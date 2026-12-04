import AppKit
import OpenZelKit
import SwiftUI

/// Bong bóng tin nhắn và menu của từng tin.
extension ChatView {
    func bubble(_ line: ChatLine, album: [ChatLine], first: Bool, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if line.kind != .theirs { Spacer(minLength: 40) }
            // Ảnh đại diện chỉ ở tin đầu cụm; các tin sau chừa chỗ cho thẳng hàng.
            if line.kind == .theirs {
                if first {
                    let name = line.sender.map { chat?.name(of: $0) ?? "?" } ?? peer.display_name
                    Avatar(user: User(id: line.sender ?? peer.id, display_name: name), size: 30)
                } else {
                    Color.clear.frame(width: 30, height: 1)
                }
            }
            VStack(alignment: line.kind == .mine ? .trailing : line.kind == .theirs ? .leading : .center, spacing: 2) {
                if first, line.kind == .theirs, let sender = line.sender {
                    Text(chat?.name(of: sender) ?? "Thành viên cũ").font(.caption.bold()).foregroundStyle(.secondary)
                }
                if line.kind == .notice {
                    Text(line.text).font(.caption).foregroundStyle(.secondary)
                } else if album.count > 1 {
                    albumView(album)
                } else {
                    content(line, last: last)
                        .contextMenu { actions(line) }
                    if let reactions = line.reactions {
                        Text(summary(reactions))
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                // Tin chữ đã có giờ trong bong bóng.
                if last, let date = line.date, line.kind != .notice, line.file != nil || line.poll != nil || line.sticker == true {
                    Text(Timeline.time(date))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                status(line)
            }
            if line.kind != .mine { Spacer(minLength: 40) }
        }
    }

    /// Trạng thái gửi, chỉ ghi ở tin cần biết: tin lỗi, tin đang gửi, tin mới nhất của mình.
    @ViewBuilder func status(_ line: ChatLine) -> some View {
        let latest = line.id == chat?.lines.last(where: { $0.kind == .mine && $0.seq != nil })?.id
        let readers = latest && chat?.isGroup == true ? line.seq.flatMap { chat?.readers(of: $0) } ?? [] : []
        if let failed = line.failed {
            HStack(spacing: 6) {
                Label(AppModel.describe(APIError(failed)), systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                // File và bình chọn phải tạo lại từ đầu.
                if line.file == nil && line.poll == nil && chat?.left != true && !readOnly {
                    Button("Gửi lại") { resend(line) }.buttonStyle(.link)
                }
            }
            .font(.caption2)
        } else if line.kind == .mine && line.seq == nil {
            Label("Đang gửi", systemImage: "clock").font(.caption2).foregroundStyle(.secondary)
        } else if line.id == seenLine {
            Label("Đã xem", systemImage: "eye").font(.caption2).foregroundStyle(Theme.accent)
        } else if !readers.isEmpty {
            Label("Đã xem: \(readers.joined(separator: ", "))", systemImage: "eye")
                .font(.caption2).foregroundStyle(Theme.accent)
        } else if latest {
            Label("Đã gửi", systemImage: "checkmark").font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Tin lỗi là tin server đã từ chối hoặc chưa từng gửi, nên gửi lại không bị trùng.
    func resend(_ line: ChatLine) {
        let quoted = line.reply.flatMap { quote in chat?.lines.first { $0.id == quote.id } }
        model.perform {
            try await model.session?.deleteLine(line.id, peerId: peer.id)
            if line.sticker == true {
                try await model.session?.sendSticker(line.text, to: peer)
            } else {
                try await model.session?.send(line.text, to: peer, replyingTo: quoted)
            }
        }
    }

    /// Đầu hội thoại: đang nói chuyện với ai.
    var intro: some View {
        VStack(spacing: 8) {
            Avatar(user: peer, size: 72)
            Text(peer.display_name).font(.title3.bold())
            if let members = chat?.members {
                Text("\(members.count) thành viên").font(.caption).foregroundStyle(.secondary)
            } else if let bio = model.profiles[peer.id]?.bio, !bio.isEmpty {
                Text(bio).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Label("Tin nhắn và file được mã hoá đầu cuối", systemImage: "lock.fill")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.panel, in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    @ViewBuilder func content(_ line: ChatLine, last: Bool) -> some View {
        if let poll = line.poll {
            pollView(line, poll)
        } else if let file = line.file, let seconds = file.voiceSeconds {
            VoiceBubble(model: model, file: file, seconds: seconds)
        } else if let file = line.file {
            FileBubble(model: model, file: file) { viewing = line }
        } else if line.sticker == true {
            Text(line.text).font(.system(size: 72)).accessibilityLabel("Sticker \(line.text)")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let quote = line.reply { quoteView(quote) }
                Text(highlighted(line.text))
                    .font(.system(size: 14))
                    .italic(line.recalled == true)
                    .foregroundStyle(line.recalled == true ? .secondary : .primary)
                    .textSelection(.enabled)
                if last || line.edited == true || line.remindAt != nil, let date = line.date {
                    HStack(spacing: 4) {
                        Text(Timeline.time(date))
                        if line.edited == true { Text("· đã sửa") }
                        if line.remindAt != nil { Image(systemName: "alarm") }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(line.kind == .mine ? Theme.mine : Theme.theirs)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
            .frame(maxWidth: 480, alignment: line.kind == .mine ? .trailing : .leading)
        }
    }

    func albumView(_ album: [ChatLine]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(130), spacing: 4), count: album.count == 4 ? 2 : min(album.count, 3)), spacing: 4) {
            ForEach(album) { line in
                if let file = line.file {
                    Thumbnail(model: model, file: file, size: 130) { viewing = line }
                        .contextMenu { actions(line) }
                }
            }
        }
        .fixedSize()
    }

    func pollView(_ line: ChatLine, _ poll: Poll) -> some View {
        let me = model.session?.me.id ?? ""
        let mine = poll.votes[me] ?? []
        let canVote = line.seq != nil && chat?.left != true
        return VStack(alignment: .leading, spacing: 8) {
            Label(poll.question, systemImage: "chart.bar").bold()
            ForEach(Array(poll.options.enumerated()), id: \.offset) { index, option in
                Button {
                    let choices = mine.contains(index) ? mine.filter { $0 != index } : mine + [index]
                    model.perform { try await model.session?.vote(choices, on: line.id, in: peer) }
                } label: {
                    HStack {
                        Image(systemName: mine.contains(index) ? "checkmark.square.fill" : "square")
                        Text(option)
                        Spacer()
                        Text("\(poll.count(index))").monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canVote)
                .help(poll.votes.filter { $0.value.contains(index) }
                    .map { chat?.name(of: $0.key) ?? "Thành viên cũ" }.sorted().joined(separator: ", "))
            }
            Text("\(poll.votes.count) người đã bình chọn").font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 280)
        .background(Theme.theirs, in: RoundedRectangle(cornerRadius: 10))
    }

    /// Tô đậm các đoạn `@Tên` trong nhóm.
    func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for link in Timeline.links(in: text) {
            guard let range = Range(link.range, in: result) else { continue }
            result[range].link = link.url
            result[range].underlineStyle = .single
        }
        guard let members = chat?.members else { return result }
        let names = [Mentions.everyone] + members.map(\.display_name)
        for found in Mentions.ranges(in: text, names: names) {
            guard let range = Range(found.range, in: result) else { continue }
            result[range].foregroundColor = .blue
            result[range].font = .body.bold()
        }
        return result
    }

    func pin(_ line: ChatLine, _ on: Bool) {
        model.perform { try await model.session?.pin(line.id, on: on, peer: peer) }
    }

    func quoteView(_ quote: Quote) -> some View {
        // Ưu tiên tin gốc trên máy: phần trích do người gửi khai có thể không đúng.
        let original = chat?.lines.first { $0.id == quote.id && $0.kind != .notice }
        let mine = original.map { $0.kind == .mine } ?? (quote.from == model.session?.me.id)
        return HStack(spacing: 6) {
            Rectangle().fill(.blue).frame(width: 3)
            VStack(alignment: .leading) {
                Text(mine ? "Bạn" : chat?.isGroup == true
                    ? chat?.name(of: original?.sender ?? quote.from) ?? "Thành viên cũ" : peer.display_name)
                    .font(.caption.bold())
                Text(original?.text ?? quote.text).font(.caption).lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func summary(_ reactions: [String: String]) -> String {
        let emojis = Set(reactions.values).sorted().joined()
        return reactions.count > 1 ? "\(emojis) \(reactions.count)" : emojis
    }

    @ViewBuilder func actions(_ line: ChatLine) -> some View {
        let sent = line.seq != nil && line.recalled != true && chat?.left != true
        if sent {
            Button("Trả lời") {
                replyingId = line.id
                typingFocused = true
            }
            // Thả cảm xúc cũng là gửi tin, nên chưa chấp nhận thì không cho.
            if chat?.pending == false && !isBlocked {
                let current = line.reactions?[model.session?.me.id ?? ""]
                Menu("Thả cảm xúc") {
                    ForEach(["👍", "❤️", "😆", "😮", "😢", "😡"], id: \.self) { emoji in
                        Button(current == emoji ? "\(emoji)  ✓" : emoji) { react(emoji, line) }
                    }
                    if current != nil { Button("Bỏ cảm xúc") { react("", line) } }
                }
            }
            if chat?.pending == false && !isBlocked {
                let pinned = chat?.pins?.contains(line.id) == true
                Button(pinned ? "Bỏ ghim tin" : "Ghim tin") { pin(line, !pinned) }
            }
            // Bình chọn chuyển tiếp thì mất các lựa chọn nên không cho.
            if line.poll == nil { Button("Chuyển tiếp…") { forwarding = line } }
        }
        if line.file == nil && line.recalled != true {
            Button("Sao chép") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            }
        }
        if sent && line.kind == .mine && line.file == nil && line.poll == nil && line.sticker != true && chat?.pending == false && !isBlocked {
            Button("Sửa tin") { startEditing(line) }
        }
        if line.seq != nil && line.recalled != true {
            if line.remindAt != nil {
                Button("Bỏ nhắc hẹn") { remind(nil, line) }
            } else {
                Menu("Nhắc tôi") {
                    Button("Sau 15 phút") { remind(Date().addingTimeInterval(15 * 60), line) }
                    Button("Sau 1 giờ") { remind(Date().addingTimeInterval(3600), line) }
                    Button("8 giờ sáng mai") {
                        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                        remind(Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow), line)
                    }
                }
            }
        }
        if sent && line.kind == .mine {
            Button("Thu hồi", role: .destructive) {
                guard confirmed("Thu hồi tin này?", "Tin bị gỡ ở cả hai phía.", action: "Thu hồi") else { return }
                model.perform { try await model.session?.recall(line.id, peer: peer) }
            }
        }
        if line.seq != nil || line.failed != nil {
            Button("Xoá ở máy này", role: .destructive) {
                guard confirmed("Xoá tin ở máy này?", "Người khác vẫn còn tin này.", action: "Xoá") else { return }
                model.perform { try await model.session?.deleteLine(line.id, peerId: peer.id) }
            }
        }
    }

    func remind(_ date: Date?, _ line: ChatLine) {
        model.perform { try await model.session?.setReminder(date, lineId: line.id, peerId: peer.id) }
    }

    func react(_ emoji: String, _ line: ChatLine) {
        model.perform { try await model.session?.react(emoji, to: line.id, peer: peer) }
    }

    var seenLine: String? {
        guard let read = chat?.peerReadSeq else { return nil }
        return chat?.lines.last { $0.kind == .mine && ($0.seq ?? .max) <= read }?.id
    }
}
