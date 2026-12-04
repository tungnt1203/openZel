//! Lỗi trả về cho client: mã HTTP và một mã chữ.

use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use openzel_protocol::ErrorResponse;

pub(crate) struct ApiError(pub(crate) StatusCode, pub(crate) &'static str);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(ErrorResponse { code: self.1.into() })).into_response()
    }
}

impl From<sqlx::Error> for ApiError {
    fn from(e: sqlx::Error) -> Self {
        eprintln!("database: {e}");
        INTERNAL
    }
}

pub(crate) const INTERNAL: ApiError = ApiError(StatusCode::INTERNAL_SERVER_ERROR, "internal");
pub(crate) const TOO_MANY: ApiError = ApiError(StatusCode::TOO_MANY_REQUESTS, "too_many_requests");
pub(crate) const BAD_LOGIN: ApiError = ApiError(StatusCode::UNAUTHORIZED, "bad_credentials");
pub(crate) const UNAUTHORIZED: ApiError = ApiError(StatusCode::UNAUTHORIZED, "unauthorized");

pub(crate) fn invalid(code: &'static str) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, code)
}
