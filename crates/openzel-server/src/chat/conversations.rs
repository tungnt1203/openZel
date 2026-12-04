//! Danh sách hội thoại, chấp nhận, trạng thái nhóm mã hoá và lịch sử tin.

use axum::{
    extract::{Path, Query, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{Conversation, GroupInfo, Message, MessageKind, User};
use serde::Deserialize;
use uuid::Uuid;

use super::NOT_FOUND;
use crate::{devices::NO_DEVICE, groups, social, ApiError, App, Session};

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
