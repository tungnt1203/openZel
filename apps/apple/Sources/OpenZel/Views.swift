import AppKit
import OpenZelKit
import SwiftUI

struct LoginView: View {
    @Bindable var model: AppModel
    @State private var registering = false
    @State private var phone = ""
    @State private var password = ""
    @State private var name = ""

    var body: some View {
        Form {
            TextField("Số điện thoại", text: $phone)
            SecureField("Mật khẩu", text: $password)
            if registering { TextField("Tên hiển thị", text: $name) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.atDeviceLimit {
                Button("Gỡ thiết bị cũ nhất và đăng nhập") {
                    model.login(phone: phone, password: password, name: nil, replaceOldest: true)
                }
            }
            HStack {
                Button(registering ? "Đã có tài khoản" : "Tạo tài khoản") { registering.toggle() }
                    .buttonStyle(.link)
                Spacer()
                Button(registering ? "Đăng ký" : "Đăng nhập") {
                    model.login(phone: phone, password: password, name: registering ? name : nil)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || phone.isEmpty || password.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 380)
    }
}

struct MainView: View {
    @Bindable var model: AppModel
    @State private var phone = ""
    @State private var query = ""
    @State private var showingDevices = false
    @State private var creatingGroup = false

    private var found: [Chat] {
        query.isEmpty ? model.chats : model.chats.filter {
            Chat.contains($0.peer.display_name, query) || !$0.matches(query).isEmpty
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selected) {
                Button { creatingGroup = true } label: { Label("Tạo nhóm", systemImage: "person.3") }
                    .buttonStyle(.plain)
                Section("Tìm theo số điện thoại") {
                    TextField("Số điện thoại", text: $phone, prompt: Text("Nhập số rồi Enter"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            model.perform { model.selected = try await model.session?.find(phone: phone) }
                        }
                }
                chatSection("Tin nhắn", found.filter { !$0.pending })
                chatSection("Tin nhắn chờ", found.filter(\.pending))
                userSection("Lời mời kết bạn", model.friends.incoming)
                userSection("Bạn bè", model.friends.friends)
                userSection("Đã mời", model.friends.outgoing)
                userSection("Đã chặn", model.blocked)
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Tìm trong tin nhắn")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
                    HStack {
                        Circle().fill(model.online ? .green : .gray).frame(width: 8, height: 8)
                        Text(model.session?.me.display_name ?? "")
                        Spacer()
                        Button("Thiết bị") { showingDevices = true }
                        Button("Đăng xuất") { model.logout() }
                    }
                }
                .padding(8)
            }
            .sheet(isPresented: $showingDevices) { devicesSheet }
            .sheet(isPresented: $creatingGroup) { NewGroupSheet(model: model) }
        } detail: {
            if let peer = model.selected {
                // Tên nhóm đổi được: lấy bản mới nhất.
                ChatView(model: model, peer: model.chats.first { $0.id == peer.id }?.peer ?? peer).id(peer.id)
            } else {
                Text("Chọn một người để nhắn tin").foregroundStyle(.secondary)
            }
        }
    }

    private var devicesSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Thiết bị đã đăng nhập").font(.headline)
            ForEach(model.devices) { device in
                HStack {
                    Text(device.name.isEmpty ? "Thiết bị không tên" : device.name)
                    Spacer()
                    if device.current {
                        Text("Máy này").foregroundStyle(.secondary)
                    } else {
                        Button("Gỡ", role: .destructive) {
                            model.perform {
                                try await model.session?.removeDevice(device.id)
                                try await model.refresh()
                            }
                        }
                    }
                }
            }
            Toggle("Cho người khác biết khi tôi đã xem", isOn: $model.sendsReadReceipts)
            Button("Đóng") { showingDevices = false }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 380)
    }

    @ViewBuilder private func chatSection(_ title: String, _ chats: [Chat]) -> some View {
        if !chats.isEmpty {
            Section(title) {
                ForEach(chats) { chat in
                    HStack {
                        Avatar(user: chat.peer, size: 34)
                        VStack(alignment: .leading) {
                            Text(chat.peer.display_name).bold(chat.unread != nil)
                            // Khi đang tìm thì hiện tin khớp mới nhất.
                            Text((query.isEmpty ? chat.lastMessage : chat.matches(query).last)?.text ?? "Chưa có tin nhắn")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if chat.muted == true { Image(systemName: "bell.slash").foregroundStyle(.secondary) }
                        if chat.pinned == true { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
                        if let unread = chat.unread {
                            Text("\(unread)")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(chat.muted == true ? Color.gray : Color.red, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                    .tag(chat.peer)
                    .contextMenu {
                        Button(chat.pinned == true ? "Bỏ ghim" : "Ghim hội thoại") {
                            model.perform { try await model.session?.setPinned(chat.pinned != true, peerId: chat.id) }
                        }
                        Button(chat.muted == true ? "Bật thông báo" : "Tắt thông báo") {
                            model.perform { try await model.session?.setMuted(chat.muted != true, peerId: chat.id) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func userSection(_ title: String, _ users: [User]) -> some View {
        if !users.isEmpty {
            // Không gắn tag trùng với mục chat: mỗi dòng tự chọn bằng nút.
            Section(title) {
                ForEach(users) { user in
                    Button { model.selected = user } label: {
                        HStack {
                            Avatar(user: user, size: 24)
                            Text(user.display_name)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct ChatView: View {
    @Bindable var model: AppModel
    let peer: User
    @State private var draft = ""
    @State private var showingNumber = false
    @State private var shown = 50
    @State private var pickingFile = false
    @State private var replyingId: String?
    @State private var forwarding: ChatLine?
    @State private var showingGroup = false
    @FocusState private var typingFocused: Bool
    @Environment(\.controlActiveState) private var windowState

    private var chat: Chat? { model.chats.first { $0.id == peer.id } }
    /// Tin đang trả lời; bị thu hồi hay xoá thì thôi.
    private var replying: ChatLine? {
        chat?.lines.first { $0.id == replyingId && $0.kind != .notice && $0.recalled != true }
    }
    private var isBlocked: Bool { model.blocked.contains { $0.id == peer.id } }

    var body: some View {
        VStack(spacing: 0) {
            if chat?.pending == true {
                HStack {
                    Text("Người này đang ở mục tin nhắn chờ")
                    Spacer()
                    Button("Chấp nhận") { act { try await $0.accept(peer.id) } }
                    Button("Chặn", role: .destructive) { act { try await $0.block(peer.id) } }
                }
                .padding(8)
                .background(.quaternary)
            }
            if chat?.keyChanged == true {
                HStack {
                    Label("Thiết bị hoặc khoá bảo mật đã thay đổi từ lần bạn so khớp", systemImage: "exclamationmark.shield")
                    Spacer()
                    Button("Xem mã an toàn") { showingNumber = true }
                }
                .padding(8)
                .background(Color.orange.opacity(0.25))
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    if (chat?.lines.count ?? 0) > shown {
                        Button("Xem tin cũ hơn") { shown += 50 }.buttonStyle(.link)
                    }
                    ForEach(Array((chat?.lines ?? []).suffix(shown))) { line in bubble(line) }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            if model.typing[peer.id] != nil {
                Text("\(peer.display_name) đang gõ…")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            if model.uploading > 0 {
                ProgressView("Đang tải file lên…").controlSize(.small).padding(.horizontal, 12)
            }
            if let replying {
                HStack {
                    Image(systemName: "arrowshape.turn.up.left")
                    VStack(alignment: .leading) {
                        Text("Trả lời \(replying.kind == .mine ? "chính bạn" : replying.sender.flatMap { chat?.name(of: $0) } ?? peer.display_name)").font(.caption.bold())
                        Text(replying.text).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Button { replyingId = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
            if chat?.left == true {
                Text("Bạn không còn trong nhóm này").foregroundStyle(.secondary).padding(8)
            }
            HStack {
                Button { pickingFile = true } label: { Image(systemName: "paperclip") }
                    .help("Gửi ảnh hoặc file")
                TextField("Nhắn tin", text: $draft)
                    .focused($typingFocused)
                    .onSubmit(send)
                    .onChange(of: draft) {
                        if !draft.isEmpty, chat?.pending == false, chat?.isGroup == false { model.userIsTyping(to: peer.id) }
                    }
                Button("Gửi", action: send).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(8)
            .disabled(chat?.left == true)
        }
        .navigationTitle(peer.display_name)
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { model.sendFile(url, to: peer) }
        }
        // Chỉ tính là đã đọc khi cửa sổ đang được dùng.
        .onChange(of: chat?.unread, initial: true) { markRead() }
        .onChange(of: windowState) { markRead() }
        .toolbar {
            if chat?.isGroup == true {
                if chat?.left != true { Button("Thành viên") { showingGroup = true } }
            } else {
                if chat?.safetyNumber != nil {
                    Button("Mã an toàn") { showingNumber = true }
                }
                friendButtons
            }
        }
        .sheet(isPresented: $showingNumber) { safetySheet }
        .sheet(isPresented: $showingGroup) { GroupSheet(model: model, groupId: peer.id) }
        .sheet(item: $forwarding) { ForwardSheet(model: model, line: $0) }
    }

    @ViewBuilder private var safetySheet: some View {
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

    @ViewBuilder private var friendButtons: some View {
        if isBlocked {
            Button("Bỏ chặn") { act { try await $0.unblock(peer.id) } }
        } else {
            if model.friends.friends.contains(where: { $0.id == peer.id }) {
                Button("Huỷ kết bạn") { act { try await $0.removeFriend(peer.id) } }
            } else if model.friends.incoming.contains(where: { $0.id == peer.id }) {
                Button("Chấp nhận kết bạn") { act { try await $0.addFriend(peer.id) } }
                Button("Từ chối") { act { try await $0.removeFriend(peer.id) } }
            } else if model.friends.outgoing.contains(where: { $0.id == peer.id }) {
                Button("Rút lời mời") { act { try await $0.removeFriend(peer.id) } }
            } else {
                Button("Kết bạn") { act { try await $0.addFriend(peer.id) } }
            }
            Button("Chặn") { act { try await $0.block(peer.id) } }
        }
    }

    private func bubble(_ line: ChatLine) -> some View {
        HStack {
            if line.kind != .theirs { Spacer(minLength: 40) }
            VStack(alignment: .trailing, spacing: 2) {
                if line.kind == .theirs, let sender = line.sender {
                    Text(chat?.name(of: sender) ?? "Thành viên cũ").font(.caption.bold()).foregroundStyle(.secondary)
                }
                if line.kind == .notice {
                    Text(line.text).font(.caption).foregroundStyle(.secondary)
                } else {
                    content(line)
                        .contextMenu { actions(line) }
                    if let reactions = line.reactions {
                        Text(summary(reactions))
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                if let date = line.date, line.kind != .notice {
                    Text(date, format: Calendar.current.isDateInToday(date)
                        ? .dateTime.hour().minute()
                        : .dateTime.day().month().hour().minute())
                        .font(.caption2).foregroundStyle(.secondary)
                }
                // Chỉ ghi ở tin mới nhất đã được xem.
                if line.id == seenLine {
                    Text("Đã xem").font(.caption2).foregroundStyle(.secondary)
                }
                if let failed = line.failed {
                    Text(AppModel.describe(APIError(failed))).font(.caption2).foregroundStyle(.red)
                } else if line.kind == .mine && line.seq == nil {
                    Text("Đang gửi").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if line.kind != .mine { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder private func content(_ line: ChatLine) -> some View {
        if let file = line.file {
            FileBubble(model: model, file: file)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let quote = line.reply { quoteView(quote) }
                Text(line.text)
                    .italic(line.recalled == true)
                    .foregroundStyle(line.recalled == true ? .secondary : .primary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(line.kind == .mine ? Color.blue.opacity(0.22) : Color.gray.opacity(0.2))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func quoteView(_ quote: Quote) -> some View {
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

    private func summary(_ reactions: [String: String]) -> String {
        let emojis = Set(reactions.values).sorted().joined()
        return reactions.count > 1 ? "\(emojis) \(reactions.count)" : emojis
    }

    @ViewBuilder private func actions(_ line: ChatLine) -> some View {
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
            Button("Chuyển tiếp…") { forwarding = line }
        }
        if line.file == nil && line.recalled != true {
            Button("Sao chép") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            }
        }
        if sent && line.kind == .mine {
            Button("Thu hồi", role: .destructive) {
                model.perform { try await model.session?.recall(line.id, peer: peer) }
            }
        }
        if line.seq != nil || line.failed != nil {
            Button("Xoá ở máy này", role: .destructive) {
                model.perform { try await model.session?.deleteLine(line.id, peerId: peer.id) }
            }
        }
    }

    private func react(_ emoji: String, _ line: ChatLine) {
        model.perform { try await model.session?.react(emoji, to: line.id, peer: peer) }
    }

    private var seenLine: String? {
        guard let read = chat?.peerReadSeq else { return nil }
        return chat?.lines.last { $0.kind == .mine && ($0.seq ?? .max) <= read }?.id
    }

    private func markRead() {
        guard windowState != .inactive, chat?.unread != nil else { return }
        model.perform { try await model.session?.markRead(peer.id) }
    }

    private func act(_ work: @escaping (Session) async throws -> Void) {
        model.perform {
            guard let session = model.session else { return }
            try await work(session)
            try await session.sync()
            try await model.refresh()
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 4000 else { model.error = "Tin dài quá 4000 ký tự"; return }
        draft = ""
        let quoted = replying
        replyingId = nil
        model.perform { try await model.session?.send(text, to: peer, replyingTo: quoted) }
    }
}

struct NewGroupSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tạo nhóm").font(.headline)
            TextField("Tên nhóm", text: $name)
            if model.friends.friends.isEmpty {
                Text("Cần có bạn bè để tạo nhóm").foregroundStyle(.secondary)
            }
            List(model.friends.friends) { user in
                Toggle(isOn: Binding(
                    get: { chosen.contains(user.id) },
                    set: { if $0 { chosen.insert(user.id) } else { chosen.remove(user.id) } })) {
                    HStack {
                        Avatar(user: user, size: 24)
                        Text(user.display_name)
                    }
                }
            }
            .frame(height: 240)
            HStack {
                Spacer()
                Button("Huỷ") { dismiss() }
                Button("Tạo") {
                    let (name, members) = (name, Array(chosen))
                    model.perform { model.selected = try await model.session?.createGroup(name: name, members: members) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// Danh sách thành viên; quản trị đổi tên, thêm và xoá người.
struct GroupSheet: View {
    @Bindable var model: AppModel
    let groupId: String
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var chat: Chat? { model.chats.first { $0.id == groupId } }

    var body: some View {
        let members = chat?.members ?? []
        let me = model.session?.me.id ?? ""
        let admin = members.contains { $0.id == me && $0.admin }
        let others = model.friends.friends.filter { friend in !members.contains { $0.id == friend.id } }
        VStack(alignment: .leading, spacing: 12) {
            Text("\(chat?.peer.display_name ?? "") (\(members.count) người)").font(.headline)
            if admin {
                HStack {
                    TextField("Tên mới", text: $name)
                    Button("Đổi tên") { act { try await $0.renameGroup(groupId, to: name) } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            List(members) { member in
                HStack {
                    Avatar(user: User(id: member.id, display_name: member.display_name), size: 24)
                    Text(member.id == me ? "\(member.display_name) (bạn)" : member.display_name)
                    if member.admin { Text("Quản trị").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if admin && member.id != me {
                        Button("Xoá", role: .destructive) { act { try await $0.removeMember(member.id, from: groupId) } }
                    }
                }
            }
            .frame(height: 220)
            HStack {
                if admin && !others.isEmpty {
                    Menu("Thêm bạn bè") {
                        ForEach(others) { user in
                            Button(user.display_name) { act { try await $0.addMember(user.id, to: groupId) } }
                        }
                    }
                    .fixedSize()
                }
                Button("Rời nhóm", role: .destructive) {
                    act { try await $0.removeMember(me, from: groupId) }
                    dismiss()
                }
                Spacer()
                Button("Đóng") { dismiss() }
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func act(_ work: @escaping (Session) async throws -> Void) {
        model.perform {
            if let session = model.session { try await work(session) }
        }
    }
}

/// Chữ cái đầu của tên trên nền màu, giữ nguyên màu cho mỗi người.
struct Avatar: View {
    let user: User
    let size: CGFloat

    var body: some View {
        let colors: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .brown]
        let index = user.id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count
        // Tên người Việt: tên gọi nằm cuối.
        Text(user.display_name.split(separator: " ").last?.prefix(1).uppercased() ?? "?")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(colors[index], in: Circle())
    }
}

struct ForwardSheet: View {
    let model: AppModel
    let line: ChatLine
    @Environment(\.dismiss) private var dismiss

    private var targets: [User] {
        var seen = Set(model.blocked.map(\.id))
        return (model.chats.filter { $0.left != true }.map(\.peer) + model.friends.friends).filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chuyển tiếp tới").font(.headline)
            Text(line.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            List(targets) { user in
                HStack {
                    Avatar(user: user, size: 24)
                    Text(user.display_name)
                    Spacer()
                    Button("Gửi") {
                        model.forward(line, to: user)
                        dismiss()
                    }
                }
            }
            .frame(height: 240)
            Button("Đóng") { dismiss() }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// Ảnh hiện luôn; file khác chỉ lưu khi người dùng bấm, không tự mở.
struct FileBubble: View {
    let model: AppModel
    let file: FileRef
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 260)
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
        .background(Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
        .task(id: file.id) {
            guard file.isImage, let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (file.name as NSString).lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.perform {
            guard let data = try await model.session?.fileData(file) else { return }
            try data.write(to: url, options: .atomic)
        }
    }
}
