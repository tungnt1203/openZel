#!/bin/sh
# Build lõi Rust và sinh binding Swift. Dùng: Scripts/build-core.sh [macos|ios|ios-sim]
# `ios` và `ios-sim` cần Xcode và `rustup target add` tương ứng.
set -eu
cd "$(dirname "$0")/.."
ROOT=../..
PLATFORM=${1:-macos}
case $PLATFORM in
  macos) TARGET= ; DIR=macos ;;
  ios) TARGET=aarch64-apple-ios ; DIR=ios ;;
  ios-sim) TARGET=aarch64-apple-ios-sim ; DIR=ios ;;
  *) echo "Không biết nền tảng: $PLATFORM" >&2; exit 1 ;;
esac

# Binding luôn sinh từ bản build của máy này.
(cd $ROOT && cargo build --release -p openzel-core)
OUT=$(mktemp -d)
(cd $ROOT && cargo run -q --release -p openzel-core --bin uniffi-bindgen -- \
  generate --library target/release/libopenzel_core.dylib --language swift --out-dir "$OUT")
mkdir -p Generated/ffi "Generated/lib/$DIR" Sources/OpenZelCore
cp "$OUT/openzel_core.swift" Sources/OpenZelCore/
cp "$OUT/openzel_coreFFI.h" Generated/ffi/
cp "$OUT/openzel_coreFFI.modulemap" Generated/ffi/module.modulemap
rm -rf "$OUT"

if [ -n "$TARGET" ]; then
  (cd $ROOT && cargo build --release -p openzel-core --target "$TARGET")
  cp "$ROOT/target/$TARGET/release/libopenzel_core.a" "Generated/lib/$DIR/"
else
  cp $ROOT/target/release/libopenzel_core.a "Generated/lib/$DIR/"
fi
