import OpenZelKit
import SwiftUI

/// Cài đặt: quyền riêng tư, thiết bị, bảo mật.
struct SettingsSheet: View {
    enum Section: String, CaseIterable, Identifiable {
        case privacy = "Quyền riêng tư"
        case devices = "Thiết bị"
        case security = "Bảo mật"
        var id: Self { self }
        var icon: String {
            switch self {
            case .privacy: "hand.raised"
            case .devices: "laptopcomputer.and.iphone"
            case .security: "lock"
            }
        }
    }

    @Bindable var model: AppModel
    @State var section = Section.privacy
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Cài đặt").font(.title3.bold()).padding(12)
                ForEach(Section.allCases) { item in
                    SidebarRow(selected: section == item, action: { section = item }) {
                        Label(item.rawValue, systemImage: item.icon)
                    }
                }
                Spacer()
            }
            .frame(width: 180)
            .background(Theme.canvas)
            VStack(alignment: .leading, spacing: 16) {
                Text(section.rawValue).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch section {
                        case .privacy: privacy
                        case .devices: devices
                        case .security: security
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
                Button("Đóng") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(20)
        }
        .frame(width: 600, height: 420)
        .background(Theme.panel)
    }

    @ViewBuilder private var privacy: some View {
        option("Báo đã xem", "Người gửi biết khi bạn đã đọc tin của họ.", $model.sendsReadReceipts)
        if let me = model.session?.me, let shown = model.profiles[me.id]?.show_online {
            option(
                "Hiện trạng thái hoạt động", "Bạn bè thấy khi bạn đang dùng openZel.",
                Binding(get: { shown }, set: { on in
                    model.perform {
                        try await model.session?.setShowOnline(on)
                        try await model.loadProfiles()
                    }
                }))
        }
        Divider()
        Text("Đã chặn (\(model.blocked.count))").font(.subheadline.bold())
        if model.blocked.isEmpty { Text("Bạn chưa chặn ai.").foregroundStyle(.secondary) }
        ForEach(model.blocked) { user in
            HStack {
                Avatar(user: user, size: 28)
                Text(user.display_name)
                Spacer()
                Button("Bỏ chặn") { model.update { try await $0.unblock(user.id) } }
            }
        }
    }

    private var devices: some View {
        ForEach(model.devices) { device in
            let name = device.name.isEmpty ? "Thiết bị không tên" : device.name
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading) {
                    Text(name)
                    if device.current { Text("Máy này").font(.caption).foregroundStyle(.green) }
                }
                Spacer()
                if !device.current {
                    Button("Gỡ", role: .destructive) {
                        guard confirmed(
                            "Gỡ “\(name)”?", "Thiết bị đó bị đăng xuất và không nhận được tin mới.", action: "Gỡ")
                        else { return }
                        model.perform {
                            try await model.session?.removeDevice(device.id)
                            try await model.refresh()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var security: some View {
        Label("Tin nhắn, file và nhóm được mã hoá đầu cuối.", systemImage: "lock.fill")
        Label("Nhật ký, khoảnh khắc và hồ sơ thì không: máy chủ đọc được.", systemImage: "lock.open")
            .foregroundStyle(.secondary)
        Divider()
        PasswordForm(model: model)
    }

    private func option(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch)
        }
    }
}
