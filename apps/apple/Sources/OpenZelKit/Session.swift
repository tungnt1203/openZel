import CryptoKit
import Foundation
import OpenZelCore

/// Chạy lần lượt các việc đụng tới trạng thái MLS. Actor thôi chưa đủ,
/// vì việc khác có thể chen vào ở mỗi `await`.
actor SerialQueue {
    private var last: Task<Void, Never>?

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task { () async throws -> T in
            await previous?.value
            return try await work()
        }
        last = Task { _ = try? await task.value }
        return try await task.value
    }
}

/// Nối câu trả lời trên WebSocket với lời gửi đang chờ.
actor Pending {
    private var waiting: [String: CheckedContinuation<Reply, Error>] = [:]

    struct Reply: Sendable { let conversationId: String; let seq: Int }

    func wait(_ id: String, send: @escaping @Sendable () async throws -> Void) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            Task {
                do { try await send() } catch { self.resolve(id, .failure(APIError("offline"))) }
            }
            Task {
                try? await Task.sleep(for: .seconds(10))
                self.resolve(id, .failure(APIError("offline")))
            }
        }
    }

    func resolve(_ id: String, _ result: Result<Reply, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }

    func failAll() {
        for continuation in waiting.values { continuation.resume(throwing: APIError("offline")) }
        waiting = [:]
    }
}

private struct Frame: Encodable {
    let type = "send"
    let to: String
    let client_msg_id: String
    let kind: String
    let epoch: UInt64
    let ciphertext: Data
    var group_info: Data?
    var welcome: Data?
}

private struct ServerFrame: Decodable {
    let type: String
    let from: String?
    let group: String?
    let client_msg_id: String?
    let conversation_id: String?
    let seq: Int?
    let code: String?
}

let maxPins = 3

/// Một tài khoản đang đăng nhập.
public final class Session: @unchecked Sendable {
    public let me: User
    private var api: API
    private let store: Store
    // `device` và `data` chỉ được đụng tới bên trong `queue`.
    private var device: Device
    private var data: Snapshot
    private let queue = SerialQueue()
    private let pending = Pending()
    private var socket: URLSessionWebSocketTask?
    private var listener: Task<Void, Never>?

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

    public func devices() async throws -> [DeviceInfo] { try await api.get("/v1/devices") }

    /// Gỡ một thiết bị của mình, rồi xoá nó khỏi các nhóm mã hoá.
    public func removeDevice(_ id: String) async throws {
        _ = try await api.request("DELETE", "/v1/devices/\(id)")
        try await sync()
    }

    private func uploadKeyPackages(count: Int, withLastResort: Bool) async throws {
        struct Upload: Encodable { let packages: [Data]; let last_resort: Data? }
        let upload = Upload(
            packages: try (0..<count).map { _ in try device.keyPackage() },
            last_resort: withLastResort ? try device.lastResortKeyPackage() : nil)
        // Lưu khoá riêng trước, rồi mới công bố khoá công khai.
        try save()
        _ = try await api.request("POST", "/v1/key-packages", body: upload)
    }

    private func replenishKeyPackages() async throws {
        struct Count: Decodable { let unused: Int }
        let count: Count = try await api.get("/v1/key-packages")
        if count.unused < 5 {
            try await uploadKeyPackages(count: 20 - count.unused, withLastResort: false)
        }
    }

    public func unusedKeyPackages() async throws -> Int {
        struct Count: Decodable { let unused: Int }
        let count: Count = try await api.get("/v1/key-packages")
        return count.unused
    }

    /// Lấy KeyPackage cho mọi thiết bị của một người. Kiểm thử cũng dùng để làm cạn khoá.
    @discardableResult
    public func claimKeyPackages(_ userId: String) async throws -> [Data] {
        let response: KeyPackagesResponse = try await api.post("/v1/users/\(userId)/key-packages/claim")
        return response.packages
    }

    /// Người dùng xác nhận đã so khớp mã đang hiển thị.
    public func markVerified(_ peerId: String, number: String) async throws {
        try await queue.run { [self] in
            guard data.chats[peerId]?.safetyNumber == number else { return }
            data.chats[peerId]?.verifiedNumber = number
            try save()
        }
    }

    public func logout() async {
        listener?.cancel()
        socket?.cancel()
        await pending.failAll()
        _ = try? await api.request("POST", "/v1/logout")
        // Chờ việc đang chạy xong rồi mới nhả file.
        try? await queue.run { [self] in store.lock.release() }
    }

    // MARK: - Bạn bè, chặn

    public func find(phone: String) async throws -> User {
        let query = phone.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return try await api.get("/v1/users?phone=\(query)")
    }

    public func friends() async throws -> FriendList { try await api.get("/v1/friends") }
    public func addFriend(_ id: String) async throws { _ = try await api.request("POST", "/v1/friends/\(id)") }

    public func removeFriend(_ id: String) async throws {
        _ = try await api.request("DELETE", "/v1/friends/\(id)")
    }

    public func block(_ id: String) async throws { _ = try await api.request("PUT", "/v1/blocks/\(id)") }
    public func unblock(_ id: String) async throws { _ = try await api.request("DELETE", "/v1/blocks/\(id)") }
    public func blocked() async throws -> [User] { try await api.get("/v1/blocks") }

    public func accept(_ peerId: String) async throws {
        try await queue.run { [self] in
            guard let id = data.chats[peerId]?.conversationId else { return }
            _ = try await api.request("POST", "/v1/conversations/\(id)/accept")
            data.chats[peerId]?.pending = false
            try save()
        }
    }

    public func markRead(_ peerId: String) async throws {
        try await queue.run { [self] in
            guard data.chats[peerId]?.unread != nil else { return }
            data.chats[peerId]?.unread = nil
            try save()
            // Không gửi được "đã xem" thì bỏ qua, lần đọc sau sẽ gửi mốc mới.
            try? await sendReceipt(peerId)
        }
    }

    private func sendReceipt(_ peerId: String) async throws {
        guard sendsReadReceipts, let chat = data.chats[peerId], chat.left != true, chat.joined, !chat.pending,
              let seq = chat.lines.compactMap({ $0.kind == .theirs ? $0.seq : nil }).max(),
              seq > (chat.sentReadSeq ?? 0)
        else { return }
        let group = groupId(peerId)
        let ciphertext = try device.encrypt(conversationId: group, plaintext: try Content.read(seq).encoded())
        // Lưu trạng thái khoá trước khi gửi, để không bao giờ dùng lại một khoá.
        try save()
        _ = try await transmit(Frame(
            to: peerId, client_msg_id: newId(), kind: "receipt",
            epoch: try device.epoch(conversationId: group), ciphertext: ciphertext))
        data.chats[peerId]?.sentReadSeq = seq
        try save()
    }

    /// Tín hiệu tạm, mất cũng không sao.
    public func sendTyping(to peerId: String) async {
        let text = String(
            decoding: (try? JSONEncoder().encode(["type": "typing", "to": peerId])) ?? Data(), as: UTF8.self)
        try? await socket?.send(.string(text))
    }

    // MARK: - Hồ sơ

    public func profiles(_ ids: [String]) async throws -> [Profile] {
        var result: [Profile] = []
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start..<min(start + 200, ids.count)])
            let page: [Profile] = try await api.post("/v1/profiles", body: ["ids": batch])
            result += page
        }
        return result
    }

    public func updateProfile(name: String, bio: String, gender: String?, birthday: String?) async throws {
        struct Update: Encodable {
            let display_name: String
            let bio: String
            let gender: String?
            let birthday: String?
        }
        _ = try await api.request(
            "PUT", "/v1/profile", body: Update(display_name: name, bio: bio, gender: gender, birthday: birthday))
    }

    /// Ảnh được cắt vuông, thu nhỏ và ghi lại (bỏ vị trí, thông tin máy). `nil` là xoá ảnh.
    public func setAvatar(_ contents: Data?) async throws {
        if let contents {
            _ = try await api.raw("PUT", "/v1/profile/avatar", body: try Files.avatar(contents))
        } else {
            _ = try await api.request("DELETE", "/v1/profile/avatar")
        }
    }

    public func avatar(_ userId: String) async throws -> Data {
        // Id đến từ server, vẫn chỉ nhận đúng dạng UUID trước khi ghép vào đường dẫn.
        guard UUID(uuidString: userId) != nil else { throw APIError("not_found") }
        return try await api.raw("GET", "/v1/users/\(userId)/avatar")
    }

    /// `nil` là xoá ảnh bìa.
    public func setCover(_ contents: Data?) async throws {
        if let contents {
            _ = try await api.raw("PUT", "/v1/profile/cover", body: try Files.cover(contents))
        } else {
            _ = try await api.request("DELETE", "/v1/profile/cover")
        }
    }

    public func cover(_ userId: String) async throws -> Data {
        guard UUID(uuidString: userId) != nil else { throw APIError("not_found") }
        return try await api.raw("GET", "/v1/users/\(userId)/cover")
    }

    public func setShowOnline(_ on: Bool) async throws {
        _ = try await api.request("PUT", "/v1/privacy", body: ["show_online": on])
    }

    /// Các thiết bị khác bị đăng xuất.
    public func changePassword(old: String, new: String) async throws {
        _ = try await api.request("PUT", "/v1/password", body: ["old_password": old, "new_password": new])
    }

    // MARK: - Nhóm

    /// Tạo nhóm rồi lập nhóm mã hoá ngay. Chỉ thêm được bạn bè.
    @discardableResult
    public func createGroup(name: String, members: [String]) async throws -> User {
        struct New: Encodable { let name: String; let members: [String] }
        struct Created: Decodable { let id: String }
        let created: Created = try await api.post("/v1/groups", body: New(name: name, members: members))
        return try await queue.run { [self] in
            try await syncLocked()
            try await ensureGroup(created.id)
            guard let peer = data.chats[created.id]?.peer else { throw APIError("not_found") }
            return peer
        }
    }

    public func addMember(_ userId: String, to groupId: String) async throws {
        _ = try await api.request("POST", "/v1/groups/\(groupId)/members", body: ["user_id": userId])
        await bringIn(userId, to: groupId)
    }

    /// Thêm luôn vào nhóm mã hoá, để họ đọc được tin gửi trong lúc đang offline.
    /// Không được thì máy của họ vẫn tự vào khi kết nối.
    private func bringIn(_ userId: String, to groupId: String) async {
        do {
            try await queue.run { [self] in
                try await syncLocked()
                try await invite(userId, to: groupId)
            }
        } catch { print("invite \(groupId): \(error)") }
    }

    public func setDeputy(_ on: Bool, userId: String, in groupId: String) async throws {
        _ = try await api.request("PUT", "/v1/groups/\(groupId)/members/\(userId)/role", body: ["deputy": on])
        try await sync()
    }

    /// Chỉ trưởng nhóm. `nil` là giữ nguyên.
    public func setGroupSettings(
        _ groupId: String, adminsOnly: Bool? = nil, link: Bool? = nil, newLink: Bool = false, approval: Bool? = nil
    ) async throws {
        struct Settings: Encodable { let admins_only: Bool?; let link: Bool?; let new_link: Bool; let approval: Bool? }
        _ = try await api.request(
            "PUT", "/v1/groups/\(groupId)/settings",
            body: Settings(admins_only: adminsOnly, link: link, new_link: newLink, approval: approval))
        try await sync()
    }

    /// Vào nhóm bằng mã trong link. `pending` là đang chờ duyệt.
    public func joinGroup(code: String) async throws -> Joined {
        let joined: Joined = try await api.post("/v1/join", body: ["code": code])
        try await sync()
        return joined
    }

    public func approve(_ userId: String, in groupId: String) async throws {
        _ = try await api.request("POST", "/v1/groups/\(groupId)/requests/\(userId)")
        await bringIn(userId, to: groupId)
    }

    public func reject(_ userId: String, in groupId: String) async throws {
        _ = try await api.request("DELETE", "/v1/groups/\(groupId)/requests/\(userId)")
        try await sync()
    }

    private func invite(_ userId: String, to chatId: String) async throws {
        guard data.chats[chatId]?.joined == true else { return }
        let packages = try await claimKeyPackages(userId)
        for attempt in 1... {
            let before = try device.exportState()
            do {
                let epoch = try device.epoch(conversationId: chatId)
                // Họ đã tự vào trước thì không còn gì để thêm.
                guard let added = try device.addMembers(conversationId: chatId, keyPackages: packages) else { break }
                _ = try await transmit(Frame(
                    to: chatId, client_msg_id: newId(), kind: "commit", epoch: epoch,
                    ciphertext: added.commit, group_info: added.groupInfo, welcome: added.welcome))
                break
            } catch {
                device = try Device.restore(state: before)
                guard (error as? APIError)?.code == "stale_epoch", attempt < 3 else { throw error }
                try await syncLocked()
            }
        }
        try save()
    }

    /// Xoá người khác (quản trị), hoặc rời nhóm khi `userId` là mình.
    public func removeMember(_ userId: String, from groupId: String) async throws {
        _ = try await api.request("DELETE", "/v1/groups/\(groupId)/members/\(userId)")
        try await sync()
    }

    public func renameGroup(_ groupId: String, to name: String) async throws {
        _ = try await api.request("PUT", "/v1/groups/\(groupId)", body: ["name": name])
        try await sync()
    }

    private func isGroup(_ chatId: String) -> Bool { data.chats[chatId]?.isGroup == true }

    private func remoteConversation(_ group: RemoteGroup) -> RemoteConversation {
        RemoteConversation(
            id: group.id, peer: User(id: group.id, display_name: group.name), last_seq: group.last_seq,
            pending: false, device_keys: group.device_keys)
    }

    /// Cập nhật tên, thành viên của các nhóm, và đánh dấu nhóm mình không còn ở trong.
    private func syncGroups() async throws -> [RemoteConversation] {
        let groups: [RemoteGroup] = try await api.get("/v1/groups")
        for group in groups {
            var chat = data.chats[group.id] ?? Chat(peer: User(id: group.id, display_name: group.name))
            let old = chat.left == true ? nil : chat.members
            chat.peer = User(id: group.id, display_name: group.name)
            chat.conversationId = group.id
            chat.members = group.members
            chat.adminsOnly = group.admins_only
            chat.approval = group.approval
            chat.linkCode = group.link_code
            chat.requests = group.requests
            chat.left = nil
            data.chats[group.id] = chat
            guard let old else { continue }
            let before = Set(old.map(\.id))
            let after = Set(group.members.map(\.id))
            for member in group.members where !before.contains(member.id) {
                notice(group.id, "\(member.display_name) đã vào nhóm", seq: chat.lastSeq)
            }
            for member in old where !after.contains(member.id) {
                notice(group.id, "\(member.display_name) không còn trong nhóm", seq: chat.lastSeq)
            }
        }
        let current = Set(groups.map(\.id))
        for (id, chat) in data.chats where chat.isGroup && chat.left != true && !current.contains(id) {
            notice(id, "Bạn không còn trong nhóm này", seq: chat.lastSeq)
            data.chats[id]?.left = true
            data.chats[id]?.joined = false
            data.chats[id]?.unread = nil
            data.outbox.removeAll { $0.peerId == id }
            for index in data.chats[id]!.lines.indices
            where data.chats[id]!.lines[index].kind == .mine && data.chats[id]!.lines[index].seq == nil {
                data.chats[id]!.lines[index].failed = "cannot_send"
            }
            try? device.discardGroup(conversationId: id)
        }
        return groups.map(remoteConversation)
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

    private func handle(_ text: String) async {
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

    private func sorted() -> [Chat] {
        data.chats.values.sorted {
            if ($0.pinned == true) != ($1.pinned == true) { return $0.pinned == true }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return ($0.peer.display_name, $0.id) < ($1.peer.display_name, $1.id)
        }
    }

    private func save() throws {
        data.device = try device.exportState()
        for (peerId, chat) in data.chats where chat.joined {
            let number = try? device.safetyNumber(conversationId: groupId(peerId))
            data.chats[peerId]?.safetyNumber = number
        }
        try store.save(data)
        onChange?(sorted())
    }

    private func groupId(_ peerId: String) -> String {
        if isGroup(peerId) { return peerId }
        return me.id < peerId ? "\(me.id):\(peerId)" : "\(peerId):\(me.id)"
    }

    private func syncLocked() async throws {
        let remote: [RemoteConversation] = try await api.get("/v1/conversations")
        for conversation in remote {
            let peerId = conversation.peer.id
            var chat = data.chats[peerId] ?? Chat(peer: conversation.peer)
            chat.peer = conversation.peer
            chat.conversationId = conversation.id
            chat.pending = conversation.pending
            data.chats[peerId] = chat
            // Một hội thoại lỗi không được chặn các hội thoại khác.
            do {
                try await pull(conversation)
                try await reconcile(conversation)
            } catch { print("sync \(conversation.id): \(error)") }
        }
        for group in try await syncGroups() {
            do {
                try await pull(group)
                try await reconcile(group)
            } catch { print("sync \(group.id): \(error)") }
        }
        try save()
    }

    private func notice(_ peerId: String, _ text: String, seq: Int) {
        // Nhiều tin liền nhau cùng một thông báo thì chỉ hiện một dòng.
        if let last = data.chats[peerId]?.lines.last, last.kind == .notice, last.text == text { return }
        data.chats[peerId]?.lines.append(ChatLine(id: UUID().uuidString, kind: .notice, text: text, seq: seq))
    }

    private func pull(_ conversation: RemoteConversation) async throws {
        let peerId = conversation.peer.id
        while true {
            let after = data.chats[peerId]!.lastSeq
            let page: [RemoteMessage] = try await api.get(
                "/v1/conversations/\(conversation.id)/messages?after=\(after)&limit=100")
            for message in page {
                apply(message, peerId: peerId)
                data.chats[peerId]?.lastSeq = message.seq
                // Khoá giải mã chỉ dùng một lần: lưu tin cùng trạng thái MLS ngay.
                try save()
            }
            if page.count < 100 { break }
        }
        // Nhóm vừa tạo, chưa có tin nào: chưa có nhóm mã hoá để vào.
        if data.chats[peerId]?.joined == false && !(isGroup(peerId) && conversation.last_seq == 0) {
            try await rejoin(peerId, conversation.id)
        }
    }

    private func apply(_ message: RemoteMessage, peerId: String) {
        // Tin do chính thiết bị này gửi đã có sẵn trên máy.
        let own = message.sender_id == me.id
        if own && (message.sender_device_id == nil || message.sender_device_id == deviceId) {
            // Server đã nhận commit nhưng máy không kịp lưu (mất ack): vào lại nhóm.
            if message.kind == "commit", data.chats[peerId]?.joined == true,
               let epoch = try? device.epoch(conversationId: groupId(peerId)), epoch <= message.epoch {
                data.chats[peerId]?.joined = false
            }
            return
        }
        let group = groupId(peerId)
        let joined = data.chats[peerId]?.joined == true
        switch message.kind {
        case "welcome":
            if isGroup(peerId) && joined {
                // Welcome cho người mới. Chỉ dùng nếu máy này đã tụt lại và được mời.
                guard let epoch = try? device.epoch(conversationId: group), epoch < message.epoch,
                      let before = try? device.exportState()
                else { return }
                try? device.discardGroup(conversationId: group)
                if (try? device.join(welcome: message.ciphertext)) == nil,
                   let restored = try? Device.restore(state: before) {
                    device = restored
                }
                return
            }
            try? device.discardGroup(conversationId: group)
            // Welcome không mời thiết bị này sẽ lỗi, sau đó `rejoin` lo.
            data.chats[peerId]?.joined = (try? device.join(welcome: message.ciphertext)) != nil
        case "commit":
            guard joined else { return }
            let before = try? device.safetyNumber(conversationId: group)
            let count = (try? device.memberKeys(conversationId: group))?.count ?? 0
            if (try? device.process(conversationId: group, message: message.ciphertext)) == nil {
                // Lỗi ở commit đáng lẽ áp dụng được: trạng thái đã lệch.
                if let epoch = try? device.epoch(conversationId: group), epoch <= message.epoch {
                    data.chats[peerId]?.joined = false
                }
            } else if (try? device.isMember(conversationId: group)) != true {
                data.chats[peerId]?.joined = false
            } else if !isGroup(peerId), before != (try? device.safetyNumber(conversationId: group)) {
                let now = (try? device.memberKeys(conversationId: group))?.count ?? 0
                let name = data.chats[peerId]?.peer.display_name ?? ""
                // Thêm thiết bị là do chính chủ tự vào; gỡ thì bên nào cũng có thể gửi commit.
                let text = if now > count {
                    own ? "Bạn vừa đăng nhập trên một thiết bị khác" : "\(name) vừa đăng nhập trên một thiết bị mới"
                } else if now < count {
                    "Một thiết bị cũ đã được gỡ khỏi cuộc trò chuyện"
                } else {
                    "Khoá bảo mật của cuộc trò chuyện đã thay đổi"
                }
                notice(peerId, text, seq: message.seq)
            }
        case "receipt":
            // Đọc không được (thiết bị mới) thì bỏ qua, không cần báo.
            guard joined,
                  case .application(let plaintext)? = try? device.process(conversationId: group, message: message.ciphertext),
                  case .read(let seq) = Content(decoding: plaintext)
            else { return }
            if !own && isGroup(peerId) {
                var reads = data.chats[peerId]?.reads ?? [:]
                reads[message.sender_id] = max(seq, reads[message.sender_id] ?? 0)
                data.chats[peerId]?.reads = reads
            } else if !own {
                let previous = data.chats[peerId]?.peerReadSeq ?? 0
                data.chats[peerId]?.peerReadSeq = max(seq, previous)
            } else if let chat = data.chats[peerId],
                      !chat.lines.contains(where: { $0.kind == .theirs && ($0.seq ?? 0) > seq }) {
                // Mình đã đọc trên thiết bị khác.
                data.chats[peerId]?.unread = nil
                data.chats[peerId]?.sentReadSeq = seq
            }
        default:
            if joined,
               case .application(let plaintext)? = try? device.process(conversationId: group, message: message.ciphertext) {
                let content = Content(decoding: plaintext)
                if content.isControl {
                    applyControl(content, from: message.sender_id, peerId: peerId)
                    return
                }
                let sender = isGroup(peerId) ? message.sender_id : nil
                data.chats[peerId]?.lines.append(ChatLine(
                    id: message.client_msg_id, kind: own ? .mine : .theirs,
                    text: content.display, seq: message.seq, date: message.date, file: content.file,
                    reply: content.quote, poll: content.poll, sticker: content.isSticker, sender: sender))
                if !own {
                    let unread = data.chats[peerId]?.unread ?? 0
                    data.chats[peerId]?.unread = unread + 1
                }
            } else {
                notice(peerId, "Có tin không đọc được trên thiết bị này", seq: message.seq)
            }
        }
    }

    /// Áp dụng cảm xúc hoặc thu hồi lên tin đã có. Không thấy tin đích thì bỏ qua.
    private func applyControl(_ content: Content, from sender: String, peerId: String) {
        guard var lines = data.chats[peerId]?.lines else { return }
        switch content {
        case .react(let target, let emoji):
            // `emoji` đến từ người kia: chỉ nhận một ký tự.
            guard emoji.count <= 1,
                  let index = lines.firstIndex(where: { $0.id == target && $0.kind != .notice }),
                  lines[index].recalled != true
            else { return }
            var reactions = lines[index].reactions ?? [:]
            reactions[sender] = emoji.isEmpty ? nil : emoji
            lines[index].reactions = reactions.isEmpty ? nil : reactions
        case .recall(let target):
            // Chỉ người gửi tin gốc được thu hồi.
            let kind: ChatLine.Kind = sender == me.id ? .mine : .theirs
            let group = isGroup(peerId)
            guard let index = lines.firstIndex(where: {
                $0.id == target && $0.kind == kind && (!group || kind == .mine || $0.sender == sender)
            }) else { return }
            if let file = lines[index].file, let path = try? cachePath(file.id) {
                try? FileManager.default.removeItem(at: path)
            }
            lines[index].text = recalledText
            lines[index].file = nil
            lines[index].reply = nil
            lines[index].reactions = nil
            lines[index].poll = nil
            lines[index].sticker = nil
            lines[index].recalled = true
            lines[index].edited = nil
            lines[index].remindAt = nil
            data.chats[peerId]?.pins?.removeAll { $0 == target }
            for other in lines.indices where lines[other].reply?.id == target {
                lines[other].reply?.text = recalledText
            }
        case .edit(let target, let text):
            // Như thu hồi: chỉ người gửi tin gốc, và chỉ tin chữ.
            let kind: ChatLine.Kind = sender == me.id ? .mine : .theirs
            let group = isGroup(peerId)
            guard (1...4000).contains(text.count),
                  let index = lines.firstIndex(where: {
                      $0.id == target && $0.kind == kind && (!group || kind == .mine || $0.sender == sender)
                  }),
                  lines[index].recalled != true, lines[index].file == nil, lines[index].poll == nil,
                  lines[index].sticker != true,
                  lines[index].text != text
            else { return }
            lines[index].text = text
            lines[index].edited = true
            for other in lines.indices where lines[other].reply?.id == target {
                lines[other].reply?.text = String(text.prefix(100))
            }
        case .vote(let target, let choices):
            guard let index = lines.firstIndex(where: { $0.id == target && $0.poll != nil }),
                  let count = lines[index].poll?.options.count,
                  choices.allSatisfy({ (0..<count).contains($0) })
            else { return }
            lines[index].poll?.votes[sender] = choices.isEmpty ? nil : Array(Set(choices)).sorted()
        case .pin(let target, let on):
            guard lines.contains(where: { $0.id == target && $0.kind != .notice && $0.recalled != true })
            else { return }
            var pins = data.chats[peerId]?.pins ?? []
            if pins.contains(target) == on { return }
            pins.removeAll { $0 == target }
            if on { pins.append(target) }
            data.chats[peerId]?.pins = Array(pins.suffix(maxPins))
            let name = sender == me.id ? "Bạn"
                : data.chats[peerId]?.name(of: sender) ?? data.chats[peerId]?.peer.display_name ?? ""
            let seq = data.chats[peerId]?.lastSeq ?? 0
            notice(peerId, "\(name) \(on ? "đã ghim" : "đã bỏ ghim") một tin nhắn", seq: seq)
            return
        default:
            return
        }
        data.chats[peerId]?.lines = lines
    }

    /// Thiết bị chưa có trong nhóm tự thêm mình bằng external commit.
    private func rejoin(_ peerId: String, _ conversationId: String) async throws {
        let group = groupId(peerId)
        for attempt in 1... {
            let info: GroupInfoResponse = try await api.get("/v1/conversations/\(conversationId)/group-info")
            let before = try device.exportState()
            do {
                try? device.discardGroup(conversationId: group)
                let join = try device.joinExternal(groupInfo: info.group_info)
                _ = try await transmit(Frame(
                    to: peerId, client_msg_id: newId(), kind: "commit", epoch: info.epoch,
                    ciphertext: join.message, group_info: join.groupInfo))
                break
            } catch {
                device = try Device.restore(state: before)
                // Thiết bị khác vừa đổi nhóm trước: lấy thông tin mới rồi thử lại.
                guard (error as? APIError)?.code == "stale_epoch", attempt < 5 else { throw error }
            }
        }
        data.chats[peerId]?.joined = true
        try save()
    }

    /// Xoá khỏi nhóm những thiết bị đã bị gỡ.
    private func reconcile(_ conversation: RemoteConversation) async throws {
        let peerId = conversation.peer.id
        let group = groupId(peerId)
        guard data.chats[peerId]?.joined == true else { return }
        let members = try device.memberKeys(conversationId: group)
        if members.allSatisfy(conversation.device_keys.contains) { return }
        // Danh sách lấy trước khi đọc tin có thể thiếu thiết bị vừa vào: hỏi lại.
        let latest: [RemoteConversation]
        if isGroup(peerId) {
            let groups: [RemoteGroup] = try await api.get("/v1/groups")
            latest = groups.map(remoteConversation)
        } else {
            latest = try await api.get("/v1/conversations")
        }
        guard let active = latest.first(where: { $0.id == conversation.id })?.device_keys, !active.isEmpty
        else { return }
        let before = try device.exportState()
        do {
            let epoch = try device.epoch(conversationId: group)
            guard let remove = try device.removeDevices(conversationId: group, activeKeys: active) else { return }
            _ = try await transmit(Frame(
                to: peerId, client_msg_id: newId(), kind: "commit", epoch: epoch,
                ciphertext: remove.message, group_info: remove.groupInfo))
        } catch {
            device = try Device.restore(state: before)
            // Thiết bị khác xoá trước: lần đồng bộ sau sẽ thấy.
            guard (error as? APIError)?.code == "stale_epoch" else { throw error }
        }
        try save()
    }

    // MARK: - File

    /// Bản mã của file được giữ lại trên máy; khoá nằm trong database đã mã hoá.
    private func cachePath(_ id: String) throws -> URL {
        // `id` đến từ người gửi: chỉ nhận đúng dạng UUID để không thoát khỏi thư mục.
        guard let uuid = UUID(uuidString: id) else { throw APIError("bad_file") }
        let folder = store.directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(uuid.uuidString.lowercased())
    }

    public func sendFile(_ contents: Data, name: String, to peer: User) async throws {
        guard !contents.isEmpty, contents.count <= maxFileSize else { throw APIError("file_too_large") }
        let clean = try Files.stripMetadata(contents)
        guard clean.count <= maxFileSize else { throw APIError("file_too_large") }
        // Có nhóm trước thì server mới có hội thoại để gắn file vào.
        try await queue.run { [self] in
            if data.chats[peer.id] == nil { data.chats[peer.id] = Chat(peer: peer) }
            try await ensureGroup(peer.id)
        }
        // Tải lên ngoài hàng đợi để không chặn tin đến.
        let sealed = try Files.seal(clean)
        struct Uploaded: Decodable { let id: String }
        let reply = try await api.raw("POST", "/v1/files?to=\(peer.id)", body: sealed.ciphertext)
        let id = try JSONDecoder().decode(Uploaded.self, from: reply).id
        try sealed.ciphertext.write(to: cachePath(id), options: .atomic)
        let file = FileRef(
            id: id, key: sealed.key, sha256: Data(SHA256.hash(data: sealed.ciphertext)),
            name: String((name as NSString).lastPathComponent.prefix(200)), size: clean.count)
        try await queue.run { [self] in
            try await ensureGroup(peer.id)
            try enqueue(.file(file), peerId: peer.id, id: newId())
            try await flush()
        }
    }


    /// Lấy nội dung file, từ máy nếu đã có, nếu không thì tải về.
    public func fileData(_ file: FileRef) async throws -> Data {
        let path = try cachePath(file.id)
        if let cached = try? Data(contentsOf: path), let data = try? Files.open(cached, file) { return data }
        let ciphertext = try await api.raw("GET", "/v1/files/\(path.lastPathComponent)")
        let data = try Files.open(ciphertext, file)
        try ciphertext.write(to: path, options: .atomic)
        return data
    }

    // MARK: - Gửi

    private func newId() -> String { UUID().uuidString.lowercased() }

    private func transmit(_ frame: Frame) async throws -> Pending.Reply {
        guard let socket else { throw APIError("offline") }
        let text = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
        return try await pending.wait(frame.client_msg_id) { try await socket.send(.string(text)) }
    }

    public func send(_ text: String, to peer: User, replyingTo line: ChatLine? = nil) async throws {
        let quote = line.map {
            Quote(id: $0.id, from: $0.kind == .mine ? me.id : $0.sender ?? peer.id, text: String($0.text.prefix(100)))
        }
        try await send(quote.map { .reply(text, $0) } ?? .text(text), to: peer)
    }

    /// `emoji` rỗng là bỏ cảm xúc đã thả.
    public func react(_ emoji: String, to lineId: String, peer: User) async throws {
        try await send(.react(target: lineId, emoji: emoji), to: peer)
    }

    /// Thu hồi ở cả hai bên. Bản app cũ và file đã lưu ra ngoài thì không thu hồi được.
    public func recall(_ lineId: String, peer: User) async throws {
        try await send(.recall(target: lineId), to: peer)
    }

    /// Ghim cho cả hội thoại, tối đa `maxPins` tin.
    public func pin(_ lineId: String, on: Bool, peer: User) async throws {
        try await send(.pin(target: lineId, on: on), to: peer)
    }

    public func sendSticker(_ sticker: String, to peer: User) async throws {
        guard sticker.count == 1 else { throw APIError("unsupported_content") }
        try await send(.sticker(sticker), to: peer)
    }

    public func edit(_ lineId: String, text: String, peer: User) async throws {
        try await send(.edit(target: lineId, text: text), to: peer)
    }

    public func createPoll(_ question: String, options: [String], in group: User) async throws {
        guard Poll.valid(question, options) else { throw APIError("invalid_poll") }
        try await send(.poll(question: question, options: options), to: group)
    }

    /// Thay toàn bộ lựa chọn của mình; rỗng là bỏ phiếu.
    public func vote(_ choices: [Int], on lineId: String, in group: User) async throws {
        try await send(.vote(target: lineId, choices: choices), to: group)
    }

    private func send(_ content: Content, to peer: User) async throws {
        try await queue.run { [self] in
            if data.chats[peer.id] == nil { data.chats[peer.id] = Chat(peer: peer) }
            try await ensureGroup(peer.id)
            try enqueue(content, peerId: peer.id, id: newId())
            try await flush()
        }
    }

    // MARK: - Chỉ trên máy này

    public func deleteLine(_ lineId: String, peerId: String) async throws {
        try await queue.run { [self] in
            // Tin còn chờ gửi thì không xoá, vì nó vẫn sẽ được gửi đi.
            guard !data.outbox.contains(where: { $0.clientMsgId == lineId }) else { return }
            data.chats[peerId]?.lines.removeAll { $0.id == lineId && $0.kind != .notice }
            data.chats[peerId]?.pins?.removeAll { $0 == lineId }
            try save()
        }
    }

    public func setPinned(_ on: Bool, peerId: String) async throws {
        try await queue.run { [self] in
            data.chats[peerId]?.pinned = on ? true : nil
            try save()
        }
    }

    public func setMuted(_ on: Bool, peerId: String) async throws {
        try await queue.run { [self] in
            data.chats[peerId]?.muted = on ? true : nil
            try save()
        }
    }

    public func setDraft(_ text: String, peerId: String) async throws {
        try await queue.run { [self] in
            let draft = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            guard data.chats[peerId] != nil, data.chats[peerId]?.draft != draft else { return }
            data.chats[peerId]?.draft = draft
            try save()
        }
    }

    public func setLabel(_ label: String?, peerId: String) async throws {
        try await queue.run { [self] in
            data.chats[peerId]?.label = label
            try save()
        }
    }

    /// `nil` là bỏ nhắc.
    public func setReminder(_ date: Date?, lineId: String, peerId: String) async throws {
        try await queue.run { [self] in
            guard let index = data.chats[peerId]?.lines.firstIndex(where: { $0.id == lineId && $0.recalled != true })
            else { return }
            data.chats[peerId]?.lines[index].remindAt = date
            try save()
        }
    }

    private func ensureGroup(_ peerId: String) async throws {
        if data.chats[peerId]?.joined == true { return }
        try await syncLocked()
        if data.chats[peerId]?.joined == true { return }
        if data.chats[peerId]?.left == true { throw APIError("cannot_send") }
        let members = data.chats[peerId]?.members
        // Đã có hội thoại mà chưa vào được thì không tạo nhóm thứ hai.
        if members == nil && data.chats[peerId]?.conversationId != nil { throw APIError("not_joined") }

        var packages = try await claimKeyPackages(me.id)
        if let members {
            // Ai chưa lấy được khoá thì tự vào nhóm sau.
            for member in members where member.id != me.id {
                packages += (try? await claimKeyPackages(member.id)) ?? []
            }
            if packages.isEmpty { throw APIError("not_ready") }
        } else {
            packages += try await claimKeyPackages(peerId)
        }
        let group = groupId(peerId)
        let before = try device.exportState()
        do {
            try? device.discardGroup(conversationId: group)
            let hello = try device.createGroup(conversationId: group, keyPackages: packages)
            let reply = try await transmit(Frame(
                to: peerId, client_msg_id: newId(), kind: "welcome",
                epoch: try device.epoch(conversationId: group),
                ciphertext: hello.message, group_info: hello.groupInfo))
            data.chats[peerId]?.conversationId = reply.conversationId
            data.chats[peerId]?.joined = true
            try save()
        } catch {
            device = try Device.restore(state: before)
            guard (error as? APIError)?.code == "group_exists" else { throw error }
            // Người kia tạo nhóm trước: đồng bộ để dùng nhóm đó.
            try await syncLocked()
            if data.chats[peerId]?.joined != true { throw APIError("not_joined") }
        }
    }

    /// Mã hoá và lưu vào máy trước khi gửi: máy gửi không giải mã lại được tin của mình.
    private func enqueue(_ content: Content, peerId: String, id: String) throws {
        try append(content, peerId: peerId, id: id)
        try save()
    }

    private func append(_ content: Content, peerId: String, id: String) throws {
        let group = groupId(peerId)
        let ciphertext = try device.encrypt(conversationId: group, plaintext: try content.encoded())
        data.outbox.append(Outgoing(
            peerId: peerId, clientMsgId: id,
            epoch: try device.epoch(conversationId: group), ciphertext: ciphertext,
            content: try content.encoded()))
        // Cảm xúc và thu hồi chỉ áp dụng khi server đã nhận.
        if content.isControl { return }
        let sender = isGroup(peerId) ? me.id : nil
        data.chats[peerId]?.lines.append(ChatLine(
            id: id, kind: .mine, text: content.display, date: Date(), file: content.file,
            reply: content.quote, poll: content.poll, sticker: content.isSticker, sender: sender))
    }

    private func flush() async throws {
        var retries = 0
        // Cảm xúc, thu hồi không có dòng riêng để ghi lỗi: báo cho người gọi.
        var rejected: APIError?
        while let item = data.outbox.first {
            let line = data.chats[item.peerId]?.lines.firstIndex { $0.id == item.clientMsgId }
            do {
                let reply = try await transmit(Frame(
                    to: item.peerId, client_msg_id: item.clientMsgId, kind: "application",
                    epoch: item.epoch, ciphertext: item.ciphertext))
                if let line {
                    data.chats[item.peerId]?.lines[line].seq = reply.seq
                } else if let content = item.content {
                    applyControl(Content(decoding: content), from: me.id, peerId: item.peerId)
                }
                data.outbox.removeFirst()
            } catch let error as APIError {
                // Mất mạng hoặc quá nhanh: giữ nguyên bản mã, gửi lại sau.
                if error.code == "offline" || error.code == "too_many_requests" { throw error }
                if error.code == "stale_epoch", retries < 3 {
                    retries += 1
                    // Tin cũ vẫn nằm trong hàng đợi nếu đồng bộ lỗi.
                    try await syncLocked()
                    try reencrypt(item.peerId)
                    continue
                }
                data.outbox.removeFirst()
                if let line { data.chats[item.peerId]?.lines[line].failed = error.code } else { rejected = error }
            }
            retries = 0
            try save()
        }
        if let rejected { throw rejected }
    }

    /// Khoá nhóm đã đổi: mọi tin đang chờ của người này đều cũ. Mã hoá lại cả loạt
    /// với id mới, giữ nguyên thứ tự. Server chưa nhận tin nào trong số này.
    private func reencrypt(_ peerId: String) throws {
        // Chưa vào được nhóm thì để nguyên hàng đợi, lần kết nối sau thử lại.
        guard data.chats[peerId]?.joined == true else { throw APIError("not_joined") }
        let stale = data.outbox.filter { $0.peerId == peerId }
        data.outbox.removeAll { $0.peerId == peerId }
        let contents: [Content] = stale.compactMap { item in
            if let content = item.content { return Content(decoding: content) }
            guard let line = data.chats[peerId]?.lines.first(where: { $0.kind == .mine && $0.id == item.clientMsgId })
            else { return nil }
            return line.file.map(Content.file) ?? .text(line.text)
        }
        let ids = Set(stale.map(\.clientMsgId))
        // Đưa xuống cuối, sau các thông báo vừa đồng bộ về.
        data.chats[peerId]?.lines.removeAll { $0.kind == .mine && ids.contains($0.id) }
        for content in contents { try append(content, peerId: peerId, id: newId()) }
        // Ghi một lần, để tắt app giữa chừng không mất tin nào.
        try save()
    }
}
