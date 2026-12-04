//! Bạn bè.

use serde::{Deserialize, Serialize};
use crate::{User};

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
