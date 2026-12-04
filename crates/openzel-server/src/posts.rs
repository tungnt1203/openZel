//! Nhật ký và khoảnh khắc 24 giờ. Server đọc được nội dung.
//! Bạn thấy bài của mình và của bạn bè, trừ người chặn nhau.

use axum::{
    extract::{Path, Query, State},
    http::{header::CONTENT_TYPE, StatusCode},
    response::IntoResponse,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{Activity, ActivitySeen, Comment, NewComment, NewPost, Post, PostCreated};
use serde::Deserialize;
use sqlx::PgPool;
use uuid::Uuid;

use crate::{invalid, ApiError, App, Session, TOO_MANY};

/// Một ảnh tối đa 512 KB.
const MAX_IMAGE: usize = 512 * 1024;
const MAX_IMAGES: usize = 4;
/// Cả yêu cầu đăng bài: 4 ảnh dạng base64 và chữ.
pub(crate) const MAX_BODY: usize = 3 * 1024 * 1024;
const NOT_FOUND: ApiError = ApiError(StatusCode::NOT_FOUND, "not_found");

/// Điều kiện "người `$1` được xem bài `p`".
macro_rules! visible {
    () => {
        "(p.expires_at IS NULL OR p.expires_at > now())
         AND (p.author_id = $1 OR EXISTS (
             SELECT 1 FROM friendships f WHERE f.status = 'accepted'
               AND f.user_low = LEAST($1::uuid, p.author_id) AND f.user_high = GREATEST($1::uuid, p.author_id)))
         AND NOT EXISTS (
             SELECT 1 FROM blocks b WHERE (b.blocker_id = $1 AND b.blocked_id = p.author_id)
                OR (b.blocker_id = p.author_id AND b.blocked_id = $1))"
    };
}

/// Bình luận `c` không thuộc người mà `$1` chặn hoặc bị người đó chặn.
macro_rules! unblocked_comment {
    () => {
        "NOT EXISTS (
             SELECT 1 FROM blocks b WHERE (b.blocker_id = $1 AND b.blocked_id = c.author_id)
                OR (b.blocker_id = c.author_id AND b.blocked_id = $1))"
    };
}

/// Trả về tác giả nếu người gọi được xem bài.
async fn author_of(db: &PgPool, me: Uuid, post: Uuid) -> Result<Uuid, ApiError> {
    sqlx::query_scalar(concat!("SELECT p.author_id FROM posts p WHERE p.id = $2 AND ", visible!()))
        .bind(me)
        .bind(post)
        .fetch_optional(db)
        .await?
        .ok_or(NOT_FOUND)
}

fn jpeg(data: &str) -> Option<Vec<u8>> {
    let bytes = BASE64_STANDARD.decode(data).ok()?;
    (bytes.len() <= MAX_IMAGE && bytes.starts_with(&[0xFF, 0xD8, 0xFF])).then_some(bytes)
}

pub(crate) async fn create(
    State(app): State<App>,
    session: Session,
    Json(req): Json<NewPost>,
) -> Result<(StatusCode, Json<PostCreated>), ApiError> {
    let text = req.text.trim();
    let (max_text, max_images) = if req.moment { (200, 1) } else { (2000, MAX_IMAGES) };
    if text.chars().count() > max_text
        || req.images.len() > max_images
        || (text.is_empty() && req.images.is_empty())
        || text.chars().any(|c| c.is_control() && c != '\n')
    {
        return Err(invalid("invalid_post"));
    }
    let images: Vec<Vec<u8>> = req
        .images
        .iter()
        .map(|i| jpeg(i))
        .collect::<Option<_>>()
        .ok_or(invalid("invalid_image"))?;
    if !app.posts.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let id = Uuid::new_v4();
    let mut tx = app.db.begin().await?;
    // Dọn luôn khoảnh khắc đã hết hạn.
    sqlx::query("DELETE FROM posts WHERE expires_at <= now()").execute(&mut *tx).await?;
    sqlx::query(
        "INSERT INTO posts (id, author_id, body, expires_at)
         VALUES ($1, $2, $3, CASE WHEN $4 THEN now() + interval '24 hours' END)",
    )
    .bind(id)
    .bind(session.user_id)
    .bind(text)
    .bind(req.moment)
    .execute(&mut *tx)
    .await?;
    for (position, data) in images.into_iter().enumerate() {
        sqlx::query("INSERT INTO post_images (post_id, position, data) VALUES ($1, $2, $3)")
            .bind(id)
            .bind(position as i32)
            .bind(data)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok((StatusCode::CREATED, Json(PostCreated { id })))
}

#[derive(Deserialize)]
pub(crate) struct Feed {
    #[serde(default)]
    moment: bool,
    author: Option<Uuid>,
    /// Lấy các bài cũ hơn `seq` này.
    before: Option<i64>,
}

type PostRow = (Uuid, i64, Uuid, String, String, i64, String, i64, bool, i64);

/// Các bài người `me` được xem, mới trước. Tham số `None` thì không lọc theo nó.
async fn query(
    db: &PgPool,
    me: Uuid,
    moment: Option<bool>,
    author: Option<Uuid>,
    before: Option<i64>,
    id: Option<Uuid>,
) -> Result<Vec<Post>, sqlx::Error> {
    let rows: Vec<PostRow> = sqlx::query_as(concat!(
        r#"SELECT p.id, p.seq, p.author_id, u.display_name, p.body,
                  (SELECT count(*) FROM post_images i WHERE i.post_id = p.id),
                  to_char(p.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
                  (SELECT count(*) FROM post_likes l WHERE l.post_id = p.id),
                  EXISTS (SELECT 1 FROM post_likes l WHERE l.post_id = p.id AND l.user_id = $1),
                  (SELECT count(*) FROM post_comments c WHERE c.post_id = p.id AND "#,
        unblocked_comment!(),
        ") FROM posts p JOIN users u ON u.id = p.author_id
           WHERE ($2::bool IS NULL OR (p.expires_at IS NOT NULL) = $2)
             AND ($3::uuid IS NULL OR p.author_id = $3) AND ($4::bigint IS NULL OR p.seq < $4)
             AND ($5::uuid IS NULL OR p.id = $5)
             AND ",
        visible!(),
        " ORDER BY p.seq DESC LIMIT 20"
    ))
    .bind(me)
    .bind(moment)
    .bind(author)
    .bind(before)
    .bind(id)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
            .map(|(id, seq, author_id, author_name, text, image_count, created_at, likes, liked, comments)| Post {
                id,
                seq,
                author_id,
                author_name,
                text,
                image_count,
                created_at,
                likes,
                liked,
                comments,
            })
            .collect())
}

pub(crate) async fn list(
    State(app): State<App>,
    session: Session,
    Query(feed): Query<Feed>,
) -> Result<Json<Vec<Post>>, ApiError> {
    Ok(Json(query(&app.db, session.user_id, Some(feed.moment), feed.author, feed.before, None).await?))
}

pub(crate) async fn one(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<Json<Post>, ApiError> {
    let mut posts = query(&app.db, session.user_id, None, None, None, Some(id)).await?;
    Ok(Json(posts.pop().ok_or(NOT_FOUND)?))
}

type ActivityRow = (Uuid, Uuid, String, Option<String>, String, String, bool);

/// 30 lượt thích và bình luận mới nhất vào bài còn hiện của mình.
pub(crate) async fn activity(
    State(app): State<App>,
    session: Session,
) -> Result<Json<Vec<Activity>>, ApiError> {
    let rows: Vec<ActivityRow> = sqlx::query_as(concat!(
        r#"SELECT c.post_id, c.author_id, u.display_name, c.body, p.body,
                  to_char(c.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
                  c.created_at > me.posts_seen_at
           FROM (SELECT post_id, author_id, body, created_at FROM post_comments
                 UNION ALL
                 SELECT post_id, user_id, NULL, created_at FROM post_likes) c
           JOIN posts p ON p.id = c.post_id
           JOIN users u ON u.id = c.author_id
           JOIN users me ON me.id = $1
           WHERE p.author_id = $1 AND c.author_id <> $1
             AND (p.expires_at IS NULL OR p.expires_at > now()) AND "#,
        unblocked_comment!(),
        " ORDER BY c.created_at DESC LIMIT 30"
    ))
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|(post_id, user_id, user_name, comment, post_text, created_at, unread)| Activity {
                post_id,
                user_id,
                user_name,
                comment,
                post_text,
                created_at,
                unread,
            })
            .collect(),
    ))
}

/// Chỉ đánh dấu tới mục client đã thấy, để mục đến sau vẫn là chưa xem.
pub(crate) async fn seen(
    State(app): State<App>,
    session: Session,
    Json(req): Json<ActivitySeen>,
) -> Result<StatusCode, ApiError> {
    let updated = sqlx::query(
        "UPDATE users SET posts_seen_at = GREATEST(posts_seen_at, LEAST($2::timestamptz, clock_timestamp()))
         WHERE id = $1",
    )
    .bind(session.user_id)
    .bind(req.until)
    .execute(&app.db)
    .await;
    match updated {
        Ok(_) => Ok(StatusCode::NO_CONTENT),
        // PostgreSQL báo lỗi khi chuỗi không phải thời điểm.
        Err(sqlx::Error::Database(_)) => Err(invalid("invalid_time")),
        Err(e) => Err(e.into()),
    }
}

pub(crate) async fn image(
    State(app): State<App>,
    session: Session,
    Path((id, position)): Path<(Uuid, i32)>,
) -> Result<impl IntoResponse, ApiError> {
    author_of(&app.db, session.user_id, id).await?;
    let data: Option<Vec<u8>> =
        sqlx::query_scalar("SELECT data FROM post_images WHERE post_id = $1 AND position = $2")
            .bind(id)
            .bind(position)
            .fetch_optional(&app.db)
            .await?;
    Ok(([(CONTENT_TYPE, "image/jpeg")], data.ok_or(NOT_FOUND)?))
}

pub(crate) async fn remove(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let removed = sqlx::query("DELETE FROM posts WHERE id = $1 AND author_id = $2")
        .bind(id)
        .bind(session.user_id)
        .execute(&app.db)
        .await?;
    if removed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn like(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    author_of(&app.db, session.user_id, id).await?;
    sqlx::query("INSERT INTO post_likes (post_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING")
        .bind(id)
        .bind(session.user_id)
        .execute(&app.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn unlike(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    sqlx::query("DELETE FROM post_likes WHERE post_id = $1 AND user_id = $2")
        .bind(id)
        .bind(session.user_id)
        .execute(&app.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn comments(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
) -> Result<Json<Vec<Comment>>, ApiError> {
    author_of(&app.db, session.user_id, id).await?;
    let rows: Vec<(Uuid, Uuid, String, String, String)> = sqlx::query_as(concat!(
        r#"SELECT c.id, c.author_id, u.display_name, c.body,
                  to_char(c.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
           FROM post_comments c JOIN users u ON u.id = c.author_id
           WHERE c.post_id = $2 AND "#,
        unblocked_comment!(),
        " ORDER BY c.created_at, c.id LIMIT 200"
    ))
    .bind(session.user_id)
    .bind(id)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(
        rows.into_iter()
            .map(|(id, author_id, author_name, text, created_at)| Comment {
                id,
                author_id,
                author_name,
                text,
                created_at,
            })
            .collect(),
    ))
}

pub(crate) async fn comment(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<NewComment>,
) -> Result<StatusCode, ApiError> {
    let text = req.text.trim();
    if !(1..=500).contains(&text.chars().count()) || text.chars().any(|c| c.is_control() && c != '\n') {
        return Err(invalid("invalid_comment"));
    }
    author_of(&app.db, session.user_id, id).await?;
    if !app.comments.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    sqlx::query("INSERT INTO post_comments (id, post_id, author_id, body) VALUES ($1, $2, $3, $4)")
        .bind(Uuid::new_v4())
        .bind(id)
        .bind(session.user_id)
        .bind(text)
        .execute(&app.db)
        .await?;
    Ok(StatusCode::CREATED)
}

/// Người viết bình luận hoặc chủ bài được xoá.
pub(crate) async fn remove_comment(
    State(app): State<App>,
    session: Session,
    Path((id, comment)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let removed = sqlx::query(
        "DELETE FROM post_comments c USING posts p
         WHERE c.id = $1 AND c.post_id = $2 AND p.id = c.post_id AND (c.author_id = $3 OR p.author_id = $3)",
    )
    .bind(comment)
    .bind(id)
    .bind(session.user_id)
    .execute(&app.db)
    .await?;
    if removed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    Ok(StatusCode::NO_CONTENT)
}
