import AppKit
import OpenZelKit
import SwiftUI

/// Đầu khung chat, thanh tìm kiếm, tin ghim và mã an toàn.
extension ChatView {
    var header: some View {
        HStack(spacing: 10) {
            Avatar(user: peer, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(peer.display_name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if chat?.isGroup != true { friendButtons.buttonStyle(.bordered) }
            if chat?.isGroup == true, chat?.left != true {
                IconButton(icon: "person.2", title: "Thành viên") { showingGroup = true }
            }
            IconButton(icon: "magnifyingglass", title: "Tìm trong hội thoại", active: searching) {
                (searching, search) = (!searching, "")
            }
            IconButton(icon: "photo.on.rectangle", title: "Ảnh & file") { showingMedia = true }
            IconButton(icon: "sidebar.right", title: "Thông tin hội thoại", active: showingInfo) { showingInfo.toggle() }
        }
        .padding(.horizontal, 14)
        .frame(height: 68)
    }

    var subtitle: String {
        if chat?.isGroup == true { return "\(chat?.members?.count ?? 0) thành viên" }
        return model.profiles[peer.id].flatMap(presence) ?? "Tin nhắn mã hoá đầu cuối"
    }

    func openProfile() {
        showingProfile = true
        model.perform { try await model.loadProfiles() }
    }

    @ViewBuilder var safetySheet: some View {
        if let number = chat?.safetyNumber {
            VStack(spacing: 16) {
                Text("Mã an toàn với \(peer.display_name)").font(.headline)
                Text(number)
                    .font(.system(.title3, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Text("So mã này trực tiếp hoặc qua cuộc gọi. Hai bên giống nhau thì không ai chen giữa.")
                    .font(.caption).foregroundStyle(.secondary)
                if chat?.verifiedNumber == number { Label("Đã so khớp", systemImage: "checkmark.shield") }
                HStack {
                    Button("Đóng") { showingNumber = false }
                    Button("Mã khớp nhau") {
                        showingNumber = false
                        act { try await $0.markVerified(peer.id, number: number) }
                    }
                }
            }
            .padding(24)
            .frame(width: 420)
        }
    }

    @ViewBuilder var friendButtons: some View {
        if isBlocked {
            Button("Bỏ chặn") { act { try await $0.unblock(peer.id) } }
        } else if !model.friends.friends.contains(where: { $0.id == peer.id }) {
            if model.friends.incoming.contains(where: { $0.id == peer.id }) {
                Button("Chấp nhận kết bạn") { act { try await $0.addFriend(peer.id) } }
                Button("Từ chối") { act { try await $0.removeFriend(peer.id) } }
            } else if model.friends.outgoing.contains(where: { $0.id == peer.id }) {
                Button("Rút lời mời") { act { try await $0.removeFriend(peer.id) } }
            } else {
                Button("Kết bạn") { act { try await $0.addFriend(peer.id) } }
            }
        }
    }

    func jump(to line: ChatLine, _ proxy: ScrollViewProxy) {
        // Tin cũ có thể chưa được nạp vào khung.
        if let chat, let index = chat.lines.firstIndex(of: line) {
            shown = max(shown, chat.lines.count - index)
        }
        // Ảnh gộp thì cuộn tới hàng chứa nó.
        let rows = Timeline.albums(Array((chat?.lines ?? []).suffix(shown)))
        let row = rows.first { $0.contains { $0.id == line.id } }?.first?.id
        DispatchQueue.main.async { proxy.scrollTo(row, anchor: .center) }
    }

    func searchBar(_ proxy: ScrollViewProxy) -> some View {
        // Mới nhất đứng đầu.
        let found = search.isEmpty ? [] : Array((chat?.matches(search) ?? []).reversed())
        func go(_ index: Int) {
            guard !found.isEmpty else { return }
            match = (index + found.count) % found.count
            jump(to: found[match], proxy)
        }
        return HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Tìm trong hội thoại", text: $search)
                .textFieldStyle(.plain)
                .onSubmit { go(match + 1) }
                .onChange(of: search) {
                    match = 0
                    if let first = chat?.matches(search).last, !search.isEmpty { jump(to: first, proxy) }
                }
            if !search.isEmpty {
                Text(found.isEmpty ? "Không thấy" : "\(min(match, found.count - 1) + 1)/\(found.count)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            IconButton(icon: "chevron.up", title: "Tin cũ hơn") { go(match + 1) }
            IconButton(icon: "chevron.down", title: "Tin mới hơn") { go(match - 1) }
            IconButton(icon: "xmark", title: "Đóng tìm kiếm") { (searching, search) = (false, "") }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    func pinBar(_ chat: Chat, _ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 4) {
            ForEach(chat.pinnedLines.reversed()) { line in
                HStack {
                    Image(systemName: "pin.fill").foregroundStyle(.orange)
                    Button { jump(to: line, proxy) } label: {
                        Text(line.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if chat.left != true && !chat.pending {
                        Button { pin(line, false) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .help("Bỏ ghim")
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.quaternary)
    }
}
