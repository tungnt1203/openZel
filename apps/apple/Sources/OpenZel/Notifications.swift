import AppKit
import UserNotifications

/// Banner của macOS. Chỉ chạy được khi mở từ `OpenZel.app`.
/// Không đưa nội dung tin vào thông báo, vì hệ thống lưu lại thông báo.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    /// Gọi khi người dùng bấm vào banner, kèm id hội thoại.
    var onOpen: ((String) -> Void)?

    func start() {
        guard Self.available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    func show(chatId: String, title: String, body: String = "Bạn có tin nhắn mới") {
        guard Self.available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // Cùng hội thoại thì thay banner cũ.
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: chatId, content: content, trigger: nil))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            onOpen?(id)
        }
    }
}
