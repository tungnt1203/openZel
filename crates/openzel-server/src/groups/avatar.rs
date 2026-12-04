//! Ảnh đại diện nhóm: trưởng và phó nhóm đổi, chỉ thành viên xem. Không mã hoá đầu cuối.

use axum::{
    body::Bytes,
    extract::{Path, State},
    http::{header::CONTENT_TYPE, StatusCode},
    response::IntoResponse,
};
use uuid::Uuid;

use super::{lock, notify, rank, NOT_ALLOWED, NOT_FOUND};
use crate::{invalid, ApiError, App, Session, TOO_MANY};

pub(crate) async fn set_avatar(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    body: Bytes,
) -> Result<StatusCode, ApiError> {
    save(&app, id, session.user_id, Some(body)).await
}

pub(crate) async fn remove_avatar(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    save(&app, id, session.user_id, None).await
}

/// `body` là `None` thì xoá.
async fn save(app: &App, id: Uuid, me: Uuid, body: Option<Bytes>) -> Result<StatusCode, ApiError> {
    // Chỉ nhận JPEG, giống ảnh đại diện của người.
    if body.as_ref().is_some_and(|b| !b.starts_with(&[0xFF, 0xD8, 0xFF])) {
        return Err(invalid("invalid_avatar"));
    }
    let (mut tx, rank) = lock(app, id, me).await?;
    if !rank.manages() {
        return Err(NOT_ALLOWED);
    }
    if body.is_some() && !app.avatar_uploads.take(&me.to_string()) {
        return Err(TOO_MANY);
    }
    sqlx::query("UPDATE conversations SET avatar_version = $2 WHERE id = $1")
        .bind(id)
        .bind(body.is_some().then(Uuid::new_v4))
        .execute(&mut *tx)
        .await?;
    match body {
        Some(data) => {
            sqlx::query(
                "INSERT INTO group_avatars (conversation_id, data) VALUES ($1, $2)
                 ON CONFLICT (conversation_id) DO UPDATE SET data = $2",
            )
            .bind(id)
            .bind(data.to_vec())
            .execute(&mut *tx)
            .await?
        }
        None => {
            sqlx::query("DELETE FROM group_avatars WHERE conversation_id = $1")
                .bind(id)
                .execute(&mut *tx)
                .await?
        }
    };
    tx.commit().await?;
    notify(app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn avatar(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, ApiError> {
    let mut db = app.db.acquire().await?;
    rank(&mut db, id, session.user_id).await?.ok_or(NOT_FOUND)?;
    let data: Option<Vec<u8>> = sqlx::query_scalar("SELECT data FROM group_avatars WHERE conversation_id = $1")
        .bind(id)
        .fetch_optional(&mut *db)
        .await?;
    Ok(([(CONTENT_TYPE, "image/jpeg")], data.ok_or(NOT_FOUND)?))
}
