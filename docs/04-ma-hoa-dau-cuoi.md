# openZel: Mã hoá đầu cuối

Trạng thái: đề xuất. Cần chạy thử (spike) trước khi chốt.

## Chọn giao thức
MLS (RFC 9420) qua thư viện `openmls` (MIT). Không tự viết thuật toán.
- Dùng được cho 1-1 và sau này cho nhóm, nhiều thiết bị
- Phương án khác: libsignal (AGPL-3.0, ràng buộc giấy phép chặt hơn)
- Ngày 2026-12-03 bản mới nhất là 0.10.0-rc.1 (bản thử), cần chọn phiên bản để ghim

## Server được và không được biết
- Không biết: nội dung tin, khoá riêng
- Vẫn biết: ai nhắn ai, lúc nào, kích thước tin, địa chỉ IP

## Giai đoạn 1
- Mỗi tài khoản **một thiết bị** hoạt động. Đăng nhập máy mới sẽ thu hồi máy cũ
- Máy mới không đọc được lịch sử cũ. Mất máy là mất lịch sử
- Chưa có sao lưu khoá

Vì vậy chưa thể dùng cùng lúc trên cả Mac và iPhone. Đây là việc đầu tiên của giai đoạn 2.

## Luồng
1. Thiết bị tạo khoá, tải khoá công khai và một lô KeyPackage lên server
2. Người bắt đầu chat lấy một KeyPackage của người nhận, tạo nhóm MLS 2 người, gửi Welcome
3. Tin nhắn được mã hoá trên máy, server chỉ chuyển và lưu bản mã
4. Thay đổi khoá (commit) được server xếp thứ tự; commit dựa trên epoch cũ bị từ chối, client đồng bộ rồi tạo lại

Tin nhắn chờ cũng được mã hoá đầu cuối như tin thường. Vì người lạ cũng lấy được KeyPackage nên có thể bị lấy cạn: mỗi thiết bị tải thêm một gói dự phòng dùng lại được (last resort), chỉ phát khi hết gói thường.

## Hai người bắt đầu chat cùng lúc
`welcome` nào đến server trước thì được nhận. `welcome` đến sau cho cùng hội thoại bị từ chối với mã lỗi `group_exists`. App của bên đến sau tự bỏ nhóm vừa tạo, tham gia nhóm kia, mã hoá lại tin với `client_msg_id` mới rồi gửi. Người dùng không phải làm gì.

## Đăng nhập máy mới
Thêm máy mới vào từng hội thoại cũ, rồi xoá máy cũ. Không tạo nhóm mới.

Máy mới dùng **external commit** của MLS để tự vào nhóm, rồi gửi tiếp một commit thường để xoá máy cũ. Không cần máy cũ hay người kia đang online. Nếu một bên đã chặn bên kia thì server không nhận commit này.

1. Máy mới đăng ký khoá. Server thu hồi máy cũ (phiên đăng nhập và KeyPackage chưa dùng)
2. Với mỗi hội thoại, máy mới lấy GroupInfo mới nhất, tạo external commit và gửi lên
3. Server nhận xong, máy mới tạo commit xoá máy cũ và gửi lên. Bị tắt giữa chừng thì làm lại bước này
4. Máy của người kia áp dụng hai commit và cảnh báo khoá đã thay đổi

Không gộp hai việc vào một commit được: `openmls` 0.10.0-rc.1 chỉ tự xoá lá trùng khoá chữ ký, còn thêm lệnh xoá thủ công thì bị panic. Giữa hai commit, máy cũ vẫn nằm trong nhóm nhưng server đã thu hồi nên không nhận được tin.

Mỗi lần commit, thiết bị gửi kèm GroupInfo mới để server lưu.

**Tin đang chờ:** tin gửi trước khi máy mới vào nhóm mà máy cũ chưa nhận thì chấp nhận mất. Máy mới hiện dòng "có tin không đọc được trên thiết bị này". Giai đoạn 1 không tự gửi lại.

## Chống mạo danh
Server phát khoá công khai nên có thể tráo khoá. Hai người so **mã an toàn** (số hoặc QR). App cảnh báo khi khoá của người đang chat thay đổi.

Hiện đã có mã 60 chữ số, tính từ danh tính và khoá chữ ký của hai thành viên. QR chưa làm. Đổi máy của một trong hai bên làm mã đổi.

## Trên máy
- Khoá riêng và khoá mở database nằm trong Keychain
- Lịch sử đã giải mã lưu trong database cục bộ được mã hoá
- Khoá giải mã tin chỉ dùng một lần, nên phải lưu tin và trạng thái MLS cùng một transaction
- Tìm kiếm chỉ làm được trên máy
- Thông báo đẩy không chứa nội dung

## Rust và Swift
`openzel-core` bọc `openmls`, xuất sang Swift bằng UniFFI.

## Kết quả chạy thử
Mã ở `crates/openzel-core` và `spike/swift`. Phiên bản đã dùng: `openmls` 0.10.0-rc.1 (bản thử).

Đạt trong test Rust: mã hoá và giải mã, khôi phục từ trạng thái đã xuất, nhận bù 20 tin đúng thứ tự, hai người tạo nhóm cùng lúc, thay máy. Máy gửi không giải mã lại được tin của chính nó, nên app phải lưu nội dung trước khi gửi.

Đạt khi Swift gọi qua UniFFI trên macOS: mã hoá, khôi phục từ file, thay máy.

Chưa làm:
- Chạy trên iPhone (máy phát triển chưa cài Xcode)
- Kiểm tra hai commit khi thay máy qua server thật
- Lưu trữ MLS cho bản thật: vẫn dùng bộ nhớ của `openmls` (chỉ dành cho thử nghiệm) và xuất toàn bộ trạng thái mỗi lần. App macOS mã hoá khối này trước khi ghi

App macOS lưu trong SQLite, từng giá trị mã hoá AES-GCM bằng khoá giữ trong Keychain. Tên bảng, số dòng và kích thước vẫn nhìn thấy được. Khi mở app, toàn bộ lịch sử được nạp vào bộ nhớ
