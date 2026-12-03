//! Cần PostgreSQL: `docker compose up -d --wait`.

use axum::{body::Body, http::Request, Router};
use serde_json::{json, Value};
use tower::ServiceExt;

async fn app() -> (Router, sqlx::PgPool) {
    let url = std::env::var("DATABASE_URL")
        .unwrap_or_else(|_| "postgres://openzel:openzel-dev@127.0.0.1:5433/openzel".into());
    let db = sqlx::PgPool::connect(&url).await.expect("PostgreSQL chua chay");
    openzel_server::migrate(&db).await.unwrap();
    (openzel_server::router(db.clone()), db)
}

fn new_phone() -> String {
    format!("+1{:010}", uuid::Uuid::new_v4().as_u128() % 10_000_000_000)
}

async fn call(app: &Router, method: &str, uri: &str, token: Option<&str>, body: Value) -> (u16, Value) {
    let mut req = Request::builder().method(method).uri(uri).header("content-type", "application/json");
    if let Some(token) = token {
        req = req.header("authorization", format!("Bearer {token}"));
    }
    let res = app.clone().oneshot(req.body(Body::from(body.to_string())).unwrap()).await.unwrap();
    let status = res.status().as_u16();
    let bytes = axum::body::to_bytes(res.into_body(), 64 * 1024).await.unwrap();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

async fn register(app: &Router, phone: &str) -> (u16, Value) {
    let body = json!({"phone": phone, "password": "mat-khau-tot", "display_name": "An"});
    call(app, "POST", "/v1/register", None, body).await
}

async fn login(app: &Router, phone: &str, password: &str) -> (u16, Value) {
    call(app, "POST", "/v1/login", None, json!({"phone": phone, "password": password})).await
}

fn search(phone: &str) -> String {
    format!("/v1/users?phone={}", phone.replace('+', "%2B"))
}

#[tokio::test]
async fn register_login_search_logout() {
    let (app, db) = app().await;
    let phone = new_phone();
    let (status, user) = register(&app, &phone).await;
    assert_eq!(status, 201);

    let (status, session) = login(&app, &phone, "mat-khau-tot").await;
    assert_eq!(status, 200);
    let token = session["token"].as_str().unwrap();

    let (status, found) = call(&app, "GET", &search(&phone), Some(token), Value::Null).await;
    assert_eq!((status, &found["id"]), (200, &user["id"]));
    assert!(found.get("phone").is_none());

    // Database không giữ mật khẩu hay token dạng đọc được.
    let (hash,): (String,) = sqlx::query_as("SELECT password_hash FROM users WHERE phone = $1")
        .bind(&phone).fetch_one(&db).await.unwrap();
    assert!(hash.starts_with("$argon2id$"));
    let (plain,): (i64,) = sqlx::query_as("SELECT count(*) FROM sessions WHERE token_hash = $1")
        .bind(token.as_bytes()).fetch_one(&db).await.unwrap();
    assert_eq!(plain, 0);

    assert_eq!(call(&app, "POST", "/v1/logout", Some(token), Value::Null).await.0, 204);
    assert_eq!(call(&app, "GET", &search(&phone), Some(token), Value::Null).await.0, 401);
}

#[tokio::test]
async fn duplicate_phone_and_bad_input() {
    let (app, _) = app().await;
    let phone = new_phone();
    assert_eq!(register(&app, &phone).await.0, 201);
    let (status, body) = register(&app, &phone).await;
    assert_eq!((status, body["code"].as_str()), (409, Some("phone_taken")));
    assert_eq!(register(&app, "123").await.1["code"], "invalid_phone");
    let short = json!({"phone": new_phone(), "password": "ngan", "display_name": "An"});
    assert_eq!(call(&app, "POST", "/v1/register", None, short).await.1["code"], "invalid_password");
    assert_eq!(call(&app, "GET", &search(&phone), None, Value::Null).await.0, 401);
}

#[tokio::test]
async fn expired_session_is_rejected() {
    let (app, db) = app().await;
    let phone = new_phone();
    let (_, user) = register(&app, &phone).await;
    let (_, session) = login(&app, &phone, "mat-khau-tot").await;
    let id: uuid::Uuid = user["id"].as_str().unwrap().parse().unwrap();
    sqlx::query("UPDATE sessions SET expires_at = now() - interval '1 second' WHERE user_id = $1")
        .bind(id).execute(&db).await.unwrap();
    let token = session["token"].as_str();
    assert_eq!(call(&app, "GET", &search(&phone), token, Value::Null).await.0, 401);
}

#[tokio::test]
async fn too_many_wrong_passwords() {
    let (app, _) = app().await;
    let phone = new_phone();
    register(&app, &phone).await;
    // Đăng nhập đúng không bị tính vào số lần sai.
    for _ in 0..7 {
        assert_eq!(login(&app, &phone, "mat-khau-tot").await.0, 200);
    }
    for _ in 0..5 {
        assert_eq!(login(&app, &phone, "sai-mat-khau").await.0, 401);
    }
    assert_eq!(login(&app, &phone, "mat-khau-tot").await.0, 429);
}
