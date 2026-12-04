import OpenZelKit
import SwiftUI

/// Cột thông tin bên phải khung chat.
struct InfoPanel: View {
    let model: AppModel
    let peer: User
    let openMedia: () -> Void
    let openMembers: () -> Void
    let openProfile: () -> Void
    let openNumber: () -> Void

    private var chat: Chat? { model.chats.first { $0.id == peer.id } }

    var body: some View {
        let photos = (chat?.lines ?? []).filter { $0.file?.isImage == true && $0.seq != nil }.suffix(6).reversed()
        VStack(spacing: 0) {
        Text("Thông tin hội thoại").font(.headline).frame(height: 68)
        Divider()
        ScrollView {
            VStack(spacing: 0) {
                Avatar(user: peer, size: 64).padding(.top, 16)
                Text(peer.display_name).font(.title3.bold()).multilineTextAlignment(.center).padding(8)
                if let chat {
                    HStack(spacing: 24) {
                        toggle(chat.muted == true ? "bell.slash.fill" : "bell", chat.muted == true ? "Bật báo" : "Tắt báo") {
                            try await model.session?.setMuted(chat.muted != true, peerId: chat.id)
                        }
                        toggle(chat.pinned == true ? "pin.fill" : "pin", chat.pinned == true ? "Bỏ ghim" : "Ghim") {
                            try await model.session?.setPinned(chat.pinned != true, peerId: chat.id)
                        }
                    }
                    .padding(.bottom, 14)
                }
                Divider()
                if chat?.isGroup == true {
                    if chat?.left != true {
                        row("person.2", "Thành viên (\(chat?.members?.count ?? 0))", openMembers)
                    }
                } else {
                    row("person.crop.circle", "Hồ sơ", openProfile)
                    if chat?.safetyNumber != nil { row("checkmark.shield", "Mã an toàn", openNumber) }
                }
                row("photo.on.rectangle", "Ảnh & file", openMedia)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(76)), count: 3)) {
                    ForEach(Array(photos)) { line in
                        if let file = line.file { Thumbnail(model: model, file: file, size: 76, open: openMedia) }
                    }
                }
                .padding(.bottom, 12)
                if chat?.isGroup != true {
                    Divider()
                    if model.friends.friends.contains(where: { $0.id == peer.id }) {
                        danger("person.badge.minus", "Huỷ kết bạn") { try await $0.removeFriend(peer.id) }
                    }
                    if !model.blocked.contains(where: { $0.id == peer.id }) {
                        danger("hand.raised", "Chặn") { try await $0.block(peer.id) }
                    }
                }
            }
        }
        }
        .frame(width: 270)
        .background(Theme.panel)
    }

    private func danger(_ icon: String, _ title: String, _ work: @escaping (Session) async throws -> Void) -> some View {
        SidebarRow(selected: false, action: {
            model.perform {
                guard let session = model.session else { return }
                try await work(session)
                try await session.sync()
                try await model.refresh()
            }
        }) {
            Label(title, systemImage: icon).foregroundStyle(.red)
        }
    }

    private func toggle(_ icon: String, _ title: String, _ work: @escaping () async throws -> Void) -> some View {
        VStack(spacing: 4) {
            IconButton(icon: icon, title: title) { model.perform(work) }
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        SidebarRow(selected: false, action: action) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct Thumbnail: View {
    let model: AppModel
    let file: FileRef
    let size: CGFloat
    let open: () -> Void
    @State private var image: NSImage?

    var body: some View {
        Button(action: open) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFill() } else { Theme.field }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.name)
        .task(id: file.id) {
            guard let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }
}

struct StickerPicker: View {
    let pick: (String) -> Void
    private let stickers = "🐶 🐱 🐻 🐼 🐸 🐵 🦊 🐰 🥰 🤩 😭 🤯 🥱 🤗 🫡 🫶 🎉 🎁 🌈 🌻 🍀 🍕 🧋 🚀"
        .split(separator: " ").map(String.init)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(56)), count: 6), spacing: 6) {
            ForEach(stickers, id: \.self) { sticker in
                Button { pick(sticker) } label: { Text(sticker).font(.system(size: 40)) }
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
    }
}

/// Xem ảnh lớn, chuyển qua lại giữa các ảnh của hội thoại.
struct ImageViewer: View {
    let model: AppModel
    let chatId: String
    @State var lineId: String
    @State private var image: NSImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let photos = (model.chats.first { $0.id == chatId }?.lines ?? [])
            .filter { $0.file?.isImage == true && $0.seq != nil }
        let index = photos.firstIndex { $0.id == lineId }
        let file = index.flatMap { photos[$0].file }
        VStack(spacing: 10) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                IconButton(icon: "chevron.left", title: "Ảnh trước") { if let index { lineId = photos[index - 1].id } }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled((index ?? 0) == 0)
                Text(index.map { "\($0 + 1)/\(photos.count)" } ?? "Ảnh không còn").monospacedDigit()
                IconButton(icon: "chevron.right", title: "Ảnh sau") { if let index { lineId = photos[index + 1].id } }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index.map { $0 + 1 >= photos.count } ?? true)
                Spacer()
                if let file { Button("Lưu…") { model.save(file) } }
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 720, height: 540)
        .task(id: file?.id) {
            image = nil
            guard let file, let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }
}

struct EmojiPicker: View {
    let pick: (String) -> Void
    private let emojis = "😀 😁 😂 🤣 😊 😍 😘 😜 🤔 😎 🥳 😴 😢 😭 😡 😱 🥰 😅 🙄 😇 👍 👎 👏 🙏 💪 👌 ✌️ 🤝 ❤️ 💔 🔥 🎉 🌹 🎂 ☕️ 🍜 ⭐️ ✅ ❓ 💯"
        .split(separator: " ").map(String.init)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32)), count: 8), spacing: 4) {
            ForEach(emojis, id: \.self) { emoji in
                Button { pick(emoji) } label: { Text(emoji).font(.title2) }
                    .buttonStyle(.plain)
            }
        }
        .padding(10)
    }
}
