#!/bin/sh
# Build lõi Rust, sinh binding Swift, rồi build app. Chạy: ./build.sh
set -eu
cd "$(dirname "$0")"
ROOT=../..
(cd $ROOT && cargo build --release -p openzel-core)
OUT=$(mktemp -d)
(cd $ROOT && cargo run -q --release -p openzel-core --bin uniffi-bindgen -- \
  generate --library target/release/libopenzel_core.dylib --language swift --out-dir "$OUT")
mkdir -p Generated/ffi Generated/lib Sources/OpenZelCore
cp "$OUT/openzel_core.swift" Sources/OpenZelCore/
cp "$OUT/openzel_coreFFI.h" Generated/ffi/
cp "$OUT/openzel_coreFFI.modulemap" Generated/ffi/module.modulemap
cp $ROOT/target/release/libopenzel_core.a Generated/lib/
rm -rf "$OUT"
swift build "$@"

# Đóng gói .app: cần cho banner thông báo và quyền micro. Chỉ ký tạm để chạy trên máy này.
APP=.build/OpenZel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build "$@" --show-bin-path)/OpenZel" "$APP/Contents/MacOS/OpenZel"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "App: $(pwd)/$APP"
