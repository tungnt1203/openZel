import CryptoKit
import Foundation
import OpenZelCore

extension Session {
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
    func bringIn(_ userId: String, to groupId: String) async {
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

    func invite(_ userId: String, to chatId: String) async throws {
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

    /// Ảnh được cắt vuông, thu nhỏ và ghi lại. `nil` là xoá ảnh. Không mã hoá đầu cuối.
    public func setGroupAvatar(_ contents: Data?, groupId: String) async throws {
        let path = "/v1/groups/\(groupId)/avatar"
        if let contents {
            _ = try await api.raw("PUT", path, body: try Files.avatar(contents))
        } else {
            _ = try await api.request("DELETE", path)
        }
        try await sync()
    }

    public func groupAvatar(_ groupId: String) async throws -> Data {
        // Id đến từ server, vẫn chỉ nhận đúng dạng UUID trước khi ghép vào đường dẫn.
        guard UUID(uuidString: groupId) != nil else { throw APIError("not_found") }
        return try await api.raw("GET", "/v1/groups/\(groupId)/avatar")
    }

    func isGroup(_ chatId: String) -> Bool { data.chats[chatId]?.isGroup == true }

    func remoteConversation(_ group: RemoteGroup) -> RemoteConversation {
        RemoteConversation(
            id: group.id, peer: User(id: group.id, display_name: group.name), last_seq: group.last_seq,
            pending: false, device_keys: group.device_keys)
    }

    /// Cập nhật tên, thành viên của các nhóm, và đánh dấu nhóm mình không còn ở trong.
    func syncGroups() async throws -> [RemoteConversation] {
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
            chat.avatar = group.avatar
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
}
