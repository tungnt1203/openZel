// swift-tools-version:5.9
import PackageDescription

// Lõi Rust do Scripts/build-core.sh đặt vào Generated/, mỗi nền tảng một thư mục.
let generated = "\(Context.packageDirectory)/Generated"

let package = Package(
    name: "OpenZel",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        // Dùng chung cho app macOS và iOS.
        .library(name: "OpenZelKit", targets: ["OpenZelKit"]),
    ],
    targets: [
        .systemLibrary(name: "openzel_coreFFI", path: "Generated/ffi"),
        .target(
            name: "OpenZelCore",
            dependencies: ["openzel_coreFFI"],
            linkerSettings: [
                .unsafeFlags(["-L\(generated)/lib/macos"], .when(platforms: [.macOS])),
                .unsafeFlags(["-L\(generated)/lib/ios"], .when(platforms: [.iOS])),
                .linkedLibrary("openzel_core"),
            ]
        ),
        .target(name: "OpenZelKit", dependencies: ["OpenZelCore"]),
        .executableTarget(name: "OpenZel", dependencies: ["OpenZelKit"], path: "Apps/macOS", exclude: ["Support"]),
        // Kiểm thử đầu cuối là chương trình chạy được: cần server thật, và Command Line Tools không có XCTest.
        .executableTarget(name: "openzel-e2e", dependencies: ["OpenZelKit"], path: "Tests/E2E"),
    ]
)
