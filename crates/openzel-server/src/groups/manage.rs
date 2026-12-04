//! Tạo nhóm, danh sách, thành viên, quyền và cài đặt.

use axum::{
    extract::{Path, State},
    http::StatusCode,
    Json,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use openzel_protocol::{
    Group, GroupMember, GroupName, GroupSettings, JoinRequest, NewGroup, NewMember, Role,
};
use uuid::Uuid;

use super::{
    friends, insert_member, lock, notify, rank, valid_name, MAX_MEMBERS, NOT_ALLOWED, NOT_FOUND,
};
use crate::{devices::NO_DEVICE, invalid, ApiError, App, Session, TOO_MANY};

/// id, tên, `last_seq`, `admins_only`, `approval`, `link_code`, người gọi có quyền quản lý, phiên bản ảnh.
type GroupRow = (Uuid, String, i64, bool, bool, Option<Uuid>, bool, Option<Uuid>);

pub(crate) async fn create(
    State(app): State<App>,
    session: Session,
    Json(req): Json<NewGroup>,
) -> Result<(StatusCode, Json<openzel_protocol::GroupCreated>), ApiError> {
    session.device_id.ok_or(NO_DEVICE)?;
    let name = valid_name(&req.name)?;
    let mut members = req.members;
    members.sort();
    members.dedup();
    members.retain(|m| *m != session.user_id);
    if members.is_empty() || members.len() >= MAX_MEMBERS {
        return Err(invalid("invalid_members"));
    }
    if !app.new_groups.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let mut tx = app.db.begin().await?;
    for member in &members {
        if !friends(&mut tx, session.user_id, *member).await? {
            return Err(NOT_ALLOWED);
        }
    }
    let id = Uuid::new_v4();
    // `group_info` rỗng: chưa có nhóm MLS, chờ `welcome` đầu tiên.
    sqlx::query(
        "INSERT INTO conversations (id, name, epoch, group_info, low_accepted, high_accepted)
         VALUES ($1, $2, 0, ''::bytea, false, false)",
    )
    .bind(id)
    .bind(name)
    .execute(&mut *tx)
    .await?;
    members.push(session.user_id);
    for member in members {
        sqlx::query(
            "INSERT INTO group_members (conversation_id, user_id, admin, joined_seq) VALUES ($1, $2, $3, 0)",
        )
        .bind(id)
        .bind(member)
        .bind(member == session.user_id)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok((StatusCode::CREATED, Json(openzel_protocol::GroupCreated { id })))
}

pub(crate) async fn list(State(app): State<App>, session: Session) -> Result<Json<Vec<Group>>, ApiError> {
    let groups: Vec<GroupRow> = sqlx::query_as(
        "SELECT c.id, c.name, c.last_seq, c.admins_only, c.approval, c.link_code, m.admin OR m.deputy, c.avatar_version
         FROM conversations c
         JOIN group_members m ON m.conversation_id = c.id
         WHERE m.user_id = $1 ORDER BY c.id",
    )
    .bind(session.user_id)
    .fetch_all(&app.db)
    .await?;
    let mut result = Vec::with_capacity(groups.len());
    for (id, name, last_seq, admins_only, approval, link_code, manages, avatar) in groups {
        let requests: Vec<(Uuid, String)> = sqlx::query_as(
            "SELECT u.id, u.display_name FROM join_requests r JOIN users u ON u.id = r.user_id
             WHERE r.conversation_id = $1 AND $2 ORDER BY r.created_at, u.id",
        )
        .bind(id)
        .bind(manages)
        .fetch_all(&app.db)
        .await?;
        let members: Vec<(Uuid, String, bool, bool)> = sqlx::query_as(
            "SELECT u.id, u.display_name, m.admin, m.deputy FROM group_members m JOIN users u ON u.id = m.user_id
             WHERE m.conversation_id = $1 ORDER BY m.joined_at, u.id",
        )
        .bind(id)
        .fetch_all(&app.db)
        .await?;
        let keys: Vec<Vec<u8>> = sqlx::query_scalar(
            "SELECT d.signature_public_key FROM devices d
             JOIN group_members m ON m.user_id = d.user_id
             WHERE m.conversation_id = $1 AND d.revoked_at IS NULL",
        )
        .bind(id)
        .fetch_all(&app.db)
        .await?;
        result.push(Group {
            id,
            name,
            last_seq,
            members: members
                .into_iter()
                .map(|(id, display_name, admin, deputy)| GroupMember { id, display_name, admin, deputy })
                .collect(),
            device_keys: keys.iter().map(|k| BASE64_STANDARD.encode(k)).collect(),
            admins_only,
            approval,
            link_code: link_code.filter(|_| manages),
            requests: requests.into_iter().map(|(id, display_name)| JoinRequest { id, display_name }).collect(),
            avatar,
        });
    }
    Ok(Json(result))
}

pub(crate) async fn rename(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<GroupName>,
) -> Result<StatusCode, ApiError> {
    let name = valid_name(&req.name)?;
    let (mut tx, rank) = lock(&app, id, session.user_id).await?;
    if !rank.manages() {
        return Err(NOT_ALLOWED);
    }
    sqlx::query("UPDATE conversations SET name = $2 WHERE id = $1")
        .bind(id)
        .bind(name)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Trưởng và phó nhóm được thêm, và chỉ thêm bạn bè của mình.
pub(crate) async fn add(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<NewMember>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, rank) = lock(&app, id, session.user_id).await?;
    if !rank.manages() || !friends(&mut tx, session.user_id, req.user_id).await? {
        return Err(NOT_ALLOWED);
    }
    insert_member(&mut tx, id, req.user_id).await?;
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Tự rời nhóm; trưởng nhóm xoá được mọi người; phó nhóm chỉ xoá thành viên thường.
pub(crate) async fn remove(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if user != session.user_id && !me.admin {
        let target = rank(&mut tx, id, user).await?;
        if !me.deputy || target.is_some_and(|(admin, deputy)| admin || deputy) {
            return Err(NOT_ALLOWED);
        }
    }
    let removed = sqlx::query("DELETE FROM group_members WHERE conversation_id = $1 AND user_id = $2")
        .bind(id)
        .bind(user)
        .execute(&mut *tx)
        .await?;
    if removed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    // Không còn trưởng nhóm thì phó nhóm, rồi người vào sớm nhất, lên thay.
    sqlx::query(
        "UPDATE group_members SET admin = true, deputy = false
         WHERE conversation_id = $1
           AND user_id = (SELECT user_id FROM group_members WHERE conversation_id = $1
                          ORDER BY deputy DESC, joined_at, user_id LIMIT 1)
           AND NOT EXISTS (SELECT 1 FROM group_members WHERE conversation_id = $1 AND admin)",
    )
    .bind(id)
    .execute(&mut *tx)
    .await?;
    sqlx::query("UPDATE conversations SET stale = (group_info <> ''::bytea) WHERE id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    // Không còn ai thì xoá luôn.
    sqlx::query(
        "DELETE FROM conversations WHERE id = $1
         AND NOT EXISTS (SELECT 1 FROM group_members WHERE conversation_id = $1)",
    )
    .bind(id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    notify(&app, id, &[user]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Chỉ trưởng nhóm cử và bỏ phó nhóm.
pub(crate) async fn set_role(
    State(app): State<App>,
    session: Session,
    Path((id, user)): Path<(Uuid, Uuid)>,
    Json(req): Json<Role>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if !me.admin || user == session.user_id {
        return Err(NOT_ALLOWED);
    }
    let changed =
        sqlx::query("UPDATE group_members SET deputy = $3 WHERE conversation_id = $1 AND user_id = $2")
            .bind(id)
            .bind(user)
            .bind(req.deputy)
            .execute(&mut *tx)
            .await?;
    if changed.rows_affected() == 0 {
        return Err(NOT_FOUND);
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Chỉ trưởng nhóm đổi cài đặt.
pub(crate) async fn settings(
    State(app): State<App>,
    session: Session,
    Path(id): Path<Uuid>,
    Json(req): Json<GroupSettings>,
) -> Result<StatusCode, ApiError> {
    let (mut tx, me) = lock(&app, id, session.user_id).await?;
    if !me.admin {
        return Err(NOT_ALLOWED);
    }
    let current: Option<Uuid> = sqlx::query_scalar("SELECT link_code FROM conversations WHERE id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let on = req.link.unwrap_or(current.is_some());
    let code = on.then(|| current.filter(|_| !req.new_link).unwrap_or_else(Uuid::new_v4));
    // Vừa bật link thì duyệt thành viên cũng bật, trừ khi nói rõ khác đi.
    let approval = req.approval.or((current.is_none() && on).then_some(true));
    sqlx::query(
        "UPDATE conversations SET link_code = $2, approval = COALESCE($3, approval),
             admins_only = COALESCE($4, admins_only)
         WHERE id = $1",
    )
    .bind(id)
    .bind(code)
    .bind(approval)
    .bind(req.admins_only)
    .execute(&mut *tx)
    .await?;
    if code.is_none() {
        sqlx::query("DELETE FROM join_requests WHERE conversation_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    notify(&app, id, &[]).await?;
    Ok(StatusCode::NO_CONTENT)
}
