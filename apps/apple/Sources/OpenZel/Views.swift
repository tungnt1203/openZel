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

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selected) {
                Section("Tìm theo số điện thoại") {
                    TextField("Nhập số rồi Enter", text: $phone).onSubmit {
                        model.perform { model.selected = try await model.session?.find(phone: phone) }
                    }
                }
                chatSection("Tin nhắn", model.chats.filter { !$0.pending })
                chatSection("Tin nhắn chờ", model.chats.filter(\.pending))
                userSection("Lời mời kết bạn", model.friends.incoming)
                userSection("Bạn bè", model.friends.friends)
                userSection("Đã mời", model.friends.outgoing)
                userSection("Đã chặn", model.blocked)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
                    HStack {
                        Circle().fill(model.online ? .green : .gray).frame(width: 8, height: 8)
                        Text(model.session?.me.display_name ?? "")
                        Spacer()
                        Button("Đăng xuất") { model.logout() }
                    }
                }
                .padding(8)
            }
        } detail: {
            if let peer = model.selected {
                ChatView(model: model, peer: peer).id(peer.id)
            } else {
                Text("Chọn một người để nhắn tin").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func chatSection(_ title: String, _ chats: [Chat]) -> some View {
        if !chats.isEmpty {
            Section(title) {
                ForEach(chats) { chat in
                    VStack(alignment: .leading) {
                        Text(chat.peer.display_name)
                        Text(chat.lines.last?.text ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(chat.peer)
                }
            }
        }
    }

    @ViewBuilder private func userSection(_ title: String, _ users: [User]) -> some View {
        if !users.isEmpty {
            // Không gắn tag trùng với mục chat: mỗi dòng tự chọn bằng nút.
            Section(title) {
                ForEach(users) { user in
                    Button(user.display_name) { model.selected = user }.buttonStyle(.plain)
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

    private var chat: Chat? { model.chats.first { $0.id == peer.id } }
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
                    Label("Khoá bảo mật đã thay đổi từ lần bạn so khớp", systemImage: "exclamationmark.shield")
                    Spacer()
                    Button("Xem mã an toàn") { showingNumber = true }
                }
                .padding(8)
                .background(Color.orange.opacity(0.25))
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(chat?.lines ?? []) { line in bubble(line) }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            HStack {
                TextField("Nhắn tin", text: $draft).onSubmit(send)
                Button("Gửi", action: send).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(8)
        }
        .navigationTitle(peer.display_name)
        .toolbar {
            if chat?.safetyNumber != nil {
                Button("Mã an toàn") { showingNumber = true }
            }
            friendButtons
        }
        .sheet(isPresented: $showingNumber) { safetySheet }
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
                if line.kind == .notice {
                    Text(line.text).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(line.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(line.kind == .mine ? Color.accentColor.opacity(0.25) : Color.gray.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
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
        model.perform { try await model.session?.send(text, to: peer) }
    }
}
