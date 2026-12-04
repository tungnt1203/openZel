# App Apple

```
Apps/macOS/      app macOS: App, DesignSystem, Features/<màn hình>, Services, Debug, Support
Apps/iOS/        khung app iOS, chưa có giao diện
Sources/
  OpenZelKit/    dùng chung: Models, Networking, Session, Storage, Media, Utilities
  OpenZelCore/   binding Swift sinh từ lõi Rust (không đưa lên git)
Tests/E2E/       kiểm thử đầu cuối, cần server đang chạy
Scripts/         build-core.sh (lõi Rust), build.sh (app macOS)
Package.swift    gói SwiftPM
project.yml      dự án Xcode cho XcodeGen
```

## macOS
Chỉ cần Command Line Tools: `Scripts/build.sh`.

## iOS (chưa làm, chưa kiểm chứng)
Cần Xcode, XcodeGen (`brew install xcodegen`) và `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`.
Chạy `xcodegen generate` rồi mở `OpenZel.xcodeproj`.
