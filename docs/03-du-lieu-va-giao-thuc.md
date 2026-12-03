# openZel: Dữ liệu và giao thức

Trạng thái: đề xuất.

## Bảng
| Bảng | Cột chính | Ràng buộc |
|---|---|---|
| users | id, phone, display_name, password_hash, created_at | phone duy nhất, dạng E.164 |
| sessions | token_hash, user_id, expires_at | chỉ lưu bản băm của token |
| friendships | user_low, user_high, requested_by, status | khoá chính (user_low, user_high), user_low < user_high |
| conversations | id, user_low, user_high, last_seq, epoch, group_info, low_accepted, high_accepted, low_unaccepted_count, high_unaccepted_count | cặp người dùng duy nhất |
| blocks | blocker_id, blocked_id, created_at | khoá chính (blocker_id, blocked_id) |
| messages | conversation_id, seq, sender_id, client_msg_id, kind, epoch, ciphertext, created_at | khoá chính (conversation_id, seq); duy nhất (sender_id, client_msg_id) |
| devices | id, user_id, signature_public_key, revoked_at | một thiết bị chưa thu hồi cho mỗi user |
| key_packages | id, device_id, data, claimed_at, last_resort | mỗi gói dùng một lần, trừ gói dự phòng |

`kind` là `welcome`, `commit` hoặc `application`. `sessions` gắn thêm `device_id`.

`seq` tăng dần theo từng hội thoại, cấp bằng cách cập nhật `last_seq` trong cùng transaction với việc lưu tin. Thứ tự dựa vào `seq`, không dựa vào đồng hồ.

Từ chối lời mời thì xoá dòng friendships.

Chặn thì xoá luôn kết bạn và lời mời giữa hai người. Khi một bên đang chặn, lời mời kết bạn bị từ chối với mã `not_allowed`. Bỏ chặn không khôi phục kết bạn.

`low_accepted`, `high_accepted` cho biết mỗi bên đã chấp nhận cuộc chat chưa. Bên chưa chấp nhận thấy nó ở "Tin nhắn chờ". Gửi tin hoặc bấm chấp nhận thì cờ của mình bật. Kết bạn bật cả hai, huỷ kết bạn tắt cả hai.

## HTTP (`/v1`)
| Method, đường dẫn | Việc |
|---|---|
| POST /register | tạo tài khoản (OTP thêm sau) |
| POST /login | lấy token |
| POST /logout | huỷ token |
| GET /users?phone= | tìm người dùng theo số, giới hạn tần suất |
| PUT /devices/current | đăng ký khoá công khai của thiết bị |
| POST /key-packages | tải lên một lô KeyPackage |
| GET /key-packages | số gói dùng một lần còn lại; app tải thêm khi dưới 5 |
| POST /users/{user_id}/key-packages/claim | lấy một KeyPackage, từ chối nếu bị chặn, giới hạn tần suất |
| GET /friends | bạn bè và lời mời |
| POST /friends/{user_id} | mời, hoặc chấp nhận lời mời đang chờ |
| DELETE /friends/{user_id} | từ chối, huỷ kết bạn |
| GET /conversations | danh sách kèm last_seq và trạng thái chờ |
| POST /conversations/{id}/accept | chấp nhận tin nhắn chờ |
| GET /blocks | danh sách đã chặn |
| PUT /blocks/{user_id} | chặn |
| DELETE /blocks/{user_id} | bỏ chặn |
| GET /conversations/{id}/group-info | GroupInfo mới nhất, chỉ cho thành viên hội thoại |
| GET /conversations/{id}/messages?after=&before=&limit= | lịch sử, limit tối đa 100 |

## WebSocket (`/v1/ws`)
Xác thực bằng header `Authorization`, không đưa token lên URL.

```json
{"type":"send","to":"<user_id>","client_msg_id":"<uuid>","kind":"application","epoch":1,"ciphertext":"<base64>"}
{"type":"ack","client_msg_id":"<uuid>","conversation_id":"<id>","seq":42}
{"type":"message","conversation_id":"<id>","seq":42,"sender_id":"<id>","client_msg_id":"<uuid>","kind":"application","epoch":1,"ciphertext":"<base64>","created_at":"<RFC 3339>"}
{"type":"error","client_msg_id":"<uuid>","code":"cannot_send"}
```

Tin `send` có `kind` là `welcome` hoặc `commit` kèm thêm `group_info` (base64).

Mã lỗi `cannot_send`: không được phép gửi, ví dụ bị chặn. Không nói rõ lý do.

Mã lỗi `group_exists`: hội thoại đã có nhóm, xem 04-ma-hoa-dau-cuoi.md.

Mã lỗi `stale_epoch`: client đồng bộ rồi mã hoá lại với `client_msg_id` mới.

Mã lỗi khác: `no_group` (chưa có welcome), `pending_limit` (đã gửi 5 tin chưa được chấp nhận), `too_many_requests`, `unauthorized`, `invalid`, `internal`.

## Quy ước cho client
- Mã nhóm MLS là `<id nhỏ>:<id lớn>` của hai người, dạng chữ thường
- `epoch`: với `welcome` và `application` là epoch hiện tại của nhóm sau khi tạo tin; với `commit` là epoch mà commit dựa trên (trước khi áp dụng). Server tăng epoch sau mỗi commit
- Server không đọc nội dung MLS nên tin vào `epoch` client khai
- Tin đẩy qua WebSocket có thể đến lệch thứ tự. Thấy hổng `seq` thì tải lại bằng `after` và xử lý theo thứ tự
- Bỏ qua tin do chính mình gửi khi đồng bộ
- Lõi mã hoá áp dụng commit ngay khi tạo. Server từ chối commit thì phải khôi phục trạng thái đã lưu trước đó
- `PUT /devices/current` phải gọi sau mỗi lần đăng nhập. Khoá khác khoá đang dùng nghĩa là máy mới: trả `201`, và app phải tạo khoá mới rồi vào lại các hội thoại. Cùng khoá thì trả `204`
- Lỗi `not_ready` khi lấy KeyPackage: người nhận chưa sẵn sàng. `no_device`: phiên chưa đăng ký thiết bị

## Nội dung tin
Bản rõ của tin `application`, nằm trong phần mã hoá, là JSON:

```json
{"v":1,"type":"text","text":"..."}
```

- Bản rõ không có `v` và `type` được hiểu là chữ trần (tin của bản app đầu)
- `v` hoặc `type` chưa biết: app hiện "cần phiên bản mới hơn" và đồng bộ tiếp
- App bản đầu không hiểu định dạng này, sẽ hiện nguyên JSON

## Đồng bộ lại
Mở WebSocket trước và giữ tạm tin đến, sau đó gọi GET /conversations, tải phần thiếu bằng `after`, rồi gộp và loại trùng theo (conversation_id, seq).

## Giới hạn
Văn bản tối đa 4000 ký tự (app kiểm tra), server giới hạn bản mã 32 KB. Giới hạn tần suất cho đăng nhập, đăng ký, gửi tin và lấy KeyPackage. Nhắn người lạ tối đa 20 người mới mỗi ngày và 5 tin khi chưa được chấp nhận. Lời mời kết bạn tối đa 20 mỗi ngày.
