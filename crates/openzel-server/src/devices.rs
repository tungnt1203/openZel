//! Thiết bị và KeyPackage.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{
    DeviceInfo, DeviceRequest, DeviceResponse, KeyPackageCount, KeyPackages, KeyPackagesRequest,
};
use sqlx::PgConnection;
use uuid::Uuid;

use crate::{invalid, social, ApiError, App, Session, TOO_MANY};

pub(crate) fn decode(data: &str, max: usize) -> Option<Vec<u8>> {
    let bytes = BASE64_STANDARD.decode(data).ok()?;
    (!bytes.is_empty() && bytes.len() <= max).then_some(bytes)
}

pub(crate) const NO_DEVICE: ApiError = ApiError(StatusCode::CONFLICT, "no_device");

const MAX_DEVICES: i64 = 5;

async fn revoke(tx: &mut PgConnection, device: Uuid) -> Result<Vec<Vec<u8>>, sqlx::Error> {
    sqlx::query("UPDATE devices SET revoked_at = now() WHERE id = $1")
        .bind(device)
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM key_packages WHERE device_id = $1")
        .bind(device)
        .execute(&mut *tx)
        .await?;
    sqlx::query_scalar("DELETE FROM sessions WHERE device_id = $1 RETURNING token_hash")
        .bind(device)
        .fetch_all(tx)
        .await
}

/// Gắn phiên này với thiết bị. Khoá đã đăng ký thì trả `200`, khoá mới trả `201`.
pub(crate) async fn register(
    State(app): State<App>,
    session: Session,
    Json(req): Json<DeviceRequest>,
) -> Result<(StatusCode, Json<DeviceResponse>), ApiError> {
    let key = decode(&req.signature_public_key, 128).ok_or(invalid("invalid_key"))?;
    let name: String = req.name.trim().chars().filter(|c| !c.is_control()).take(50).collect();
    let mut tx = app.db.begin().await?;
    // Khoá dòng user để hai máy đăng ký cùng lúc được xử lý lần lượt.
    sqlx::query("SELECT 1 FROM users WHERE id = $1 FOR UPDATE")
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    let existing: Option<Uuid> = sqlx::query_scalar(
        "SELECT id FROM devices
         WHERE user_id = $1 AND signature_public_key = $2 AND revoked_at IS NULL",
    )
    .bind(session.user_id)
    .bind(&key)
    .fetch_optional(&mut *tx)
    .await?;
    let mut dropped = Vec::new();
    let (status, device_id) = match existing {
        Some(id) => (StatusCode::OK, id),
        None => {
            let active: Vec<Uuid> = sqlx::query_scalar(
                "SELECT id FROM devices WHERE user_id = $1 AND revoked_at IS NULL
                 ORDER BY created_at, id",
            )
            .bind(session.user_id)
            .fetch_all(&mut *tx)
            .await?;
            if active.len() as i64 >= MAX_DEVICES {
                if !req.replace_oldest {
                    return Err(ApiError(StatusCode::CONFLICT, "device_limit"));
                }
                dropped = revoke(&mut tx, active[0]).await?;
            }
            let id = Uuid::new_v4();
            sqlx::query(
                "INSERT INTO devices (id, user_id, signature_public_key, name)
                 VALUES ($1, $2, $3, $4)",
            )
            .bind(id)
            .bind(session.user_id)
            .bind(&key)
            .bind(name)
            .execute(&mut *tx)
            .await?;
            (StatusCode::CREATED, id)
        }
    };
    sqlx::query("UPDATE sessions SET device_id = $1 WHERE token_hash = $2")
        .bind(device_id)
        .bind(&session.token_hash)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    for token in dropped {
        app.hub.disconnect_session(session.user_id, &token);
    }
    Ok((status, Json(DeviceResponse { device_id })))
}

pub(crate) async fn list(
    State(app): State<App>,
    session: Session,
) -> Result<Json<Vec<DeviceInfo>>, ApiError> {
    let rows: Vec<(Uuid, String)> = sqlx::query_as(
        "SELECT id, name FROM devices WHERE user_id = $1 AND revoked_at IS NULL
         ORDER BY created_at, id",
    )
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|(id, name)| DeviceInfo { id, name, current: session.device_id == Some(id) })
            .collect(),
    ))
}

/// Gỡ một thiết bị của chính mình.
pub(crate) async fn remove(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let mut tx = app.db.begin().await?;
    let owned: Option<i32> = sqlx::query_scalar(
        "SELECT 1 FROM devices WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL FOR UPDATE",
    )
    .bind(id)
    .bind(session.user_id)
    .fetch_optional(&mut *tx)
    .await?;
    owned.ok_or(ApiError(StatusCode::NOT_FOUND, "not_found"))?;
    let dropped = revoke(&mut tx, id).await?;
    tx.commit().await?;
    for token in dropped {
        app.hub.disconnect_session(session.user_id, &token);
    }
    Ok(StatusCode::NO_CONTENT)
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

/// Lấy mỗi thiết bị đang hoạt động một KeyPackage. Với chính mình thì bỏ qua
/// thiết bị đang gọi. Gói thường chỉ phát một lần, gói dự phòng dùng lại được.
pub(crate) async fn claim(
    State(app): State<App>,
    session: Session,
    Path(user_id): Path<Uuid>,
) -> Result<Json<KeyPackages>, ApiError> {
    let own_device = session.device_id.ok_or(NO_DEVICE)?;
    let own = user_id == session.user_id;
    let mut tx = if own {
        app.db.begin().await?
    } else {
        if !app.claims.take(&session.user_id.to_string()) {
            return Err(TOO_MANY);
        }
        let (mut tx, _, _) = social::lock_pair(&app, session.user_id, user_id).await?;
        if social::blocked_either_way(&mut tx, session.user_id, user_id).await? {
            return Err(ApiError(StatusCode::FORBIDDEN, "not_allowed"));
        }
        tx
    };
    let devices: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM devices WHERE user_id = $1 AND revoked_at IS NULL AND id <> $2",
    )
    .bind(user_id)
    .bind(own_device)
    .fetch_all(&mut *tx)
    .await?;
    let mut packages = Vec::new();
    for device in devices {
        let found: Option<(i64, Vec<u8>, bool)> = sqlx::query_as(
            "SELECT id, data, last_resort FROM key_packages
             WHERE device_id = $1 AND claimed_at IS NULL
             ORDER BY last_resort, id LIMIT 1 FOR UPDATE SKIP LOCKED",
        )
        .bind(device)
        .fetch_optional(&mut *tx)
        .await?;
        // Thiết bị hết khoá sẽ tự vào nhóm sau bằng external commit.
        let Some((id, data, last_resort)) = found else { continue };
        if !last_resort {
            sqlx::query("UPDATE key_packages SET claimed_at = now() WHERE id = $1")
                .bind(id)
                .execute(&mut *tx)
                .await?;
        }
        packages.push(BASE64_STANDARD.encode(data));
    }
    if packages.is_empty() && !own {
        return Err(ApiError(StatusCode::CONFLICT, "not_ready"));
    }
    tx.commit().await?;
    Ok(Json(KeyPackages { packages }))
}
