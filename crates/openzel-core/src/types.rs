//! Kiểu dữ liệu đi qua ranh giới Rust và Swift.

/// Dữ liệu cần gửi lên server sau khi tạo nhóm hoặc vào nhóm.
#[derive(uniffi::Record)]
pub struct Handshake {
    /// `welcome` hoặc external `commit`.
    pub message: Vec<u8>,
    pub group_info: Vec<u8>,
}

/// Commit thêm thiết bị, kèm `welcome` cho các thiết bị đó.
#[derive(uniffi::Record)]
pub struct Addition {
    pub commit: Vec<u8>,
    pub welcome: Vec<u8>,
    pub group_info: Vec<u8>,
}

#[derive(uniffi::Enum, Debug, PartialEq)]
pub enum Incoming {
    Application { plaintext: Vec<u8> },
    /// Thành viên nhóm thay đổi: app phải cảnh báo khoá đã đổi.
    Commit,
}
