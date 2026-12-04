//! Chat nhóm: thành viên, quyền và gửi tin. Server quyết định ai ở trong nhóm;
//! các máy tự vào nhóm MLS (external commit) và tự xoá người không còn ở đó.

use axum::http::StatusCode;
use openzel_protocol::ServerFrame;
use sqlx::{PgConnection, Postgres, Transaction};
use uuid::Uuid;

use crate::{invalid, ApiError, App, Session};

mod avatar;
mod links;
mod manage;
mod messages;

pub(crate) use avatar::{avatar, remove_avatar, set_avatar};
pub(crate) use links::{approve, join, reject};
pub(crate) use manage::{add, create, list, remove, rename, set_role, settings};
pub(crate) use messages::store;

const MAX_MEMBERS: usize = 50;
const NOT_FOUND: ApiError = ApiError(StatusCode::NOT_FOUND, "not_found");
const NOT_ALLOWED: ApiError = ApiError(StatusCode::FORBIDDEN, "not_allowed");

fn valid_name(name: &str) -> Result<String, ApiError> {
    let name = name.trim();
    if !(1..=50).contains(&name.chars().count()) || name.chars().any(char::is_control) {
        return Err(invalid("invalid_group_name"));
    }
    Ok(name.into())
}

async fn friends(db: &mut PgConnection, a: Uuid, b: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM friendships
         WHERE user_low = LEAST($1::uuid, $2::uuid) AND user_high = GREATEST($1::uuid, $2::uuid)
           AND status = 'accepted')",
    )
    .bind(a)
    .bind(b)
    .fetch_one(db)
    .await
}

/// Quyền của một thành viên.
#[derive(Clone, Copy)]
struct Rank {
    admin: bool,
    deputy: bool,
}

impl Rank {
    /// Trưởng hoặc phó nhóm.
    fn manages(self) -> bool {
        self.admin || self.deputy
    }
}

/// Khoá dòng nhóm, để đổi thành viên và gửi tin được xử lý lần lượt.
/// Trả về quyền của người gọi; người ngoài nhận 404.
async fn lock(app: &App, id: Uuid, me: Uuid) -> Result<(Transaction<'static, Postgres>, Rank), ApiError> {
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT 1 FROM conversations WHERE id = $1 FOR UPDATE")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    let (admin, deputy) = rank(&mut tx, id, me).await?.ok_or(NOT_FOUND)?;
    Ok((tx, Rank { admin, deputy }))
}

async fn rank(db: &mut PgConnection, id: Uuid, user: Uuid) -> Result<Option<(bool, bool)>, sqlx::Error> {
    sqlx::query_as("SELECT admin, deputy FROM group_members WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .fetch_optional(db)
        .await
}

/// Thêm một người, kiểm tra giới hạn số thành viên. Gọi khi đã khoá dòng nhóm.
async fn insert_member(tx: &mut PgConnection, id: Uuid, user: Uuid) -> Result<(), ApiError> {
    sqlx::query(
        "INSERT INTO group_members (conversation_id, user_id, joined_seq)
         SELECT $1, $2, last_seq FROM conversations WHERE id = $1
         ON CONFLICT DO NOTHING",
    )
    .bind(id)
    .bind(user)
    .execute(&mut *tx)
    .await?;
    sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_one(tx)
        .await?;
    if count > MAX_MEMBERS as i64 {
        return Err(invalid("invalid_members"));
    }
    Ok(())
}

async fn member_ids(app: &App, id: Uuid) -> Result<Vec<Uuid>, sqlx::Error> {
    sqlx::query_scalar("SELECT user_id FROM group_members WHERE conversation_id = $1")
        .bind(id)
        .fetch_all(&app.db)
        .await
}

/// Báo các máy đang mở để đồng bộ lại.
async fn notify(app: &App, id: Uuid, also: &[Uuid]) -> Result<(), sqlx::Error> {
    for user in member_ids(app, id).await?.iter().chain(also) {
        app.hub.push(*user, r#"{"type":"changed"}"#, &[]);
    }
    Ok(())
}

pub(crate) async fn is_group(app: &App, id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM conversations WHERE id = $1 AND user_low IS NULL)")
        .bind(id)
        .fetch_one(&app.db)
        .await
}

/// "Đang gõ" tới các thành viên khác. Người ngoài nhóm thì bỏ qua.
pub(crate) async fn typing(app: &App, session: &Session, id: Uuid) {
    let members = match member_ids(app, id).await {
        Ok(members) if members.contains(&session.user_id) => members,
        Ok(_) => return,
        Err(e) => return eprintln!("database: {e}"),
    };
    let frame = ServerFrame::Typing { from: session.user_id, group: Some(id) };
    let Ok(frame) = serde_json::to_string(&frame) else { return };
    for user in members {
        if user != session.user_id {
            app.hub.push(user, &frame, &[]);
        }
    }
}
