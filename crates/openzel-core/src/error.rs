//! Lỗi của lõi.

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("mls: {0}")]
    Mls(String),
    #[error("du lieu trang thai khong hop le")]
    BadState,
}

pub(crate) fn mls<E: std::fmt::Debug>(e: E) -> CoreError {
    CoreError::Mls(format!("{e:?}"))
}
