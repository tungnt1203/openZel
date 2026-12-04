import AppKit
import OpenZelKit
import SwiftUI

/// Soạn bài hoặc khoảnh khắc: xem trước ảnh, bỏ từng ảnh, kéo thả ảnh vào.
struct NewPostSheet: View {
    let model: AppModel
    let moment: Bool
    let posted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var photos: [Photo] = []
    @State private var picking = false
    @State private var sending = false
    @State private var problem: String?

    private struct Photo: Identifiable {
        let id = UUID()
        let data: Data
        let preview: NSImage
    }

    private var limit: Int { moment ? 1 : 4 }
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(moment ? "Khoảnh khắc 24 giờ" : "Đăng bài").font(.headline)
            Text("Bạn bè đều thấy. Không mã hoá đầu cuối.").font(.caption).foregroundStyle(.secondary)
            TextField(moment ? "Vài chữ…" : "Bạn đang nghĩ gì?", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(4...10)
                .padding(10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                ForEach(photos) { photo in thumbnail(photo) }
                if photos.count < limit {
                    Button { picking = true } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.badge.plus").font(.title2)
                            Text("Thêm ảnh").font(.caption)
                        }
                        .frame(width: 88, height: 88)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(moment ? "Một ảnh. Có thể kéo ảnh vào đây." : "Tối đa 4 ảnh. Có thể kéo ảnh vào đây.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = problem ?? model.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if sending { ProgressView().controlSize(.small) }
                Spacer()
                Button("Huỷ") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Đăng", action: send)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending || empty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image], allowsMultipleSelection: !moment) { result in
            if case .success(let urls) = result { add(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        }
    }

    private func thumbnail(_ photo: Photo) -> some View {
        Image(nsImage: photo.preview).resizable().scaledToFill()
            .frame(width: 88, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                Button { photos.removeAll { $0.id == photo.id } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .padding(3)
                .accessibilityLabel("Bỏ ảnh")
            }
    }

    /// Đọc ngay lúc chọn để xem trước; tệp lỗi hoặc quá lớn thì báo và bỏ qua.
    private func add(_ urls: [URL]) {
        problem = nil
        for url in urls {
            guard photos.count < limit else {
                problem = "Chỉ được \(limit) ảnh"
                return
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileSize else {
                problem = "Không đọc được hoặc ảnh quá lớn: \(url.lastPathComponent)"
                continue
            }
            guard let data = try? Data(contentsOf: url), let preview = NSImage(data: data) else {
                problem = "Không phải ảnh: \(url.lastPathComponent)"
                continue
            }
            photos.append(Photo(data: data, preview: preview))
        }
    }

    private func send() {
        sending = true
        problem = nil
        model.perform {
            defer { sending = false }
            try await model.session?.createPost(text, images: photos.map(\.data), moment: moment)
            posted()
            dismiss()
        }
    }
}
