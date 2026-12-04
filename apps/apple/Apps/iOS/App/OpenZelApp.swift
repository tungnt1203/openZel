import OpenZelKit
import SwiftUI

/// Khung app iOS. Giao diện chưa làm; phần mạng, mã hoá và lưu trữ nằm ở OpenZelKit.
@main
struct OpenZelApp: App {
    var body: some Scene {
        WindowGroup {
            ContentUnavailableView(
                "openZel cho iOS", systemImage: "bubble.left.and.bubble.right",
                description: Text("Chưa làm giao diện"))
        }
    }
}
