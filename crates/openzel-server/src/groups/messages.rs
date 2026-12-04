//! Lưu tin gửi vào nhóm và kiểm tra commit.

use openzel_protocol::{Message, MessageKind};
use sqlx::PgConnection;
use uuid::Uuid;

use super::lock;
use crate::{
    chat::{Failure, Outgoing, MAX_CIPHERTEXT},
    devices::decode,
    mls, App, Session,
};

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
