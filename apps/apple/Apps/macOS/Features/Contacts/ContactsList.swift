import OpenZelKit
import SwiftUI

/// Danh bạ ở cột giữa: lời mời, bạn bè theo chữ cái, nhóm, lời mời đã gửi.
struct ContactsList: View {
    let model: AppModel
    let query: String
    let addFriend: () -> Void

    private func matching(_ users: [User]) -> [User] {
        query.isEmpty ? users : users.filter { Chat.contains($0.display_name, query) }
    }

    var body: some View {
        let incoming = matching(model.friends.incoming)
        let friends = matching(model.friends.friends)
        let groups = matching(model.chats.filter { $0.isGroup && $0.left != true }.map(\.peer))
        let outgoing = matching(model.friends.outgoing)

        if query.isEmpty {
            SidebarRow(selected: false, action: addFriend) {
                Label("Thêm bạn bằng số điện thoại hoặc mã", systemImage: "person.badge.plus")
                    .foregroundStyle(Theme.accent)
            }
        }
        if !incoming.isEmpty {
            header("Lời mời kết bạn (\(incoming.count))")
            ForEach(incoming) { request($0) }
        }
        if !groups.isEmpty {
            header("Nhóm (\(groups.count))")
            ForEach(groups) { row($0) }
        }
        if !friends.isEmpty {
            header("Bạn bè (\(friends.count))")
            ForEach(Contacts.grouped(friends)) { group in
                Text(group.id).font(.caption.bold()).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
                ForEach(group.users) { row($0) }
            }
        }
        if !outgoing.isEmpty {
            header("Đã gửi lời mời")
            ForEach(outgoing) { user in
                HStack(spacing: 0) {
                    row(user)
                    Button("Rút") { model.update { try await $0.removeFriend(user.id) } }
                        .controlSize(.small)
                        .padding(.trailing, 12)
                }
            }
        }
        if incoming.isEmpty && friends.isEmpty && groups.isEmpty && outgoing.isEmpty {
            Text(query.isEmpty ? "Chưa có ai trong danh bạ." : "Không tìm thấy")
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.bold()).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
    }

    private func row(_ user: User) -> some View {
        SidebarRow(selected: model.selected?.id == user.id, action: { model.selected = user }) {
            HStack(spacing: 12) {
                Avatar(user: user, size: 40)
                Text(user.display_name).lineLimit(1)
                Spacer()
            }
        }
    }

    private func request(_ user: User) -> some View {
        VStack(spacing: 8) {
            row(user)
            HStack {
                Button { model.update { try await $0.removeFriend(user.id) } } label: {
                    Text("Từ chối").frame(maxWidth: .infinity)
                }
                Button { model.update { try await $0.addFriend(user.id) } } label: {
                    Text("Đồng ý").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 6).padding(.bottom, 6)
    }
}

/// Tìm theo số điện thoại, dán mã hoặc link nhóm, và xem mã của mình.
struct AddFriendSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Thêm bạn").font(.title3.bold())
            Text("Số điện thoại").font(.subheadline.bold())
            HStack {
                TextField("Số điện thoại", text: $phone, prompt: Text("Ví dụ 0912345678"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(find)
                Button("Tìm", action: find).disabled(phone.isEmpty)
            }
            Text("Mã kết bạn, link nhóm hoặc ảnh QR").font(.subheadline.bold())
            AddByCode(model: model)
            if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
            Divider()
            if let me = model.session?.me { MyCode(userId: me.id) }
            Button("Đóng") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            model.error = nil
            model.notice = nil
        }
        // Tìm thấy thì mở hội thoại với người đó.
        .onChange(of: model.selected?.id) { dismiss() }
    }

    private func find() {
        guard !phone.isEmpty else { return }
        model.perform {
            model.selected = try await model.session?.find(phone: phone)
            dismiss()
        }
    }
}
