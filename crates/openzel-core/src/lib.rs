//! Bản chạy thử phần MLS của openZel. Chưa phải API cuối cùng.
//!
//! `export_state` chứa khoá riêng ở dạng thô: app phải mã hoá khi lưu.
//! Nếu một thao tác báo lỗi, app nên `restore` lại từ trạng thái đã lưu gần nhất.

uniffi::setup_scaffolding!();

mod device;
mod error;
mod types;

pub use device::Device;
pub use error::CoreError;
pub use types::{Addition, Handshake, Incoming};
