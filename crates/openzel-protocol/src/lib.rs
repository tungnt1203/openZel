//! Kiểu dữ liệu của giao thức HTTP. App Swift phải khớp với file này.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Serialize, Deserialize)]
pub struct RegisterRequest {
    pub phone: String,
    pub password: String,
    pub display_name: String,
}

#[derive(Serialize, Deserialize)]
pub struct LoginRequest {
    pub phone: String,
    pub password: String,
}

#[derive(Serialize, Deserialize)]
pub struct LoginResponse {
    pub token: String,
    pub user: User,
}

/// Không trả số điện thoại: người gọi đã biết số khi tìm.
#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct User {
    pub id: Uuid,
    pub display_name: String,
}

#[derive(Serialize, Deserialize)]
pub struct FriendList {
    pub friends: Vec<User>,
    /// Lời mời người khác gửi cho mình.
    pub incoming: Vec<User>,
    /// Lời mời mình đã gửi.
    pub outgoing: Vec<User>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum FriendStatus {
    Pending,
    Accepted,
}

#[derive(Serialize, Deserialize)]
pub struct FriendResponse {
    pub status: FriendStatus,
}

/// Các trường `Vec<u8>` đi trên dây là base64, nên ở đây là `String`.
#[derive(Serialize, Deserialize)]
pub struct DeviceRequest {
    pub signature_public_key: String,
    #[serde(default)]
    pub name: String,
    /// Đã đủ số thiết bị thì gỡ máy đăng ký lâu nhất.
    #[serde(default)]
    pub replace_oldest: bool,
}

#[derive(Serialize, Deserialize)]
pub struct DeviceResponse {
    pub device_id: Uuid,
}

#[derive(Serialize, Deserialize)]
pub struct DeviceInfo {
    pub id: Uuid,
    pub name: String,
    pub current: bool,
}

#[derive(Serialize, Deserialize)]
pub struct KeyPackagesRequest {
    pub packages: Vec<String>,
    pub last_resort: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct KeyPackageCount {
    pub unused: i64,
}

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
pub struct NewGroup {
    pub name: String,
    pub members: Vec<Uuid>,
}

#[derive(Serialize, Deserialize)]
pub struct GroupCreated {
    pub id: Uuid,
}

#[derive(Serialize, Deserialize)]
pub struct GroupName {
    pub name: String,
}

#[derive(Serialize, Deserialize)]
pub struct NewMember {
    pub user_id: Uuid,
}

#[derive(Serialize, Deserialize)]
pub struct GroupMember {
    pub id: Uuid,
    pub display_name: String,
    /// Trưởng nhóm.
    pub admin: bool,
    pub deputy: bool,
}

#[derive(Serialize, Deserialize)]
pub struct Group {
    pub id: Uuid,
    pub name: String,
    pub last_seq: i64,
    pub members: Vec<GroupMember>,
    /// Khoá chữ ký của mọi thiết bị đang hoạt động của các thành viên.
    pub device_keys: Vec<String>,
    pub admins_only: bool,
    pub approval: bool,
    /// Chỉ trưởng và phó nhóm thấy mã link và danh sách chờ duyệt.
    pub link_code: Option<Uuid>,
    pub requests: Vec<JoinRequest>,
}

#[derive(Serialize, Deserialize)]
pub struct JoinRequest {
    pub id: Uuid,
    pub display_name: String,
}

#[derive(Serialize, Deserialize)]
pub struct GroupSettings {
    pub admins_only: Option<bool>,
    /// Bật hoặc tắt link vào nhóm.
    pub link: Option<bool>,
    /// Đổi mã, link cũ hết dùng được.
    #[serde(default)]
    pub new_link: bool,
    pub approval: Option<bool>,
}

#[derive(Serialize, Deserialize)]
pub struct Role {
    pub deputy: bool,
}

#[derive(Serialize, Deserialize)]
pub struct JoinCode {
    pub code: Uuid,
}

#[derive(Serialize, Deserialize)]
pub struct Joined {
    pub group_id: Uuid,
    pub name: String,
    /// Đang chờ duyệt.
    pub pending: bool,
}

#[derive(Serialize, Deserialize)]
pub struct ProfileIds {
    pub ids: Vec<Uuid>,
}

#[derive(Serialize, Deserialize)]
pub struct Profile {
    pub id: Uuid,
    pub display_name: String,
    pub bio: String,
    /// Phiên bản ảnh đại diện; `None` là chưa có.
    pub avatar: Option<Uuid>,
    pub cover: Option<Uuid>,
    /// `online`, `last_seen` chỉ có với bạn bè đang cho xem.
    pub online: bool,
    pub last_seen: Option<String>,
    /// Cài đặt của chính mình; `None` với người khác.
    pub show_online: Option<bool>,
    pub gender: Option<String>,
    pub birthday: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct ProfileUpdate {
    pub display_name: String,
    #[serde(default)]
    pub bio: String,
    pub gender: Option<String>,
    pub birthday: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct PasswordChange {
    pub old_password: String,
    pub new_password: String,
}

#[derive(Serialize, Deserialize)]
pub struct Privacy {
    pub show_online: bool,
}

#[derive(Serialize, Deserialize)]
pub struct FileUploaded {
    pub id: Uuid,
}

#[derive(Serialize, Deserialize)]
pub struct ErrorResponse {
    pub code: String,
}
