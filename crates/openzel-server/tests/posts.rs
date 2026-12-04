//! Cần PostgreSQL: `docker compose up -d --wait`.

mod common;

use axum::Router;
use common::*;
use serde_json::{json, Value};

struct Person {
    id: String,
    token: String,
}

async fn person(app: &Router) -> Person {
    let phone = new_phone();
    let (status, user) = register(app, &phone).await;
    assert_eq!(status, 201);
    let (_, session) = login(app, &phone, "mat-khau-tot").await;
    Person { id: user["id"].as_str().unwrap().into(), token: session["token"].as_str().unwrap().into() }
}

async fn act(app: &Router, who: &Person, method: &str, uri: &str, body: Value) -> (u16, Value) {
    call(app, method, uri, Some(&who.token), body).await
}

async fn feed(app: &Router, who: &Person, query: &str) -> Vec<Value> {
    let (status, list) = act(app, who, "GET", &format!("/v1/posts{query}"), Value::Null).await;
    assert_eq!(status, 200, "{list}");
    list.as_array().unwrap().clone()
}

#[tokio::test]
async fn only_friends_see_posts_and_blocking_hides_them() {
    let (app, db) = app().await;
    let (a, b, c) = (person(&app).await, person(&app).await, person(&app).await);
    for (from, to) in [(&a, &b), (&b, &a), (&a, &c), (&c, &a)] {
        act(&app, from, "POST", &format!("/v1/friends/{}", to.id), Value::Null).await;
    }
    let stranger = person(&app).await;

    // Nội dung không hợp lệ bị từ chối.
    for body in [json!({"text": "  "}), json!({"text": "x", "images": ["aGk="]}), json!({"text": "x".repeat(201), "moment": true})] {
        assert_eq!(act(&app, &a, "POST", "/v1/posts", body).await.0, 400);
    }
    // JPEG tối thiểu đủ cho server (chỉ xem phần đầu).
    let (status, created) = act(&app, &a, "POST", "/v1/posts", json!({"text": "chao", "images": ["/9j/4AAQ"]})).await;
    assert_eq!(status, 201, "{created}");
    let post = format!("/v1/posts/{}", created["id"].as_str().unwrap());
    let image = format!("{post}/images/0");

    assert_eq!(feed(&app, &b, "").await[0]["image_count"], 1);
    assert!(feed(&app, &stranger, "").await.is_empty());
    assert!(feed(&app, &b, "?moment=true").await.is_empty());
    for (method, uri, body) in [
        ("GET", image.as_str(), Value::Null),
        ("PUT", &format!("{post}/like"), Value::Null),
        ("GET", &format!("{post}/comments"), Value::Null),
        ("POST", &format!("{post}/comments"), json!({"text": "hi"})),
    ] {
        assert_eq!(act(&app, &stranger, method, uri, body).await.0, 404, "{method} {uri}");
    }
    assert_eq!(act(&app, &b, "DELETE", &post, Value::Null).await.0, 404);

    // Thích hai lần chỉ tính một; bình luận của người bị chặn thì ẩn.
    for _ in 0..2 {
        assert_eq!(act(&app, &b, "PUT", &format!("{post}/like"), Value::Null).await.0, 204);
    }
    let comments = format!("{post}/comments");
    assert_eq!(act(&app, &b, "POST", &comments, json!({"text": "dep"})).await.0, 201);
    assert_eq!(act(&app, &c, "POST", &comments, json!({"text": "hay"})).await.0, 201);
    let mine = feed(&app, &b, "").await.remove(0);
    assert_eq!((mine["likes"].as_i64(), mine["liked"].as_bool(), mine["comments"].as_i64()), (Some(1), Some(true), Some(2)));
    act(&app, &b, "PUT", &format!("/v1/blocks/{}", c.id), Value::Null).await;
    let (_, seen) = act(&app, &b, "GET", &comments, Value::Null).await;
    assert_eq!(seen.as_array().unwrap().len(), 1);
    assert_eq!(feed(&app, &b, "").await[0]["comments"], 1);

    // C không xoá được bình luận của B; chủ bài thì được.
    let (_, all) = act(&app, &a, "GET", &comments, Value::Null).await;
    let first = format!("{comments}/{}", all[0]["id"].as_str().unwrap());
    assert_eq!(act(&app, &c, "DELETE", &first, Value::Null).await.0, 404);
    assert_eq!(act(&app, &a, "DELETE", &first, Value::Null).await.0, 204);

    // Khoảnh khắc hết hạn thì không còn thấy.
    let (_, moment) = act(&app, &a, "POST", "/v1/posts", json!({"text": "24 gio", "moment": true})).await;
    assert_eq!(feed(&app, &b, "?moment=true").await.len(), 1);
    sqlx::query("UPDATE posts SET expires_at = now() - interval '1 second' WHERE id = $1::uuid")
        .bind(moment["id"].as_str().unwrap())
        .execute(&db)
        .await
        .unwrap();
    assert!(feed(&app, &b, "?moment=true").await.is_empty());

    // Huỷ kết bạn hoặc chặn thì hết thấy.
    act(&app, &b, "DELETE", &format!("/v1/friends/{}", a.id), Value::Null).await;
    assert!(feed(&app, &b, "").await.is_empty());
    assert_eq!(act(&app, &b, "GET", &image, Value::Null).await.0, 404);
    act(&app, &a, "PUT", &format!("/v1/blocks/{}", c.id), Value::Null).await;
    assert!(feed(&app, &c, "").await.is_empty());
    assert_eq!(act(&app, &a, "DELETE", &post, Value::Null).await.0, 204);
}

#[tokio::test]
async fn owner_is_told_about_likes_and_comments_until_seen() {
    let (app, _) = app().await;
    let (a, b) = (person(&app).await, person(&app).await);
    for (from, to) in [(&a, &b), (&b, &a)] {
        act(&app, from, "POST", &format!("/v1/friends/{}", to.id), Value::Null).await;
    }
    let (_, created) = act(&app, &a, "POST", "/v1/posts", json!({"text": "bai"})).await;
    let post = format!("/v1/posts/{}", created["id"].as_str().unwrap());
    // Thích và bình luận bài của chính mình thì không báo.
    act(&app, &a, "PUT", &format!("{post}/like"), Value::Null).await;
    act(&app, &b, "PUT", &format!("{post}/like"), Value::Null).await;
    let activity = "/v1/posts/activity";
    let (status, first) = act(&app, &a, "GET", activity, Value::Null).await;
    assert_eq!(status, 200, "{first}");
    assert_eq!(first.as_array().unwrap().len(), 1);
    assert_eq!((first[0]["comment"].is_null(), first[0]["unread"].as_bool()), (true, Some(true)));

    // Bình luận đến sau khi đã tải danh sách vẫn còn là chưa xem.
    act(&app, &b, "POST", &format!("{post}/comments"), json!({"text": "hay"})).await;
    let until = json!({"until": first[0]["created_at"]});
    assert_eq!(act(&app, &a, "PUT", activity, until).await.0, 204);
    let (_, later) = act(&app, &a, "GET", activity, Value::Null).await;
    let unread: Vec<bool> = later.as_array().unwrap().iter().map(|x| x["unread"].as_bool().unwrap()).collect();
    assert_eq!(unread, [true, false]);
    assert_eq!(later[0]["comment"], "hay");
    assert_eq!(act(&app, &a, "PUT", activity, json!({"until": "khong phai gio"})).await.0, 400);

    // Mở một bài theo id; người lạ không mở được.
    assert_eq!(act(&app, &b, "GET", &post, Value::Null).await.1["likes"], 2);
    let stranger = person(&app).await;
    assert_eq!(act(&app, &stranger, "GET", &post, Value::Null).await.0, 404);
    assert_eq!(feed(&app, &b, &format!("?author={}", a.id)).await.len(), 1);
    assert!(feed(&app, &b, &format!("?author={}", b.id)).await.is_empty());
}
