//! Hội thoại, gửi tin qua WebSocket và đồng bộ.

use crate::ApiError;
use axum::http::StatusCode;
use openzel_protocol::MessageKind;
use uuid::Uuid;

mod conversations;
mod direct;
mod socket;

pub(crate) use conversations::{accept, group_info, history, list};
pub(crate) use socket::websocket;

pub(crate) const MAX_CIPHERTEXT: usize = 32 * 1024;
const NOT_FOUND: ApiError = ApiError(StatusCode::NOT_FOUND, "not_found");

/// Một tin client muốn gửi.
pub(crate) struct Outgoing {
    pub to: Uuid,
    pub client_msg_id: Uuid,
    pub kind: MessageKind,
    pub epoch: i64,
    pub ciphertext: String,
    pub group_info: Option<String>,
    pub welcome: Option<String>,
}

/// Vì sao không gửi được.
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
