//! Thiết bị và KeyPackage.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{DeviceRequest, KeyPackage, KeyPackageCount, KeyPackagesRequest};
use uuid::Uuid;

use crate::{invalid, social, ApiError, App, Session, TOO_MANY};

pub(crate) fn decode(data: &str, max: usize) -> Option<Vec<u8>> {
    let bytes = BASE64_STANDARD.decode(data).ok()?;
    (!bytes.is_empty() && bytes.len() <= max).then_some(bytes)
}

pub(crate) const NO_DEVICE: ApiError = ApiError(StatusCode::CONFLICT, "no_device");

/// Gắn phiên này với thiết bị. Khoá mới nghĩa là máy mới: máy cũ bị thu hồi.
pub(crate) async fn register(
    State(app): State<App>,
    session: Session,
    Json(req): Json<DeviceRequest>,
) -> Result<StatusCode, ApiError> {
    let key = decode(&req.signature_public_key, 128).ok_or(invalid("invalid_key"))?;
    let mut tx = app.db.begin().await?;
    // Khoá dòng user để hai máy đăng ký cùng lúc được xử lý lần lượt.
    sqlx::query("SELECT 1 FROM users WHERE id = $1 FOR UPDATE")
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    let current: Option<(Uuid, Vec<u8>)> = sqlx::query_as(
        "SELECT id, signature_public_key FROM devices WHERE user_id = $1 AND revoked_at IS NULL",
    )
    .bind(session.user_id)
    .fetch_optional(&mut *tx)
    .await?;
    let mut replaced = false;
    let mut status = StatusCode::NO_CONTENT;
    let device_id = match current {
        Some((id, existing)) if existing == key => id,
        old => {
            status = StatusCode::CREATED;
            if let Some((old_id, _)) = old {
                replaced = true;
                sqlx::query("UPDATE devices SET revoked_at = now() WHERE id = $1")
                    .bind(old_id)
                    .execute(&mut *tx)
                    .await?;
                sqlx::query("DELETE FROM key_packages WHERE device_id = $1")
                    .bind(old_id)
                    .execute(&mut *tx)
                    .await?;
            }
            // Phiên của máy cũ, và phiên đăng nhập dở chưa có thiết bị, đều bị huỷ khi đổi máy.
            if replaced {
                sqlx::query("DELETE FROM sessions WHERE user_id = $1 AND token_hash <> $2")
                    .bind(session.user_id)
                    .bind(&session.token_hash)
                    .execute(&mut *tx)
                    .await?;
            }
            let id = Uuid::new_v4();
            sqlx::query("INSERT INTO devices (id, user_id, signature_public_key) VALUES ($1, $2, $3)")
                .bind(id)
                .bind(session.user_id)
                .bind(&key)
                .execute(&mut *tx)
                .await?;
            id
        }
    };
    sqlx::query("UPDATE sessions SET device_id = $1 WHERE token_hash = $2")
        .bind(device_id)
        .bind(&session.token_hash)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    if replaced {
        app.hub.disconnect_others(session.user_id, &session.token_hash);
    }
    Ok(status)
}

pub(crate) async fn upload(
    State(app): State<App>,
    session: Session,
    Json(req): Json<KeyPackagesRequest>,
) -> Result<StatusCode, ApiError> {
    let device = session.device_id.ok_or(NO_DEVICE)?;
    if req.packages.len() > 100 {
        return Err(invalid("too_many_packages"));
    }
    let parse = |data: &String| decode(data, 4096).ok_or(invalid("invalid_key_package"));
    let mut rows = req.packages.iter().map(|p| Ok((parse(p)?, false))).collect::<Result<Vec<_>, ApiError>>()?;
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT 1 FROM devices WHERE id = $1 FOR UPDATE")
        .bind(device)
        .execute(&mut *tx)
        .await?;
    if let Some(data) = &req.last_resort {
        rows.push((parse(data)?, true));
        sqlx::query("DELETE FROM key_packages WHERE device_id = $1 AND last_resort")
            .bind(device)
            .execute(&mut *tx)
            .await?;
    }
    for (data, last_resort) in rows {
        sqlx::query("INSERT INTO key_packages (device_id, data, last_resort) VALUES ($1, $2, $3)")
            .bind(device)
            .bind(data)
            .bind(last_resort)
            .execute(&mut *tx)
            .await?;
    }
    let unused: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM key_packages WHERE device_id = $1 AND claimed_at IS NULL",
    )
    .bind(device)
    .fetch_one(&mut *tx)
    .await?;
    if unused > 101 {
        return Err(invalid("too_many_packages"));
    }
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Số gói dùng một lần còn lại của thiết bị này, để app biết lúc nào cần tải thêm.
pub(crate) async fn count(
    State(app): State<App>,
    session: Session,
) -> Result<Json<KeyPackageCount>, ApiError> {
    let device = session.device_id.ok_or(NO_DEVICE)?;
    let unused: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM key_packages
         WHERE device_id = $1 AND claimed_at IS NULL AND NOT last_resort",
    )
    .bind(device)
    .fetch_one(&app.db)
    .await?;
    Ok(Json(KeyPackageCount { unused }))
}

/// Lấy một KeyPackage. Gói thường chỉ phát một lần, gói dự phòng dùng lại được.
pub(crate) async fn claim(
    State(app): State<App>,
    session: Session,
    Path(user_id): Path<Uuid>,
) -> Result<Json<KeyPackage>, ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    if !app.claims.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let (mut tx, _, _) = social::lock_pair(&app, session.user_id, user_id).await?;
    if social::blocked_either_way(&mut tx, session.user_id, user_id).await? {
        return Err(ApiError(StatusCode::FORBIDDEN, "not_allowed"));
    }
    let found: Option<(i64, Vec<u8>, bool)> = sqlx::query_as(
        "SELECT k.id, k.data, k.last_resort FROM key_packages k
         JOIN devices d ON d.id = k.device_id
         WHERE d.user_id = $1 AND d.revoked_at IS NULL AND k.claimed_at IS NULL
         ORDER BY k.last_resort, k.id LIMIT 1 FOR UPDATE OF k SKIP LOCKED",
    )
    .bind(user_id)
    .fetch_optional(&mut *tx)
    .await?;
    let (id, data, last_resort) = found.ok_or(ApiError(StatusCode::CONFLICT, "not_ready"))?;
    if !last_resort {
        sqlx::query("UPDATE key_packages SET claimed_at = now() WHERE id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(Json(KeyPackage { data: BASE64_STANDARD.encode(data) }))
}
