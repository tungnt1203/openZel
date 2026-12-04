//! Chat nhóm: thành viên, quyền và gửi tin. Server quyết định ai ở trong nhóm;
//! các máy tự vào nhóm MLS (external commit) và tự xoá người không còn ở đó.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{
    Group, GroupMember, GroupName, GroupSettings, JoinCode, JoinRequest, Joined, Message, MessageKind,
    NewGroup, NewMember, Role, ServerFrame,
};
use sqlx::{PgConnection, Postgres, Transaction};
use uuid::Uuid;

use crate::{
    chat::{Failure, Outgoing, MAX_CIPHERTEXT},
    devices::{decode, NO_DEVICE},
    invalid, mls, ApiError, App, Session, TOO_MANY,
};

const MAX_MEMBERS: usize = 50;
const NOT_FOUND: ApiError = ApiError(StatusCode::NOT_FOUND, "not_found");
const NOT_ALLOWED: ApiError = ApiError(StatusCode::FORBIDDEN, "not_allowed");

fn valid_name(name: &str) -> Result<String, ApiError> {
    let name = name.trim();
    if !(1..=50).contains(&name.chars().count()) || name.chars().any(char::is_control) {
        return Err(invalid("invalid_group_name"));
    }
    Ok(name.into())
}

async fn friends(db: &mut PgConnection, a: Uuid, b: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM friendships
         WHERE user_low = LEAST($1::uuid, $2::uuid) AND user_high = GREATEST($1::uuid, $2::uuid)
           AND status = 'accepted')",
    )
    .bind(a)
    .bind(b)
    .fetch_one(db)
    .await
}

/// Quyền của một thành viên.
#[derive(Clone, Copy)]
struct Rank {
    admin: bool,
    deputy: bool,
}

impl Rank {
    /// Trưởng hoặc phó nhóm.
    fn manages(self) -> bool {
        self.admin || self.deputy
    }
}

/// Khoá dòng nhóm, để đổi thành viên và gửi tin được xử lý lần lượt.
/// Trả về quyền của người gọi; người ngoài nhận 404.
async fn lock(app: &App, id: Uuid, me: Uuid) -> Result<(Transaction<'static, Postgres>, Rank), ApiError> {
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT 1 FROM conversations WHERE id = $1 FOR UPDATE")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    let (admin, deputy) = rank(&mut tx, id, me).await?.ok_or(NOT_FOUND)?;
    Ok((tx, Rank { admin, deputy }))
}

async fn rank(db: &mut PgConnection, id: Uuid, user: Uuid) -> Result<Option<(bool, bool)>, sqlx::Error> {
    sqlx::query_as("SELECT admin, deputy FROM group_members WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .fetch_optional(db)
        .await
}

/// Thêm một người, kiểm tra giới hạn số thành viên. Gọi khi đã khoá dòng nhóm.
async fn insert_member(tx: &mut PgConnection, id: Uuid, user: Uuid) -> Result<(), ApiError> {
    sqlx::query(
        "INSERT INTO group_members (conversation_id, user_id, joined_seq)
         SELECT $1, $2, last_seq FROM conversations WHERE id = $1
         ON CONFLICT DO NOTHING",
    )
    .bind(id)
    .bind(user)
    .execute(&mut *tx)
    .await?;
    sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_one(tx)
        .await?;
    if count > MAX_MEMBERS as i64 {
        return Err(invalid("invalid_members"));
    }
    Ok(())
}

pub(crate) async fn create(
    State(app): State<App>,
    session: Session,
    Json(req): Json<NewGroup>,
) -> Result<(StatusCode, Json<openzel_protocol::GroupCreated>), ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    let name = valid_name(&req.name)?;
    let mut members = req.members;
    members.sort();
    members.dedup();
    members.retain(|m| *m != session.user_id);
    if members.is_empty() || members.len() >= MAX_MEMBERS {
        return Err(invalid("invalid_members"));
    }
    if !app.new_groups.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let mut tx = app.db.begin().await?;
    for member in &members {
        if !friends(&mut tx, session.user_id, *member).await? {
            return Err(NOT_ALLOWED);
        }
    }
    let id = Uuid::new_v4();
    // `group_info` rỗng: chưa có nhóm MLS, chờ `welcome` đầu tiên.
    sqlx::query(
        "INSERT INTO conversations (id, name, epoch, group_info, low_accepted, high_accepted)
         VALUES ($1, $2, 0, ''::bytea, false, false)",
    )
    .bind(id)
    .bind(name)
    .execute(&mut *tx)
    .await?;
    members.push(session.user_id);
    for member in members {
        sqlx::query(
            "INSERT INTO group_members (conversation_id, user_id, admin, joined_seq) VALUES ($1, $2, $3, 0)",
        )
        .bind(id)
        .bind(member)
        .bind(member == session.user_id)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok((StatusCode::CREATED, Json(openzel_protocol::GroupCreated { id })))
}

pub(crate) async fn list(State(app): State<App>, session: Session) -> Result<Json<Vec<Group>>, ApiError> {
    let groups: Vec<(Uuid, String, i64, bool, bool, Option<Uuid>, bool)> = sqlx::query_as(
        "SELECT c.id, c.name, c.last_seq, c.admins_only, c.approval, c.link_code, m.admin OR m.deputy
         FROM conversations c
         JOIN group_members m ON m.conversation_id = c.id
         WHERE m.user_id = $1 ORDER BY c.id",
    )
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    let mut result = Vec::with_capacity(groups.len());
    for (id, name, last_seq, admins_only, approval, link_code, manages) in groups {
        let requests: Vec<(Uuid, String)> = sqlx::query_as(
            "SELECT u.id, u.display_name FROM join_requests r JOIN users u ON u.id = r.user_id
             WHERE r.conversation_id = $1 AND $2 ORDER BY r.created_at, u.id",
        )
        .bind(id)
        .bind(manages)
        .fetch_all(&app.db)
        .await?;
        let members: Vec<(Uuid, String, bool, bool)> = sqlx::query_as(
            "SELECT u.id, u.display_name, m.admin, m.deputy FROM group_members m JOIN users u ON u.id = m.user_id
             WHERE m.conversation_id = $1 ORDER BY m.joined_at, u.id",
        )
        .bind(id)
        .fetch_all(&app.db)
        .await?;
        let keys: Vec<Vec<u8>> = sqlx::query_scalar(
            "SELECT d.signature_public_key FROM devices d
             JOIN group_members m ON m.user_id = d.user_id
             WHERE m.conversation_id = $1 AND d.revoked_at IS NULL",
        )
        .bind(id)
        .fetch_all(&app.db)
        .await?;
        result.push(Group {
            id,
            name,
            last_seq,
            members: members
                .into_iter()
                .map(|(id, display_name, admin, deputy)| GroupMember { id, display_name, admin, deputy })
                .collect(),
            device_keys: keys.iter().map(|k| BASE64_STANDARD.encode(k)).collect(),
            admins_only,
            approval,
            link_code: link_code.filter(|_| manages),
            requests: requests.into_iter().map(|(id, display_name)| JoinRequest { id, display_name }).collect(),
        });
    }
    Ok(Json(result))
}

pub(crate) async fn rename(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<GroupName>,
) -> Result<StatusCode, ApiError> {
    let name = valid_name(&req.name)?;
    let (mut tx, rank) = lock(&app, id, session.user_id).await?;
    if !rank.manages() {
        return Err(NOT_ALLOWED);
    }
    sqlx::query("UPDATE conversations SET name = $2 WHERE id = $1")
        .bind(id)
        .bind(name)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Trưởng và phó nhóm được thêm, và chỉ thêm bạn bè của mình.
pub(crate) async fn add(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<NewMember>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, rank) = lock(&app, id, session.user_id).await?;
    if !rank.manages() || !friends(&mut tx, session.user_id, req.user_id).await? {
        return Err(NOT_ALLOWED);
    }
    insert_member(&mut tx, id, req.user_id).await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Tự rời nhóm; trưởng nhóm xoá được mọi người; phó nhóm chỉ xoá thành viên thường.
pub(crate) async fn remove(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if user != session.user_id && !me.admin {
        let target = rank(&mut tx, id, user).await?;
        if !me.deputy || target.is_some_and(|(admin, deputy)| admin || deputy) {
            return Err(NOT_ALLOWED);
        }
    }
    let removed = sqlx::query("DELETE FROM group_members WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    if removed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    // Không còn trưởng nhóm thì phó nhóm, rồi người vào sớm nhất, lên thay.
    sqlx::query(
        "UPDATE group_members SET admin = true, deputy = false
         WHERE conversation_id = $1
           AND user_id = (SELECT user_id FROM group_members WHERE conversation_id = $1
                          ORDER BY deputy DESC, joined_at, user_id LIMIT 1)
           AND NOT EXISTS (SELECT 1 FROM group_members WHERE conversation_id = $1 AND admin)",
    )
    .bind(id)
    .execute(&mut *tx)
    .await?;
    sqlx::query("UPDATE conversations SET stale = (group_info <> ''::bytea) WHERE id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    // Không còn ai thì xoá luôn.
    sqlx::query(
        "DELETE FROM conversations WHERE id = $1
         AND NOT EXISTS (SELECT 1 FROM group_members WHERE conversation_id = $1)",
    )
    .bind(id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    notify(&app, id, &[user]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Chỉ trưởng nhóm cử và bỏ phó nhóm.
pub(crate) async fn set_role(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
    Json(req): Json<Role>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if !me.admin || user == session.user_id {
        return Err(NOT_ALLOWED);
    }
    let changed =
        sqlx::query("UPDATE group_members SET deputy = $3 WHERE conversation_id = $1 AND user_id = $2")
            .bind(id)
            .bind(user)
            .bind(req.deputy)
            .execute(&mut *tx)
            .await?;
    if changed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Chỉ trưởng nhóm đổi cài đặt.
pub(crate) async fn settings(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<GroupSettings>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if !me.admin {
        return Err(NOT_ALLOWED);
    }
    let current: Option<Uuid> = sqlx::query_scalar("SELECT link_code FROM conversations WHERE id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let on = req.link.unwrap_or(current.is_some());
    let code = on.then(|| current.filter(|_| !req.new_link).unwrap_or_else(Uuid::new_v4));
    // Vừa bật link thì duyệt thành viên cũng bật, trừ khi nói rõ khác đi.
    let approval = req.approval.or((current.is_none() && on).then_some(true));
    sqlx::query(
        "UPDATE conversations SET link_code = $2, approval = COALESCE($3, approval),
             admins_only = COALESCE($4, admins_only)
         WHERE id = $1",
    )
    .bind(id)
    .bind(code)
    .bind(approval)
    .bind(req.admins_only)
    .execute(&mut *tx)
    .await?;
    if code.is_none() {
        sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Vào nhóm bằng link. Mã sai, link tắt và bị chặn đều trả 404 như nhau.
pub(crate) async fn join(
    State(app): State<App>,
    session: Session,
    Json(req): Json<JoinCode>,
) -> Result<Json<Joined>, ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    if !app.joins.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let mut tx = app.db.begin().await?;
    let (id, name, approval): (Uuid, String, bool) =
        sqlx::query_as("SELECT id, name, approval FROM conversations WHERE link_code = $1 FOR UPDATE")
            .bind(req.code)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or(NOT_FOUND)?;
    if rank(&mut tx, id, session.user_id).await?.is_some() {
        return Ok(Json(Joined { group_id: id, name, pending: false }));
    }
    let blocked: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM blocks b JOIN group_members m ON m.conversation_id = $1 AND m.admin
         WHERE (b.blocker_id = m.user_id AND b.blocked_id = $2)
            OR (b.blocker_id = $2 AND b.blocked_id = m.user_id))",
    )
    .bind(id)
    .bind(session.user_id)
    .fetch_one(&mut *tx)
    .await?;
    if blocked {
        return Err(NOT_FOUND);
    }
    if approval {
        sqlx::query(
            "INSERT INTO join_requests (conversation_id, user_id)
             SELECT $1, $2 WHERE (SELECT count(*) FROM join_requests WHERE conversation_id = $1) < 100
             ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    } else {
        insert_member(&mut tx, id, session.user_id).await?;
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(Json(Joined { group_id: id, name, pending: approval }))
}

pub(crate) async fn approve(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let mut tx = take_request(&app, id, session.user_id, user).await?;
    insert_member(&mut tx, id, user).await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn reject(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    take_request(&app, id, session.user_id, user).await?.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Gỡ một yêu cầu khỏi danh sách chờ; chỉ trưởng và phó nhóm.
async fn take_request(
    app: &App,
    id: Uuid,
    me: Uuid,
    user: Uuid,
) -> Result<Transaction<'static, Postgres>, ApiError> {
    let (mut tx, rank) = lock(app, id, me).await?;
    if !rank.manages() {
        return Err(NOT_ALLOWED);
    }
    let taken = sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    if taken.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    Ok(tx)
}

async fn member_ids(app: &App, id: Uuid) -> Result<Vec<Uuid>, sqlx::Error> {
    sqlx::query_scalar("SELECT user_id FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_all(&app.db)
        .await
}

/// Báo các máy đang mở để đồng bộ lại.
async fn notify(app: &App, id: Uuid, also: &[Uuid]) -> Result<(), sqlx::Error> {
    for user in member_ids(app, id).await?.iter().chain(also) {
        app.hub.push(*user, r#"{"type":"changed"}"#, &[]);
    }
    Ok(())
}

pub(crate) async fn is_group(app: &App, id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM conversations WHERE id = $1 AND user_low IS NULL)")
        .bind(id)
        .fetch_one(&app.db)
        .await
}

/// "Đang gõ" tới các thành viên khác. Người ngoài nhóm thì bỏ qua.
pub(crate) async fn typing(app: &App, session: &Session, id: Uuid) {
    let members = match member_ids(app, id).await {
        Ok(members) if members.contains(&session.user_id) => members,
        Ok(_) => return,
        Err(e) => return eprintln!("database: {e}"),
    };
    let frame = ServerFrame::Typing { from: session.user_id, group: Some(id) };
    let Ok(frame) = serde_json::to_string(&frame) else { return };
    for user in members {
        if user != session.user_id {
            app.hub.push(user, &frame, &[]);
        }
    }
}

/// Lưu tin gửi vào nhóm. Trả thêm danh sách người nhận để đẩy tin.
pub(crate) async fn store(
    app: &App,
    session: &Session,
    msg: Outgoing,
) -> Result<(i64, Option<(Vec<Message>, Vec<Uuid>)>), Failure> {
    let me = session.user_id;
    let id = msg.to;
    // Nhóm đông thì `welcome` và `group_info` lớn hơn một tin thường.
    let max = match msg.kind {
        MessageKind::Application | MessageKind::Receipt => MAX_CIPHERTEXT,
        _ => 4 * MAX_CIPHERTEXT,
    };
    let ciphertext = decode(&msg.ciphertext, max).ok_or("invalid")?;
    let welcome = match &msg.welcome {
        Some(data) if msg.kind == MessageKind::Commit => {
            Some(decode(data, 4 * MAX_CIPHERTEXT).ok_or("invalid")?)
        }
        Some(_) => return Err("invalid".into()),
        None => None,
    };
    let group_info = match (msg.kind, &msg.group_info) {
        (MessageKind::Application | MessageKind::Receipt, _) => None,
        (MessageKind::Welcome | MessageKind::Commit, Some(data)) => {
            Some(decode(data, 4 * MAX_CIPHERTEXT).ok_or("invalid")?)
        }
        _ => return Err("invalid".into()),
    };
    let (mut tx, rank) = lock(app, id, me).await.map_err(|_| "cannot_send")?;
    let alive: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM sessions s JOIN devices d ON d.id = s.device_id
         WHERE s.token_hash = $1 AND s.expires_at > now() AND d.revoked_at IS NULL)",
    )
    .bind(&session.token_hash)
    .fetch_one(&mut *tx)
    .await?;
    if !alive {
        return Err("unauthorized".into());
    }
    let existing: Option<(Uuid, i64)> = sqlx::query_as(
        "SELECT conversation_id, seq FROM messages WHERE sender_id = $1 AND client_msg_id = $2",
    )
    .bind(me)
    .bind(msg.client_msg_id)
    .fetch_optional(&mut *tx)
    .await?;
    if let Some((conversation, seq)) = existing {
        return if conversation == id { Ok((seq, None)) } else { Err("invalid".into()) };
    }
    let limiter = if msg.kind == MessageKind::Receipt { &app.receipts } else { &app.sends };
    if !limiter.take(&me.to_string()) {
        return Err("too_many_requests".into());
    }
    let (epoch, previous, stale, admins_only): (i64, Vec<u8>, bool, bool) =
        sqlx::query_as("SELECT epoch, group_info, stale, admins_only FROM conversations WHERE id = $1")
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
    // Server không đọc được nội dung nên cảm xúc, bình chọn cũng bị chặn theo.
    if admins_only && msg.kind == MessageKind::Application && !rank.manages() {
        return Err("admins_only".into());
    }
    match msg.kind {
        MessageKind::Welcome if !previous.is_empty() => return Err("group_exists".into()),
        MessageKind::Welcome => {}
        _ if previous.is_empty() => return Err("no_group".into()),
        _ if msg.epoch != epoch => return Err("stale_epoch".into()),
        // Phải xoá người đã rời khỏi nhóm MLS trước: client đồng bộ rồi mã hoá lại.
        MessageKind::Application | MessageKind::Receipt if stale => return Err("stale_epoch".into()),
        _ => {}
    }
    if let Some(info) = &group_info {
        let devices: mls::Devices = sqlx::query_as::<_, (Vec<u8>, Uuid)>(
            "SELECT d.signature_public_key, d.user_id FROM devices d
             JOIN group_members m ON m.user_id = d.user_id
             WHERE m.conversation_id = $1 AND d.revoked_at IS NULL",
        )
        .bind(id)
        .fetch_all(&mut *tx)
        .await?
        .into_iter()
        .collect();
        let key: Vec<u8> = sqlx::query_scalar("SELECT signature_public_key FROM devices WHERE id = $1")
            .bind(session.device_id)
            .fetch_one(&mut *tx)
            .await?;
        let sender = mls::Sender { user: me, key: &key };
        // `clean`: mọi lá còn lại đều thuộc thành viên hiện tại.
        let clean = if msg.kind == MessageKind::Welcome {
            mls::new_group(&id.to_string(), info, msg.epoch, &sender, &devices).map(|()| true)
        } else {
            mls::commit(&previous, &ciphertext, info, &sender, &devices, true)
        }
        .ok_or("invalid_commit")?;
        let next = if msg.kind == MessageKind::Welcome { msg.epoch } else { epoch + 1 };
        sqlx::query("UPDATE conversations SET epoch = $2, group_info = $3, stale = $4 WHERE id = $1")
            .bind(id)
            .bind(next)
            .bind(info)
            .bind(!clean)
            .execute(&mut *tx)
            .await?;
    }
    let kind = msg.kind;
    let epoch = msg.epoch;
    let first = insert(&mut tx, session, id, msg.client_msg_id, kind, epoch, ciphertext, msg.ciphertext).await?;
    let seq = first.seq;
    let mut messages = vec![first];
    // `welcome` đi ngay sau commit, trong cùng transaction.
    if let (Some(data), Some(text)) = (welcome, msg.welcome) {
        let welcome = insert(
            &mut tx, session, id, Uuid::new_v4(), MessageKind::Welcome, epoch + 1, data, text,
        )
        .await?;
        messages.push(welcome);
    }
    let recipients: Vec<Uuid> = sqlx::query_scalar("SELECT user_id FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok((seq, Some((messages, recipients))))
}

/// Cấp `seq` và lưu một tin của nhóm.
#[allow(clippy::too_many_arguments)]
async fn insert(
    tx: &mut PgConnection,
    session: &Session,
    id: Uuid,
    client_msg_id: Uuid,
    kind: MessageKind,
    epoch: i64,
    data: Vec<u8>,
    ciphertext: String,
) -> Result<Message, sqlx::Error> {
    let seq: i64 = sqlx::query_scalar(
        "UPDATE conversations SET last_seq = last_seq + 1 WHERE id = $1 RETURNING last_seq",
    )
    .bind(id)
    .fetch_one(&mut *tx)
    .await?;
    let name = match kind {
        MessageKind::Welcome => "welcome",
        MessageKind::Commit => "commit",
        MessageKind::Application => "application",
        MessageKind::Receipt => "receipt",
    };
    let created_at: String = sqlx::query_scalar(
        r#"INSERT INTO messages
               (conversation_id, seq, sender_id, client_msg_id, kind, epoch, ciphertext, sender_device_id)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
           RETURNING to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')"#,
    )
    .bind(id)
    .bind(seq)
    .bind(session.user_id)
    .bind(client_msg_id)
    .bind(name)
    .bind(epoch)
    .bind(data)
    .bind(session.device_id)
    .fetch_one(tx)
    .await?;
    Ok(Message {
        conversation_id: id,
        seq,
        sender_id: session.user_id,
        sender_device_id: session.device_id,
        client_msg_id,
        kind,
        epoch,
        ciphertext,
        created_at,
    })
}
