import Foundation
import Observation
import OpenZelKit

@MainActor @Observable
final class AppModel {
    var session: Session?
    var chats: [Chat] = []
    var friends = FriendList()
    var blocked: [User] = []
    var selected: User?
    var error: String?
    var busy = false
    var online = false
    private var poller: Task<Void, Never>?

    private let server = URL(string: ProcessInfo.processInfo.environment["OPENZEL_URL"] ?? "http://127.0.0.1:8080")!
    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("openZel")
    }

    /// Chạy một việc và hiện lỗi nếu có.
    func perform(_ work: @escaping () async throws -> Void) {
        Task {
            error = nil
            do { try await work() } catch { self.error = Self.describe(error) }
        }
    }

    static func describe(_ error: Error) -> String {
        guard let code = (error as? APIError)?.code else { return error.localizedDescription }
        return [
            "offline": "Không kết nối được máy chủ",
            "bad_credentials": "Sai số điện thoại hoặc mật khẩu",
            "phone_taken": "Số này đã đăng ký",
            "invalid_phone": "Số điện thoại không hợp lệ",
            "invalid_password": "Mật khẩu cần 8 đến 128 ký tự",
            "invalid_display_name": "Tên cần 1 đến 50 ký tự",
            "not_found": "Không tìm thấy",
            "not_allowed": "Không thực hiện được",
            "cannot_send": "Không gửi được",
            "not_ready": "Người này chưa sẵn sàng nhận tin",
            "pending_limit": "Chờ người nhận chấp nhận rồi mới gửi tiếp được",
            "too_many_requests": "Thao tác quá nhanh, thử lại sau",
            "already_open": "Tài khoản này đang mở ở một cửa sổ khác trên máy",
        ][code] ?? "Lỗi: \(code)"
    }

    func login(phone: String, password: String, name: String?) {
        busy = true
        perform { [self] in
            defer { busy = false }
            if let name {
                try await Session.register(server: server, phone: phone, password: password, name: name)
            }
            let session = try await Session.login(
                server: server, phone: phone, password: password, directory: directory)
            session.onChange = { [weak self] chats in
                Task { @MainActor in self?.chats = chats }
            }
            self.session = session
            chats = await session.chats()
            startPolling()
        }
    }

    /// Kết nối lại khi rớt, và làm mới danh sách bạn bè.
    private func startPolling() {
        poller = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let session = self.session else { return }
                do {
                    if !session.isConnected { try await session.connect() }
                    try await self.refresh()
                    self.online = true
                } catch let error as APIError where error.code == "unauthorized" {
                    self.signedOut()
                    await session.logout()
                    self.error = "Tài khoản đã đăng nhập ở máy khác hoặc phiên đã hết hạn"
                    return
                } catch {
                    self.online = false
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func refresh() async throws {
        guard let session else { return }
        friends = try await session.friends()
        blocked = try await session.blocked()
    }

    private func signedOut() {
        poller?.cancel()
        session = nil
        chats = []
        friends = FriendList()
        blocked = []
        selected = nil
    }

    func logout() {
        let old = session
        signedOut()
        Task { await old?.logout() }
    }
}
