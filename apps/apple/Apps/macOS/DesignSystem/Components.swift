import AppKit
import OpenZelKit
import SwiftUI

struct SidebarRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Theme.selected : hovering ? Theme.hover : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}


/// Chữ cái đầu của tên trên nền màu, giữ nguyên màu cho mỗi người.
struct Avatar: View {
    let user: User
    let size: CGFloat
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        picture.overlay(alignment: .bottomTrailing) {
            // Chấm xanh: bạn bè đang hoạt động. Mình thì cột bên đã có chấm riêng.
            if size >= 30, user.id != model?.session?.me.id, model?.profiles[user.id]?.online == true {
                Circle().fill(.green)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
            }
        }
    }

    @ViewBuilder private var picture: some View {
        if let image = model?.avatars[user.id] {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else if model?.chats.contains(where: { $0.id == user.id && $0.isGroup }) == true {
            Image(systemName: "person.2.fill")
                .font(.system(size: size * 0.4))
                .foregroundStyle(Theme.accent)
                .frame(width: size, height: size)
                .background(Theme.selected, in: Circle())
                .overlay(Circle().stroke(Theme.accent.opacity(0.25)))
        } else {
            initial
        }
    }

    private var initial: some View {
        let colors: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .brown]
        let index = user.id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count
        // Tên người Việt: tên gọi nằm cuối.
        return Text(user.display_name.split(separator: " ").last?.prefix(1).uppercased() ?? "?")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(colors[index], in: Circle())
    }
}


/// Ảnh đại diện có nút máy ảnh để đổi hoặc xoá.
struct EditableAvatar: View {
    let user: User
    let size: CGFloat
    let hasPicture: Bool
    /// `nil` là xoá ảnh.
    let change: (URL?) -> Void
    @State private var picking = false

    var body: some View {
        Avatar(user: user, size: size)
            .overlay(alignment: .bottomTrailing) {
                Menu {
                    Button("Chọn ảnh…") { picking = true }
                    if hasPicture { Button("Xoá ảnh", role: .destructive) { change(nil) } }
                } label: {
                    Image(systemName: "camera.fill").font(.system(size: 11))
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .fixedSize()
                .accessibilityLabel("Đổi ảnh đại diện")
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { change(url) }
            }
    }
}


struct VoiceBubble: View {
    let model: AppModel
    let file: FileRef
    let seconds: Int
    @State private var player = VoicePlayer()

    var body: some View {
        Button {
            model.perform {
                if player.playing { return player.stop() }
                guard let data = try await model.session?.fileData(file) else { return }
                try player.toggle(data)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: player.playing ? "stop.circle.fill" : "play.circle.fill").font(.title2)
                Image(systemName: "waveform")
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.mine, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tin nhắn thoại \(seconds) giây")
        .onDisappear { player.stop() }
    }
}

/// Ảnh hiện luôn; file khác chỉ lưu khi người dùng bấm, không tự mở.
struct FileBubble: View {
    let model: AppModel
    let file: FileRef
    /// Bấm vào ảnh để xem lớn.
    var open: (() -> Void)?
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 260)
                    .onTapGesture { open?() }
                    .accessibilityAddTraits(open == nil ? [] : .isButton)
            }
            HStack {
                Image(systemName: file.isImage ? "photo" : "doc")
                VStack(alignment: .leading) {
                    Text(file.name).lineLimit(1)
                    Text(Int64(file.size), format: .byteCount(style: .file))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Button("Lưu…", action: save)
            }
        }
        .padding(10)
        .background(Theme.theirs, in: RoundedRectangle(cornerRadius: 10))
        .task(id: file.id) {
            guard file.isImage, let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }

    private func save() { model.save(file) }
}
