//! Chat nhóm: thành viên, quyền và gửi tin. Server quyết định ai ở trong nhóm;
//! các máy tự vào nhóm MLS (external commit) và tự xoá người không còn ở đó.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{
    Group, GroupMember, GroupName, Message, MessageKind, NewGroup, NewMember, ServerFrame,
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

/// Khoá dòng nhóm, để đổi thành viên và gửi tin được xử lý lần lượt.
/// Trả về `admin` của người gọi; người ngoài nhận 404.
async fn lock(app: &App, id: Uuid, me: Uuid) -> Result<(Transaction<'static, Postgres>, bool), ApiError> {
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT 1 FROM conversations WHERE id = $1 FOR UPDATE")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    let admin: Option<bool> =
        sqlx::query_scalar("SELECT admin FROM group_members WHERE conversation_id = $1 AND user_id = $2")
            .bind(id)
            .bind(me)
            .fetch_optional(&mut *tx)
            .await?;
    Ok((tx, admin.ok_or(NOT_FOUND)?))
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
    let groups: Vec<(Uuid, String, i64)> = sqlx::query_as(
        "SELECT c.id, c.name, c.last_seq FROM conversations c
         JOIN group_members m ON m.conversation_id = c.id
         WHERE m.user_id = $1 ORDER BY c.id",
    )
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    let mut result = Vec::with_capacity(groups.len());
    for (id, name, last_seq) in groups {
        let members: Vec<(Uuid, String, bool)> = sqlx::query_as(
            "SELECT u.id, u.display_name, m.admin FROM group_members m JOIN users u ON u.id = m.user_id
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
                .map(|(id, display_name, admin)| GroupMember { id, display_name, admin })
                .collect(),
            device_keys: keys.iter().map(|k| BASE64_STANDARD.encode(k)).collect(),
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
    let (mut tx, admin) = lock(&app, id, session.user_id).await?;
    if !admin {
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

/// Chỉ quản trị được thêm, và chỉ thêm bạn bè của mình.
pub(crate) async fn add(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<NewMember>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, admin) = lock(&app, id, session.user_id).await?;
    if !admin || !friends(&mut tx, session.user_id, req.user_id).await? {
        return Err(NOT_ALLOWED);
    }
    sqlx::query(
        "INSERT INTO group_members (conversation_id, user_id, joined_seq)
         SELECT $1, $2, last_seq FROM conversations WHERE id = $1
         ON CONFLICT DO NOTHING",
    )
    .bind(id)
    .bind(req.user_id)
    .execute(&mut *tx)
    .await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    if count > MAX_MEMBERS as i64 {
        return Err(invalid("invalid_members"));
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Quản trị xoá người khác, hoặc tự rời nhóm.
pub(crate) async fn remove(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, admin) = lock(&app, id, session.user_id).await?;
    if user != session.user_id && !admin {
        return Err(NOT_ALLOWED);
    }
    let removed = sqlx::query("DELETE FROM group_members WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    if removed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    // Không còn quản trị thì người vào sớm nhất lên thay.
    sqlx::query(
        "UPDATE group_members SET admin = true
         WHERE conversation_id = $1
           AND user_id = (SELECT user_id FROM group_members WHERE conversation_id = $1
                          ORDER BY joined_at, user_id LIMIT 1)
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
    let (mut tx, _) = lock(app, id, me).await.map_err(|_| "cannot_send")?;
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
    let (epoch, previous, stale): (i64, Vec<u8>, bool) =
        sqlx::query_as("SELECT epoch, group_info, stale FROM conversations WHERE id = $1")
            .bind(id)
            .fetch_one(&mut *tx)
            .await?;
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
