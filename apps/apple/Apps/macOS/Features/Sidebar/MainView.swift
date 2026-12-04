import AppKit
import OpenZelKit
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    private var tab: AppModel.Tab {
        get { model.tab }
        nonmutating set { model.tab = newValue }
    }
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
            if tab == .diary {
                DiaryView(model: model)
            } else {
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
            railButton(
                "photo.stack.fill", "Nhật ký", selected: tab == .diary,
                badge: model.activity.filter(\.unread).count
            ) {
                model.diaryAuthor = nil
                tab = .diary
            }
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
            if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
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
