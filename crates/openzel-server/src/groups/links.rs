//! Vào nhóm bằng link và duyệt thành viên.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use openzel_protocol::{JoinCode, Joined};
use sqlx::{Postgres, Transaction};
use uuid::Uuid;

use super::{insert_member, lock, notify, rank, NOT_ALLOWED, NOT_FOUND};
use crate::{devices::NO_DEVICE, ApiError, App, Session, TOO_MANY};

/// Vào nhóm bằng link. Mã sai, link tắt và bị chặn đều trả 404 như nhau.
pub(crate) async fn join(
    State(app): State<App>,
    session: Session,
    Json(req): Json<JoinCode>,
) -> Result<Json<Joined>, ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    if !app.joins.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let mut tx = app.db.begin().await?;
    let (id, name, approval): (Uuid, String, bool) =
        sqlx::query_as("SELECT id, name, approval FROM conversations WHERE link_code = $1 FOR UPDATE")
            .bind(req.code)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or(NOT_FOUND)?;
    if rank(&mut tx, id, session.user_id).await?.is_some() {
        return Ok(Json(Joined { group_id: id, name, pending: false }));
    }
    let blocked: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM blocks b JOIN group_members m ON m.conversation_id = $1 AND m.admin
         WHERE (b.blocker_id = m.user_id AND b.blocked_id = $2)
            OR (b.blocker_id = $2 AND b.blocked_id = m.user_id))",
    )
    .bind(id)
    .bind(session.user_id)
    .fetch_one(&mut *tx)
    .await?;
    if blocked {
        return Err(NOT_FOUND);
    }
    if approval {
        sqlx::query(
            "INSERT INTO join_requests (conversation_id, user_id)
             SELECT $1, $2 WHERE (SELECT count(*) FROM join_requests WHERE conversation_id = $1) < 100
             ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    } else {
        insert_member(&mut tx, id, session.user_id).await?;
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(Json(Joined { group_id: id, name, pending: approval }))
}

pub(crate) async fn approve(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let mut tx = take_request(&app, id, session.user_id, user).await?;
    insert_member(&mut tx, id, user).await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn reject(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    take_request(&app, id, session.user_id, user).await?.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Gỡ một yêu cầu khỏi danh sách chờ; chỉ trưởng và phó nhóm.
async fn take_request(
    app: &App,
    id: Uuid,
    me: Uuid,
    user: Uuid,
) -> Result<Transaction<'static, Postgres>, ApiError> {
    let (mut tx, rank) = lock(app, id, me).await?;
    if !rank.manages() {
        return Err(NOT_ALLOWED);
    }
    let taken = sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    if taken.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    Ok(tx)
}
