import AppKit
import OpenZelKit
import SwiftUI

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
