// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenZel",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "openzel_coreFFI", path: "Generated/ffi"),
        .target(
            name: "OpenZelCore",
            dependencies: ["openzel_coreFFI"],
            linkerSettings: [
                .unsafeFlags(["-L\(Context.packageDirectory)/Generated/lib"]),
                .linkedLibrary("openzel_core"),
            ]
        ),
        .target(name: "OpenZelKit", dependencies: ["OpenZelCore"]),
        .executableTarget(name: "OpenZel", dependencies: ["OpenZelKit"]),
        .executableTarget(name: "openzel-e2e", dependencies: ["OpenZelKit"]),
    ]
)
