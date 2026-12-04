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
    device_id: String,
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
    let mut c = Client { id, device_id: String::new(), phone, token, device };
    let key = json!({"signature_public_key": b64(&c.device.public_key().unwrap())});
    let (status, body) = http(s, &c, "PUT", "/v1/devices/current", key.clone()).await;
    assert_eq!(status, 201);
    // Đăng ký lại cùng khoá không tạo thiết bị mới.
    assert_eq!(http(s, &c, "PUT", "/v1/devices/current", key).await, (200, body.clone()));
    c.device_id = body["device_id"].as_str().unwrap().into();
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

/// Bỏ qua tin đẩy đang chờ, chỉ lấy câu trả lời cho lời gửi này.
async fn send(socket: &mut Socket, frame: &Value) -> Value {
    socket.send(Ws::text(frame.to_string())).await.unwrap();
    loop {
        let reply = recv(socket).await;
        if reply["type"] == "ack" || reply["type"] == "error" {
            return reply;
        }
    }
}

fn packages(response: &Value) -> Vec<Vec<u8>> {
    response["packages"].as_array().unwrap().iter().map(unb64).collect()
}

/// Lấy KeyPackage, tạo nhóm và gửi welcome. Trả về frame đã gửi và phản hồi.
async fn start(s: &Server, from: &Client, socket: &mut Socket, to: &Client) -> Value {
    let (status, kp) = http(s, from, "POST", &format!("/v1/users/{}/key-packages/claim", to.id), Value::Null).await;
    assert_eq!(status, 200, "{kp}");
    let group = group_id(from, to);
    let h = from.device.create_group(group.clone(), packages(&kp)).unwrap();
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
async fn simultaneous_start_and_second_device() {
    let s = server().await;
    let (a, old) = (client(&s).await, client(&s).await);
    befriend(&s, &a, &old).await;
    let group = group_id(&a, &old);
    let mut wa = connect(&s, &a).await;
    let mut wo = connect(&s, &old).await;

    // Cả hai lấy khoá trước khi bên nào gửi welcome.
    let claim = |to: &Client| format!("/v1/users/{}/key-packages/claim", to.id);
    let for_a = packages(&http(&s, &a, "POST", &claim(&old), Value::Null).await.1);
    let for_old = packages(&http(&s, &old, "POST", &claim(&a), Value::Null).await.1);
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

    // Đăng nhập máy thứ hai: máy cũ vẫn dùng được.
    let new = sign_in(&s, old.phone.clone(), old.id.clone()).await;
    assert_eq!(http(&s, &old, "GET", "/v1/conversations", Value::Null).await.0, 200);
    let (_, list) = http(&s, &a, "GET", "/v1/conversations", Value::Null).await;
    assert_eq!(list[0]["device_keys"].as_array().unwrap().len(), 3);

    let info_uri = format!("/v1/conversations/{conversation}/group-info");
    let info = http(&s, &new, "GET", &info_uri, Value::Null).await.1;
    let mut wn = connect(&s, &new).await;
    let epoch = info["epoch"].as_u64().unwrap();
    let join = new.device.join_external(unb64(&info["group_info"])).unwrap();
    let r = send(&mut wn, &frame(&a, Uuid::new_v4(), "commit", epoch, &join.message, Some(&join.group_info))).await;
    assert_eq!(r["type"], "ack");
    let to_a = recv(&mut wa).await;
    assert_eq!(to_a["sender_device_id"], new.device_id.as_str());
    assert_eq!(read(&a, &group, &to_a), "<commit>");
    // Máy khác của người gửi cũng được đẩy.
    assert_eq!(read(&old, &group, &recv(&mut wo).await), "<commit>");

    // Tin mã hoá bằng epoch cũ bị từ chối.
    assert_eq!(send(&mut wa, &before_switch).await["code"], "stale_epoch");

    send(&mut wa, &text_frame(&a, &new, "chao ca hai may")).await;
    assert_eq!(read(&new, &group, &recv(&mut wn).await), "chao ca hai may");
    assert_eq!(read(&old, &group, &recv(&mut wo).await), "chao ca hai may");

    // Gỡ máy cũ: phiên bị huỷ, kết nối đóng, khoá biến khỏi danh sách.
    let stranger = client(&s).await;
    let remove_uri = format!("/v1/devices/{}", old.device_id);
    assert_eq!(http(&s, &stranger, "DELETE", &remove_uri, Value::Null).await.0, 404);
    assert_eq!(http(&s, &new, "DELETE", &remove_uri, Value::Null).await.0, 204);
    assert_eq!(http(&s, &old, "GET", "/v1/conversations", Value::Null).await.0, 401);
    let closed = tokio::time::timeout(std::time::Duration::from_secs(5), wo.next()).await.unwrap();
    assert!(!matches!(closed, Some(Ok(Ws::Text(_)))), "ket noi may da go phai dong");
    let (_, list) = http(&s, &a, "GET", "/v1/conversations", Value::Null).await;
    assert_eq!(list[0]["device_keys"].as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn at_most_five_devices() {
    let s = server().await;
    let first = client(&s).await;
    for _ in 0..4 {
        sign_in(&s, first.phone.clone(), first.id.clone()).await;
    }
    let (_, session) = login(&s.app, &first.phone, "mat-khau-tot").await;
    let token = session["token"].as_str().unwrap();
    let mut body = json!({"signature_public_key": b64(Uuid::new_v4().as_bytes())});
    let (status, error) = call(&s.app, "PUT", "/v1/devices/current", Some(token), body.clone()).await;
    assert_eq!((status, error["code"].as_str()), (409, Some("device_limit")));
    body["replace_oldest"] = json!(true);
    assert_eq!(call(&s.app, "PUT", "/v1/devices/current", Some(token), body).await.0, 201);
    assert_eq!(http(&s, &first, "GET", "/v1/devices", Value::Null).await.0, 401);
    let (_, list) = call(&s.app, "GET", "/v1/devices", Some(token), Value::Null).await;
    assert_eq!(list.as_array().unwrap().len(), 5);
}

#[tokio::test]
async fn receipts_and_typing_only_between_accepted_users() {
    let s = server().await;
    let (a, b) = (client(&s).await, client(&s).await);
    let mut wa = connect(&s, &a).await;
    let ack = start(&s, &a, &mut wa, &b).await;
    let conversation = ack["conversation_id"].as_str().unwrap().to_string();
    let mut wb = connect(&s, &b).await;
    let typing = |to: &Client| Ws::text(json!({"type": "typing", "to": to.id}).to_string());
    let receipt = |to: &Client| frame(to, Uuid::new_v4(), "receipt", 1, b"ban ma", None);

    // B chưa chấp nhận: không lộ gì theo cả hai chiều.
    assert_eq!(send(&mut wa, &receipt(&b)).await["code"], "cannot_send");
    wa.send(typing(&b)).await.unwrap();
    wb.send(typing(&a)).await.unwrap();
    // Tin thường vẫn tới, và là thứ đầu tiên B nhận được.
    send(&mut wa, &text_frame(&a, &b, "xin chao")).await;
    assert_eq!(recv(&mut wb).await["type"], "message");

    let accept = format!("/v1/conversations/{conversation}/accept");
    http(&s, &b, "POST", &accept, Value::Null).await;
    wb.send(typing(&a)).await.unwrap();
    assert_eq!(recv(&mut wa).await, json!({"type": "typing", "from": b.id}));
    assert_eq!(send(&mut wb, &receipt(&a)).await["type"], "ack");
    assert_eq!(recv(&mut wa).await["kind"], "receipt");
    // Đang gõ không được lưu.
    assert_eq!(history(&s, &a, &conversation, 0).await.len(), 3);
}

async fn raw(s: &Server, c: &Client, method: &str, uri: &str, body: Vec<u8>) -> (u16, Vec<u8>) {
    use tower::ServiceExt;
    let req = axum::http::Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {}", c.token))
        .body(axum::body::Body::from(body))
        .unwrap();
    let res = s.app.clone().oneshot(req).await.unwrap();
    let status = res.status().as_u16();
    (status, axum::body::to_bytes(res.into_body(), 64 * 1024 * 1024).await.unwrap().to_vec())
}

#[tokio::test]
async fn files_need_an_accepted_chat_and_membership() {
    let s = server().await;
    let (a, b, c) = (client(&s).await, client(&s).await, client(&s).await);
    let upload = format!("/v1/files?to={}", b.id);
    let data = vec![7u8; 3 * 1024 * 1024];
    // Chưa có cuộc chat, rồi có nhưng B chưa chấp nhận.
    assert_eq!(raw(&s, &a, "POST", &upload, data.clone()).await.0, 403);
    let mut wa = connect(&s, &a).await;
    start(&s, &a, &mut wa, &b).await;
    assert_eq!(raw(&s, &a, "POST", &upload, data.clone()).await.0, 403);

    befriend(&s, &a, &b).await;
    let (status, body) = raw(&s, &a, "POST", &upload, data.clone()).await;
    assert_eq!(status, 201);
    let id: Value = serde_json::from_slice(&body).unwrap();
    let uri = format!("/v1/files/{}", id["id"].as_str().unwrap());
    assert_eq!(raw(&s, &b, "GET", &uri, vec![]).await, (200, data));
    assert_eq!(raw(&s, &c, "GET", &uri, vec![]).await.0, 404);

    let too_big = vec![0u8; 25 * 1024 * 1024 + 29];
    assert_eq!(raw(&s, &a, "POST", &upload, too_big).await.0, 413);

    // Hết hạn mức: giả lập bằng một dòng gần đầy.
    sqlx::query("UPDATE files SET size = 1024 * 1024 * 1024 - 10 WHERE uploader_id = $1")
        .bind(a.id.parse::<Uuid>().unwrap()).execute(&s.db).await.unwrap();
    assert_eq!(raw(&s, &a, "POST", &upload, vec![1; 100]).await.0, 413);
    sqlx::query("DELETE FROM files WHERE uploader_id = $1")
        .bind(a.id.parse::<Uuid>().unwrap()).execute(&s.db).await.unwrap();

    http(&s, &b, "PUT", &format!("/v1/blocks/{}", a.id), Value::Null).await;
    assert_eq!(raw(&s, &a, "POST", &upload, vec![1; 100]).await.0, 403);
}

#[tokio::test]
async fn server_rejects_commits_and_groups_it_should_not_accept() {
    let s = server().await;
    let (a, b, c) = (client(&s).await, client(&s).await, client(&s).await);
    befriend(&s, &a, &b).await;
    befriend(&s, &a, &c).await;
    let mut wa = connect(&s, &a).await;
    let group = group_id(&a, &b);
    let claim = |to: &Client| format!("/v1/users/{}/key-packages/claim", to.id);

    // Welcome lén thêm người thứ ba.
    let (_, kp_b) = http(&s, &a, "POST", &claim(&b), Value::Null).await;
    let (_, kp_c) = http(&s, &a, "POST", &claim(&c), Value::Null).await;
    let mut both = packages(&kp_b);
    both.extend(packages(&kp_c));
    let h = a.device.create_group(group.clone(), both).unwrap();
    let r = send(&mut wa, &frame(&b, Uuid::new_v4(), "welcome", 1, &h.message, Some(&h.group_info))).await;
    assert_eq!(r["code"], "invalid_commit", "{r}");
    a.device.discard_group(group.clone()).unwrap();

    // group_info bịa.
    let r = send(&mut wa, &frame(&b, Uuid::new_v4(), "welcome", 1, b"x", Some(b"y"))).await;
    assert_eq!(r["code"], "invalid_commit", "{r}");

    // Mã nhóm của cặp khác.
    let c_packages = client(&s).await;
    let h = c_packages.device.create_group("khac".into(), vec![b.device.key_package().unwrap()]).unwrap();
    let r = send(&mut wa, &frame(&b, Uuid::new_v4(), "welcome", 1, &h.message, Some(&h.group_info))).await;
    assert_eq!(r["code"], "invalid_commit", "{r}");

    // Nhóm hợp lệ (gói dùng lại được của B chỉ cần đúng thiết bị).
    let h = a.device.create_group(group.clone(), vec![b.device.key_package().unwrap()]).unwrap();
    let r = send(&mut wa, &frame(&b, Uuid::new_v4(), "welcome", 1, &h.message, Some(&h.group_info))).await;
    assert_eq!(r["type"], "ack", "{r}");

    // Xoá thiết bị đang hoạt động của người kia.
    let before = a.device.export_state().unwrap();
    let remove = a.device.remove_devices(group.clone(), vec![]).unwrap().unwrap();
    let bad = frame(&b, Uuid::new_v4(), "commit", 1, &remove.message, Some(&remove.group_info));
    let r = send(&mut wa, &bad).await;
    assert_eq!(r["code"], "invalid_commit", "{r}");
    let a_device = Device::restore(before).unwrap();

    // Tin thường vẫn gửi được: commit bị từ chối không đổi epoch.
    let data = a_device.encrypt(group.clone(), b"con song".to_vec()).unwrap();
    let r = send(&mut wa, &frame(&b, Uuid::new_v4(), "application", 1, &data, None)).await;
    assert_eq!(r["type"], "ack", "{r}");

    // Máy đã gỡ thì xoá được; group_info phải khớp commit.
    let uri = format!("/v1/devices/{}", b.device_id);
    assert_eq!(http(&s, &b, "DELETE", &uri, Value::Null).await.0, 204);
    let remove = a_device.remove_devices(group.clone(), vec![]).unwrap().unwrap();
    let stale = frame(&b, Uuid::new_v4(), "commit", 1, &remove.message, Some(&h.group_info));
    let r = send(&mut wa, &stale).await;
    assert_eq!(r["code"], "invalid_commit", "{r}");
    let good = frame(&b, Uuid::new_v4(), "commit", 1, &remove.message, Some(&remove.group_info));
    let r = send(&mut wa, &good).await;
    assert_eq!(r["type"], "ack", "{r}");
}

#[tokio::test]
async fn groups_enforce_membership_and_removed_members_lose_access() {
    let s = server().await;
    let (a, b, c, d) = (client(&s).await, client(&s).await, client(&s).await, client(&s).await);
    befriend(&s, &a, &b).await;
    befriend(&s, &a, &c).await;

    // Người lạ không bị thêm vào nhóm.
    let r = http(&s, &a, "POST", "/v1/groups", json!({"name": "N", "members": [b.id, d.id]})).await;
    assert_eq!((r.0, r.1["code"].as_str()), (403, Some("not_allowed")));
    let (status, created) = http(&s, &a, "POST", "/v1/groups", json!({"name": "N", "members": [b.id]})).await;
    assert_eq!(status, 201, "{created}");
    let group = created["id"].as_str().unwrap().to_string();

    let claim = format!("/v1/users/{}/key-packages/claim", b.id);
    let (_, kp) = http(&s, &a, "POST", &claim, Value::Null).await;
    let h = a.device.create_group(group.clone(), packages(&kp)).unwrap();
    let to = |kind: &str, epoch: u64, data: &[u8], info: Option<&[u8]>| {
        json!({"type": "send", "to": group, "client_msg_id": Uuid::new_v4(), "kind": kind,
               "epoch": epoch, "ciphertext": b64(data), "group_info": info.map(b64)})
    };
    let mut wa = connect(&s, &a).await;
    let r = send(&mut wa, &to("welcome", 1, &h.message, Some(&h.group_info))).await;
    assert_eq!(r["type"], "ack", "{r}");
    let first = a.device.encrypt(group.clone(), b"truoc khi C vao".to_vec()).unwrap();
    assert_eq!(send(&mut wa, &to("application", 1, &first, None)).await["type"], "ack");
    b.device.join(h.message.clone()).unwrap();

    // Thành viên thường không thêm người, người ngoài không thấy gì.
    let members = format!("/v1/groups/{group}/members");
    assert_eq!(http(&s, &b, "POST", &members, json!({"user_id": c.id})).await.0, 403);
    let uri = format!("/v1/conversations/{group}/messages");
    let info_uri = format!("/v1/conversations/{group}/group-info");
    assert_eq!(http(&s, &c, "GET", &uri, Value::Null).await.0, 404);
    assert_eq!(http(&s, &c, "GET", &info_uri, Value::Null).await.0, 404);

    // C được thêm: không thấy tin cũ, tự vào bằng external commit.
    assert_eq!(http(&s, &a, "POST", &members, json!({"user_id": c.id})).await.0, 204);
    assert_eq!(http(&s, &c, "GET", &uri, Value::Null).await.1, json!([]));
    let (_, info) = http(&s, &c, "GET", &info_uri, Value::Null).await;
    let join = c.device.join_external(unb64(&info["group_info"])).unwrap();
    let mut wc = connect(&s, &c).await;
    let r = send(&mut wc, &to("commit", 1, &join.message, Some(&join.group_info))).await;
    assert_eq!(r["type"], "ack", "{r}");
    a.device.process(group.clone(), join.message.clone()).unwrap();
    b.device.process(group.clone(), join.message.clone()).unwrap();

    // Xoá C: chưa có commit xoá thì không ai gửi tin được.
    let remove_c = format!("{members}/{}", c.id);
    assert_eq!(http(&s, &b, "DELETE", &remove_c, Value::Null).await.0, 403);
    assert_eq!(http(&s, &a, "DELETE", &remove_c, Value::Null).await.0, 204);
    let early = a.device.encrypt(group.clone(), b"chua xoa la".to_vec()).unwrap();
    assert_eq!(send(&mut wa, &to("application", 2, &early, None)).await["code"], "stale_epoch");
    assert_eq!(http(&s, &c, "GET", &uri, Value::Null).await.0, 404);
    let r = send(&mut wc, &to("application", 2, b"x", None)).await;
    assert_eq!(r["code"], "cannot_send", "{r}");

    let (_, list) = http(&s, &a, "GET", "/v1/groups", Value::Null).await;
    let mine = list.as_array().unwrap().iter().find(|g| g["id"] == group.as_str()).unwrap();
    let keys = mine["device_keys"].as_array().unwrap().iter().map(unb64).collect();
    let remove = a.device.remove_devices(group.clone(), keys).unwrap().unwrap();
    let r = send(&mut wa, &to("commit", 2, &remove.message, Some(&remove.group_info))).await;
    assert_eq!(r["type"], "ack", "{r}");
    b.device.process(group.clone(), remove.message.clone()).unwrap();
    let after = a.device.encrypt(group.clone(), b"sau khi xoa".to_vec()).unwrap();
    assert_eq!(send(&mut wa, &to("application", 3, &after, None)).await["type"], "ack");
    assert!(c.device.process(group.clone(), after.clone()).is_err());
    assert_eq!(
        b.device.process(group.clone(), after).unwrap(),
        Incoming::Application { plaintext: b"sau khi xoa".to_vec() }
    );

    // Quản trị rời thì người còn lại lên thay.
    assert_eq!(http(&s, &a, "DELETE", &format!("{members}/{}", a.id), Value::Null).await.0, 204);
    let (_, list) = http(&s, &b, "GET", "/v1/groups", Value::Null).await;
    assert_eq!(list[0]["members"], json!([{"id": b.id, "display_name": "An", "admin": true, "deputy": false}]));

    // Thêm lại C bằng commit kèm welcome: C đọc được tin gửi trước khi mình kết nối.
    assert_eq!(http(&s, &b, "POST", &format!("/v1/friends/{}", c.id), Value::Null).await.0, 200);
    http(&s, &c, "POST", &format!("/v1/friends/{}", b.id), Value::Null).await;
    assert_eq!(http(&s, &b, "POST", &members, json!({"user_id": c.id})).await.0, 204);
    // Quản trị cũ đã rời nhưng lá còn đó: xoá trước.
    let mut wb = connect(&s, &b).await;
    let keys = vec![b.device.public_key().unwrap()];
    let remove = b.device.remove_devices(group.clone(), keys).unwrap().unwrap();
    let r = send(&mut wb, &to("commit", 3, &remove.message, Some(&remove.group_info))).await;
    assert_eq!(r["type"], "ack", "{r}");
    let before = r["seq"].as_i64().unwrap();
    let added = b
        .device
        .add_members(group.clone(), vec![c.device.key_package().unwrap()])
        .unwrap()
        .unwrap();
    let mut frame = to("commit", 4, &added.commit, Some(&added.group_info));
    frame["welcome"] = json!(b64(&added.welcome));
    let r = send(&mut wb, &frame).await;
    assert_eq!(r["type"], "ack", "{r}");
    let later = b.device.encrypt(group.clone(), b"C chua online".to_vec()).unwrap();
    assert_eq!(send(&mut wb, &to("application", 5, &later, None)).await["type"], "ack");
    let (_, list) = http(&s, &c, "GET", &uri, Value::Null).await;
    let kinds: Vec<&str> = list.as_array().unwrap().iter().map(|m| m["kind"].as_str().unwrap()).collect();
    assert!(list[0]["seq"].as_i64().unwrap() <= before);
    assert_eq!(kinds, ["commit", "commit", "welcome", "application"]);
    c.device.discard_group(group.clone()).unwrap();
    c.device.join(unb64(&list[2]["ciphertext"])).unwrap();
    assert_eq!(read(&c, &group, &list[3]), "C chua online");
}

#[tokio::test]
async fn deputies_links_and_approval_follow_permissions() {
    let s = server().await;
    let (a, b, c, d) = (client(&s).await, client(&s).await, client(&s).await, client(&s).await);
    befriend(&s, &a, &b).await;
    befriend(&s, &a, &c).await;
    let body = json!({"name": "N", "members": [b.id, c.id]});
    let (_, created) = http(&s, &a, "POST", "/v1/groups", body).await;
    let group = created["id"].as_str().unwrap().to_string();
    let base = format!("/v1/groups/{group}");
    let settings = format!("{base}/settings");
    let role = |user: &str| format!("{base}/members/{user}/role");
    let member = |user: &str| format!("{base}/members/{user}");
    let find = |list: Value| list.as_array().unwrap().iter().find(|g| g["id"] == group.as_str()).cloned().unwrap();

    // Chỉ trưởng nhóm cử phó và đổi cài đặt.
    assert_eq!(http(&s, &b, "PUT", &role(&c.id), json!({"deputy": true})).await.0, 403);
    assert_eq!(http(&s, &b, "PUT", &settings, json!({"link": true})).await.0, 403);
    assert_eq!(http(&s, &a, "PUT", &role(&b.id), json!({"deputy": true})).await.0, 204);
    assert_eq!(http(&s, &b, "PUT", &settings, json!({"link": true})).await.0, 403);
    // Phó nhóm không xoá được trưởng nhóm.
    assert_eq!(http(&s, &b, "DELETE", &member(&a.id), Value::Null).await.0, 403);

    // Link mặc định tắt; bật lên thì duyệt cũng bật, và thành viên thường không thấy mã.
    let g = find(http(&s, &a, "GET", "/v1/groups", Value::Null).await.1);
    assert_eq!(g["link_code"], Value::Null);
    assert_eq!(http(&s, &a, "PUT", &settings, json!({"approval": false})).await.0, 204);
    assert_eq!(http(&s, &a, "PUT", &settings, json!({"link": true})).await.0, 204);
    let g = find(http(&s, &a, "GET", "/v1/groups", Value::Null).await.1);
    let code = g["link_code"].as_str().unwrap().to_string();
    assert_eq!(g["approval"], true);
    assert_eq!(find(http(&s, &c, "GET", "/v1/groups", Value::Null).await.1)["link_code"], Value::Null);

    // Người lạ xin vào: chờ duyệt, chưa thấy gì.
    let (status, joined) = http(&s, &d, "POST", "/v1/join", json!({"code": code})).await;
    assert_eq!((status, joined["pending"].as_bool()), (200, Some(true)), "{joined}");
    assert_eq!(http(&s, &d, "GET", "/v1/groups", Value::Null).await.1, json!([]));
    let request = format!("{base}/requests/{}", d.id);
    assert_eq!(http(&s, &c, "POST", &request, Value::Null).await.0, 403);
    assert_eq!(find(http(&s, &c, "GET", "/v1/groups", Value::Null).await.1)["requests"], json!([]));
    assert_eq!(find(http(&s, &b, "GET", "/v1/groups", Value::Null).await.1)["requests"][0]["id"], d.id.as_str());
    assert_eq!(http(&s, &b, "POST", &request, Value::Null).await.0, 204);
    assert_eq!(find(http(&s, &d, "GET", "/v1/groups", Value::Null).await.1)["id"], group.as_str());
    assert_eq!(http(&s, &b, "POST", &request, Value::Null).await.0, 404);

    // Đổi mã thì link cũ hết dùng; tắt link cũng vậy.
    assert_eq!(http(&s, &b, "DELETE", &member(&d.id), Value::Null).await.0, 204);
    assert_eq!(http(&s, &a, "PUT", &settings, json!({"new_link": true})).await.0, 204);
    assert_eq!(http(&s, &d, "POST", "/v1/join", json!({"code": code})).await.0, 404);
    let g = find(http(&s, &a, "GET", "/v1/groups", Value::Null).await.1);
    let fresh = g["link_code"].as_str().unwrap().to_string();
    // Trưởng nhóm đã chặn thì không vào được.
    http(&s, &a, "PUT", &format!("/v1/blocks/{}", d.id), Value::Null).await;
    assert_eq!(http(&s, &d, "POST", "/v1/join", json!({"code": fresh})).await.0, 404);
    assert_eq!(http(&s, &a, "PUT", &settings, json!({"link": false})).await.0, 204);
    assert_eq!(http(&s, &d, "POST", "/v1/join", json!({"code": fresh})).await.0, 404);

    // Chỉ trưởng, phó được gửi tin.
    assert_eq!(http(&s, &a, "PUT", &settings, json!({"admins_only": true})).await.0, 204);
    let mut wc = connect(&s, &c).await;
    let frame = json!({"type": "send", "to": group, "client_msg_id": Uuid::new_v4(), "kind": "application",
                       "epoch": 1, "ciphertext": b64(b"x"), "group_info": null});
    assert_eq!(send(&mut wc, &frame).await["code"], "admins_only");

    // Trưởng nhóm rời thì phó lên thay.
    assert_eq!(http(&s, &a, "DELETE", &member(&a.id), Value::Null).await.0, 204);
    let g = find(http(&s, &b, "GET", "/v1/groups", Value::Null).await.1);
    let new_admin = g["members"].as_array().unwrap().iter().find(|m| m["admin"] == true).unwrap();
    assert_eq!((new_admin["id"].as_str(), new_admin["deputy"].as_bool()), (Some(b.id.as_str()), Some(false)));
}
