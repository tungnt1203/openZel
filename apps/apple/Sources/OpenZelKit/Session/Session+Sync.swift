import CryptoKit
import Foundation
import OpenZelCore

extension Session {
    func syncLocked() async throws {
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

    func notice(_ peerId: String, _ text: String, seq: Int) {
        // Nhiều tin liền nhau cùng một thông báo thì chỉ hiện một dòng.
        if let last = data.chats[peerId]?.lines.last, last.kind == .notice, last.text == text { return }
        data.chats[peerId]?.lines.append(ChatLine(id: UUID().uuidString, kind: .notice, text: text, seq: seq))
    }

    func pull(_ conversation: RemoteConversation) async throws {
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

    func apply(_ message: RemoteMessage, peerId: String) {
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
    func applyControl(_ content: Content, from sender: String, peerId: String) {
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
    func rejoin(_ peerId: String, _ conversationId: String) async throws {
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
    func reconcile(_ conversation: RemoteConversation) async throws {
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


}
