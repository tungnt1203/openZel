//! Hội thoại, tin nhắn và khung WebSocket.

use serde::{Deserialize, Serialize};
use uuid::Uuid;
use crate::{User};

#[derive(Serialize, Deserialize)]
pub struct KeyPackages {
    pub packages: Vec<String>,
}

#[derive(Serialize, Deserialize)]
pub struct Conversation {
    pub id: Uuid,
    pub peer: User,
    pub last_seq: i64,
    /// `true`: nằm ở "Tin nhắn chờ" của người gọi.
    pub pending: bool,
    /// Khoá chữ ký của mọi thiết bị đang hoạt động của hai người.
    pub device_keys: Vec<String>,
}

#[derive(Serialize, Deserialize)]
pub struct GroupInfo {
    pub group_info: String,
    pub epoch: i64,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum MessageKind {
    Welcome,
    Commit,
    Application,
    /// "Đã xem": mã hoá như tin thường, nhưng không tính là tin nhắn.
    Receipt,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Message {
    pub conversation_id: Uuid,
    pub seq: i64,
    pub sender_id: Uuid,
    /// `None` với tin gửi trước khi có nhiều thiết bị.
    pub sender_device_id: Option<Uuid>,
    pub client_msg_id: Uuid,
    pub kind: MessageKind,
    pub epoch: i64,
    pub ciphertext: String,
    pub created_at: String,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum ClientFrame {
    Send {
        to: Uuid,
        client_msg_id: Uuid,
        kind: MessageKind,
        epoch: i64,
        ciphertext: String,
        group_info: Option<String>,
        /// Chỉ cho commit thêm người vào nhóm chat.
        #[serde(default)]
        welcome: Option<String>,
    },
    /// "Đang gõ": chuyển tiếp ngay, không lưu, không trả lời.
    Typing { to: Uuid },
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum ServerFrame {
    Ack { client_msg_id: Uuid, conversation_id: Uuid, seq: i64 },
    Message(Message),
    Typing {
        from: Uuid,
        /// Đang gõ trong nhóm nào.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        group: Option<Uuid>,
    },
    Error { client_msg_id: Option<Uuid>, code: String },
}

#[derive(Serialize, Deserialize)]
pub struct FileUploaded {
    pub id: Uuid,
}
