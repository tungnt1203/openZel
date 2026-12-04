#!/bin/sh
# Build và đóng gói app macOS. Chạy: Scripts/build.sh
set -eu
cd "$(dirname "$0")/.."
Scripts/build-core.sh macos
swift build "$@"

# Đóng gói .app: cần cho banner thông báo và quyền micro. Chỉ ký tạm để chạy trên máy này.
APP=.build/OpenZel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build "$@" --show-bin-path)/OpenZel" "$APP/Contents/MacOS/OpenZel"
cp Apps/macOS/Support/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "App: $(pwd)/$APP"
