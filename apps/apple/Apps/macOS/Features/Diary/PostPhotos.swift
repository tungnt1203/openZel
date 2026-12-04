import AppKit
import OpenZelKit
import SwiftUI

/// Ảnh của một bài: một ảnh giữ nguyên tỉ lệ, nhiều ảnh xếp ô vuông. Bấm để xem lớn.
struct PostPhotos: View {
    let model: AppModel
    let post: Post
    @State private var viewing: Viewing?

    private struct Viewing: Identifiable {
        let id: Int
    }

    var body: some View {
        Group {
            if post.image_count == 1 {
                tile(0) { PostImage(model: model, postId: post.id, index: 0).frame(maxHeight: 420) }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible())], spacing: 4) {
                    ForEach(0..<post.image_count, id: \.self) { index in
                        tile(index) {
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay { PostImage(model: model, postId: post.id, index: index, fill: true) }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                    }
                }
            }
        }
        .sheet(item: $viewing) { PostImageViewer(model: model, post: post, index: $0.id) }
    }

    private func tile(_ index: Int, @ViewBuilder _ content: () -> some View) -> some View {
        Button { viewing = Viewing(id: index) } label: { content() }
            .buttonStyle(.plain)
            .accessibilityLabel("Xem ảnh \(index + 1)")
    }
}

/// Ảnh của một bài, tải khi hiện ra.
struct PostImage: View {
    let model: AppModel
    let postId: String
    let index: Int
    var fill = false
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                if fill {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                }
            } else {
                Theme.field.frame(minHeight: 160)
                    .overlay {
                        if failed { Image(systemName: "photo.badge.exclamationmark") } else { ProgressView() }
                    }
            }
        }
        .task(id: "\(postId)/\(index)") {
            image = nil
            failed = false
            let data = try? await model.session?.postImage(postId, index)
            image = data.flatMap(NSImage.init(data:))
            failed = image == nil
        }
    }
}

/// Xem ảnh lớn, chuyển qua lại giữa các ảnh của một bài.
struct PostImageViewer: View {
    let model: AppModel
    let post: Post
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            PostImage(model: model, postId: post.id, index: index)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                IconButton(icon: "chevron.left", title: "Ảnh trước") { index -= 1 }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index == 0)
                Text("\(index + 1)/\(post.image_count)").monospacedDigit()
                IconButton(icon: "chevron.right", title: "Ảnh sau") { index += 1 }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index + 1 >= post.image_count)
                Spacer()
                Button("Lưu…", action: save)
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 720, height: 540)
    }

    private func save() {
        let panel = NSSavePanel()
        // Ảnh bài đăng luôn được chuyển sang JPEG trước khi gửi.
        panel.nameFieldStringValue = "anh-\(index + 1).jpg"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let number = index
        model.perform {
            guard let data = try await model.session?.postImage(post.id, number) else { return }
            try data.write(to: url)
        }
    }
}
