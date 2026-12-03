//! File đính kèm. Server chỉ giữ bản mã; khoá nằm trong tin nhắn đã mã hoá.

use axum::{
    body::Bytes,
    extract::{Path, Query, State},
    http::{header::CONTENT_TYPE, StatusCode},
    response::IntoResponse,
    Json,
};
use openzel_protocol::FileUploaded;
use serde::Deserialize;
use sqlx::{Postgres, Transaction};
use uuid::Uuid;

use crate::{devices::NO_DEVICE, groups, social, ApiError, App, Session, INTERNAL, TOO_MANY};

/// 25 MB nội dung, cộng nonce và thẻ xác thực của AES-GCM.
pub(crate) const MAX_FILE: usize = 25 * 1024 * 1024 + 28;
const QUOTA: i64 = 1024 * 1024 * 1024;

#[derive(Deserialize)]
pub(crate) struct Upload {
    to: Uuid,
}

pub(crate) async fn upload(
    State(app): State<App>,
    session: Session,
    Query(query): Query<Upload>,
    body: Bytes,
) -> Result<(StatusCode, Json<FileUploaded>), ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    if body.is_empty() {
        return Err(crate::invalid("invalid_file"));
    }
    if !app.uploads.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let (mut tx, conversation) = if groups::is_group(&app, query.to).await? {
        let mut tx = app.db.begin().await?;
        let member: Option<i32> =
            sqlx::query_scalar("SELECT 1 FROM group_members WHERE conversation_id = $1 AND user_id = $2")
                .bind(query.to)
                .bind(session.user_id)
                .fetch_optional(&mut *tx)
                .await?;
        member.ok_or(ApiError(StatusCode::FORBIDDEN, "cannot_send"))?;
        (tx, query.to)
    } else {
        pair_conversation(&app, session.user_id, query.to).await?
    };
    // Khoá dòng user để các lần tải song song không cùng vượt hạn mức.
    sqlx::query("SELECT 1 FROM users WHERE id = $1 FOR NO KEY UPDATE")
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    let used: i64 = sqlx::query_scalar(
        "SELECT COALESCE(sum(size), 0)::bigint FROM files WHERE uploader_id = $1",
    )
    .bind(session.user_id)
    .fetch_one(&mut *tx)
    .await?;
    if used + body.len() as i64 > QUOTA {
        return Err(ApiError(StatusCode::PAYLOAD_TOO_LARGE, "quota_exceeded"));
    }
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO files (id, conversation_id, uploader_id, size) VALUES ($1, $2, $3, $4)")
        .bind(id)
        .bind(conversation)
        .bind(session.user_id)
        .bind(body.len() as i64)
        .execute(&mut *tx)
        .await?;
    let path = app.files.join(id.to_string());
    let write = async {
        tokio::fs::create_dir_all(&*app.files).await?;
        tokio::fs::write(&path, &body).await
    };
    if let Err(e) = write.await {
        eprintln!("file: {e}");
        let _ = tokio::fs::remove_file(&path).await;
        return Err(INTERNAL);
    }
    if let Err(e) = tx.commit().await {
        let _ = tokio::fs::remove_file(&path).await;
        return Err(e.into());
    }
    Ok((StatusCode::CREATED, Json(FileUploaded { id })))
}

/// Hội thoại 1-1 với `to`, nếu được phép gửi file.
async fn pair_conversation(
    app: &App,
    me: Uuid,
    to: Uuid,
) -> Result<(Transaction<'static, Postgres>, Uuid), ApiError> {
    let (mut tx, low, high) = social::lock_pair(app, me, to).await?;
    if social::blocked_either_way(&mut tx, me, to).await? {
        return Err(ApiError(StatusCode::FORBIDDEN, "cannot_send"));
    }
    let conversation: Option<(Uuid, bool)> = sqlx::query_as(
        "SELECT id, CASE WHEN $3 THEN high_accepted ELSE low_accepted END
         FROM conversations WHERE user_low = $1 AND user_high = $2",
    )
    .bind(low)
    .bind(high)
    .bind(me == low)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((conversation, true)) = conversation else {
        return Err(ApiError(StatusCode::FORBIDDEN, "not_accepted"));
    };
    Ok((tx, conversation))
}

/// Chỉ thành viên của hội thoại tải được.
pub(crate) async fn download(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, ApiError> {
    let found: Option<i32> = sqlx::query_scalar(
        "SELECT 1 FROM files f JOIN conversations c ON c.id = f.conversation_id
         WHERE f.id = $1 AND (c.user_low = $2 OR c.user_high = $2
             OR EXISTS (SELECT 1 FROM group_members m WHERE m.conversation_id = c.id AND m.user_id = $2))",
    )
    .bind(id)
    .bind(session.user_id)
    .fetch_optional(&app.db)
    .await?;
    found.ok_or(ApiError(StatusCode::NOT_FOUND, "not_found"))?;
    let data = tokio::fs::read(app.files.join(id.to_string())).await.map_err(|e| {
        eprintln!("file {id}: {e}");
        INTERNAL
    })?;
    Ok(([(CONTENT_TYPE, "application/octet-stream")], data))
}
