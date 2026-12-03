//! Hồ sơ và ảnh đại diện. Khác tin nhắn, server đọc được những thứ này.

use axum::{
    body::Bytes,
    extract::{Path, State},
    http::{header::CONTENT_TYPE, StatusCode},
    response::IntoResponse,
    Json,
};
use openzel_protocol::{Privacy, Profile, ProfileIds, ProfileUpdate};
use uuid::Uuid;

use crate::{invalid, social, ApiError, App, Session, TOO_MANY};

pub(crate) const MAX_AVATAR: usize = 256 * 1024;
pub(crate) const MAX_COVER: usize = 512 * 1024;
const MAX_IDS: usize = 200;

#[derive(sqlx::FromRow)]
struct Row {
    id: Uuid,
    display_name: String,
    bio: String,
    avatar: Option<Uuid>,
    cover: Option<Uuid>,
    gender: Option<String>,
    birthday: Option<String>,
    last_seen: Option<String>,
    show_online: bool,
    friend: bool,
    blocked: bool,
}

/// Ai biết id thì xem được tên, ảnh, giới thiệu. Giới tính, ngày sinh và trạng thái
/// hoạt động chỉ bạn bè. Hai người chặn nhau thì chỉ còn tên.
pub(crate) async fn list(
    State(app): State<App>,
    session: Session,
    Json(req): Json<ProfileIds>,
) -> Result<Json<Vec<Profile>>, ApiError> {
    if req.ids.len() > MAX_IDS {
        return Err(invalid("too_many_ids"));
    }
    let rows: Vec<Row> = sqlx::query_as(
        r#"SELECT u.id, u.display_name, u.bio, u.avatar_version AS avatar, u.cover_version AS cover,
                u.gender, to_char(u.birthday, 'YYYY-MM-DD') AS birthday,
                to_char(u.last_seen AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS last_seen,
                u.show_online,
                u.id = $1 OR EXISTS (SELECT 1 FROM friendships f
                    WHERE f.user_low = LEAST(u.id, $1) AND f.user_high = GREATEST(u.id, $1)
                      AND f.status = 'accepted') AS friend,
                EXISTS (SELECT 1 FROM blocks b
                    WHERE (b.blocker_id = $1 AND b.blocked_id = u.id)
                       OR (b.blocker_id = u.id AND b.blocked_id = $1)) AS blocked
         FROM users u WHERE u.id = ANY($2)"#,
    )
    .bind(session.user_id)
    .bind(&req.ids)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|r| {
                let open = !r.blocked;
                let close = r.friend && open;
                let presence = close && r.show_online;
                Profile {
                    online: presence && app.hub.online(r.id),
                    last_seen: r.last_seen.filter(|_| presence),
                    show_online: (r.id == session.user_id).then_some(r.show_online),
                    id: r.id,
                    display_name: r.display_name,
                    bio: if open { r.bio } else { String::new() },
                    avatar: r.avatar.filter(|_| open),
                    cover: r.cover.filter(|_| open),
                    gender: r.gender.filter(|_| close),
                    birthday: r.birthday.filter(|_| close),
                }
            })
            .collect(),
    ))
}

pub(crate) async fn privacy(
    State(app): State<App>,
    session: Session,
    Json(req): Json<Privacy>,
) -> Result<StatusCode, ApiError> {
    sqlx::query("UPDATE users SET show_online = $2 WHERE id = $1")
        .bind(session.user_id)
        .bind(req.show_online)
        .execute(&app.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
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

/// Ảnh đại diện và ảnh bìa lưu giống nhau.
#[derive(Clone, Copy)]
enum Picture {
    Avatar,
    Cover,
}

impl Picture {
    /// Câu lệnh viết sẵn: đổi phiên bản, lưu, xoá, đọc.
    fn sql(self) -> [&'static str; 4] {
        match self {
            Picture::Avatar => [
                "UPDATE users SET avatar_version = $2 WHERE id = $1",
                "INSERT INTO avatars (user_id, data) VALUES ($1, $2) ON CONFLICT (user_id) DO UPDATE SET data = $2",
                "DELETE FROM avatars WHERE user_id = $1",
                "SELECT data FROM avatars WHERE user_id = $1",
            ],
            Picture::Cover => [
                "UPDATE users SET cover_version = $2 WHERE id = $1",
                "INSERT INTO covers (user_id, data) VALUES ($1, $2) ON CONFLICT (user_id) DO UPDATE SET data = $2",
                "DELETE FROM covers WHERE user_id = $1",
                "SELECT data FROM covers WHERE user_id = $1",
            ],
        }
    }
}

/// `body` là `None` thì xoá.
async fn save(app: &App, user: Uuid, picture: Picture, body: Option<Bytes>) -> Result<StatusCode, ApiError> {
    // Chỉ nhận JPEG; app tự thu nhỏ và bỏ thông tin kèm theo trước khi gửi.
    if body.as_ref().is_some_and(|b| !b.starts_with(&[0xFF, 0xD8, 0xFF])) {
        return Err(invalid("invalid_avatar"));
    }
    if body.is_some() && !app.avatar_uploads.take(&user.to_string()) {
        return Err(TOO_MANY);
    }
    let [version, insert, delete, _] = picture.sql();
    let mut tx = app.db.begin().await?;
    sqlx::query(version)
        .bind(user)
        .bind(body.is_some().then(Uuid::new_v4))
        .execute(&mut *tx)
        .await?;
    match body {
        Some(data) => sqlx::query(insert).bind(user).bind(data.to_vec()).execute(&mut *tx).await?,
        None => sqlx::query(delete).bind(user).execute(&mut *tx).await?,
    };
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn load(app: &App, me: Uuid, id: Uuid, picture: Picture) -> Result<impl IntoResponse, ApiError> {
    let not_found = ApiError(StatusCode::NOT_FOUND, "not_found");
    let mut db = app.db.acquire().await?;
    if social::blocked_either_way(&mut db, me, id).await? {
        return Err(not_found);
    }
    let data: Option<Vec<u8>> = sqlx::query_scalar(picture.sql()[3])
        .bind(id)
        .fetch_optional(&mut *db)
        .await?;
    Ok(([(CONTENT_TYPE, "image/jpeg")], data.ok_or(not_found)?))
}

pub(crate) async fn set_avatar(State(app): State<App>, session: Session, body: Bytes) -> Result<StatusCode, ApiError> {
    save(&app, session.user_id, Picture::Avatar, Some(body)).await
}

pub(crate) async fn remove_avatar(State(app): State<App>, session: Session) -> Result<StatusCode, ApiError> {
    save(&app, session.user_id, Picture::Avatar, None).await
}

pub(crate) async fn avatar(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, ApiError> {
    load(&app, session.user_id, id, Picture::Avatar).await
}

pub(crate) async fn set_cover(State(app): State<App>, session: Session, body: Bytes) -> Result<StatusCode, ApiError> {
    save(&app, session.user_id, Picture::Cover, Some(body)).await
}

pub(crate) async fn remove_cover(State(app): State<App>, session: Session) -> Result<StatusCode, ApiError> {
    save(&app, session.user_id, Picture::Cover, None).await
}

pub(crate) async fn cover(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, ApiError> {
    load(&app, session.user_id, id, Picture::Cover).await
}
