#!/usr/bin/env bash
# Sao lưu database và file đã gửi vào backups/<giờ UTC>/.
# Bản sao lưu chứa dữ liệu người dùng (Nhật ký, hồ sơ không mã hoá): cất như dữ liệu thật.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

db=${OPENZEL_DB:-openzel}
files=${OPENZEL_FILES_DIR:-data/files}
root=${OPENZEL_BACKUP_DIR:-backups}
out="$root/$(date -u +%Y%m%dT%H%M%SZ)"

mkdir -p "$root"
[ ! -e "$out" ] || { echo "đã có $out" >&2; exit 1; }
# Làm trong thư mục tạm, xong mới đổi tên: lỗi giữa chừng không để lại bản dở dang.
tmp=$(mktemp -d "$root/.dang-lam.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Database trước, file sau: server ghi file xong mới ghi dòng, nên dòng nào trong bản này cũng có file.
docker compose exec -T db pg_dump -U openzel -Fc "$db" > "$tmp/db.dump"
mkdir -p "$files"
tar -czf "$tmp/files.tar.gz" -C "$files" .
(cd "$tmp" && shasum -a 256 db.dump files.tar.gz > SHA256SUMS)

mv "$tmp" "$out"
echo "$out"
