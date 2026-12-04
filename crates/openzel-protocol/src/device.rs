//! Thiết bị và KeyPackage.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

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
