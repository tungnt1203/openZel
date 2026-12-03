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
Server ở địa chỉ khác `http://127.0.0.1:8080` thì đặt biến `OPENZEL_URL`.

Server chưa có TLS và chưa xác minh số điện thoại: chỉ dùng trên máy phát triển với dữ liệu thử.

Thiết kế ở `docs/`.
