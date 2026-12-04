# openZel

## Cấu trúc
```
apps/apple/                app macOS và khung iOS (xem apps/apple/README.md)
crates/openzel-protocol/   kiểu dữ liệu của API, theo mảng
crates/openzel-core/       mã hoá MLS, dùng chung với Swift qua UniFFI
crates/openzel-server/     src/: auth, chat/, groups/, social, profile, devices, files; routes, state, error
  migrations/              thay đổi database, không sửa file đã áp dụng
docs/                      thiết kế và kế hoạch
```

## Chạy khi phát triển
```sh
docker compose up -d --wait
DATABASE_URL=postgres://openzel:openzel-dev@127.0.0.1:5433/openzel cargo run -p openzel-server
cargo test
```
## App macOS
Cần server đang chạy.
```sh
apps/apple/Scripts/build.sh              # build lõi Rust, sinh binding, build app
open apps/apple/.build/OpenZel.app       # mở app; có banner thông báo và tin nhắn thoại
apps/apple/.build/debug/OpenZel          # chạy không đóng gói (mở hai lần để thử hai tài khoản)
apps/apple/.build/debug/openzel-e2e      # kiểm thử đầu cuối bằng hai client
```
Bản debug lưu dữ liệu và khoá mã hoá trong `upload/` (không dùng Keychain, không đưa lên git). Bản release dùng Keychain và `~/Library/Application Support/openZel`.

Cửa sổ thứ hai bản đóng gói: `open -n apps/apple/.build/OpenZel.app`. Chạy không đóng gói thì không có banner và không ghi âm được. App chỉ được ký tạm để chạy trên máy build.

Thử một tài khoản trên hai "thiết bị" ở cùng máy: mở cửa sổ thứ hai với `OPENZEL_DATA_DIR=/tmp/openzel-2`.

Server ở địa chỉ khác `http://127.0.0.1:8080` thì đặt biến `OPENZEL_URL`.

File gửi qua chat được lưu (đã mã hoá) trong `data/files`; đổi bằng `OPENZEL_FILES_DIR`. Sao lưu server phải gồm cả thư mục này.

## Sao lưu và khôi phục server
```sh
scripts/backup.sh                          # database + file vào backups/<giờ UTC>/
scripts/restore.sh backups/<tên>           # tắt server trước; chỉ ghi vào chỗ đang trống
```
Khôi phục thử mà không đụng dữ liệu đang chạy:
```sh
OPENZEL_DB=openzel_thu OPENZEL_FILES_DIR=/tmp/openzel-thu scripts/restore.sh backups/<tên>
```
`OPENZEL_BACKUP_DIR` đổi nơi lưu. Bản sao lưu **không được mã hoá** và chứa dữ liệu người dùng: chép ra máy khác và giữ kín. Chưa có lịch tự chạy và chưa tự xoá bản cũ.

Server chưa có TLS và chưa xác minh số điện thoại: chỉ dùng trên máy phát triển với dữ liệu thử.

Cấu trúc thư mục app: `apps/apple/README.md`. Thiết kế ở `docs/`.
