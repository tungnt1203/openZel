#!/usr/bin/env bash
# Khôi phục một bản sao lưu. Chỉ ghi vào database và thư mục file đang TRỐNG, không ghi đè.
# Dùng: scripts/restore.sh backups/<tên>      (tắt server trước)
set -euo pipefail
umask 077
[ $# -eq 1 ] || { echo "dùng: $0 <thư mục sao lưu>" >&2; exit 2; }
backup=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."

db=${OPENZEL_DB:-openzel}
files=${OPENZEL_FILES_DIR:-data/files}
[[ $db =~ ^[a-z0-9_]+$ ]] || { echo "tên database không hợp lệ: $db" >&2; exit 2; }

(cd "$backup" && shasum -a 256 -c SHA256SUMS)

psql() { docker compose exec -T db psql -U openzel -v ON_ERROR_STOP=1 -tA "$@"; }
if [ -z "$(psql -d postgres -c "SELECT 1 FROM pg_database WHERE datname = '$db'")" ]; then
    psql -d postgres -c "CREATE DATABASE $db" > /dev/null
fi
tables=$(psql -d "$db" -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")
[ "$tables" = 0 ] || { echo "database $db đã có dữ liệu, không ghi đè" >&2; exit 1; }
mkdir -p "$files"
[ -z "$(ls -A "$files")" ] || { echo "thư mục $files không trống, không ghi đè" >&2; exit 1; }

docker compose exec -T db pg_restore -U openzel -d "$db" --single-transaction --exit-on-error --no-owner \
    < "$backup/db.dump"
tar -xzf "$backup/files.tar.gz" -C "$files"
echo "đã khôi phục vào database $db và $files"
