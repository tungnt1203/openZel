import AppKit
import OpenZelKit
import SwiftUI

/// Nhật ký của mình và bạn bè, kèm hàng khoảnh khắc 24 giờ.
struct DiaryView: View {
    let model: AppModel
    @State private var posts: [Post] = []
    @State private var moments: [Post] = []
    @State private var more = false
    @State private var composing: Composing?
    @State private var viewing: Post?

    struct Composing: Identifiable {
        let moment: Bool
        var id: Bool { moment }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Nhật ký").font(.title2.bold())
                Label("Không mã hoá đầu cuối: máy chủ đọc được", systemImage: "lock.open")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                IconButton(icon: "arrow.clockwise", title: "Tải lại") { reload() }
                Button("Đăng bài") { composing = Composing(moment: false) }.buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16).frame(height: 68)
            Divider()
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red).padding(6) }
            ScrollView {
                LazyVStack(spacing: 14) {
                    momentStrip
                    ForEach(posts) { post in
                        PostCard(model: model, post: post) { reload() }
                    }
                    if posts.isEmpty { Text("Chưa có bài nào").foregroundStyle(.secondary).padding(30) }
                    if more { Button("Xem bài cũ hơn") { older() } }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            .background(Theme.canvas)
        }
        .background(Theme.panel)
        .task { reload() }
        .sheet(item: $composing) { NewPostSheet(model: model, moment: $0.moment) { reload() } }
        .sheet(item: $viewing) { MomentSheet(model: model, post: $0) { reload() } }
    }

    private var momentStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                Button { composing = Composing(moment: true) } label: {
                    bubble("Thêm") { Image(systemName: "plus").font(.title2).foregroundStyle(Theme.accent) }
                }
                .buttonStyle(.plain)
                ForEach(moments) { moment in
                    Button { viewing = moment } label: {
                        bubble(moment.author_name) {
                            Avatar(user: User(id: moment.author_id, display_name: moment.author_name), size: 50)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func bubble(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 4) {
            content()
                .frame(width: 56, height: 56)
                .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
            Text(title).font(.caption).lineLimit(1).frame(width: 70)
        }
        .contentShape(Rectangle())
    }

    private func reload() {
        model.perform {
            guard let session = model.session else { return }
            moments = try await session.posts(moment: true)
            posts = try await session.posts()
            more = posts.count == 20
        }
    }

    private func older() {
        model.perform {
            guard let session = model.session, let last = posts.last else { return }
            let next = try await session.posts(before: last.seq)
            posts += next
            more = next.count == 20
        }
    }
}

/// Ảnh của một bài, tải khi hiện ra.
struct PostImage: View {
    let model: AppModel
    let postId: String
    let index: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else { Theme.field.frame(height: 160) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: "\(postId)/\(index)") {
            guard let data = try? await model.session?.postImage(postId, index) else { return }
            image = NSImage(data: data)
        }
    }
}

struct PostCard: View {
    let model: AppModel
    @State var post: Post
    let changed: () -> Void
    @State private var comments: [Comment]?
    @State private var draft = ""

    private var mine: Bool { post.author_id == model.session?.me.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Avatar(user: User(id: post.author_id, display_name: post.author_name), size: 38)
                VStack(alignment: .leading) {
                    Text(post.author_name).bold()
                    if let date = post.date {
                        Text("\(Timeline.dayLabel(date)) \(Timeline.time(date))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if mine {
                    IconButton(icon: "trash", title: "Xoá bài") {
                        model.perform {
                            try await model.session?.deletePost(post.id)
                            changed()
                        }
                    }
                }
            }
            if !post.text.isEmpty { Text(post.text).textSelection(.enabled) }
            if post.image_count > 0 {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: min(post.image_count, 2))) {
                    ForEach(0..<post.image_count, id: \.self) { PostImage(model: model, postId: post.id, index: $0) }
                }
            }
            HStack(spacing: 18) {
                Button { toggleLike() } label: {
                    Label("\(post.likes)", systemImage: post.liked ? "heart.fill" : "heart")
                        .foregroundStyle(post.liked ? .red : .primary)
                }
                .accessibilityLabel(post.liked ? "Bỏ thích" : "Thích")
                Button { comments == nil ? loadComments() : (comments = nil) } label: {
                    Label("\(post.comments)", systemImage: "bubble.right")
                }
                .accessibilityLabel("Bình luận")
            }
            .buttonStyle(.plain)
            if let comments {
                Divider()
                ForEach(comments) { comment in
                    HStack(alignment: .top) {
                        Text("\(Text(comment.author_name).bold())  \(comment.text)").textSelection(.enabled)
                        Spacer()
                        if mine || comment.author_id == model.session?.me.id {
                            Button { remove(comment) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Xoá bình luận")
                        }
                    }
                }
                TextField("Viết bình luận rồi Enter", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
            }
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func toggleLike() {
        model.perform {
            let on = !post.liked
            try await model.session?.like(on, postId: post.id)
            post.liked = on
            post.likes += on ? 1 : -1
        }
    }

    private func loadComments() {
        model.perform {
            comments = try await model.session?.comments(post.id)
            post.comments = comments?.count ?? post.comments
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.perform {
            try await model.session?.comment(text, postId: post.id)
            draft = ""
            loadComments()
        }
    }

    private func remove(_ comment: Comment) {
        model.perform {
            try await model.session?.deleteComment(comment.id, postId: post.id)
            loadComments()
        }
    }
}

struct NewPostSheet: View {
    let model: AppModel
    let moment: Bool
    let posted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var files: [URL] = []
    @State private var picking = false
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(moment ? "Khoảnh khắc 24 giờ" : "Đăng bài").font(.headline)
            Text("Bạn bè đều thấy. Không mã hoá đầu cuối.").font(.caption).foregroundStyle(.secondary)
            TextField(moment ? "Vài chữ…" : "Bạn đang nghĩ gì?", text: $text, axis: .vertical)
                .lineLimit(3...8)
            HStack {
                Button(moment ? "Chọn ảnh…" : "Chọn ảnh (tối đa 4)…") { picking = true }
                if !files.isEmpty {
                    Text(files.map(\.lastPathComponent).joined(separator: ", ")).font(.caption).lineLimit(1)
                    Button("Bỏ ảnh") { files = [] }
                }
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Huỷ") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Đăng", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(sending || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 420)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image], allowsMultipleSelection: !moment) { result in
            if case .success(let urls) = result { files = Array(urls.prefix(moment ? 1 : 4)) }
        }
    }

    private func send() {
        sending = true
        model.perform {
            defer { sending = false }
            let images = try files.map { url in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= maxFileSize
                else { throw APIError("file_too_large") }
                return try Data(contentsOf: url)
            }
            try await model.session?.createPost(text, images: images, moment: moment)
            posted()
            dismiss()
        }
    }
}

struct MomentSheet: View {
    let model: AppModel
    let post: Post
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            PostCard(model: model, post: post) {
                changed()
                dismiss()
            }
            Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(12)
        .frame(width: 440)
        .frame(maxHeight: 640)
    }
}
