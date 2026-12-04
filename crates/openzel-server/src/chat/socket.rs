//! Kết nối WebSocket: nhận tin gửi lên, đẩy tin xuống, tín hiệu "đang gõ".

use std::time::Duration;

use axum::{
    extract::{
        ws::{self, WebSocket, WebSocketUpgrade},
        State,
    },
    response::Response,
};
use openzel_protocol::{ClientFrame, ServerFrame};
use uuid::Uuid;

use super::{direct::store, Failure, Outgoing};
use crate::{devices::NO_DEVICE, groups, ApiError, App, Session};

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
