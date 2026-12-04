import AppKit
import OpenZelKit
import SwiftUI

/// Ô nhập, trả lời và sửa tin.
extension ChatView {
    /// Hàng biểu tượng phía trên, ô nhập phía dưới.
    var composer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                IconButton(icon: "face.smiling", title: "Biểu tượng cảm xúc", active: pickingEmoji) { pickingEmoji.toggle() }
                    .popover(isPresented: $pickingEmoji, arrowEdge: .top) {
                        EmojiPicker { draft += $0 }
                    }
                IconButton(icon: "face.dashed", title: "Sticker", active: pickingSticker) { pickingSticker.toggle() }
                    .popover(isPresented: $pickingSticker, arrowEdge: .top) {
                        StickerPicker { sticker in
                            pickingSticker = false
                            model.perform { try await model.session?.sendSticker(sticker, to: peer) }
                        }
                    }
                IconButton(icon: "paperclip", title: "Gửi ảnh hoặc file") { pickingFile = true }
                IconButton(icon: "mic", title: "Ghi tin nhắn thoại") { model.perform { try await recorder.start() } }
                    .disabled(recorder.started != nil)
                if chat?.isGroup == true {
                    IconButton(icon: "chart.bar", title: "Tạo bình chọn") { creatingPoll = true }
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Nhắn tin tới \(peer.display_name)", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...5)
                    .focused($typingFocused)
                    // Enter gửi, Shift+Enter xuống dòng.
                    .onKeyPress(keys: [.return]) { press in
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        send()
                        return .handled
                    }
                    .onChange(of: draft) {
                        if !draft.isEmpty, chat?.pending == false { model.userIsTyping(to: peer.id) }
                    }
                    .padding(.vertical, 7)
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        model.perform { try await model.session?.send("👍", to: peer) }
                    } label: { Text("👍").font(.system(size: 22)).frame(width: 36, height: 32) }
                        .buttonStyle(.plain)
                        .help("Gửi nhanh 👍")
                } else {
                    Button("GỬI", action: send)
                        .buttonStyle(.plain)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(height: 32)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
        .background(Theme.panel)
        .disabled(chat?.left == true || readOnly)
    }

    func startEditing(_ line: ChatLine) {
        if editingId == nil { savedDraft = draft }
        replyingId = nil
        editingId = line.id
        draft = line.text
        typingFocused = true
    }

    func stopEditing() {
        editingId = nil
        draft = savedDraft
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 4000 else { model.error = "Tin dài quá 4000 ký tự"; return }
        if let editing = editingId {
            stopEditing()
            model.perform { try await model.session?.edit(editing, text: text, peer: peer) }
            return
        }
        draft = ""
        let quoted = replying
        replyingId = nil
        model.perform { try await model.session?.send(text, to: peer, replyingTo: quoted) }
    }
}
