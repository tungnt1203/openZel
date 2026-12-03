use axum::{body::Body, http::Request, Router};
use serde_json::{json, Value};
use tower::ServiceExt;

pub async fn app() -> (Router, sqlx::PgPool) {
    let url = std::env::var("DATABASE_URL")
        .unwrap_or_else(|_| "postgres://openzel:openzel-dev@127.0.0.1:5433/openzel".into());
    let db = sqlx::PgPool::connect(&url).await.expect("PostgreSQL chua chay");
    openzel_server::migrate(&db).await.unwrap();
    (openzel_server::router(db.clone()), db)
}

pub fn new_phone() -> String {
    format!("+1{:010}", uuid::Uuid::new_v4().as_u128() % 10_000_000_000)
}

pub async fn call(app: &Router, method: &str, uri: &str, token: Option<&str>, body: Value) -> (u16, Value) {
    let mut req = Request::builder().method(method).uri(uri).header("content-type", "application/json");
    if let Some(token) = token {
        req = req.header("authorization", format!("Bearer {token}"));
    }
    let res = app.clone().oneshot(req.body(Body::from(body.to_string())).unwrap()).await.unwrap();
    let status = res.status().as_u16();
    let bytes = axum::body::to_bytes(res.into_body(), 4 * 1024 * 1024).await.unwrap();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

pub async fn register(app: &Router, phone: &str) -> (u16, Value) {
    let body = json!({"phone": phone, "password": "mat-khau-tot", "display_name": "An"});
    call(app, "POST", "/v1/register", None, body).await
}

pub async fn login(app: &Router, phone: &str, password: &str) -> (u16, Value) {
    call(app, "POST", "/v1/login", None, json!({"phone": phone, "password": password})).await
}
