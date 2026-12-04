import CryptoKit
import Foundation
import OpenZelCore

extension Session {
    // MARK: - File

    /// Bản mã của file được giữ lại trên máy; khoá nằm trong database đã mã hoá.
    func cachePath(_ id: String) throws -> URL {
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

    func newId() -> String { UUID().uuidString.lowercased() }

    func transmit(_ frame: Frame) async throws -> Pending.Reply {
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

    func send(_ content: Content, to peer: User) async throws {
        try await queue.run { [self] in
            if data.chats[peer.id] == nil { data.chats[peer.id] = Chat(peer: peer) }
            try await ensureGroup(peer.id)
            try enqueue(content, peerId: peer.id, id: newId())
            try await flush()
        }
    }

    func ensureGroup(_ peerId: String) async throws {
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
    func enqueue(_ content: Content, peerId: String, id: String) throws {
        try append(content, peerId: peerId, id: id)
        try save()
    }

    func append(_ content: Content, peerId: String, id: String) throws {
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

    func flush() async throws {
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
    func reencrypt(_ peerId: String) throws {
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
