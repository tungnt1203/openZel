# openZel: Kiến trúc

Trạng thái: đề xuất.

```
App  --HTTPS (tài khoản, bạn bè, lịch sử)-->  openzel-server  -->  PostgreSQL
App  <--WebSocket (tin thời gian thực)---->  openzel-server
```

| Phần | Chọn | Lý do |
|---|---|---|
| Server | Rust, axum, tokio | Giữ nhiều kết nối tốt |
| Dữ liệu | PostgreSQL, sqlx | Ràng buộc chặt, kiểm tra được câu truy vấn |
| App | Swift, SwiftUI | Chỉ nhắm macOS và iPhone |

Một server, một database. Chưa dùng Redis, message queue hay microservice.

## Cấu trúc repo
```
crates/openzel-protocol   kiểu dữ liệu của giao thức
crates/openzel-server     HTTP, WebSocket, truy cập database
crates/openzel-core       mã hoá MLS, xuất sang Swift bằng UniFFI
apps/apple                app SwiftUI cho macOS và iPhone
docs/
```
Giao diện và mạng viết bằng Swift, phần mã hoá gọi `openzel-core`. App nói chuyện với server qua HTTP, WebSocket. Swift không dùng `openzel-protocol` trực tiếp, nên kiểu dữ liệu bên Swift phải khớp tài liệu giao thức và có test kiểm tra.

## Luồng gửi tin
1. Client tạo `client_msg_id` (UUID), mã hoá tin, gửi bản mã qua WebSocket. Gửi lại thì dùng đúng bản mã cũ
2. Server kiểm tra quyền (không bị chặn, chưa vượt giới hạn), cấp `seq`, lưu trong một transaction
3. Lưu xong mới trả `ack` cho người gửi
4. Đẩy tin tới kết nối của người nhận
5. Khi kết nối lại, client gửi `seq` cuối đã có để lấy phần còn thiếu
