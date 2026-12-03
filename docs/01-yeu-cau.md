# openZel: Yêu cầu giai đoạn 1

Trạng thái: bản nháp, chờ duyệt.

## Mục tiêu
Hai người nhắn tin 1-1 được, không mất và không trùng tin.

## Trong phạm vi
1. Đăng ký, đăng nhập bằng số điện thoại và mật khẩu (xác minh OTP làm trước khi ra mắt)
2. Tìm người dùng theo số điện thoại chính xác
3. Gửi, chấp nhận, từ chối lời mời kết bạn
4. Chat 1-1 dạng văn bản thời gian thực
5. Lưu lịch sử, xem lại theo trang
6. Nhận bù tin khi kết nối lại
7. Tin nhắn chờ: người chưa kết bạn vẫn nhắn được
8. Chặn và bỏ chặn người dùng

## Tài khoản
- Số điện thoại lưu theo chuẩn quốc tế (E.164), ví dụ `+84912345678`
- Mỗi tài khoản có tên hiển thị
- **Chưa xác minh số.** OTP qua SMS làm khi gần ra mắt, bắt buộc trước khi có người dùng thật. Trong lúc đó chỉ dùng dữ liệu thử
- Khi làm OTP: mã 6 số, hết hạn sau 5 phút, dùng một lần, tối đa 5 lần nhập sai
- Mật khẩu 8–128 ký tự, token hạn 30 ngày và tự gia hạn, đăng nhập sai quá 5 lần trong 15 phút thì tạm chặn
- Giới hạn số lần tìm theo số để không dò hàng loạt

## Tin nhắn chờ và chặn
- Tin từ người lạ hoặc người đã huỷ kết bạn vào mục "Tin nhắn chờ" của người nhận
- Người nhận chấp nhận hoặc trả lời thì cuộc chat chuyển sang hộp thư chính, không tự kết bạn
- Bạn bè nhắn nhau vào thẳng hộp thư chính
- Huỷ kết bạn vẫn giữ lịch sử. Cuộc chat trở lại trạng thái chưa chấp nhận ở cả hai bên
- Bị chặn thì không gửi được nữa. Lịch sử cũ vẫn giữ
- Chống spam: giới hạn số người lạ được nhắn mỗi ngày và số tin gửi khi chưa được chấp nhận

## Ngoài phạm vi
Chat nhóm, file/ảnh, đã xem, đang gõ, thông báo đẩy, gọi thoại/video. (Đã xem và đang gõ được thêm ở giai đoạn 2.)

## Yêu cầu chất lượng
- Tin đã được server xác nhận thì không mất khi server khởi động lại
- Gửi lại cùng một tin không tạo bản trùng
- Thứ tự tin trong một hội thoại giống nhau ở mọi thiết bị
- Mật khẩu băm bằng Argon2id; kết nối thật bắt buộc dùng TLS

## Tiêu chí hoàn thành
- Test: A gửi khi B offline, B kết nối lại trên cùng thiết bị nhận đủ, đúng thứ tự
- Test: gửi lại cùng `client_msg_id` chỉ lưu một bản
- Test: tin của người chưa kết bạn vào mục tin nhắn chờ
- Test: người bị chặn không nhắn được
- Test: không đọc được hội thoại của người khác

## Nền tảng
Chỉ Apple (macOS, iPhone), viết bằng SwiftUI. Chưa làm Android. Làm và thử trên macOS trước, iPhone sau.

## Mã hoá đầu cuối
Có ngay từ giai đoạn 1, xem 04-ma-hoa-dau-cuoi.md. Giai đoạn 2 cho tối đa 5 thiết bị mỗi tài khoản.

- Test: database của server không chứa nội dung tin ở dạng đọc được
