//! Mã hoá MLS thật đi qua server thật. Cần PostgreSQL.

mod common;

use std::{net::SocketAddr, sync::Arc};

use axum::Router;
use base64::{prelude::BASE64_STANDARD, Engine};
use common::*;
use futures_util::{SinkExt, StreamExt};
use openzel_core::{Device, Incoming};
use serde_json::{json, Value};
use tokio_tungstenite::tungstenite::{client::IntoClientRequest, Message as Ws};
use uuid::Uuid;

type Socket = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

struct Server {
    app: Router,
    db: sqlx::PgPool,
    addr: SocketAddr,
}

async fn server() -> Server {
    let (app, db) = app().await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let served = app.clone();
    tokio::spawn(async move { axum::serve(listener, served).await.unwrap() });
    Server { app, db, addr }
}

struct Client {
    id: String,
    phone: String,
    token: String,
    device: Arc<Device>,
}

fn b64(data: &[u8]) -> String {
    BASE64_STANDARD.encode(data)
}

fn unb64(v: &Value) -> Vec<u8> {
    BASE64_STANDARD.decode(v.as_str().unwrap()).unwrap()
}

async fn http(s: &Server, c: &Client, method: &str, uri: &str, body: Value) -> (u16, Value) {
    call(&s.app, method, uri, Some(&c.token), body).await
}

/// Đăng nhập, tạo thiết bị mới, tải khoá lên.
async fn sign_in(s: &Server, phone: String, id: String) -> Client {
    let (status, session) = login(&s.app, &phone, "mat-khau-tot").await;
    assert_eq!(status, 200);
    let token = session["token"].as_str().unwrap().to_string();
    let device = Device::new(id.clone()).unwrap();
    let c = Client { id, phone, token, device };
    // Server chỉ so khoá để biết có phải máy mới không.
    let unique = json!({"signature_public_key": b64(Uuid::new_v4().as_bytes())});
    assert_eq!(http(s, &c, "PUT", "/v1/devices/current", unique).await.0, 201);
    let packages = json!({"packages": [b64(&c.device.key_package().unwrap())]});
    assert_eq!(http(s, &c, "POST", "/v1/key-packages", packages).await.0, 204);
    c
}

async fn client(s: &Server) -> Client {
    let phone = new_phone();
    let (_, user) = register(&s.app, &phone).await;
    sign_in(s, phone, user["id"].as_str().unwrap().into()).await
}

async fn befriend(s: &Server, a: &Client, b: &Client) {
    http(s, a, "POST", &format!("/v1/friends/{}", b.id), Value::Null).await;
    let (_, r) = http(s, b, "POST", &format!("/v1/friends/{}", a.id), Value::Null).await;
    assert_eq!(r["status"], "accepted");
}

fn group_id(a: &Client, b: &Client) -> String {
    let (low, high) = if a.id < b.id { (&a.id, &b.id) } else { (&b.id, &a.id) };
    format!("{low}:{high}")
}

async fn connect(s: &Server, c: &Client) -> Socket {
    let mut req = format!("ws://{}/v1/ws", s.addr).into_client_request().unwrap();
    req.headers_mut().insert("authorization", format!("Bearer {}", c.token).parse().unwrap());
    tokio_tungstenite::connect_async(req).await.unwrap().0
}

async fn recv(socket: &mut Socket) -> Value {
    loop {
        let next = tokio::time::timeout(std::time::Duration::from_secs(5), socket.next()).await;
        match next.expect("het thoi gian cho") {
            Some(Ok(Ws::Text(text))) => return serde_json::from_str(&text).unwrap(),
            Some(Ok(_)) => continue,
            other => panic!("ket noi dong: {other:?}"),
        }
    }
}

fn frame(to: &Client, id: Uuid, kind: &str, epoch: u64, data: &[u8], info: Option<&[u8]>) -> Value {
    json!({"type": "send", "to": to.id, "client_msg_id": id, "kind": kind, "epoch": epoch,
           "ciphertext": b64(data), "group_info": info.map(b64)})
}

async fn send(socket: &mut Socket, frame: &Value) -> Value {
    socket.send(Ws::text(frame.to_string())).await.unwrap();
    recv(socket).await
}

/// Lấy KeyPackage, tạo nhóm và gửi welcome. Trả về frame đã gửi và phản hồi.
async fn start(s: &Server, from: &Client, socket: &mut Socket, to: &Client) -> Value {
    let (status, kp) = http(s, from, "POST", &format!("/v1/users/{}/key-packages/claim", to.id), Value::Null).await;
    assert_eq!(status, 200, "{kp}");
    let group = group_id(from, to);
    let h = from.device.create_group(group.clone(), unb64(&kp["data"])).unwrap();
    let epoch = from.device.epoch(group).unwrap();
    send(socket, &frame(to, Uuid::new_v4(), "welcome", epoch, &h.message, Some(&h.group_info))).await
}

fn text_frame(from: &Client, to: &Client, text: &str) -> Value {
    let group = group_id(from, to);
    let data = from.device.encrypt(group.clone(), text.into()).unwrap();
    let epoch = from.device.epoch(group).unwrap();
    frame(to, Uuid::new_v4(), "application", epoch, &data, None)
}

async fn history(s: &Server, c: &Client, conversation: &str, after: i64) -> Vec<Value> {
    let uri = format!("/v1/conversations/{conversation}/messages?after={after}&limit=100");
    let (status, list) = http(s, c, "GET", &uri, Value::Null).await;
    assert_eq!(status, 200);
    list.as_array().unwrap().clone()
}

fn read(c: &Client, group: &str, message: &Value) -> String {
    match c.device.process(group.into(), unb64(&message["ciphertext"])).unwrap() {
        Incoming::Application { plaintext } => String::from_utf8(plaintext).unwrap(),
        Incoming::Commit => "<commit>".into(),
    }
}

#[tokio::test]
async fn offline_delivery_realtime_dedup_and_no_plaintext() {
    let s = server().await;
    let (a, b, c) = (client(&s).await, client(&s).await, client(&s).await);
    befriend(&s, &a, &b).await;
    let mut wa = connect(&s, &a).await;
    let ack = start(&s, &a, &mut wa, &b).await;
    assert_eq!((ack["type"].as_str(), ack["seq"].as_i64()), (Some("ack"), Some(1)));
    let conversation = ack["conversation_id"].as_str().unwrap().to_string();

    // B đang offline.
    for i in 0..3 {
        assert_eq!(send(&mut wa, &text_frame(&a, &b, &format!("bi mat {i}"))).await["seq"], i + 2);
    }
    // Gửi lại cùng client_msg_id chỉ lưu một bản.
    let repeated = text_frame(&a, &b, "bi mat 3");
    let first = send(&mut wa, &repeated).await;
    assert_eq!(send(&mut wa, &repeated).await, first);

    let mut wb = connect(&s, &b).await;
    let missed = history(&s, &b, &conversation, 0).await;
    assert_eq!(missed.len(), 5);
    let group = group_id(&a, &b);
    b.device.join(unb64(&missed[0]["ciphertext"])).unwrap();
    for (i, m) in missed[1..].iter().enumerate() {
        assert_eq!((m["seq"].as_i64().unwrap(), read(&b, &group, m)), (i as i64 + 2, format!("bi mat {i}")));
    }

    // Thời gian thực, hai chiều.
    send(&mut wa, &text_frame(&a, &b, "dang online")).await;
    assert_eq!(read(&b, &group, &recv(&mut wb).await), "dang online");
    send(&mut wb, &text_frame(&b, &a, "tra loi")).await;
    assert_eq!(read(&a, &group, &recv(&mut wa).await), "tra loi");

    // Database không có nội dung đọc được.
    let stored: Vec<(Vec<u8>,)> = sqlx::query_as("SELECT ciphertext FROM messages WHERE conversation_id = $1")
        .bind(conversation.parse::<Uuid>().unwrap()).fetch_all(&s.db).await.unwrap();
    assert!(stored.iter().all(|(data,)| !data.windows(6).any(|w| w == b"bi mat")));

    // Người ngoài không đọc được.
    let uri = format!("/v1/conversations/{conversation}/messages");
    assert_eq!(http(&s, &c, "GET", &uri, Value::Null).await.0, 404);
    let info = format!("/v1/conversations/{conversation}/group-info");
    assert_eq!(http(&s, &c, "GET", &info, Value::Null).await.0, 404);
    assert_eq!(http(&s, &c, "GET", "/v1/conversations", Value::Null).await.1, json!([]));
}

#[tokio::test]
async fn strangers_are_pending_then_limited_and_blockable() {
    let s = server().await;
    let (a, b) = (client(&s).await, client(&s).await);
    let mut wa = connect(&s, &a).await;
    let ack = start(&s, &a, &mut wa, &b).await;
    let conversation = ack["conversation_id"].as_str().unwrap().to_string();
    let pending = |list: Value| list[0]["pending"].as_bool().unwrap();
    assert!(pending(http(&s, &b, "GET", "/v1/conversations", Value::Null).await.1));
    assert!(!pending(http(&s, &a, "GET", "/v1/conversations", Value::Null).await.1));

    for i in 0..5 {
        assert_eq!(send(&mut wa, &text_frame(&a, &b, &format!("{i}"))).await["type"], "ack");
    }
    assert_eq!(send(&mut wa, &text_frame(&a, &b, "6")).await["code"], "pending_limit");

    let accept = format!("/v1/conversations/{conversation}/accept");
    assert_eq!(http(&s, &b, "POST", &accept, Value::Null).await.0, 204);
    assert!(!pending(http(&s, &b, "GET", "/v1/conversations", Value::Null).await.1));
    assert_eq!(send(&mut wa, &text_frame(&a, &b, "7")).await["type"], "ack");

    // Kết bạn rồi huỷ: cả hai về trạng thái chờ.
    befriend(&s, &a, &b).await;
    http(&s, &a, "DELETE", &format!("/v1/friends/{}", b.id), Value::Null).await;
    assert!(pending(http(&s, &a, "GET", "/v1/conversations", Value::Null).await.1));
    assert!(pending(http(&s, &b, "GET", "/v1/conversations", Value::Null).await.1));

    http(&s, &b, "PUT", &format!("/v1/blocks/{}", a.id), Value::Null).await;
    assert_eq!(send(&mut wa, &text_frame(&a, &b, "8")).await["code"], "cannot_send");
    let claim = format!("/v1/users/{}/key-packages/claim", b.id);
    assert_eq!(http(&s, &a, "POST", &claim, Value::Null).await.0, 403);
    let info = format!("/v1/conversations/{conversation}/group-info");
    assert_eq!(http(&s, &a, "GET", &info, Value::Null).await.0, 403);
}

#[tokio::test]
async fn simultaneous_start_and_new_device() {
    let s = server().await;
    let (a, old) = (client(&s).await, client(&s).await);
    befriend(&s, &a, &old).await;
    let group = group_id(&a, &old);
    let mut wa = connect(&s, &a).await;
    let mut wo = connect(&s, &old).await;

    // Cả hai lấy khoá trước khi bên nào gửi welcome.
    let claim = |to: &Client| format!("/v1/users/{}/key-packages/claim", to.id);
    let for_a = unb64(&http(&s, &a, "POST", &claim(&old), Value::Null).await.1["data"]);
    let for_old = unb64(&http(&s, &old, "POST", &claim(&a), Value::Null).await.1["data"]);
    // Hết gói thường, chưa có gói dự phòng.
    assert_eq!(http(&s, &a, "POST", &claim(&old), Value::Null).await.1["code"], "not_ready");

    let from_a = a.device.create_group(group.clone(), for_a).unwrap();
    let from_old = old.device.create_group(group.clone(), for_old).unwrap();
    let ack = send(&mut wa, &frame(&old, Uuid::new_v4(), "welcome", 1, &from_a.message, Some(&from_a.group_info))).await;
    let conversation = ack["conversation_id"].as_str().unwrap().to_string();
    let welcome = recv(&mut wo).await;
    let lost = send(&mut wo, &frame(&a, Uuid::new_v4(), "welcome", 1, &from_old.message, Some(&from_old.group_info))).await;
    assert_eq!(lost["code"], "group_exists");
    old.device.discard_group(group.clone()).unwrap();
    old.device.join(unb64(&welcome["ciphertext"])).unwrap();
    let before_switch = text_frame(&a, &old, "truoc khi doi may");

    // Đăng nhập máy mới.
    let new = sign_in(&s, old.phone.clone(), old.id.clone()).await;
    assert_eq!(http(&s, &old, "GET", "/v1/conversations", Value::Null).await.0, 401);
    let closed = tokio::time::timeout(std::time::Duration::from_secs(5), wo.next()).await.unwrap();
    assert!(!matches!(closed, Some(Ok(Ws::Text(_)))), "ket noi may cu phai dong");

    let info_uri = format!("/v1/conversations/{conversation}/group-info");
    let info = http(&s, &new, "GET", &info_uri, Value::Null).await.1;
    let mut wn = connect(&s, &new).await;
    let epoch = info["epoch"].as_u64().unwrap();
    let join = new.device.join_external(unb64(&info["group_info"])).unwrap();
    let r = send(&mut wn, &frame(&a, Uuid::new_v4(), "commit", epoch, &join.message, Some(&join.group_info))).await;
    assert_eq!(r["type"], "ack");
    assert_eq!(read(&a, &group, &recv(&mut wa).await), "<commit>");

    let epoch = new.device.epoch(group.clone()).unwrap();
    let remove = new.device.remove_old_devices(group.clone()).unwrap().unwrap();
    let r = send(&mut wn, &frame(&a, Uuid::new_v4(), "commit", epoch, &remove.message, Some(&remove.group_info))).await;
    assert_eq!(r["type"], "ack");

    // Tin mã hoá bằng epoch cũ bị từ chối.
    // A chưa xử lý commit thứ hai (đã nằm sẵn trong socket) mà gửi tin cũ.
    let second_commit = recv(&mut wa).await;
    assert_eq!(send(&mut wa, &before_switch).await["code"], "stale_epoch");
    assert_eq!(read(&a, &group, &second_commit), "<commit>");
    send(&mut wa, &text_frame(&a, &new, "chao may moi")).await;
    assert_eq!(read(&new, &group, &recv(&mut wn).await), "chao may moi");
}
