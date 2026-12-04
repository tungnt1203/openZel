mod chat;
mod devices;
mod files;
mod groups;
mod hub;
mod limit;
mod mls;
mod phone;
mod profile;
mod social;

use std::{net::SocketAddr, sync::Arc, time::Duration};

use argon2::{
    password_hash::{rand_core::OsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use axum::{
    extract::{ConnectInfo, DefaultBodyLimit, FromRequestParts, Query, State},
    http::{header::AUTHORIZATION, request::Parts, Extensions, StatusCode},
    response::{IntoResponse, Response},
    routing::{get, post, put},
    Json, Router,
};
use openzel_protocol::{
    ErrorResponse, LoginRequest, LoginResponse, PasswordChange, RegisterRequest, User,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use uuid::Uuid;

use limit::Limiter;

#[derive(Clone)]
struct App {
    db: PgPool,
    login_failures: Arc<Limiter>,
    registrations: Arc<Limiter>,
    searches: Arc<Limiter>,
    claims: Arc<Limiter>,
    sends: Arc<Limiter>,
    /// "Đã xem" và "đang gõ" có hạn mức riêng, không ăn vào hạn mức gửi tin.
    receipts: Arc<Limiter>,
    typing: Arc<Limiter>,
    uploads: Arc<Limiter>,
    /// Thư mục lưu file đã mã hoá.
    files: Arc<std::path::Path>,
    new_strangers: Arc<Limiter>,
    invites: Arc<Limiter>,
    new_groups: Arc<Limiter>,
    joins: Arc<Limiter>,
    avatar_uploads: Arc<Limiter>,
    hub: Arc<hub::Hub>,
    /// Dùng khi số không tồn tại, để thời gian trả lời không lộ điều đó.
    dummy_hash: Arc<str>,
}

pub async fn migrate(db: &PgPool) -> Result<(), sqlx::migrate::MigrateError> {
    sqlx::migrate!().run(db).await
}

pub fn router(db: PgPool) -> Router {
    let app = App {
        db,
        login_failures: Arc::new(Limiter::new(5, Duration::from_secs(15 * 60))),
        registrations: Arc::new(Limiter::new(10, Duration::from_secs(60 * 60))),
        searches: Arc::new(Limiter::new(30, Duration::from_secs(60 * 60))),
        claims: Arc::new(Limiter::new(120, Duration::from_secs(60 * 60))),
        sends: Arc::new(Limiter::new(60, Duration::from_secs(60))),
        receipts: Arc::new(Limiter::new(60, Duration::from_secs(60))),
        typing: Arc::new(Limiter::new(30, Duration::from_secs(60))),
        uploads: Arc::new(Limiter::new(60, Duration::from_secs(60 * 60))),
        files: std::path::PathBuf::from(
            std::env::var("OPENZEL_FILES_DIR").unwrap_or_else(|_| "data/files".into()),
        )
        .into(),
        new_strangers: Arc::new(Limiter::new(20, Duration::from_secs(24 * 60 * 60))),
        invites: Arc::new(Limiter::new(20, Duration::from_secs(24 * 60 * 60))),
        new_groups: Arc::new(Limiter::new(10, Duration::from_secs(24 * 60 * 60))),
        joins: Arc::new(Limiter::new(30, Duration::from_secs(60 * 60))),
        avatar_uploads: Arc::new(Limiter::new(20, Duration::from_secs(60 * 60))),
        hub: Arc::default(),
        dummy_hash: hash_blocking("khong-phai-mat-khau-that").expect("argon2").into(),
    };
    Router::new()
        .route("/v1/register", post(register))
        .route("/v1/login", post(login))
        .route("/v1/logout", post(logout))
        .route("/v1/users", get(find_user))
        .route("/v1/friends", get(social::list_friends))
        .route("/v1/friends/{user_id}", post(social::add_friend).delete(social::remove_friend))
        .route("/v1/groups", get(groups::list).post(groups::create))
        .route("/v1/groups/{id}", put(groups::rename))
        .route("/v1/groups/{id}/members", post(groups::add))
        .route("/v1/groups/{id}/members/{user_id}", axum::routing::delete(groups::remove))
        .route("/v1/groups/{id}/members/{user_id}/role", put(groups::set_role))
        .route("/v1/groups/{id}/settings", put(groups::settings))
        .route("/v1/groups/{id}/requests/{user_id}", post(groups::approve).delete(groups::reject))
        .route("/v1/join", post(groups::join))
        .route("/v1/blocks", get(social::list_blocks))
        .route("/v1/blocks/{user_id}", put(social::block).delete(social::unblock))
        .route("/v1/profile", put(profile::update))
        .route("/v1/profiles", post(profile::list))
        .route("/v1/users/{user_id}/avatar", get(profile::avatar))
        .route("/v1/users/{user_id}/cover", get(profile::cover))
        .route("/v1/privacy", put(profile::privacy))
        .route("/v1/password", put(change_password))
        .layer(DefaultBodyLimit::max(8 * 1024))
        .route(
            "/v1/profile/avatar",
            put(profile::set_avatar)
                .delete(profile::remove_avatar)
                .layer(DefaultBodyLimit::max(profile::MAX_AVATAR)),
        )
        .route(
            "/v1/profile/cover",
            put(profile::set_cover)
                .delete(profile::remove_cover)
                .layer(DefaultBodyLimit::max(profile::MAX_COVER)),
        )
        .route("/v1/devices", get(devices::list))
        .route("/v1/devices/current", put(devices::register))
        .route("/v1/devices/{id}", axum::routing::delete(devices::remove))
        .route(
            "/v1/key-packages",
            get(devices::count).post(devices::upload).layer(DefaultBodyLimit::max(256 * 1024)),
        )
        .route("/v1/users/{user_id}/key-packages/claim", post(devices::claim))
        .route("/v1/conversations", get(chat::list))
        .route("/v1/conversations/{id}/accept", post(chat::accept))
        .route("/v1/conversations/{id}/group-info", get(chat::group_info))
        .route("/v1/conversations/{id}/messages", get(chat::history))
        .route("/v1/ws", get(chat::websocket))
        .route(
            "/v1/files",
            post(files::upload).layer(DefaultBodyLimit::max(files::MAX_FILE)),
        )
        .route("/v1/files/{id}", get(files::download))
        .with_state(app)
}

struct ApiError(StatusCode, &'static str);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(ErrorResponse { code: self.1.into() })).into_response()
    }
}

impl From<sqlx::Error> for ApiError {
    fn from(e: sqlx::Error) -> Self {
        eprintln!("database: {e}");
        INTERNAL
    }
}

const INTERNAL: ApiError = ApiError(StatusCode::INTERNAL_SERVER_ERROR, "internal");
const TOO_MANY: ApiError = ApiError(StatusCode::TOO_MANY_REQUESTS, "too_many_requests");
const BAD_LOGIN: ApiError = ApiError(StatusCode::UNAUTHORIZED, "bad_credentials");
const UNAUTHORIZED: ApiError = ApiError(StatusCode::UNAUTHORIZED, "unauthorized");

fn invalid(code: &'static str) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, code)
}

fn client_ip(extensions: &Extensions) -> String {
    extensions
        .get::<ConnectInfo<SocketAddr>>()
        .map_or_else(|| "unknown".into(), |c| c.0.ip().to_string())
}

fn valid_password(password: &str) -> bool {
    (8..=128).contains(&password.chars().count())
}

fn hash_blocking(password: &str) -> Option<String> {
    let salt = SaltString::generate(&mut OsRng);
    let hash = Argon2::default().hash_password(password.as_bytes(), &salt).ok()?;
    Some(hash.to_string())
}

async fn hash_password(password: String) -> Result<String, ApiError> {
    tokio::task::spawn_blocking(move || hash_blocking(&password))
        .await
        .ok()
        .flatten()
        .ok_or(INTERNAL)
}

async fn verify_password(password: String, hash: String) -> Result<bool, ApiError> {
    tokio::task::spawn_blocking(move || {
        PasswordHash::new(&hash)
            .is_ok_and(|h| Argon2::default().verify_password(password.as_bytes(), &h).is_ok())
    })
    .await
    .map_err(|_| INTERNAL)
}

async fn register(
    State(app): State<App>,
    extensions: Extensions,
    Json(req): Json<RegisterRequest>,
) -> Result<(StatusCode, Json<User>), ApiError> {
    if !app.registrations.take(&client_ip(&extensions)) {
        return Err(TOO_MANY);
    }
    let phone = phone::normalize(&req.phone).ok_or(invalid("invalid_phone"))?;
    if !valid_password(&req.password) {
        return Err(invalid("invalid_password"));
    }
    let display_name = req.display_name.trim().to_string();
    if !(1..=50).contains(&display_name.chars().count()) || display_name.chars().any(char::is_control) {
        return Err(invalid("invalid_display_name"));
    }
    let hash = hash_password(req.password).await?;
    let id = Uuid::new_v4();
    let inserted = sqlx::query(
        "INSERT INTO users (id, phone, display_name, password_hash) VALUES ($1, $2, $3, $4)
         ON CONFLICT (phone) DO NOTHING",
    )
    .bind(id)
    .bind(phone)
    .bind(&display_name)
    .bind(hash)
    .execute(&app.db)
    .await?;
    if inserted.rows_affected() == 0 {
        return Err(ApiError(StatusCode::CONFLICT, "phone_taken"));
    }
    Ok((StatusCode::CREATED, Json(User { id, display_name })))
}

async fn login(
    State(app): State<App>,
    extensions: Extensions,
    Json(req): Json<LoginRequest>,
) -> Result<Json<LoginResponse>, ApiError> {
    let ip = client_ip(&extensions);
    if !app.login_failures.take(&ip) {
        return Err(TOO_MANY);
    }
    if !valid_password(&req.password) {
        return Err(BAD_LOGIN);
    }
    let found: Option<(Uuid, String, String)> = match phone::normalize(&req.phone) {
        Some(phone) => {
            sqlx::query_as("SELECT id, display_name, password_hash FROM users WHERE phone = $1")
                .bind(phone)
                .fetch_optional(&app.db)
                .await?
        }
        None => None,
    };
    let hash = found.as_ref().map_or_else(|| app.dummy_hash.to_string(), |f| f.2.clone());
    let matches = verify_password(req.password, hash).await?;
    let (id, display_name, _) = found.filter(|_| matches).ok_or(BAD_LOGIN)?;
    app.login_failures.refund(&ip);

    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).map_err(|_| INTERNAL)?;
    let token: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    sqlx::query(
        "INSERT INTO sessions (token_hash, user_id, expires_at)
         VALUES ($1, $2, now() + interval '30 days')",
    )
    .bind(token_hash(&token))
    .bind(id)
    .execute(&app.db)
    .await?;
    Ok(Json(LoginResponse { token, user: User { id, display_name } }))
}

fn token_hash(token: &str) -> Vec<u8> {
    Sha256::digest(token.as_bytes()).to_vec()
}

/// Phiên đã xác thực. Mỗi lần dùng được gia hạn thêm 30 ngày.
struct Session {
    user_id: Uuid,
    token_hash: Vec<u8>,
    /// `None` cho tới khi phiên đăng ký thiết bị.
    device_id: Option<Uuid>,
}

impl FromRequestParts<App> for Session {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, ApiError> {
        let token = parts
            .headers
            .get(AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.strip_prefix("Bearer "))
            .ok_or(UNAUTHORIZED)?;
        let token_hash = token_hash(token);
        let found: Option<(Uuid, Option<Uuid>)> = sqlx::query_as(
            "UPDATE sessions SET expires_at = now() + interval '30 days'
             WHERE token_hash = $1 AND expires_at > now() RETURNING user_id, device_id",
        )
        .bind(&token_hash)
        .fetch_optional(&app.db)
        .await?;
        let (user_id, device_id) = found.ok_or(UNAUTHORIZED)?;
        Ok(Session { user_id, token_hash, device_id })
    }
}

async fn logout(State(app): State<App>, session: Session) -> Result<StatusCode, ApiError> {
    sqlx::query("DELETE FROM sessions WHERE token_hash = $1")
        .bind(&session.token_hash)
        .execute(&app.db)
        .await?;
    app.hub.disconnect_session(session.user_id, &session.token_hash);
    Ok(StatusCode::NO_CONTENT)
}

/// Đổi mật khẩu và đăng xuất mọi phiên khác.
async fn change_password(
    State(app): State<App>,
    session: Session,
    Json(req): Json<PasswordChange>,
) -> Result<StatusCode, ApiError> {
    // Dùng chung kiểu giới hạn với đăng nhập, tính theo tài khoản.
    let key = session.user_id.to_string();
    if !app.login_failures.take(&key) {
        return Err(TOO_MANY);
    }
    if !valid_password(&req.new_password) {
        return Err(invalid("invalid_password"));
    }
    let hash: String = sqlx::query_scalar("SELECT password_hash FROM users WHERE id = $1")
        .bind(session.user_id)
        .fetch_one(&app.db)
        .await?;
    // 403 chứ không 401: phiên vẫn hợp lệ.
    if !valid_password(&req.old_password) || !verify_password(req.old_password, hash).await? {
        return Err(ApiError(StatusCode::FORBIDDEN, "wrong_password"));
    }
    app.login_failures.refund(&key);
    let hash = hash_password(req.new_password).await?;
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE users SET password_hash = $2 WHERE id = $1")
        .bind(session.user_id)
        .bind(hash)
        .execute(&mut *tx)
        .await?;
    let dropped: Vec<Vec<u8>> =
        sqlx::query_scalar("DELETE FROM sessions WHERE user_id = $1 AND token_hash <> $2 RETURNING token_hash")
            .bind(session.user_id)
            .bind(&session.token_hash)
            .fetch_all(&mut *tx)
            .await?;
    tx.commit().await?;
    for token in dropped {
        app.hub.disconnect_session(session.user_id, &token);
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct FindUser {
    phone: String,
}

async fn find_user(
    State(app): State<App>,
    session: Session,
    Query(query): Query<FindUser>,
) -> Result<Json<User>, ApiError> {
    if !app.searches.take(&session.user_id.to_string()) {
        return Err(TOO_MANY);
    }
    let phone = phone::normalize(&query.phone).ok_or(invalid("invalid_phone"))?;
    let found: Option<(Uuid, String)> =
        sqlx::query_as("SELECT id, display_name FROM users WHERE phone = $1")
            .bind(phone)
            .fetch_optional(&app.db)
            .await?;
    let (id, display_name) = found.ok_or(ApiError(StatusCode::NOT_FOUND, "not_found"))?;
    Ok(Json(User { id, display_name }))
}
