# openZel

## Chạy khi phát triển
```sh
docker compose up -d --wait
DATABASE_URL=postgres://openzel:openzel-dev@127.0.0.1:5433/openzel cargo run -p openzel-server
cargo test
```
Server chưa có TLS và chưa xác minh số điện thoại: chỉ dùng trên máy phát triển với dữ liệu thử.

Thiết kế ở `docs/`.
