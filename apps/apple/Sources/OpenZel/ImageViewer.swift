import AppKit
import OpenZelKit
import SwiftUI

struct Thumbnail: View {
    let model: AppModel
    let file: FileRef
    let size: CGFloat
    let open: () -> Void
    @State private var image: NSImage?

    var body: some View {
        Button(action: open) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFill() } else { Theme.field }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.name)
        .task(id: file.id) {
            guard let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }
}


/// Xem ảnh lớn, chuyển qua lại giữa các ảnh của hội thoại.
struct ImageViewer: View {
    let model: AppModel
    let chatId: String
    @State var lineId: String
    @State private var image: NSImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let photos = (model.chats.first { $0.id == chatId }?.lines ?? [])
            .filter { $0.file?.isImage == true && $0.seq != nil }
        let index = photos.firstIndex { $0.id == lineId }
        let file = index.flatMap { photos[$0].file }
        VStack(spacing: 10) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                IconButton(icon: "chevron.left", title: "Ảnh trước") { if let index { lineId = photos[index - 1].id } }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled((index ?? 0) == 0)
                Text(index.map { "\($0 + 1)/\(photos.count)" } ?? "Ảnh không còn").monospacedDigit()
                IconButton(icon: "chevron.right", title: "Ảnh sau") { if let index { lineId = photos[index + 1].id } }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index.map { $0 + 1 >= photos.count } ?? true)
                Spacer()
                if let file { Button("Lưu…") { model.save(file) } }
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 720, height: 540)
        .task(id: file?.id) {
            image = nil
            guard let file, let data = try? await model.session?.fileData(file) else { return }
            image = NSImage(data: data)
        }
    }
}
