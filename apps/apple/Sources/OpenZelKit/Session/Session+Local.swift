import CryptoKit
import Foundation
import OpenZelCore

extension Session {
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
}
