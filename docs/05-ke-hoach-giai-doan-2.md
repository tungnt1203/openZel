# openZel: Kế hoạch giai đoạn 2

Trạng thái: đã duyệt ngày 2026-12-03.

Đã chốt: tối đa 5 thiết bị; thiết bị mới chưa nhận lịch sử cũ; cho tắt "đã xem"; file tối đa 25 MB, server giữ không thời hạn; nhóm tối đa 50 người, chỉ quản trị được thêm.

Tiến độ: bước 0, 1, 2 và 3 đã xong code và test, chờ người dùng thử app.

Làm chen trước bước 4 (chốt ngày 2026-12-03): trả lời, cảm xúc, thu hồi, chuyển tiếp, xoá ở máy, ghim, tắt thông báo, báo tin mới trên Dock. Đã xong code và test, chờ người dùng thử app. Khi làm nhóm: chỉ bạn bè của quản trị được thêm vào nhóm.

Bước 4 chia ba phần: (4a) server kiểm tra welcome và commit — xong code và test; (4b) server: bảng thành viên, quyền, API nhóm — xong code và test; (4c) app — xong code và test đầu cuối, chờ người dùng thử. Chat 1-1 giữ cặp `user_low`, `user_high`, không chuyển sang bảng thành viên như dự tính.

## Thứ tự đề xuất

| Bước | Việc | Cỡ | Vì sao ở vị trí này |
|---|---|---|---|
| 0 | Định dạng nội dung tin | nhỏ | Bước 2, 3, 4 đều cần |
| 1 | Nhiều thiết bị | lớn | Đổi nền tảng, càng để sau càng phải sửa nhiều |
| 2 | Đã xem, đang gõ | nhỏ | Làm sau bước 1 để đúng ngay với nhiều thiết bị |
| 3 | Gửi ảnh và file | vừa | Độc lập, dùng định dạng ở bước 0 |
| 4 | Chat nhóm | lớn | Dựa trên bước 0 và 1 |

Mỗi bước xong khi test đạt, tài liệu đã cập nhật, và người dùng đã thử app.

## Bước 0: Định dạng nội dung tin
Hiện bản rõ là chuỗi UTF-8. Đổi sang JSON có phiên bản và loại, ví dụ `{"v":1,"type":"text","text":"..."}`. Nội dung vẫn nằm trong phần mã hoá, server không đổi.

1. App đọc được cả tin cũ (chuỗi trần) và tin mới
2. Gặp loại chưa biết thì hiện "cần cập nhật app"

Test: đọc được lịch sử cũ; loại lạ không làm hỏng đồng bộ.

## Bước 1: Nhiều thiết bị
Mỗi thiết bị là một thành viên riêng trong nhóm MLS, cùng danh tính người dùng.

1. **Server:** bỏ ràng buộc một thiết bị; tin lưu thêm `sender_device_id`; đẩy tin tới cả thiết bị khác của người gửi; API xem và gỡ thiết bị
2. **Lõi:** tạo nhóm với nhiều KeyPackage; xoá đúng một thiết bị thay vì mọi thiết bị cũ
3. **Vào nhóm:** thiết bị mới dùng external commit như hiện nay, nhưng không xoá máy cũ
4. **App:** bỏ qua tin theo thiết bị gửi (hiện đang theo người gửi); màn hình quản lý thiết bị
5. **Mã an toàn:** thêm thiết bị làm mã đổi, cảnh báo phải ghi rõ lý do
6. **Chuyển đổi:** hội thoại đang có dùng tiếp, không tạo lại

Test: hai thiết bị cùng nhận tin; thiết bị này thấy tin thiết bị kia gửi; thiết bị đã gỡ không đọc được tin mới; hai thiết bị vào nhóm cùng lúc.

Rủi ro: nhiều commit đồng thời gây `stale_epoch` liên tục.

## Bước 2: Đã xem, đang gõ
1. "Đã xem": gửi dạng tin mã hoá, mang `seq` cuối đã đọc, gộp lại để không gửi liên tục
2. "Đang gõ": tín hiệu tạm qua WebSocket, không lưu database
3. Không gửi cả hai khi cuộc chat còn ở "Tin nhắn chờ" hoặc đã chặn
4. Tin "đã xem" không tính vào giới hạn 5 tin chờ và số tin chưa đọc

Test: đã xem đúng mốc; người đang ở mục chờ không lộ trạng thái; "đang gõ" không để lại dữ liệu.

## Bước 3: Gửi ảnh và file
1. App mã hoá file bằng khoá ngẫu nhiên rồi tải bản mã lên
2. Tin nhắn (đã mã hoá) mang id file, khoá, mã băm, tên và kích thước
3. **Server:** API tải lên và tải xuống, chỉ cho thành viên hội thoại; lưu trên đĩa; hạn mức mỗi người; dọn file không được tin nào dùng
4. **App:** chọn file, tiến độ, thử lại, xem trước ảnh, lưu bản cục bộ được mã hoá; bỏ thông tin vị trí trong ảnh trước khi gửi

Test: server chỉ giữ bản mã; file bị sửa thì app từ chối; người ngoài không tải được.

## Bước 4: Chat nhóm
1. **Dữ liệu:** thay cặp `user_low`, `user_high` bằng bảng thành viên; chat 1-1 là trường hợp hai người
2. **Quyền:** người tạo là quản trị; thêm, xoá thành viên, rời nhóm, đổi tên
3. **Mã hoá:** mỗi thay đổi thành viên là một commit; server kiểm tra quyền trước khi nhận
4. **Mời và chặn:** quy tắc khi người lạ thêm mình vào nhóm, hoặc trong nhóm có người mình đã chặn
5. **App:** tạo nhóm, danh sách thành viên, tên người gửi trên mỗi tin

Test: người bị xoá không đọc được tin mới; người mới không đọc được tin cũ; hai thay đổi đồng thời không làm hỏng nhóm.

Lưu ý: server không đọc nội dung MLS nên đang tin thông tin client khai. Với nhóm, cần cho server kiểm tra commit trước khi làm bước này.

## Trước khi có người dùng thật
Không nằm trong các bước trên nhưng bắt buộc:
- OTP xác minh số điện thoại
- TLS và nơi đặt server, sao lưu database
- Thay phần lưu trữ MLS đang dùng loại chỉ dành cho thử nghiệm
- Phiên bản `openmls` ổn định (đang dùng bản rc)
- Bản iPhone (cần Xcode)
