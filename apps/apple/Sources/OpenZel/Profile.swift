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

struct EditProfileSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bio = ""
    @State private var gender = ""
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var pickingPhoto = false
    /// Chỉ cho lưu khi đã tải được hồ sơ, để không ghi đè bằng ô trống.
    @State private var loaded = false

    var body: some View {
        Form {
            if let me = model.session?.me {
                HStack {
                    Avatar(user: me, size: 72)
                    Button("Đổi ảnh…") { pickingPhoto = true }
                    if model.avatars[me.id] != nil {
                        Button("Xoá ảnh", role: .destructive) { model.setAvatar(nil) }
                    }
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
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Đóng") { dismiss() }
                Button("Lưu", action: save).keyboardShortcut(.defaultAction).disabled(!loaded)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 500)
        .fileImporter(isPresented: $pickingPhoto, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { model.setAvatar(url) }
        }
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
            Avatar(user: user, size: 96)
            Text(profile?.display_name ?? user.display_name).font(.title2.bold())
            if let bio = profile?.bio, !bio.isEmpty {
                Text(bio).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let gender = genders.first(where: { $0.0 == profile?.gender })?.1 {
                LabeledContent("Giới tính", value: gender)
            }
            if let date = profile?.birthday.flatMap(birthdayFormat.date) {
                LabeledContent("Ngày sinh") { Text(date, format: .dateTime.day().month().year()) }
            }
            Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(width: 320)
    }
}
