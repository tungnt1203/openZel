import AppKit
import OpenZelKit
import SwiftUI

let genders = [("male", "Nam"), ("female", "Nữ"), ("other", "Khác")]

/// `YYYY-MM-DD` theo lịch Gregory, không phụ thuộc cài đặt lịch của máy.
private let birthdayFormat: DateFormatter = {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.calendar = Calendar(identifier: .gregorian)
    format.dateFormat = "yyyy-MM-dd"
    return format
}()

/// `nil` khi người đó không phải bạn hoặc đã tắt hiện trạng thái.
func presence(_ profile: Profile) -> String? {
    if profile.online { return "Đang hoạt động" }
    return profile.lastSeenDate.map { Timeline.lastSeen($0) }
}

struct CoverImage: View {
    let image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [.blue, .cyan], startPoint: .leading, endPoint: .trailing)
            }
        }
        .frame(width: 312, height: 117)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity)
    }
}

/// Mã QR của mình để người khác kết bạn.
struct MyCode: View {
    let userId: String

    var body: some View {
        DisclosureGroup("Mã kết bạn của tôi") {
            VStack {
                if let image = FriendCode.qrImage(of: FriendCode.text(for: userId)) {
                    Image(decorative: image, scale: 2).interpolation(.none).resizable().frame(width: 160, height: 160)
                }
                Button("Sao chép mã") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(FriendCode.text(for: userId), forType: .string)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct PasswordForm: View {
    @Bindable var model: AppModel
    @State private var old = ""
    @State private var new = ""
    @State private var done = false

    var body: some View {
        DisclosureGroup("Đổi mật khẩu") {
            SecureField("Mật khẩu hiện tại", text: $old)
            SecureField("Mật khẩu mới (8 đến 128 ký tự)", text: $new)
            HStack {
                if done { Text("Đã đổi. Thiết bị khác đã bị đăng xuất.").font(.caption) }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
                Spacer()
                Button("Đổi") {
                    done = false
                    model.perform {
                        try await model.session?.changePassword(old: old, new: new)
                        (old, new, done) = ("", "", true)
                    }
                }
                .disabled(old.isEmpty || new.count < 8)
            }
        }
    }
}

struct AddByCode: View {
    let model: AppModel
    @State private var code = ""
    @State private var picking = false

    var body: some View {
        HStack {
            TextField("Mã kết bạn hoặc link nhóm", text: $code, prompt: Text("Dán mã hoặc link nhóm"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.open(code: code)
                    code = ""
                }
            Button { picking = true } label: { Image(systemName: "qrcode") }
                .help("Chọn ảnh mã QR")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            model.open(code: (try? Data(contentsOf: url)).flatMap { FriendCode.texts(inImage: $0).first } ?? "")
        }
    }
}

struct EditProfileSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bio = ""
    @State private var gender = ""
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var pickingCover = false
    /// Chỉ cho lưu khi đã tải được hồ sơ, để không ghi đè bằng ô trống.
    @State private var loaded = false

    var body: some View {
        Form {
            if let me = model.session?.me {
                VStack(spacing: 0) {
                    CoverImage(image: model.covers[me.id])
                        .overlay(alignment: .topTrailing) {
                            Menu("Ảnh bìa") {
                                Button("Chọn ảnh…") { pickingCover = true }
                                if model.covers[me.id] != nil {
                                    Button("Xoá ảnh bìa", role: .destructive) { model.setCover(nil) }
                                }
                            }
                            .fixedSize()
                            .padding(6)
                        }
                    EditableAvatar(user: me, size: 80, hasPicture: model.avatars[me.id] != nil) {
                        model.setAvatar($0)
                    }
                    .padding(.top, -40)
                }
                .frame(maxWidth: .infinity)
                .fileImporter(isPresented: $pickingCover, allowedContentTypes: [.image]) { result in
                    if case .success(let url) = result { model.setCover(url) }
                }
            }
            TextField("Tên hiển thị", text: $name)
            TextField("Giới thiệu (tối đa 150 ký tự)", text: $bio, axis: .vertical).lineLimit(1...3)
            Picker("Giới tính", selection: $gender) {
                Text("Không nói").tag("")
                ForEach(genders, id: \.0) { Text($0.1).tag($0.0) }
            }
            Toggle("Ghi ngày sinh", isOn: $hasBirthday)
            if hasBirthday {
                DatePicker("Ngày sinh", selection: $birthday, in: ...Date(), displayedComponents: .date)
            }
            Text("Hồ sơ không được mã hoá đầu cuối. Giới tính và ngày sinh chỉ bạn bè thấy.")
                .font(.caption).foregroundStyle(.secondary)
            if let me = model.session?.me { MyCode(userId: me.id) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Đóng") { dismiss() }
                Button("Lưu", action: save).keyboardShortcut(.defaultAction).disabled(!loaded)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 640)
        .task {
            guard let me = model.session?.me else { return }
            model.perform {
                try await model.loadProfiles()
                guard let profile = model.profiles[me.id] else { return }
                name = profile.display_name
                bio = profile.bio
                gender = profile.gender ?? ""
                if let date = profile.birthday.flatMap(birthdayFormat.date) {
                    hasBirthday = true
                    birthday = date
                }
                loaded = true
                try await model.loadCover(me.id)
            }
        }
    }

    private func save() {
        let update = (name, bio, gender.isEmpty ? nil : gender, hasBirthday ? birthdayFormat.string(from: birthday) : nil)
        model.perform {
            try await model.session?.updateProfile(
                name: update.0, bio: update.1, gender: update.2, birthday: update.3)
            try await model.loadProfiles()
            dismiss()
        }
    }
}

struct ProfileSheet: View {
    let model: AppModel
    let user: User
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let profile = model.profiles[user.id]
        VStack(spacing: 12) {
            CoverImage(image: model.covers[user.id])
            Avatar(user: user, size: 96).padding(.top, -60)
            Text(profile?.display_name ?? user.display_name).font(.title2.bold())
            if let profile, let status = presence(profile) {
                Text(status).font(.caption).foregroundStyle(profile.online ? .green : .secondary)
            }
            if let bio = profile?.bio, !bio.isEmpty {
                Text(bio).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let gender = genders.first(where: { $0.0 == profile?.gender })?.1 {
                LabeledContent("Giới tính", value: gender)
            }
            if let date = profile?.birthday.flatMap(birthdayFormat.date) {
                LabeledContent("Ngày sinh") { Text(date, format: .dateTime.day().month().year()) }
            }
            HStack {
                if user.id != model.session?.me.id {
                    Button("Nhắn tin") {
                        model.selected = user
                        model.tab = .messages
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
                if user.id == model.session?.me.id || model.friends.friends.contains(where: { $0.id == user.id }) {
                    Button("Xem Nhật ký") {
                        model.diaryAuthor = user
                        model.tab = .diary
                        dismiss()
                    }
                }
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 360)
        .task {
            model.perform {
                try await model.loadProfiles()
                try await model.loadCover(user.id)
            }
        }
    }
}
