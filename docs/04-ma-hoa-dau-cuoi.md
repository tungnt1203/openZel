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

## Thiết bị
- Mỗi tài khoản tối đa **5 thiết bị**. Mỗi thiết bị là một thành viên riêng trong nhóm MLS, cùng danh tính người dùng
- Thiết bị mới không đọc được lịch sử cũ. Mất hết thiết bị là mất lịch sử
- Chưa có sao lưu khoá

## Luồng
1. Thiết bị tạo khoá, tải khoá công khai và một lô KeyPackage lên server
2. Người bắt đầu chat lấy một KeyPackage của người nhận, tạo nhóm MLS 2 người, gửi Welcome
3. Tin nhắn được mã hoá trên máy, server chỉ chuyển và lưu bản mã
4. Thay đổi khoá (commit) được server xếp thứ tự; commit dựa trên epoch cũ bị từ chối, client đồng bộ rồi tạo lại

Tin nhắn chờ cũng được mã hoá đầu cuối như tin thường. Vì người lạ cũng lấy được KeyPackage nên có thể bị lấy cạn: mỗi thiết bị tải thêm một gói dự phòng dùng lại được (last resort), chỉ phát khi hết gói thường.

## Hai người bắt đầu chat cùng lúc
`welcome` nào đến server trước thì được nhận. `welcome` đến sau cho cùng hội thoại bị từ chối với mã lỗi `group_exists`. App của bên đến sau tự bỏ nhóm vừa tạo, tham gia nhóm kia, mã hoá lại tin với `client_msg_id` mới rồi gửi. Người dùng không phải làm gì.

## Thêm và gỡ thiết bị
**Thêm:** thiết bị mới đăng ký khoá, rồi với mỗi hội thoại lấy GroupInfo và tự vào bằng external commit. Không cần thiết bị khác đang online. Nếu một bên đã chặn bên kia thì server không nhận commit này. Nhóm đổi trước thì lấy GroupInfo mới và thử lại.

Khi tạo nhóm, người gửi mời mọi thiết bị của người nhận và các thiết bị khác của mình. Thiết bị hết KeyPackage thì tự vào sau.

**Gỡ:** server huỷ phiên và KeyPackage của thiết bị. `GET /conversations` trả khoá của các thiết bị đang hoạt động. Thiết bị còn lại (của mình hoặc người kia) thấy trong nhóm có khoá không còn hoạt động thì tạo commit xoá nó, ở lần đồng bộ kế tiếp. Trước khi có commit đó, thiết bị bị gỡ vẫn nằm trong nhóm nhưng không nhận được tin từ server.

**Tin không đọc được:** tin gửi trước khi thiết bị mới vào nhóm. Thiết bị hiện một dòng thông báo, không tự yêu cầu gửi lại.

Server quyết định danh sách khoá đang hoạt động, nên server có thể khiến một thiết bị bị xoá khỏi nhóm (thiết bị đó sẽ tự vào lại), hoặc tự thêm thiết bị lạ bằng tài khoản. Mã an toàn đổi trong cả hai trường hợp.

## Server kiểm tra welcome và commit
Server dựng cây khoá công khai từ `group_info` đang lưu rồi áp commit lên. Nó không có khoá nào để đọc tin.

- Nhóm mới: đúng mã nhóm, mọi lá là thiết bị đang hoạt động của hai người với đúng danh tính, có máy gửi
- Commit: chỉ được xoá thiết bị không còn hoạt động; lá mới chỉ có thể là chính máy đang gửi (external commit)
- `group_info` mới phải khớp nhóm sau commit

Đổi lại, server thấy được commit: ai thêm, xoá thiết bị nào. Nội dung Welcome không được xem. App bản trước gửi commit mã hoá nên bị từ chối, phải cập nhật.

## Nhóm
Server quyết định thành viên; các máy làm cho nhóm MLS khớp theo.

- Tạo nhóm: người tạo gửi Welcome cho mọi thiết bị lấy được KeyPackage
- Thêm người: máy của quản trị lấy KeyPackage và thêm họ vào nhóm ngay, nên họ đọc được tin gửi từ lúc đó dù đang offline. Không làm được (mất mạng, họ hết khoá) thì máy của họ tự vào bằng external commit khi kết nối, và không đọc được tin trước đó
- Server cho thành viên nhóm chat commit thêm thiết bị đang hoạt động của thành viên. Chat 1-1 thì không
- Xoá người: máy bất kỳ còn lại commit xoá lá của họ trước khi gửi tin tiếp
- Server độc hại có thể tự thêm thành viên. Nhóm chưa có mã an toàn nên chưa phát hiện được ngoài danh sách thành viên

## Chống mạo danh
Server phát khoá công khai nên có thể tráo khoá. Hai người so **mã an toàn** (số hoặc QR). App cảnh báo khi khoá của người đang chat thay đổi.

Hiện đã có mã 60 chữ số, tính từ danh tính và khoá chữ ký của hai thành viên. QR chưa làm. Thêm hoặc gỡ thiết bị của một trong hai bên làm mã đổi.

## Trên máy
- Khoá riêng và khoá mở database nằm trong Keychain. Riêng bản debug để khoá trong file ở `upload/` cho tiện phát triển, không bảo vệ được dữ liệu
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
- Lưu trữ MLS cho bản thật: vẫn dùng bộ nhớ của `openmls` (chỉ dành cho thử nghiệm) và xuất toàn bộ trạng thái mỗi lần. App macOS mã hoá khối này trước khi ghi

App macOS lưu trong SQLite, từng giá trị mã hoá AES-GCM bằng khoá giữ trong Keychain. Tên bảng, số dòng và kích thước vẫn nhìn thấy được. Khi mở app, toàn bộ lịch sử được nạp vào bộ nhớ
