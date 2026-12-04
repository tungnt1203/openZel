//! Kiểm tra và lưu tin của chat 1-1.

use openzel_protocol::{Message, MessageKind};
use uuid::Uuid;

use super::{Failure, Outgoing, MAX_CIPHERTEXT};
use crate::{devices::decode, mls, social, App, Session};

const MAX_PENDING: i32 = 5;

#[derive(sqlx::FromRow)]
struct PairState {
    id: Uuid,
    epoch: i64,
    recipient_accepted: bool,
    recipient_count: i32,
}

/// Kiểm tra quyền, cấp `seq` và lưu trong một transaction.
pub(super) async fn store(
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
