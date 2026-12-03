//! Cần PostgreSQL: `docker compose up -d --wait`.

mod common;

use axum::Router;
use common::*;
use serde_json::Value;

struct Person {
    id: String,
    token: String,
}

async fn person(app: &Router) -> Person {
    let phone = new_phone();
    let (status, user) = register(app, &phone).await;
    assert_eq!(status, 201);
    let (_, session) = login(app, &phone, "mat-khau-tot").await;
    Person {
        id: user["id"].as_str().unwrap().into(),
        token: session["token"].as_str().unwrap().into(),
    }
}

async fn act(app: &Router, who: &Person, method: &str, uri: String) -> (u16, Value) {
    call(app, method, &uri, Some(&who.token), Value::Null).await
}

async fn add(app: &Router, from: &Person, to: &Person) -> (u16, Value) {
    act(app, from, "POST", format!("/v1/friends/{}", to.id)).await
}

/// Số lượng (bạn bè, lời mời đến, lời mời đi).
async fn counts(app: &Router, who: &Person) -> [usize; 3] {
    let (_, list) = act(app, who, "GET", "/v1/friends".into()).await;
    ["friends", "incoming", "outgoing"].map(|k| list[k].as_array().unwrap().len())
}

#[tokio::test]
async fn invite_accept_unfriend() {
    let (app, _) = app().await;
    let (a, b) = (person(&app).await, person(&app).await);
    assert_eq!(add(&app, &a, &b).await.1["status"], "pending");
    // Mời lại không tự chấp nhận lời mời của chính mình.
    assert_eq!(add(&app, &a, &b).await.1["status"], "pending");
    assert_eq!(counts(&app, &a).await, [0, 0, 1]);
    assert_eq!(counts(&app, &b).await, [0, 1, 0]);

    assert_eq!(add(&app, &b, &a).await.1["status"], "accepted");
    assert_eq!(counts(&app, &a).await, [1, 0, 0]);

    assert_eq!(act(&app, &a, "DELETE", format!("/v1/friends/{}", b.id)).await.0, 204);
    assert_eq!(counts(&app, &b).await, [0, 0, 0]);
}

#[tokio::test]
async fn simultaneous_invites_become_friends() {
    let (app, _) = app().await;
    let (a, b) = (person(&app).await, person(&app).await);
    let (first, second) = tokio::join!(add(&app, &a, &b), add(&app, &b, &a));
    assert_eq!((first.0, second.0), (200, 200));
    assert_eq!(counts(&app, &a).await, [1, 0, 0]);
}

#[tokio::test]
async fn block_removes_friendship_and_refuses_invites() {
    let (app, _) = app().await;
    let (a, b) = (person(&app).await, person(&app).await);
    add(&app, &a, &b).await;
    add(&app, &b, &a).await;
    assert_eq!(act(&app, &a, "PUT", format!("/v1/blocks/{}", b.id)).await.0, 204);
    assert_eq!(counts(&app, &b).await, [0, 0, 0]);
    assert_eq!(add(&app, &b, &a).await.1["code"], "not_allowed");
    assert_eq!(add(&app, &a, &b).await.1["code"], "not_allowed");

    // Người bị chặn không gỡ được chặn của người kia.
    act(&app, &b, "DELETE", format!("/v1/blocks/{}", a.id)).await;
    assert_eq!(add(&app, &b, &a).await.0, 403);
    assert_eq!(act(&app, &a, "GET", "/v1/blocks".into()).await.1.as_array().unwrap().len(), 1);

    act(&app, &a, "DELETE", format!("/v1/blocks/{}", b.id)).await;
    assert_eq!(counts(&app, &a).await, [0, 0, 0]);
    assert_eq!(add(&app, &b, &a).await.1["status"], "pending");
}

#[tokio::test]
async fn bad_targets_and_other_peoples_data() {
    let (app, _) = app().await;
    let (a, b, c) = (person(&app).await, person(&app).await, person(&app).await);
    assert_eq!(add(&app, &a, &a).await.0, 400);
    let missing = format!("/v1/friends/{}", uuid::Uuid::new_v4());
    assert_eq!(act(&app, &a, "POST", missing).await.0, 404);
    add(&app, &a, &b).await;
    assert_eq!(counts(&app, &c).await, [0, 0, 0]);
    // Người thứ ba không xoá được lời mời giữa hai người khác.
    act(&app, &c, "DELETE", format!("/v1/friends/{}", a.id)).await;
    assert_eq!(counts(&app, &b).await, [0, 1, 0]);
}

#[tokio::test]
async fn new_invites_are_limited_per_day() {
    let (app, db) = app().await;
    let a = person(&app).await;
    let mut targets = Vec::new();
    for _ in 0..21 {
        // Tạo thẳng trong database để không vướng giới hạn đăng ký.
        let id = uuid::Uuid::new_v4();
        sqlx::query("INSERT INTO users (id, phone, display_name, password_hash) VALUES ($1, $2, 'x', 'x')")
            .bind(id).bind(new_phone()).execute(&db).await.unwrap();
        targets.push(Person { id: id.to_string(), token: String::new() });
    }
    for target in &targets[..20] {
        assert_eq!(add(&app, &a, target).await.0, 200);
    }
    assert_eq!(add(&app, &a, &targets[20]).await.0, 429);
    // Mời lại người đã mời không bị tính.
    assert_eq!(add(&app, &a, &targets[0]).await.0, 200);
}
