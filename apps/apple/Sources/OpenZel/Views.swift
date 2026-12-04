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
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 44)).foregroundStyle(Theme.accent)
            Text("openZel").font(.largeTitle.bold()).foregroundStyle(Theme.accent)
            Text(registering ? "Tạo tài khoản mới" : "Đăng nhập để nhắn tin mã hoá đầu cuối")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 10) {
                field("phone") { TextField("Số điện thoại", text: $phone) }
                field("lock") { SecureField("Mật khẩu", text: $password) }
                if registering { field("person") { TextField("Tên hiển thị", text: $name) } }
            }
            .padding(.top, 8)
            if let error = model.error { Text(error).font(.callout).foregroundStyle(.red) }
            if model.atDeviceLimit {
                Button("Gỡ thiết bị cũ nhất và đăng nhập") {
                    model.login(phone: phone, password: password, name: nil, replaceOldest: true)
                }
            }
            Button {
                model.login(phone: phone, password: password, name: registering ? name : nil)
            } label: {
                Text(registering ? "Đăng ký" : "Đăng nhập").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Theme.accent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.busy || phone.isEmpty || password.isEmpty)
            Button(registering ? "Đã có tài khoản" : "Tạo tài khoản") { registering.toggle() }
                .buttonStyle(.link)
        }
        .padding(32)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel).shadow(color: .black.opacity(0.08), radius: 16, y: 6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private func field(_ icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            content().textFieldStyle(.plain)
        }
        .padding(10)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MainView: View {
    enum Tab { case messages, contacts }

    @Bindable var model: AppModel
    @State private var tab = Tab.messages
    @State private var phone = ""
    @State private var query = ""
    @State private var showingDevices = false
    @State private var creatingGroup = false
    @State private var editingProfile = false
    @State private var labelFilter: String?

    private var found: [Chat] {
        let chats = labelFilter.map { label in model.chats.filter { $0.label == label } } ?? model.chats
        return query.isEmpty ? chats : chats.filter {
            Chat.contains($0.peer.display_name, query) || !$0.matches(query).isEmpty
        }
    }

    private func matching(_ users: [User]) -> [User] {
        query.isEmpty ? users : users.filter { Chat.contains($0.display_name, query) }
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            sidebar
            Divider()
            if let peer = model.selected {
                // Tên nhóm đổi được: lấy bản mới nhất.
                ChatView(model: model, peer: model.chats.first { $0.id == peer.id }?.peer ?? peer).id(peer.id)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 54)).foregroundStyle(Theme.accent)
                    Text("Chào mừng đến với openZel").font(.title2.bold())
                    Text("Chọn một hội thoại để bắt đầu nhắn tin").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $showingDevices) { devicesSheet }
        .sheet(isPresented: $editingProfile) { EditProfileSheet(model: model) }
        .sheet(isPresented: $creatingGroup) { NewGroupSheet(model: model) }
    }

    /// Ô tìm kiếm và danh sách hội thoại hoặc danh bạ.
    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(tab == .messages ? "Tìm trong tin nhắn" : "Tìm trong danh bạ", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 7))
                IconButton(icon: "person.badge.plus", title: "Thêm bạn") { query = ""; tab = .contacts }
                IconButton(icon: "person.2.badge.plus", title: "Tạo nhóm") { creatingGroup = true }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14).padding(.bottom, 10)
            if tab == .messages, labelFilter != nil || model.chats.contains(where: { $0.label != nil }) {
                Picker("Nhãn", selection: $labelFilter) {
                    Text("Tất cả").tag(String?.none)
                    ForEach(Chat.labels, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if tab == .messages { messages } else { contacts }
                }
                .padding(.bottom, 8)
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red).padding(8)
            }
        }
        .frame(width: 300)
        .background(Theme.panel)
    }

    /// Cột biểu tượng bên trái.
    private var rail: some View {
        VStack(spacing: 10) {
            if let me = model.session?.me {
                Button { editingProfile = true } label: { Avatar(user: me, size: 38) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hồ sơ của tôi")
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(model.online ? .green : .gray).frame(width: 10, height: 10)
                    }
                    .help("\(model.myName): \(model.online ? "đang kết nối" : "mất kết nối"). Bấm để sửa hồ sơ")
                    .padding(.bottom, 12)
            }
            railButton(
                "message.fill", "Tin nhắn", selected: tab == .messages,
                badge: model.chats.filter { $0.muted != true }.reduce(0) { $0 + ($1.unread ?? 0) }
            ) { tab = .messages }
            railButton(
                "person.crop.rectangle.stack.fill", "Danh bạ", selected: tab == .contacts,
                badge: model.friends.incoming.count
            ) { tab = .contacts }
            Spacer()
            railButton("gearshape.fill", "Thiết bị và quyền riêng tư") { showingDevices = true }
            railButton("rectangle.portrait.and.arrow.right", "Đăng xuất") { model.logout() }
        }
        .padding(.top, 40).padding(.bottom, 12)
        .frame(width: 72)
        .background(Theme.rail)
    }

    private func railButton(
        _ icon: String, _ title: String, selected: Bool = false, badge: Int = 0, action: @escaping () -> Void
    ) -> some View {
        Button {
            query = ""
            action()
        } label: {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(selected ? Color.black.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(.red, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var messages: some View {
        reminderList
        chatSection(nil, found.filter { !$0.pending })
        chatSection("Tin nhắn chờ", found.filter(\.pending))
        if found.isEmpty {
            Text(query.isEmpty ? "Chưa có hội thoại. Mở Danh bạ để bắt đầu." : "Không tìm thấy")
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    @ViewBuilder private var reminderList: some View {
        let due = model.chats.flatMap { chat in chat.reminders(at: model.now).map { (chat, $0) } }
        if !due.isEmpty {
            header("Đến giờ nhắc")
            ForEach(due, id: \.1.id) { chat, line in
                HStack(spacing: 0) {
                    SidebarRow(selected: false, action: { model.selected = chat.peer }) {
                        Label {
                            VStack(alignment: .leading) {
                                Text(chat.peer.display_name).bold()
                                Text(line.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: { Image(systemName: "alarm").foregroundStyle(.orange) }
                    }
                    IconButton(icon: "checkmark", title: "Xong") {
                        model.perform { try await model.session?.setReminder(nil, lineId: line.id, peerId: chat.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var contacts: some View {
        header("Thêm bạn")
        VStack(spacing: 8) {
            TextField("Số điện thoại", text: $phone, prompt: Text("Nhập số điện thoại rồi Enter"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.perform { model.selected = try await model.session?.find(phone: phone) }
                }
            AddByCode(model: model)
        }
        .padding(.horizontal, 12)
        userSection("Lời mời kết bạn", matching(model.friends.incoming))
        userSection("Bạn bè (\(model.friends.friends.count))", matching(model.friends.friends))
        userSection("Nhóm", matching(model.chats.filter { $0.isGroup && $0.left != true }.map(\.peer)))
        userSection("Đã mời", matching(model.friends.outgoing))
        userSection("Đã chặn", matching(model.blocked))
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.bold()).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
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
            if let me = model.session?.me, let shown = model.profiles[me.id]?.show_online {
                Toggle("Cho bạn bè thấy tôi đang hoạt động", isOn: Binding(get: { shown }, set: { on in
                    model.perform {
                        try await model.session?.setShowOnline(on)
                        try await model.loadProfiles()
                    }
                }))
            }
            PasswordForm(model: model)
            Button("Đóng") { showingDevices = false }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 380)
    }

    @ViewBuilder private func chatSection(_ title: String?, _ chats: [Chat]) -> some View {
        if !chats.isEmpty {
            if let title { header(title) }
            ForEach(chats) { chat in
                SidebarRow(selected: model.selected?.id == chat.id, action: { model.selected = chat.peer }) {
                    chatRow(chat)
                }
                .contextMenu {
                    Button(chat.pinned == true ? "Bỏ ghim" : "Ghim hội thoại") {
                        model.perform { try await model.session?.setPinned(chat.pinned != true, peerId: chat.id) }
                    }
                    Button(chat.muted == true ? "Bật thông báo" : "Tắt thông báo") {
                        model.perform { try await model.session?.setMuted(chat.muted != true, peerId: chat.id) }
                    }
                    Menu("Phân loại") {
                        ForEach(Chat.labels, id: \.self) { label in
                            Button(chat.label == label ? "\(label)  ✓" : label) {
                                model.perform { try await model.session?.setLabel(label, peerId: chat.id) }
                            }
                        }
                        if chat.label != nil {
                            Button("Bỏ nhãn") { model.perform { try await model.session?.setLabel(nil, peerId: chat.id) } }
                        }
                    }
                }
            }
        }
    }

    private func chatRow(_ chat: Chat) -> some View {
        // Khi đang tìm thì hiện tin khớp mới nhất.
        let line = query.isEmpty ? chat.lastMessage : chat.matches(query).last
        return HStack(spacing: 12) {
            Avatar(user: chat.peer, size: 48)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(chat.peer.display_name)
                        .font(.system(size: 14, weight: chat.unread == nil ? .medium : .bold)).lineLimit(1)
                    Spacer()
                    if chat.pinned == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                    if let date = line?.date {
                        Text(Timeline.listLabel(date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    if let draft = chat.draft, query.isEmpty, model.selected?.id != chat.id {
                        Text("Nháp:").font(.system(size: 13)).foregroundStyle(.red)
                        Text(draft).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                    Text(preview(line, in: chat))
                        .font(.system(size: 13, weight: chat.unread == nil ? .regular : .semibold))
                        .foregroundStyle(chat.unread == nil ? .secondary : .primary).lineLimit(1)
                    }
                    Spacer()
                    if let label = chat.label {
                        Text(label).font(.caption2).padding(.horizontal, 5)
                            .background(Theme.field, in: Capsule())
                    }
                    if chat.muted == true { Image(systemName: "bell.slash").font(.caption).foregroundStyle(.secondary) }
                    if let unread = chat.unread {
                        Text(unread > 99 ? "99+" : "\(unread)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(chat.muted == true ? Color.gray : Color.red, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
    }

    private func preview(_ line: ChatLine?, in chat: Chat) -> String {
        guard let line else { return "Chưa có tin nhắn" }
        let text = line.sticker == true ? "[Sticker] \(line.text)" : line.file.map {
            $0.voiceSeconds != nil ? "[Tin nhắn thoại]" : $0.isImage ? "[Hình ảnh]" : "[File] \($0.name)"
        } ?? line.text
        if line.kind == .mine { return "Bạn: \(text)" }
        guard let sender = line.sender, let name = chat.name(of: sender) else { return text }
        return "\(name): \(text)"
    }

    private func userButton(_ user: User) -> some View {
        SidebarRow(selected: model.selected?.id == user.id, action: { model.selected = user }) {
            HStack(spacing: 12) {
                Avatar(user: user, size: 40)
                Text(user.display_name).lineLimit(1)
                Spacer()
            }
        }
    }

    @ViewBuilder private func userSection(_ title: String, _ users: [User]) -> some View {
        if !users.isEmpty {
            header(title)
            ForEach(users) { userButton($0) }
        }
    }
}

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

struct ChatView: View {
    @Bindable var model: AppModel
    let peer: User
    @State private var draft = ""
    @State private var showingNumber = false
    @State private var editingId: String?
    /// Chữ đang gõ trước khi bấm sửa, trả lại sau khi sửa xong.
    @State private var savedDraft = ""
    @State private var searching = false
    @State private var search = ""
    @State private var match = 0
    @State private var shown = 50
    @State private var pickingFile = false
    @State private var replyingId: String?
    @State private var forwarding: ChatLine?
    @State private var showingGroup = false
    @State private var showingProfile = false
    @State private var showingMedia = false
    @AppStorage("showInfo") private var showingInfo = false
    @State private var pickingEmoji = false
    @State private var pickingSticker = false
    @State private var viewing: ChatLine?
    @State private var creatingPoll = false
    @State private var recorder = VoiceRecorder()
    @FocusState private var typingFocused: Bool
    @Environment(\.controlActiveState) private var windowState

    private var chat: Chat? { model.chats.first { $0.id == peer.id } }
    /// Tin đang trả lời; bị thu hồi hay xoá thì thôi.
    private var replying: ChatLine? {
        chat?.lines.first { $0.id == replyingId && $0.kind != .notice && $0.recalled != true }
    }
    /// Tên nhắc được trong nhóm, trừ mình.
    private var mentionNames: [String] {
        guard let members = chat?.members else { return [] }
        return [Mentions.everyone] + members.filter { $0.id != model.session?.me.id }.map(\.display_name)
    }
    private var suggestions: [String] { Mentions.suggestions(for: draft, names: mentionNames) }
    private var isBlocked: Bool { model.blocked.contains { $0.id == peer.id } }

    var body: some View {
        HStack(spacing: 0) {
        VStack(spacing: 0) {
            header
            Divider()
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
            ScrollViewReader { proxy in
            if searching { searchBar(proxy) }
            if let chat, !chat.pinnedLines.isEmpty { pinBar(chat, proxy) }
            ScrollView {
                LazyVStack(spacing: 2) {
                    if (chat?.lines.count ?? 0) > shown {
                        Button("Xem tin cũ hơn") { shown += 50 }.buttonStyle(.link)
                    }
                    let rows = Timeline.albums(Array((chat?.lines ?? []).suffix(shown)))
                    let lines = rows.flatMap { $0 }
                    ForEach(Array(rows.enumerated()), id: \.element.first?.id) { position, row in
                        let line = row[0]
                        let before = rows[..<position].flatMap { $0 }
                        // Thông báo không có giờ: so với tin có giờ gần nhất.
                        let newDay = Timeline.startsDay(line, after: before.last { $0.date != nil }?.date)
                        if newDay, let date = line.date {
                            Text(Timeline.dayLabel(date))
                                .font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                                .padding(.vertical, 8)
                        }
                        let first = newDay || !(before.last.map { Timeline.sameRun($0, line) } ?? false)
                        let next = before.count + row.count
                        let last = next >= lines.count || !Timeline.sameRun(row[row.count - 1], lines[next])
                        // Giờ, "Đã xem" và trạng thái gửi tính theo ảnh cuối của hàng.
                        bubble(row[row.count - 1], album: row, first: first, last: last).padding(.top, first ? 6 : 0)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .background(Theme.canvas)
            }
            if !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(suggestions, id: \.self) { name in
                            Button("@\(name)") {
                                draft = Mentions.complete(draft, with: name)
                                typingFocused = true
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 6)
                }
            }
            if let typing = model.typing[peer.id] {
                Text("\(chat?.name(of: typing.user) ?? peer.display_name) đang gõ…")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            if model.uploading > 0 {
                ProgressView("Đang tải file lên…").controlSize(.small).padding(.horizontal, 12)
            }
            if editingId != nil {
                HStack {
                    Label("Đang sửa tin", systemImage: "pencil").font(.caption.bold())
                    Spacer()
                    Button { stopEditing() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12).padding(.top, 6)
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
            if let started = recorder.started {
                HStack {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text("Đang ghi âm")
                    Text(started, style: .timer).monospacedDigit()
                    Spacer()
                    Button("Huỷ") { _ = recorder.stop(keep: false) }
                    Button("Gửi") {
                        if let voice = recorder.stop(keep: true) {
                            model.sendVoice(voice.data, name: voice.name, to: peer)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
            composer
        }
        if showingInfo {
            Divider()
            InfoPanel(
                model: model, peer: peer,
                openMedia: { showingMedia = true }, openMembers: { showingGroup = true },
                openProfile: openProfile, openNumber: { showingNumber = true })
        }
        }
        .background(Theme.panel)
        // Đổi hội thoại thì bỏ bản đang ghi.
        .onAppear { draft = chat?.draft ?? "" }
        .onDisappear {
            _ = recorder.stop(keep: false)
            let (text, id, session) = (editingId == nil ? draft : savedDraft, peer.id, model.session)
            model.perform { try await session?.setDraft(text, peerId: id) }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.sendFiles(urls, to: peer) }
        }
        .sheet(item: $viewing) { ImageViewer(model: model, chatId: peer.id, lineId: $0.id) }
        // Chỉ tính là đã đọc khi cửa sổ đang được dùng.
        .onChange(of: chat?.unread, initial: true) { markRead() }
        .onChange(of: windowState) { markRead() }
        .sheet(isPresented: $showingNumber) { safetySheet }
        .sheet(isPresented: $showingGroup) { GroupSheet(model: model, groupId: peer.id) }
        .sheet(isPresented: $showingProfile) { ProfileSheet(model: model, user: peer) }
        .sheet(isPresented: $showingMedia) { MediaSheet(model: model, chatId: peer.id) }
        .sheet(isPresented: $creatingPoll) { NewPollSheet(model: model, group: peer) }
        // Kéo file từ Finder vào khung chat để gửi.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
            guard chat?.left != true, !isBlocked, !files.isEmpty else { return false }
            model.sendFiles(files, to: peer)
            return true
        }
        .sheet(item: $forwarding) { ForwardSheet(model: model, line: $0) }
    }

    private var header: some View {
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

    private var subtitle: String {
        if chat?.isGroup == true { return "\(chat?.members?.count ?? 0) thành viên" }
        return model.profiles[peer.id].flatMap(presence) ?? "Tin nhắn mã hoá đầu cuối"
    }

    private func openProfile() {
        showingProfile = true
        model.perform { try await model.loadProfiles() }
    }

    /// Hàng biểu tượng phía trên, ô nhập phía dưới.
    private var composer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                IconButton(icon: "face.smiling", title: "Biểu tượng cảm xúc", active: pickingEmoji) { pickingEmoji.toggle() }
                    .popover(isPresented: $pickingEmoji, arrowEdge: .top) {
                        EmojiPicker { draft += $0 }
                    }
                IconButton(icon: "face.dashed", title: "Sticker", active: pickingSticker) { pickingSticker.toggle() }
                    .popover(isPresented: $pickingSticker, arrowEdge: .top) {
                        StickerPicker { sticker in
                            pickingSticker = false
                            model.perform { try await model.session?.sendSticker(sticker, to: peer) }
                        }
                    }
                IconButton(icon: "paperclip", title: "Gửi ảnh hoặc file") { pickingFile = true }
                IconButton(icon: "mic", title: "Ghi tin nhắn thoại") { model.perform { try await recorder.start() } }
                    .disabled(recorder.started != nil)
                if chat?.isGroup == true {
                    IconButton(icon: "chart.bar", title: "Tạo bình chọn") { creatingPoll = true }
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Nhắn tin tới \(peer.display_name)", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...5)
                    .focused($typingFocused)
                    // Enter gửi, Shift+Enter xuống dòng.
                    .onKeyPress(keys: [.return]) { press in
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        send()
                        return .handled
                    }
                    .onChange(of: draft) {
                        if !draft.isEmpty, chat?.pending == false { model.userIsTyping(to: peer.id) }
                    }
                    .padding(.vertical, 7)
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        model.perform { try await model.session?.send("👍", to: peer) }
                    } label: { Text("👍").font(.system(size: 22)).frame(width: 36, height: 32) }
                        .buttonStyle(.plain)
                        .help("Gửi nhanh 👍")
                } else {
                    Button("GỬI", action: send)
                        .buttonStyle(.plain)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(height: 32)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
        .background(Theme.panel)
        .disabled(chat?.left == true)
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

    private func bubble(_ line: ChatLine, album: [ChatLine], first: Bool, last: Bool) -> some View {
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
                // Chỉ ghi ở tin mới nhất đã được xem.
                if line.id == seenLine {
                    Text("Đã xem").font(.caption2).foregroundStyle(.secondary)
                } else if line.id == chat?.lines.last(where: { $0.kind == .mine && $0.seq != nil })?.id,
                          chat?.isGroup == true, let seq = line.seq, let names = chat?.readers(of: seq), !names.isEmpty {
                    Text("Đã xem: \(names.joined(separator: ", "))").font(.caption2).foregroundStyle(.secondary)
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

    @ViewBuilder private func content(_ line: ChatLine, last: Bool) -> some View {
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

    private func albumView(_ album: [ChatLine]) -> some View {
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

    private func pollView(_ line: ChatLine, _ poll: Poll) -> some View {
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
    private func highlighted(_ text: String) -> AttributedString {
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

    private func jump(to line: ChatLine, _ proxy: ScrollViewProxy) {
        // Tin cũ có thể chưa được nạp vào khung.
        if let chat, let index = chat.lines.firstIndex(of: line) {
            shown = max(shown, chat.lines.count - index)
        }
        // Ảnh gộp thì cuộn tới hàng chứa nó.
        let rows = Timeline.albums(Array((chat?.lines ?? []).suffix(shown)))
        let row = rows.first { $0.contains { $0.id == line.id } }?.first?.id
        DispatchQueue.main.async { proxy.scrollTo(row, anchor: .center) }
    }

    private func searchBar(_ proxy: ScrollViewProxy) -> some View {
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

    private func pinBar(_ chat: Chat, _ proxy: ScrollViewProxy) -> some View {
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

    private func pin(_ line: ChatLine, _ on: Bool) {
        model.perform { try await model.session?.pin(line.id, on: on, peer: peer) }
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
                model.perform { try await model.session?.recall(line.id, peer: peer) }
            }
        }
        if line.seq != nil || line.failed != nil {
            Button("Xoá ở máy này", role: .destructive) {
                model.perform { try await model.session?.deleteLine(line.id, peerId: peer.id) }
            }
        }
    }

    private func remind(_ date: Date?, _ line: ChatLine) {
        model.perform { try await model.session?.setReminder(date, lineId: line.id, peerId: peer.id) }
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

    private func startEditing(_ line: ChatLine) {
        if editingId == nil { savedDraft = draft }
        replyingId = nil
        editingId = line.id
        draft = line.text
        typingFocused = true
    }

    private func stopEditing() {
        editingId = nil
        draft = savedDraft
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 4000 else { model.error = "Tin dài quá 4000 ký tự"; return }
        if let editing = editingId {
            stopEditing()
            model.perform { try await model.session?.edit(editing, text: text, peer: peer) }
            return
        }
        draft = ""
        let quoted = replying
        replyingId = nil
        model.perform { try await model.session?.send(text, to: peer, replyingTo: quoted) }
    }
}

/// Ảnh, file và tin thoại đã gửi trong hội thoại, mới nhất trước.
struct MediaSheet: View {
    let model: AppModel
    let chatId: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let files = (model.chats.first { $0.id == chatId }?.lines ?? [])
            .filter { $0.file != nil && $0.seq != nil }.reversed()
        VStack(alignment: .leading, spacing: 12) {
            Text("Ảnh & file (\(files.count))").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(files)) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            if let date = line.date {
                                Text(Timeline.dayLabel(date)).font(.caption).foregroundStyle(.secondary)
                            }
                            if let file = line.file, let seconds = file.voiceSeconds {
                                VoiceBubble(model: model, file: file, seconds: seconds)
                            } else if let file = line.file {
                                FileBubble(model: model, file: file)
                            }
                        }
                    }
                    if files.isEmpty { Text("Chưa có ảnh hay file nào").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Đóng") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 380, height: 460)
    }
}

struct NewPollSheet: View {
    let model: AppModel
    let group: User
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var options = ["", ""]

    var body: some View {
        let filled = options.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let title = question.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 10) {
            Text("Tạo bình chọn").font(.headline)
            TextField("Câu hỏi", text: $question)
            ForEach(options.indices, id: \.self) { index in
                TextField("Lựa chọn \(index + 1)", text: $options[index])
            }
            if options.count < 10 { Button("Thêm lựa chọn") { options.append("") }.buttonStyle(.link) }
            HStack {
                Spacer()
                Button("Huỷ") { dismiss() }
                Button("Tạo") {
                    model.perform { try await model.session?.createPoll(title, options: filled, in: group) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!Poll.valid(title, filled))
            }
        }
        .padding(20)
        .frame(width: 360)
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
        if model?.chats.contains(where: { $0.id == user.id && $0.isGroup }) == true {
            Image(systemName: "person.2.fill")
                .font(.system(size: size * 0.4))
                .foregroundStyle(Theme.accent)
                .frame(width: size, height: size)
                .background(Theme.selected, in: Circle())
                .overlay(Circle().stroke(Theme.accent.opacity(0.25)))
        } else if let image = model?.avatars[user.id] {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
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
