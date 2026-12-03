//! Hội thoại, gửi tin qua WebSocket và đồng bộ.

use std::time::Duration;

use axum::{
    extract::{
        ws::{self, WebSocket, WebSocketUpgrade},
        Path, Query, State,
    },
    http::StatusCode,
    response::Response,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{
    ClientFrame, Conversation, GroupInfo, Message, MessageKind, ServerFrame, User,
};
use serde::Deserialize;
use uuid::Uuid;

use crate::{
    devices::{decode, NO_DEVICE},
    groups, mls, social, ApiError, App, Session,
};

pub(crate) const MAX_CIPHERTEXT: usize = 32 * 1024;
const MAX_PENDING: i32 = 5;
const NOT_FOUND: ApiError = ApiError(StatusCode::NOT_FOUND, "not_found");

pub(crate) async fn list(
    State(app): State<App>,
    session: Session,
) -> Result<Json<Vec<Conversation>>, ApiError> {
    let rows: Vec<(Uuid, Uuid, String, i64, bool)> = sqlx::query_as(
        "SELECT c.id, u.id, u.display_name, c.last_seq,
                NOT CASE WHEN c.user_low = $1 THEN c.low_accepted ELSE c.high_accepted END
         FROM conversations c
         JOIN users u ON u.id = CASE WHEN c.user_low = $1 THEN c.user_high ELSE c.user_low END
         WHERE c.user_low = $1 OR c.user_high = $1
         ORDER BY c.id",
    )
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    let mut users: Vec<Uuid> = rows.iter().map(|r| r.1).collect();
    users.push(session.user_id);
    let keys: Vec<(Uuid, Vec<u8>)> = sqlx::query_as(
        "SELECT user_id, signature_public_key FROM devices
         WHERE user_id = ANY($1) AND revoked_at IS NULL",
    )
    .bind(&users)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|(id, peer, display_name, last_seq, pending)| Conversation {
                id,
                peer: User { id: peer, display_name },
                last_seq,
                pending,
                device_keys: keys
                    .iter()
                    .filter(|(user, _)| *user == peer || *user == session.user_id)
                    .map(|(_, key)| BASE64_STANDARD.encode(key))
                    .collect(),
            })
            .collect(),
    ))
}

/// Người gọi đọc được tin sau mốc nào. 404 nếu không thuộc hội thoại.
async fn readable_after(app: &App, conversation: Uuid, me: Uuid) -> Result<i64, ApiError> {
    let joined: Option<i64> =
        sqlx::query_scalar("SELECT joined_seq FROM group_members WHERE conversation_id = $1 AND user_id = $2")
            .bind(conversation)
            .bind(me)
            .fetch_optional(&app.db)
            .await?;
    match joined {
        Some(seq) => Ok(seq),
        None => peer_of(app, conversation, me).await.map(|_| 0),
    }
}

/// Trả về người còn lại, hoặc 404 nếu người gọi không thuộc hội thoại.
async fn peer_of(app: &App, conversation: Uuid, me: Uuid) -> Result<Uuid, ApiError> {
    sqlx::query_scalar(
        "SELECT CASE WHEN user_low = $2 THEN user_high ELSE user_low END
         FROM conversations WHERE id = $1 AND (user_low = $2 OR user_high = $2)",
    )
    .bind(conversation)
    .bind(me)
    .fetch_optional(&app.db)
    .await?
    .ok_or(NOT_FOUND)
}

pub(crate) async fn accept(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    peer_of(&app, id, session.user_id).await?;
    sqlx::query(
        "UPDATE conversations SET
             low_accepted = low_accepted OR user_low = $2,
             high_accepted = high_accepted OR user_high = $2,
             low_unaccepted_count = CASE WHEN user_low = $2 THEN 0 ELSE low_unaccepted_count END,
             high_unaccepted_count = CASE WHEN user_high = $2 THEN 0 ELSE high_unaccepted_count END
         WHERE id = $1",
    )
    .bind(id)
    .bind(session.user_id)
    .execute(&app.db)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn group_info(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<Json<GroupInfo>, ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    let mut db = app.db.acquire().await?;
    if groups::is_group(&app, id).await? {
        readable_after(&app, id, session.user_id).await?;
    } else {
        let peer = peer_of(&app, id, session.user_id).await?;
        if social::blocked_either_way(&mut db, session.user_id, peer).await? {
            return Err(ApiError(StatusCode::FORBIDDEN, "not_allowed"));
        }
    }
    let (data, epoch): (Vec<u8>, i64) =
        sqlx::query_as("SELECT group_info, epoch FROM conversations WHERE id = $1")
            .bind(id)
            .fetch_one(&mut *db)
            .await?;
    Ok(Json(GroupInfo { group_info: BASE64_STANDARD.encode(data), epoch }))
}

#[derive(Deserialize)]
pub(crate) struct Page {
    after: Option<i64>,
    before: Option<i64>,
    limit: Option<i64>,
}

type MessageRow = (i64, Uuid, Option<Uuid>, Uuid, String, i64, Vec<u8>, String);

/// `after`: các tin cũ nhất sau mốc. Ngược lại: các tin mới nhất trước `before`.
/// Kết quả luôn xếp theo `seq` tăng dần.
pub(crate) async fn history(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Query(page): Query<Page>,
) -> Result<Json<Vec<Message>>, ApiError> {
    let joined = readable_after(&app, id, session.user_id).await?;
    let rows: Vec<MessageRow> = sqlx::query_as(
        r#"SELECT seq, sender_id, sender_device_id, client_msg_id, kind, epoch, ciphertext,
                  to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
           FROM messages
           WHERE conversation_id = $1 AND seq > $5
             AND ($2::bigint IS NULL OR seq > $2) AND ($3::bigint IS NULL OR seq < $3)
           ORDER BY CASE WHEN $2::bigint IS NULL THEN -seq ELSE seq END
           LIMIT $4"#,
    )
    .bind(id)
    .bind(page.after)
    .bind(page.before)
    .bind(page.limit.unwrap_or(50).clamp(1, 100))
    .bind(joined)
    .fetch_all(&app.db)
    .await?;
    let mut messages: Vec<Message> = rows
        .into_iter()
        .map(|(seq, sender_id, sender_device_id, client_msg_id, kind, epoch, ciphertext, created_at)| Message {
            conversation_id: id,
            seq,
            sender_id,
            sender_device_id,
            client_msg_id,
            kind: match kind.as_str() {
                "welcome" => MessageKind::Welcome,
                "commit" => MessageKind::Commit,
                "receipt" => MessageKind::Receipt,
                _ => MessageKind::Application,
            },
            epoch,
            ciphertext: BASE64_STANDARD.encode(ciphertext),
            created_at,
        })
        .collect();
    messages.sort_by_key(|m| m.seq);
    Ok(Json(messages))
}

pub(crate) async fn websocket(
    State(app): State<App>,
    session: Session,
    upgrade: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    Ok(upgrade
        .max_message_size(512 * 1024)
        .on_upgrade(move |socket| serve(app, session, socket)))
}

fn json(frame: &ServerFrame) -> String {
    serde_json::to_string(frame).expect("frame luon ma hoa duoc")
}

async fn serve(app: App, session: Session, mut socket: WebSocket) {
    let (id, mut outgoing) = app.hub.connect(session.user_id, session.token_hash.clone());
    let mut ping = tokio::time::interval(Duration::from_secs(30));
    loop {
        let reply = tokio::select! {
            pushed = outgoing.recv() => match pushed {
                Some(frame) => ws::Message::text(frame),
                None => break,
            },
            _ = ping.tick() => ws::Message::Ping(Default::default()),
            received = socket.recv() => match received {
                Some(Ok(ws::Message::Text(text))) => match handle(&app, &session, &text).await {
                    Some(frame) => ws::Message::text(json(&frame)),
                    None => continue,
                },
                Some(Ok(ws::Message::Ping(_) | ws::Message::Pong(_))) => continue,
                _ => break,
            },
        };
        if socket.send(reply).await.is_err() {
            break;
        }
    }
    app.hub.disconnect(session.user_id, id);
    if let Err(e) = sqlx::query("UPDATE users SET last_seen = now() WHERE id = $1")
        .bind(session.user_id)
        .execute(&app.db)
        .await
    {
        eprintln!("database: {e}");
    }
}

pub(crate) enum Failure {
    Code(&'static str),
    Database(sqlx::Error),
}

impl From<sqlx::Error> for Failure {
    fn from(e: sqlx::Error) -> Self {
        Failure::Database(e)
    }
}

impl From<&'static str> for Failure {
    fn from(code: &'static str) -> Self {
        Failure::Code(code)
    }
}

/// Cả hai bên đã chấp nhận cuộc chat, không ai chặn ai, và phiên còn hiệu lực.
async fn may_share_presence(app: &App, session: &Session, to: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1 FROM conversations c
             WHERE c.user_low = LEAST($1::uuid, $2::uuid) AND c.user_high = GREATEST($1::uuid, $2::uuid)
               AND c.low_accepted AND c.high_accepted)
         AND NOT EXISTS (
             SELECT 1 FROM blocks
             WHERE (blocker_id = $1 AND blocked_id = $2) OR (blocker_id = $2 AND blocked_id = $1))
         AND EXISTS (SELECT 1 FROM sessions WHERE token_hash = $3 AND expires_at > now())",
    )
    .bind(session.user_id)
    .bind(to)
    .bind(&session.token_hash)
    .fetch_one(&app.db)
    .await
}

/// Không báo lỗi: người gửi không cần biết tín hiệu có tới hay không.
async fn typing(app: &App, session: &Session, to: Uuid) {
    if to == session.user_id || !app.typing.take(&session.user_id.to_string()) {
        return;
    }
    match groups::is_group(app, to).await {
        Ok(true) => return groups::typing(app, session, to).await,
        Ok(false) => {}
        Err(e) => return eprintln!("database: {e}"),
    }
    match may_share_presence(app, session, to).await {
        Ok(true) => app.hub.push(to, &json(&ServerFrame::Typing { from: session.user_id, group: None }), &[]),
        Ok(false) => {}
        Err(e) => eprintln!("database: {e}"),
    }
}

async fn handle(app: &App, session: &Session, text: &str) -> Option<ServerFrame> {
    let (to, client_msg_id, kind, epoch, ciphertext, group_info, welcome) = match serde_json::from_str(text) {
        Ok(ClientFrame::Send { to, client_msg_id, kind, epoch, ciphertext, group_info, welcome }) => {
            (to, client_msg_id, kind, epoch, ciphertext, group_info, welcome)
        }
        Ok(ClientFrame::Typing { to }) => {
            typing(app, session, to).await;
            return None;
        }
        Err(_) => return Some(ServerFrame::Error { client_msg_id: None, code: "invalid".into() }),
    };
    let outgoing = Outgoing { to, client_msg_id, kind, epoch, ciphertext, group_info, welcome };
    let stored = match groups::is_group(app, to).await {
        Ok(true) => groups::store(app, session, outgoing).await.map(|(seq, delivery)| match delivery {
            Some((messages, members)) => (to, seq, Some((messages, members))),
            None => (to, seq, None),
        }),
        Ok(false) => store(app, session, outgoing)
            .await
            .map(|(id, seq, message)| (id, seq, message.map(|m| (vec![m], vec![to, session.user_id])))),
        Err(e) => Err(e.into()),
    };
    Some(match stored {
        Ok((conversation_id, seq, delivery)) => {
            // Chỉ đẩy tin sau khi transaction đã commit.
            if let Some((messages, recipients)) = delivery {
                // Tới mọi thiết bị của người nhận, và máy khác của người gửi.
                for message in messages {
                    let frame = json(&ServerFrame::Message(message));
                    for user in &recipients {
                        let skip: &[u8] = if *user == session.user_id { &session.token_hash } else { &[] };
                        app.hub.push(*user, &frame, skip);
                    }
                }
            }
            ServerFrame::Ack { client_msg_id, conversation_id, seq }
        }
        Err(failure) => {
            let code = match failure {
                Failure::Code(code) => code,
                Failure::Database(e) => {
                    eprintln!("database: {e}");
                    "internal"
                }
            };
            ServerFrame::Error { client_msg_id: Some(client_msg_id), code: code.into() }
        }
    })
}

pub(crate) struct Outgoing {
    pub to: Uuid,
    pub client_msg_id: Uuid,
    pub kind: MessageKind,
    pub epoch: i64,
    pub ciphertext: String,
    pub group_info: Option<String>,
    pub welcome: Option<String>,
}

#[derive(sqlx::FromRow)]
struct PairState {
    id: Uuid,
    epoch: i64,
    recipient_accepted: bool,
    recipient_count: i32,
}

/// Kiểm tra quyền, cấp `seq` và lưu trong một transaction.
async fn store(
    app: &App,
    session: &Session,
    msg: Outgoing,
) -> Result<(Uuid, i64, Option<Message>), Failure> {
    let me = session.user_id;
    // Chat 1-1 không thêm người bằng commit.
    if msg.welcome.is_some() {
        return Err("invalid".into());
    }
    let ciphertext = decode(&msg.ciphertext, MAX_CIPHERTEXT).ok_or("invalid")?;
    let group_info = match (msg.kind, &msg.group_info) {
        (MessageKind::Application | MessageKind::Receipt, _) => None,
        (_, Some(data)) => Some(decode(data, MAX_CIPHERTEXT).ok_or("invalid")?),
        (_, None) => return Err("invalid".into()),
    };
    if msg.epoch < 0 {
        return Err("invalid".into());
    }
    let (mut tx, low, high) = social::lock_pair(app, me, msg.to).await.map_err(|e| e.1)?;

    // Phiên có thể đã bị huỷ (đăng xuất, đổi máy) sau khi mở WebSocket.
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

    // Gửi lại: trả đúng ack cũ, không lưu và không tính vào giới hạn.
    let existing: Option<(Uuid, i64)> = sqlx::query_as(
        "SELECT conversation_id, seq FROM messages WHERE sender_id = $1 AND client_msg_id = $2",
    )
    .bind(me)
    .bind(msg.client_msg_id)
    .fetch_optional(&mut *tx)
    .await?;
    if let Some((conversation, seq)) = existing {
        return Ok((conversation, seq, None));
    }

    if social::blocked_either_way(&mut tx, me, msg.to).await? {
        return Err("cannot_send".into());
    }
    let limiter = if msg.kind == MessageKind::Receipt { &app.receipts } else { &app.sends };
    if !limiter.take(&me.to_string()) {
        return Err("too_many_requests".into());
    }

    let i_am_low = me == low;
    let found: Option<PairState> = sqlx::query_as(
        "SELECT id, epoch,
                CASE WHEN $3 THEN high_accepted ELSE low_accepted END AS recipient_accepted,
                CASE WHEN $3 THEN high_unaccepted_count ELSE low_unaccepted_count END AS recipient_count
         FROM conversations WHERE user_low = $1 AND user_high = $2",
    )
    .bind(low)
    .bind(high)
    .bind(i_am_low)
    .fetch_optional(&mut *tx)
    .await?;

    let (conversation, recipient_accepted) = match (&found, msg.kind) {
        (None, MessageKind::Welcome) => {
            let friends: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM friendships
                 WHERE user_low = $1 AND user_high = $2 AND status = 'accepted')",
            )
            .bind(low)
            .bind(high)
            .fetch_one(&mut *tx)
            .await?;
            if !friends && !app.new_strangers.take(&me.to_string()) {
                return Err("too_many_requests".into());
            }
            let id = Uuid::new_v4();
            sqlx::query(
                "INSERT INTO conversations
                     (id, user_low, user_high, epoch, group_info, low_accepted, high_accepted)
                 VALUES ($1, $2, $3, $4, $5, $6, $7)",
            )
            .bind(id)
            .bind(low)
            .bind(high)
            .bind(msg.epoch)
            .bind(&group_info)
            .bind(friends || i_am_low)
            .bind(friends || !i_am_low)
            .execute(&mut *tx)
            .await?;
            (id, friends)
        }
        (None, _) => return Err("no_group".into()),
        (Some(_), MessageKind::Welcome) => return Err("group_exists".into()),
        (Some(c), _) if c.epoch != msg.epoch => return Err("stale_epoch".into()),
        (Some(c), _) => (c.id, c.recipient_accepted),
    };

    // Chỉ nhận welcome và commit mà server kiểm tra được.
    if matches!(msg.kind, MessageKind::Welcome | MessageKind::Commit) {
        let devices: mls::Devices = sqlx::query_as::<_, (Vec<u8>, Uuid)>(
            "SELECT signature_public_key, user_id FROM devices
             WHERE user_id IN ($1, $2) AND revoked_at IS NULL",
        )
        .bind(low)
        .bind(high)
        .fetch_all(&mut *tx)
        .await?
        .into_iter()
        .collect();
        let key: Vec<u8> = sqlx::query_scalar("SELECT signature_public_key FROM devices WHERE id = $1")
            .bind(session.device_id)
            .fetch_one(&mut *tx)
            .await?;
        let sender = mls::Sender { user: me, key: &key };
        let info = group_info.as_deref().ok_or("invalid")?;
        let valid = if msg.kind == MessageKind::Welcome {
            mls::new_group(&format!("{low}:{high}"), info, msg.epoch, &sender, &devices)
        } else {
            let previous: Vec<u8> = sqlx::query_scalar("SELECT group_info FROM conversations WHERE id = $1")
                .bind(conversation)
                .fetch_one(&mut *tx)
                .await?;
            mls::commit(&previous, &ciphertext, info, &sender, &devices, false).map(|_| ())
        };
        valid.ok_or("invalid_commit")?;
    }

    match msg.kind {
        MessageKind::Commit => {
            sqlx::query("UPDATE conversations SET epoch = epoch + 1, group_info = $2 WHERE id = $1")
                .bind(conversation)
                .bind(&group_info)
                .execute(&mut *tx)
                .await?;
        }
        MessageKind::Application => {
            let count = found.as_ref().map_or(0, |c| c.recipient_count);
            if !recipient_accepted && count >= MAX_PENDING {
                return Err("pending_limit".into());
            }
            // Gửi tin là chấp nhận cuộc chat ở phía mình.
            sqlx::query(
                "UPDATE conversations SET
                     low_accepted = low_accepted OR $2,
                     high_accepted = high_accepted OR NOT $2,
                     low_unaccepted_count = CASE
                         WHEN $2 THEN 0 WHEN low_accepted THEN 0 ELSE low_unaccepted_count + 1 END,
                     high_unaccepted_count = CASE
                         WHEN NOT $2 THEN 0 WHEN high_accepted THEN 0 ELSE high_unaccepted_count + 1 END
                 WHERE id = $1",
            )
            .bind(conversation)
            .bind(i_am_low)
            .execute(&mut *tx)
            .await?;
        }
        // Người chưa chấp nhận cuộc chat không để lộ là đã đọc, và cũng không nhận được.
        MessageKind::Receipt => {
            let both: bool = sqlx::query_scalar(
                "SELECT low_accepted AND high_accepted FROM conversations WHERE id = $1",
            )
            .bind(conversation)
            .fetch_one(&mut *tx)
            .await?;
            if !both {
                return Err("cannot_send".into());
            }
        }
        MessageKind::Welcome => {}
    }

    let seq: i64 = sqlx::query_scalar(
        "UPDATE conversations SET last_seq = last_seq + 1 WHERE id = $1 RETURNING last_seq",
    )
    .bind(conversation)
    .fetch_one(&mut *tx)
    .await?;
    let kind = match msg.kind {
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
    .bind(conversation)
    .bind(seq)
    .bind(me)
    .bind(msg.client_msg_id)
    .bind(kind)
    .bind(msg.epoch)
    .bind(ciphertext)
    .bind(session.device_id)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    let message = Message {
        conversation_id: conversation,
        seq,
        sender_id: me,
        sender_device_id: session.device_id,
        client_msg_id: msg.client_msg_id,
        kind: msg.kind,
        epoch: msg.epoch,
        ciphertext: msg.ciphertext,
        created_at,
    };
    Ok((conversation, seq, Some(message)))
}
