//! Hồ sơ và ảnh đại diện. Khác tin nhắn, server đọc được những thứ này.

use axum::{
    body::Bytes,
    extract::{Path, State},
    http::{header::CONTENT_TYPE, StatusCode},
    response::IntoResponse,
    Json,
};
use openzel_protocol::{Profile, ProfileIds, ProfileUpdate};
use uuid::Uuid;

use crate::{invalid, social, ApiError, App, Session, TOO_MANY};

pub(crate) const MAX_AVATAR: usize = 256 * 1024;
const MAX_IDS: usize = 200;

type Row = (Uuid, String, String, Option<Uuid>, Option<String>, Option<String>, bool, bool);

/// Ai biết id thì xem được tên, ảnh, giới thiệu. Giới tính và ngày sinh chỉ bạn bè.
/// Hai người chặn nhau thì chỉ còn tên.
pub(crate) async fn list(
    State(app): State<App>,
    session: Session,
    Json(req): Json<ProfileIds>,
) -> Result<Json<Vec<Profile>>, ApiError> {
    if req.ids.len() > MAX_IDS {
        return Err(invalid("too_many_ids"));
    }
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT u.id, u.display_name, u.bio, u.avatar_version, u.gender, to_char(u.birthday, 'YYYY-MM-DD'),
                u.id = $1 OR EXISTS (SELECT 1 FROM friendships f
                    WHERE f.user_low = LEAST(u.id, $1) AND f.user_high = GREATEST(u.id, $1)
                      AND f.status = 'accepted'),
                EXISTS (SELECT 1 FROM blocks b
                    WHERE (b.blocker_id = $1 AND b.blocked_id = u.id) OR (b.blocker_id = u.id AND b.blocked_id = $1))
         FROM users u WHERE u.id = ANY($2)",
    )
    .bind(session.user_id)
    .bind(&req.ids)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|(id, display_name, bio, avatar, gender, birthday, friend, blocked)| Profile {
                id,
                display_name,
                bio: if blocked { String::new() } else { bio },
                avatar: avatar.filter(|_| !blocked),
                gender: gender.filter(|_| friend && !blocked),
                birthday: birthday.filter(|_| friend && !blocked),
            })
            .collect(),
    ))
}

/// `YYYY-MM-DD`, từ năm 1900 và không ở tương lai.
async fn valid_birthday(app: &App, text: &str) -> Result<bool, sqlx::Error> {
    let shape = text.len() == 10
        && text.char_indices().all(|(i, c)| if i == 4 || i == 7 { c == '-' } else { c.is_ascii_digit() });
    if !shape {
        return Ok(false);
    }
    // PostgreSQL báo lỗi với ngày không có thật, ví dụ 30/02.
    let ok: Result<bool, sqlx::Error> =
        sqlx::query_scalar("SELECT $1::date BETWEEN '1900-01-01' AND current_date")
            .bind(text)
            .fetch_one(&app.db)
            .await;
    match ok {
        Err(sqlx::Error::Database(_)) => Ok(false),
        other => other,
    }
}

pub(crate) async fn update(
    State(app): State<App>,
    session: Session,
    Json(req): Json<ProfileUpdate>,
) -> Result<StatusCode, ApiError> {
    let name = req.display_name.trim();
    if !(1..=50).contains(&name.chars().count()) || name.chars().any(char::is_control) {
        return Err(invalid("invalid_display_name"));
    }
    let bio = req.bio.trim();
    if bio.chars().count() > 150 || bio.chars().any(char::is_control) {
        return Err(invalid("invalid_bio"));
    }
    if req.gender.as_deref().is_some_and(|g| !["male", "female", "other"].contains(&g)) {
        return Err(invalid("invalid_gender"));
    }
    if let Some(birthday) = &req.birthday {
        if !valid_birthday(&app, birthday).await? {
            return Err(invalid("invalid_birthday"));
        }
    }
    sqlx::query(
        "UPDATE users SET display_name = $2, bio = $3, gender = $4, birthday = $5::date WHERE id = $1",
    )
    .bind(session.user_id)
    .bind(name)
    .bind(bio)
    .bind(req.gender)
    .bind(req.birthday)
    .execute(&app.db)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn set_avatar(
    State(app): State<App>,
    session: Session,
    body: Bytes,
) -> Result<StatusCode, ApiError> {
    // Chỉ nhận JPEG; app tự thu nhỏ và bỏ thông tin kèm theo trước khi gửi.
    if !body.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Err(invalid("invalid_avatar"));
    }
    if !app.avatar_uploads.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE users SET avatar_version = $2 WHERE id = $1")
        .bind(session.user_id)
        .bind(Uuid::new_v4())
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO avatars (user_id, data) VALUES ($1, $2)
         ON CONFLICT (user_id) DO UPDATE SET data = $2",
    )
    .bind(session.user_id)
    .bind(body.as_ref())
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn remove_avatar(State(app): State<App>, session: Session) -> Result<StatusCode, ApiError> {
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE users SET avatar_version = NULL WHERE id = $1")
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM avatars WHERE user_id = $1")
        .bind(session.user_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn avatar(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, ApiError> {
    let not_found = ApiError(StatusCode::NOT_FOUND, "not_found");
    let mut db = app.db.acquire().await?;
    if social::blocked_either_way(&mut db, session.user_id, id).await? {
        return Err(not_found);
    }
    let data: Option<Vec<u8>> = sqlx::query_scalar("SELECT data FROM avatars WHERE user_id = $1")
        .bind(id)
        .fetch_optional(&mut *db)
        .await?;
    Ok(([(CONTENT_TYPE, "image/jpeg")], data.ok_or(not_found)?))
}
