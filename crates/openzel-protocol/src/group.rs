//! Nhóm.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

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
    /// Đổi mỗi khi ảnh nhóm đổi; `None` là chưa đặt ảnh.
    pub avatar: Option<Uuid>,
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
