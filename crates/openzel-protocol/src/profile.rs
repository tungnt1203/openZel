//! Hồ sơ.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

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
pub struct Privacy {
    pub show_online: bool,
}
