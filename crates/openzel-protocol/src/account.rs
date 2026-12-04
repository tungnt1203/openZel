//! Đăng ký, đăng nhập, mật khẩu và lỗi chung.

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
pub struct PasswordChange {
    pub old_password: String,
    pub new_password: String,
}

#[derive(Serialize, Deserialize)]
pub struct ErrorResponse {
    pub code: String,
}
