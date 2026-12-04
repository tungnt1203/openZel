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
| messages | conversation_id, seq, sender_id, client_msg_id, sender_device_id, kind, epoch, ciphertext, created_at | khoá chính (conversation_id, seq); duy nhất (sender_id, client_msg_id) |
| devices | id, user_id, signature_public_key, name, created_at, revoked_at | tối đa 5 thiết bị đang hoạt động mỗi user |
| key_packages | id, device_id, data, claimed_at, last_resort | mỗi gói dùng một lần, trừ gói dự phòng |

`kind` là `welcome`, `commit`, `application` hoặc `receipt`. `sessions` gắn thêm `device_id`.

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
| GET /devices | thiết bị đang hoạt động của mình |
| DELETE /devices/{id} | gỡ một thiết bị của mình |
| POST /key-packages | tải lên một lô KeyPackage |
| GET /key-packages | số gói dùng một lần còn lại; app tải thêm khi dưới 5 |
| POST /users/{user_id}/key-packages/claim | lấy mỗi thiết bị một KeyPackage (với chính mình thì trừ máy đang gọi); từ chối nếu bị chặn |
| GET /friends | bạn bè và lời mời |
| POST /friends/{user_id} | mời, hoặc chấp nhận lời mời đang chờ |
| DELETE /friends/{user_id} | từ chối, huỷ kết bạn |
| GET /conversations | danh sách kèm last_seq, trạng thái chờ và `device_keys` |
| POST /conversations/{id}/accept | chấp nhận tin nhắn chờ |
| GET /blocks | danh sách đã chặn |
| PUT /blocks/{user_id} | chặn |
| DELETE /blocks/{user_id} | bỏ chặn |
| GET /conversations/{id}/group-info | GroupInfo mới nhất, chỉ cho thành viên hội thoại |
| GET /conversations/{id}/messages?after=&before=&limit= | lịch sử, limit tối đa 100 |
| POST /files?to={user_id} | tải lên bản mã của file, trả `id` |
| GET /files/{id} | tải bản mã, chỉ cho thành viên hội thoại |

## WebSocket (`/v1/ws`)
Xác thực bằng header `Authorization`, không đưa token lên URL.

```json
{"type":"send","to":"<user_id>","client_msg_id":"<uuid>","kind":"application","epoch":1,"ciphertext":"<base64>"}
{"type":"ack","client_msg_id":"<uuid>","conversation_id":"<id>","seq":42}
{"type":"message","conversation_id":"<id>","seq":42,"sender_id":"<id>","sender_device_id":"<id>","client_msg_id":"<uuid>","kind":"application","epoch":1,"ciphertext":"<base64>","created_at":"<RFC 3339>"}
{"type":"error","client_msg_id":"<uuid>","code":"cannot_send"}
```

Tin `send` có `kind` là `welcome` hoặc `commit` kèm thêm `group_info` (base64).

Mã lỗi `cannot_send`: không được phép gửi, ví dụ bị chặn. Không nói rõ lý do.

Mã lỗi `group_exists`: hội thoại đã có nhóm, xem 04-ma-hoa-dau-cuoi.md.

Mã lỗi `stale_epoch`: client đồng bộ rồi mã hoá lại với `client_msg_id` mới.

Mã lỗi khác: `no_group` (chưa có welcome), `pending_limit` (đã gửi 5 tin chưa được chấp nhận), `too_many_requests`, `unauthorized`, `invalid`, `internal`.

## Hồ sơ
**Không mã hoá đầu cuối:** server đọc được tên, giới thiệu, giới tính, ngày sinh và ảnh đại diện.

| Method, đường dẫn | Việc |
|---|---|
| PUT /profile | đổi `{display_name, bio, gender, birthday}`; bỏ `gender`, `birthday` là xoá |
| POST /profiles | hồ sơ của tối đa 200 id |
| PUT, DELETE /profile/avatar | đặt (JPEG, tối đa 256 KB, 20 lần mỗi giờ) hoặc xoá ảnh |
| GET /users/{user_id}/avatar | tải ảnh |

- `PUT, DELETE /profile/cover` và `GET /users/{user_id}/cover`: ảnh bìa 960×360, tối đa 512 KB
- `PUT /privacy` `{show_online}`: bạn bè có thấy `online`, `last_seen` không. `online` nghĩa là đang có kết nối WebSocket; `last_seen` là lúc ngắt kết nối gần nhất
- `PUT /password` `{old_password, new_password}`: sai mật khẩu cũ trả `wrong_password`; đổi xong huỷ mọi phiên khác
- Mã kết bạn là chuỗi `openzel:user:<id>`, hiện dạng QR. Ai có mã thì mở được người đó, không đổi được
- Ai biết id người dùng thì xem được tên, giới thiệu, ảnh; giới tính và ngày sinh chỉ bạn bè
- Hai người chặn nhau chỉ còn thấy tên
- App cắt ảnh vuông 256 điểm và ghi lại để bỏ thông tin kèm theo. Server chỉ kiểm tra đầu file JPEG
- App hỏi hồ sơ mỗi lần làm mới; `avatar` đổi giá trị thì tải ảnh lại. Ảnh chỉ giữ trong bộ nhớ

## Chat nhóm
Nhóm là một dòng `conversations` không có `user_low`, `user_high`, có `name` và `stale`. Thành viên ở bảng `group_members` (conversation_id, user_id, admin, joined_seq, joined_at).

| Method, đường dẫn | Việc |
|---|---|
| POST /groups | tạo nhóm `{name, members}`; người tạo là quản trị; chỉ thêm được bạn bè; tối đa 50 người, 10 nhóm mỗi ngày |
| GET /groups | nhóm của mình, thành viên và `device_keys` |
| PUT /groups/{id} | quản trị đổi tên |
| POST /groups/{id}/members | quản trị thêm một người bạn của mình |
| DELETE /groups/{id}/members/{user_id} | quản trị xoá người khác, hoặc tự rời |

- Gửi tin: `to` là id nhóm. Mã nhóm MLS cũng là id nhóm
- Quản trị cuối cùng rời thì người vào sớm nhất lên thay; không còn ai thì xoá nhóm
- Người vào sau chỉ lấy được tin sau `joined_seq`
- Frame `send` kiểu `commit` thêm người kèm `welcome` (base64). Server lưu commit rồi `welcome` liền sau. Máy đã ở trong nhóm bỏ qua `welcome` đó
- Đổi thành viên hoặc tên: server đẩy `{"type":"changed"}`, app đồng bộ lại
- Sau khi xoá người, `stale` bật: tin thường bị trả `stale_epoch` cho tới khi có commit xoá lá của họ
- File: `POST /files?to={id nhóm}`
- "Đã xem": tin `receipt` như chat 1-1, mỗi máy nhớ mốc của từng người. "Đang gõ": `to` là id nhóm, thành viên khác nhận `{"type":"typing","from":"<user_id>","group":"<id>"}`
- Chặn nhau không ảnh hưởng tin trong nhóm chung
- Hạn mức lấy KeyPackage nâng lên 120 mỗi giờ

## Quy ước cho client
- Mã nhóm MLS là `<id nhỏ>:<id lớn>` của hai người, dạng chữ thường
- `epoch`: với `welcome` và `application` là epoch hiện tại của nhóm sau khi tạo tin; với `commit` là epoch mà commit dựa trên (trước khi áp dụng). Server tăng epoch sau mỗi commit
- Welcome và commit được server kiểm tra (xem 04). Không đạt thì trả `invalid_commit`. Tin `application`, `receipt` thì server không đọc được nên tin vào `epoch` client khai
- Commit gửi dạng MLS `PublicMessage`
- Tin đẩy qua WebSocket có thể đến lệch thứ tự. Thấy hổng `seq` thì tải lại bằng `after` và xử lý theo thứ tự
- Bỏ qua tin do chính **thiết bị** này gửi (`sender_device_id`). Tin từ thiết bị khác của mình vẫn phải xử lý
- Tin được đẩy tới mọi thiết bị của người nhận và thiết bị khác của người gửi
- Lõi mã hoá áp dụng commit ngay khi tạo. Server từ chối commit thì phải khôi phục trạng thái đã lưu trước đó
- `PUT /devices/current` phải gọi sau mỗi lần đăng nhập, trả `device_id`: `200` nếu khoá đã đăng ký, `201` nếu là thiết bị mới. Đủ 5 thiết bị thì lỗi `device_limit`, trừ khi gửi `replace_oldest`
- Thiết bị đã bị gỡ phải tạo khoá mới, không đăng ký lại khoá cũ
- Lỗi `not_ready` khi lấy KeyPackage: người nhận chưa sẵn sàng. `no_device`: phiên chưa đăng ký thiết bị

## Nội dung tin
Bản rõ của tin `application`, nằm trong phần mã hoá, là JSON:

```json
{"v":1,"type":"text","text":"..."}
```

- Bản rõ không có `v` và `type` được hiểu là chữ trần (tin của bản app đầu)
- `v` hoặc `type` chưa biết: app hiện "cần phiên bản mới hơn" và đồng bộ tiếp
- App bản đầu không hiểu định dạng này, sẽ hiện nguyên JSON

## Trả lời, cảm xúc, thu hồi
`<id>` là `client_msg_id` của tin đích. Đều là tin `application`, server không phân biệt được.

```json
{"v":1,"type":"text","text":"...","reply":{"id":"<id>","from":"<user_id>","text":"<tối đa 100 ký tự>"}}
{"v":1,"type":"react","target":"<id>","emoji":"❤️"}
{"v":1,"type":"recall","target":"<id>"}
{"v":1,"type":"pin","target":"<id>","on":true}
{"v":1,"type":"poll","question":"...","options":["...","..."]}
{"v":1,"type":"vote","target":"<id>","choices":[0]}
{"v":1,"type":"edit","target":"<id>","text":"..."}
{"v":1,"type":"sticker","sticker":"🐶"}
```

- Ghim chung cho cả hội thoại, ai cũng ghim và bỏ ghim được, giữ 3 tin mới nhất. Thiết bị đăng nhập sau không thấy tin ghim trước đó
- Nhắc tên là chữ `@Tên` hoặc `@Tất cả` trong tin, app tự nhận ra. Hai người trùng tên thì cả hai được báo
- Bình chọn (app chỉ cho tạo trong nhóm): 2 đến 10 mục, chọn nhiều được. `vote` thay toàn bộ lựa chọn của người gửi, rỗng là bỏ phiếu. Phiếu không ẩn danh
- `edit`: chỉ người gửi tin gốc, chỉ tin chữ. App bản cũ không thấy chữ mới
- Bản nháp, nhãn phân loại và nhắc hẹn chỉ nằm trên máy, không gửi lên server
- Mỗi người một cảm xúc trên một tin; `emoji` rỗng là bỏ
- Chỉ người gửi tin gốc thu hồi được, app nhận phải kiểm tra. Không giới hạn thời gian
- Thu hồi là nhờ app bên kia ẩn đi, không bảo đảm đã xoá. File đã tải lên vẫn còn trên server
- Cảm xúc và thu hồi tính vào hạn mức gửi tin và giới hạn tin chờ. Chỉ áp dụng ở máy gửi sau khi server xác nhận
- Thiết bị không có tin đích thì bỏ qua. App chưa cập nhật hiện "cần phiên bản mới hơn"
- Chuyển tiếp là gửi tin mới; file được tải lên lại

Ghim, tắt thông báo và "xoá ở máy này" chỉ lưu trên thiết bị, chưa đồng bộ giữa các thiết bị.

## Đã xem và đang gõ
**Đã xem:** tin `kind` = `receipt`, bản rõ `{"v":1,"type":"read","seq":42}`, mã hoá và lưu như tin thường. Server biết đó là "đã xem" nhưng không biết mốc. Không tính vào giới hạn tin chờ, có hạn mức riêng 60 mỗi phút. Chỉ nhận khi cả hai đã chấp nhận cuộc chat. App cho tắt; khi tắt thì các thiết bị khác của mình cũng không đồng bộ được trạng thái đã đọc.

**Đang gõ:** gửi `{"type":"typing","to":"<user_id>"}`, người kia nhận `{"type":"typing","from":"<user_id>"}`. Không lưu, không mã hoá (không có nội dung), không trả lời. Server bỏ qua nếu một bên chưa chấp nhận hoặc đã chặn. App gửi nhiều nhất 3 giây một lần và hiện trong 5 giây.

## File
App mã hoá file bằng AES-256-GCM với khoá ngẫu nhiên (dạng nonce, bản mã, thẻ), tải lên, rồi gửi tin `application` mang khoá:

```json
{"v":1,"type":"file","file":{"id":"<uuid>","key":"<base64>","sha256":"<base64 của bản mã>","name":"...","size":123}}
```

- Nội dung tối đa 25 MB; mỗi người tải lên tổng cộng 1 GB; 60 lần mỗi giờ
- Chỉ tải lên được khi người nhận đã chấp nhận cuộc chat (`not_accepted`)
- Server biết ai gửi, cho hội thoại nào, kích thước và lúc nào
- Server giữ không thời hạn, trong thư mục `OPENZEL_FILES_DIR`. Chưa dọn file không được tin nào dùng
- Tin nhắn thoại là file AAC tên `tin-nhan-thoai-<số giây>s.m4a`, tối đa 5 phút. App bản trước hiện như file thường
- App kiểm tra mã băm trước khi giải mã, chỉ nhận `id` dạng UUID
- Ảnh tĩnh được ghi lại để bỏ vị trí và thông tin kèm theo. Video và file khác gửi nguyên

## Đồng bộ lại
Mở WebSocket trước và giữ tạm tin đến, sau đó gọi GET /conversations, tải phần thiếu bằng `after`, rồi gộp và loại trùng theo (conversation_id, seq).

## Giới hạn
Văn bản tối đa 4000 ký tự (app kiểm tra), server giới hạn bản mã 32 KB. Giới hạn tần suất cho đăng nhập, đăng ký, gửi tin và lấy KeyPackage. Nhắn người lạ tối đa 20 người mới mỗi ngày và 5 tin khi chưa được chấp nhận. Lời mời kết bạn tối đa 20 mỗi ngày.

## Quyền trong nhóm
- Trưởng nhóm (`admin`): mọi quyền. Phó nhóm (`deputy`): đổi tên, thêm bạn bè, xoá thành viên thường, duyệt. Trưởng nhóm rời thì phó lên thay
- `PUT /groups/{id}/members/{user_id}/role` `{deputy}`: chỉ trưởng nhóm
- `PUT /groups/{id}/settings` `{admins_only?, link?, new_link?, approval?}`: chỉ trưởng nhóm. Link mặc định tắt; vừa bật link thì `approval` cũng bật
- `POST /join` `{code}`: vào hoặc xin vào bằng link (`openzel:group:<code>`). Mã sai, link tắt, trưởng nhóm đã chặn đều trả `not_found`. Tối đa 30 lần mỗi giờ, 100 yêu cầu chờ mỗi nhóm
- `POST, DELETE /groups/{id}/requests/{user_id}`: trưởng hoặc phó duyệt, từ chối
- `admins_only`: server từ chối mọi tin `application` của thành viên thường, kể cả cảm xúc và bình chọn vì server không đọc được nội dung
- Người bị xoá vẫn xin vào lại được bằng link; đổi link hoặc bật duyệt để chặn

## Nhật ký và khoảnh khắc
**Không mã hoá đầu cuối** (chốt ngày 2026-12-04): server đọc được chữ, ảnh, lượt thích và bình luận. Tin nhắn, file và nhóm vẫn mã hoá như cũ.

- `POST /posts` `{text, images?: [JPEG base64], moment?}`: bài tối đa 2000 ký tự và 4 ảnh; khoảnh khắc 200 ký tự, 1 ảnh, ẩn sau 24 giờ. Mỗi ảnh tối đa 512 KB. 20 bài mỗi giờ
- `GET /posts?moment=&author=&before=<seq>`: 20 bài, mới trước
- `GET /posts/{id}/images/{n}`, `DELETE /posts/{id}`, `PUT, DELETE /posts/{id}/like`, `GET, POST /posts/{id}/comments`, `DELETE /posts/{id}/comments/{comment_id}`
- `GET /posts/{id}`: một bài
- `GET /posts/activity`: 30 lượt thích và bình luận mới nhất của người khác vào bài mình. `PUT /posts/activity` `{until}`: đã xem tới mốc đó. App hỏi mỗi 5 giây, banner không kèm nội dung bình luận
- Thấy được: bài của mình và bạn bè, không ai chặn ai. Huỷ kết bạn thì hết thấy
- Bình luận của người mình chặn thì ẩn. Người xem bài thấy cả bình luận của người không phải bạn mình
- Khoảnh khắc hết hạn được xoá khỏi database ở lần đăng bài kế tiếp
- App tự thu ảnh về cạnh dài 1280 và bỏ vị trí trước khi gửi
