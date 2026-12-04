import AppKit
import OpenZelKit
import SwiftUI

/// Thành viên, quyền và cài đặt của nhóm.
struct GroupSheet: View {
    @Bindable var model: AppModel
    let groupId: String
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var chat: Chat? { model.chats.first { $0.id == groupId } }

    var body: some View {
        let members = chat?.members ?? []
        let me = model.session?.me.id ?? ""
        let mine = chat?.member(me)
        let others = model.friends.friends.filter { friend in !members.contains { $0.id == friend.id } }
        VStack(alignment: .leading, spacing: 12) {
            Text("\(chat?.peer.display_name ?? "") (\(members.count) người)").font(.headline)
            if mine?.manages == true {
                HStack {
                    TextField("Tên mới", text: $name)
                    Button("Đổi tên") { act { try await $0.renameGroup(groupId, to: name) } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            List {
                if let requests = chat?.requests, !requests.isEmpty {
                    Section("Chờ duyệt") {
                        ForEach(requests) { request in
                            HStack {
                                Avatar(user: User(id: request.id, display_name: request.display_name), size: 24)
                                Text(request.display_name)
                                Spacer()
                                Button("Duyệt") { act { try await $0.approve(request.id, in: groupId) } }
                                Button("Từ chối") { act { try await $0.reject(request.id, in: groupId) } }
                            }
                        }
                    }
                }
                Section("Thành viên") {
                    ForEach(members) { row($0, mine: mine) }
                }
            }
            .frame(height: 240)
            if mine?.admin == true { settings }
            if let code = chat?.linkCode { link(code) }
            HStack {
                if mine?.manages == true && !others.isEmpty {
                    Menu("Thêm bạn bè") {
                        ForEach(others) { user in
                            Button(user.display_name) { act { try await $0.addMember(user.id, to: groupId) } }
                        }
                    }
                    .fixedSize()
                }
                Button("Rời nhóm", role: .destructive) {
                    guard confirmed("Rời nhóm?", "Bạn sẽ không nhận được tin mới của nhóm.", action: "Rời nhóm")
                    else { return }
                    act { try await $0.removeMember(me, from: groupId) }
                    dismiss()
                }
                Spacer()
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func row(_ member: GroupMember, mine: GroupMember?) -> some View {
        let me = member.id == mine?.id
        // Phó nhóm chỉ xoá được thành viên thường.
        let removable = !me && (mine?.admin == true || mine?.deputy == true && !member.manages)
        return HStack {
            Avatar(user: User(id: member.id, display_name: member.display_name), size: 24)
            Text(me ? "\(member.display_name) (bạn)" : member.display_name)
            if member.manages {
                Text(member.admin ? "Trưởng nhóm" : "Phó nhóm").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if mine?.admin == true && !me {
                Button(member.deputy == true ? "Bỏ phó nhóm" : "Cử làm phó") {
                    act { try await $0.setDeputy(member.deputy != true, userId: member.id, in: groupId) }
                }
            }
            if removable {
                Button("Xoá", role: .destructive) {
                    if confirmed(
                        "Xoá \(member.display_name) khỏi nhóm?", "Người này không nhận được tin mới của nhóm.",
                        action: "Xoá")
                    {
                        act { try await $0.removeMember(member.id, from: groupId) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        toggle("Chỉ trưởng và phó nhóm được gửi tin", chat?.adminsOnly == true) {
            try await $0.setGroupSettings(groupId, adminsOnly: $1)
        }
        toggle("Cho vào nhóm bằng link", chat?.linkCode != nil) {
            try await $0.setGroupSettings(groupId, link: $1)
        }
        if chat?.linkCode != nil {
            toggle("Duyệt thành viên mới", chat?.approval != false) {
                try await $0.setGroupSettings(groupId, approval: $1)
            }
        }
    }

    private func link(_ code: String) -> some View {
        DisclosureGroup("Link và mã QR vào nhóm") {
            VStack {
                if let image = FriendCode.qrImage(of: FriendCode.groupText(for: code)) {
                    Image(decorative: image, scale: 2).interpolation(.none).resizable().frame(width: 140, height: 140)
                }
                HStack {
                    Button("Sao chép link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(FriendCode.groupText(for: code), forType: .string)
                    }
                    if chat?.member(model.session?.me.id ?? "")?.admin == true {
                        Button("Đổi link") { act { try await $0.setGroupSettings(groupId, newLink: true) } }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func toggle(
        _ title: String, _ value: Bool, _ work: @escaping (Session, Bool) async throws -> Void
    ) -> some View {
        Toggle(title, isOn: Binding(get: { value }, set: { on in act { try await work($0, on) } }))
    }

    private func act(_ work: @escaping (Session) async throws -> Void) {
        model.perform {
            if let session = model.session { try await work(session) }
        }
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
