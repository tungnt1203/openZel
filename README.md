# openZel

## Chạy khi phát triển
```sh
docker compose up -d --wait
DATABASE_URL=postgres://openzel:openzel-dev@127.0.0.1:5433/openzel cargo run -p openzel-server
cargo test
```
## App macOS
Cần server đang chạy.
```sh
apps/apple/build.sh                      # build lõi Rust, sinh binding, build app
apps/apple/.build/debug/OpenZel          # mở app (mở hai lần để thử hai tài khoản)
apps/apple/.build/debug/openzel-e2e      # kiểm thử đầu cuối bằng hai client
```
Bản debug lưu dữ liệu và khoá mã hoá trong `upload/` (không dùng Keychain, không đưa lên git). Bản release dùng Keychain và `~/Library/Application Support/openZel`.

Thử một tài khoản trên hai "thiết bị" ở cùng máy: mở cửa sổ thứ hai với `OPENZEL_DATA_DIR=/tmp/openzel-2`.

Server ở địa chỉ khác `http://127.0.0.1:8080` thì đặt biến `OPENZEL_URL`.

File gửi qua chat được lưu (đã mã hoá) trong `data/files`; đổi bằng `OPENZEL_FILES_DIR`. Sao lưu server phải gồm cả thư mục này.

Server chưa có TLS và chưa xác minh số điện thoại: chỉ dùng trên máy phát triển với dữ liệu thử.

Thiết kế ở `docs/`.
