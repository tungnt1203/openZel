import CryptoKit
import Foundation
import OpenZelCore

/// Một tài khoản đang đăng nhập.
public final class Session: @unchecked Sendable {
    public let me: User
    var api: API
    let store: Store
    // `device` và `data` chỉ được đụng tới bên trong `queue`.
    var device: Device
    var data: Snapshot
    let queue = SerialQueue()
    let pending = Pending()
    var socket: URLSessionWebSocketTask?
    var listener: Task<Void, Never>?

    /// Gọi mỗi khi danh sách chat thay đổi.
    public var onChange: (@Sendable ([Chat]) -> Void)?
    /// Gọi khi người kia đang gõ.
    public var onTyping: (@Sendable (_ chatId: String, _ userId: String) -> Void)?
    /// Có gửi "đã xem" cho người khác không.
    public var sendsReadReceipts = true

    private init(me: User, api: API, store: Store, device: Device, data: Snapshot) {
        self.me = me
        self.api = api
        self.store = store
        self.device = device
        self.data = data
    }

    public static func register(server: URL, phone: String, password: String, name: String) async throws {
        _ = try await API(base: server).request(
            "POST", "/v1/register", body: ["phone": phone, "password": password, "display_name": name])
    }

    /// Mã thiết bị này trên server.
    public private(set) var deviceId = ""

    public static func login(
        server: URL, phone: String, password: String, directory: URL, keys: KeyProvider = KeychainKeys(),
        deviceName: String = "Mac", replaceOldest: Bool = false
    ) async throws -> Session {
        var api = API(base: server)
        let login: LoginResponse = try await api.post("/v1/login", body: ["phone": phone, "password": password])
        api.token = login.token
        let me = login.user
        let store = try Store(directory: directory, userId: me.id, keys: keys)

        var data = try store.load() ?? Snapshot()
        let hadKeys = !data.device.isEmpty
        var device = hadKeys ? try Device.restore(state: data.device) : try Device(userId: me.id)
        var fresh = !hadKeys
        // Thiết bị này đã bị gỡ từ máy khác: không dùng lại khoá cũ.
        if hadKeys, let known = data.deviceId {
            let active: [DeviceInfo] = try await api.get("/v1/devices")
            if !active.contains(where: { $0.id == known }) {
                device = try Device(userId: me.id)
                fresh = true
            }
        }
        struct Register: Encodable {
            let signature_public_key: Data
            let name: String
            let replace_oldest: Bool
        }
        func register() async throws -> (Int, String) {
            let body = Register(
                signature_public_key: try device.publicKey(), name: deviceName, replace_oldest: replaceOldest)
            let (status, reply) = try await api.request("PUT", "/v1/devices/current", body: body)
            return (status, try JSONDecoder().decode(DeviceResponse.self, from: reply).device_id)
        }
        var (status, deviceId) = try await register()
        if status == 201 && !fresh {
            // Dữ liệu của bản app cũ (chưa lưu mã thiết bị) mà khoá đã bị thu hồi.
            let stale = deviceId
            device = try Device(userId: me.id)
            fresh = true
            (status, deviceId) = try await register()
            _ = try await api.request("DELETE", "/v1/devices/\(stale)")
        }
        let isNew = status == 201
        if isNew {
            for id in data.chats.keys {
                data.chats[id]?.joined = false
                data.chats[id]?.safetyNumber = nil
                for index in data.chats[id]!.lines.indices
                where data.chats[id]!.lines[index].kind == .mine && data.chats[id]!.lines[index].seq == nil
                    && data.chats[id]!.lines[index].failed == nil {
                    data.chats[id]!.lines[index].failed = "not_sent"
                }
            }
            data.outbox = []
        }
        data.deviceId = deviceId
        let session = Session(me: me, api: api, store: store, device: device, data: data)
        session.deviceId = deviceId
        try session.save()
        if isNew {
            // Phải tải khoá trước khi người khác lấy được.
            try await session.uploadKeyPackages(count: 20, withLastResort: true)
        }
        return session
    }


    // MARK: - Kết nối và đồng bộ

    /// Mở WebSocket trước, rồi đồng bộ, rồi gửi lại tin còn trong hàng đợi.
    public func connect() async throws {
        listener?.cancel()
        socket?.cancel()
        let socket = api.webSocket()
        self.socket = socket
        socket.resume()
        listener = Task { [weak self] in
            while !Task.isCancelled {
                guard let message = try? await socket.receive() else { break }
                guard case .string(let text) = message else { continue }
                await self?.handle(text)
            }
            await self?.pending.failAll()
        }
        try await sync()
        try await queue.run { [self] in
            try await replenishKeyPackages()
            try await flush()
        }
    }

    /// Giả lập mất mạng khi kiểm thử.
    func dropConnection() {
        listener?.cancel()
        socket?.cancel()
    }

    public var isConnected: Bool { socket?.state == .running && socket?.closeCode == .invalid }

    func handle(_ text: String) async {
        guard let frame = try? JSONDecoder().decode(ServerFrame.self, from: Data(text.utf8)) else { return }
        switch frame.type {
        case "ack":
            if let id = frame.client_msg_id, let conversation = frame.conversation_id, let seq = frame.seq {
                await pending.resolve(id, .success(.init(conversationId: conversation, seq: seq)))
            }
        case "error":
            if let id = frame.client_msg_id {
                await pending.resolve(id, .failure(APIError(frame.code ?? "internal")))
            }
        case "typing":
            if let from = frame.from { onTyping?(frame.group ?? from, from) }
        default:
            // Tin đẩy chỉ là tín hiệu: tải theo `seq` để luôn đúng thứ tự.
            // Chạy riêng để vòng đọc không bị chặn khi đang chờ ack.
            Task { try? await self.sync() }
        }
    }

    public func sync() async throws {
        try await queue.run { [self] in try await syncLocked() }
    }

    public func chats() async -> [Chat] {
        (try? await queue.run { [self] in sorted() }) ?? []
    }

    func sorted() -> [Chat] {
        data.chats.values.sorted {
            if ($0.pinned == true) != ($1.pinned == true) { return $0.pinned == true }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return ($0.peer.display_name, $0.id) < ($1.peer.display_name, $1.id)
        }
    }

    func save() throws {
        data.device = try device.exportState()
        for (peerId, chat) in data.chats where chat.joined {
            let number = try? device.safetyNumber(conversationId: groupId(peerId))
            data.chats[peerId]?.safetyNumber = number
        }
        try store.save(data)
        onChange?(sorted())
    }

    func groupId(_ peerId: String) -> String {
        if isGroup(peerId) { return peerId }
        return me.id < peerId ? "\(me.id):\(peerId)" : "\(peerId):\(me.id)"
    }
}
