import AppKit
import OpenZelKit
import SwiftUI

struct ChatView: View {
    @Bindable var model: AppModel
    let peer: User
    @State var draft = ""
    @State var showingNumber = false
    @State var editingId: String?
    /// Chữ đang gõ trước khi bấm sửa, trả lại sau khi sửa xong.
    @State var savedDraft = ""
    @State var searching = false
    @State var search = ""
    @State var match = 0
    @State var shown = 50
    @State var pickingFile = false
    @State var replyingId: String?
    @State var forwarding: ChatLine?
    @State var showingGroup = false
    @State var showingProfile = false
    @State var showingMedia = false
    @AppStorage("showInfo") var showingInfo = false
    @State var pickingEmoji = false
    @State var pickingSticker = false
    @State var viewing: ChatLine?
    @State var creatingPoll = false
    @State var recorder = VoiceRecorder()
    @FocusState var typingFocused: Bool
    @Environment(\.controlActiveState) var windowState

    var chat: Chat? { model.chats.first { $0.id == peer.id } }
    /// Tin đang trả lời; bị thu hồi hay xoá thì thôi.
    var replying: ChatLine? {
        chat?.lines.first { $0.id == replyingId && $0.kind != .notice && $0.recalled != true }
    }
    /// Tên nhắc được trong nhóm, trừ mình.
    var mentionNames: [String] {
        guard let members = chat?.members else { return [] }
        return [Mentions.everyone] + members.filter { $0.id != model.session?.me.id }.map(\.display_name)
    }
    var suggestions: [String] { Mentions.suggestions(for: draft, names: mentionNames) }
    var readOnly: Bool { chat?.isReadOnly(for: model.session?.me.id ?? "") == true }
    var isBlocked: Bool { model.blocked.contains { $0.id == peer.id } }

    var body: some View {
        HStack(spacing: 0) {
        VStack(spacing: 0) {
            header
            Divider()
            if chat?.pending == true {
                HStack {
                    Text("Người này đang ở mục tin nhắn chờ")
                    Spacer()
                    Button("Chấp nhận") { act { try await $0.accept(peer.id) } }
                    Button("Chặn", role: .destructive) {
                        if confirmed(
                            "Chặn \(peer.display_name)?",
                            "Hai bên không nhắn tin được cho nhau cho tới khi bạn bỏ chặn.", action: "Chặn")
                        {
                            act { try await $0.block(peer.id) }
                        }
                    }
                }
                .padding(8)
                .background(.quaternary)
            }
            if chat?.keyChanged == true {
                HStack {
                    Label("Thiết bị hoặc khoá bảo mật đã thay đổi từ lần bạn so khớp", systemImage: "exclamationmark.shield")
                    Spacer()
                    Button("Xem mã an toàn") { showingNumber = true }
                }
                .padding(8)
                .background(Color.orange.opacity(0.25))
            }
            ScrollViewReader { proxy in
            if searching { searchBar(proxy) }
            if let chat, !chat.pinnedLines.isEmpty { pinBar(chat, proxy) }
            ScrollView {
                LazyVStack(spacing: 2) {
                    if (chat?.lines.count ?? 0) > shown {
                        Button("Xem tin cũ hơn") { shown += 50 }.buttonStyle(.link)
                    } else {
                        intro
                    }
                    let rows = Timeline.albums(Array((chat?.lines ?? []).suffix(shown)))
                    let lines = rows.flatMap { $0 }
                    ForEach(Array(rows.enumerated()), id: \.element.first?.id) { position, row in
                        let line = row[0]
                        let before = rows[..<position].flatMap { $0 }
                        // Thông báo không có giờ: so với tin có giờ gần nhất.
                        let newDay = Timeline.startsDay(line, after: before.last { $0.date != nil }?.date)
                        if newDay, let date = line.date {
                            Text(Timeline.dayLabel(date))
                                .font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                                .padding(.vertical, 8)
                        }
                        let first = newDay || !(before.last.map { Timeline.sameRun($0, line) } ?? false)
                        let next = before.count + row.count
                        let last = next >= lines.count || !Timeline.sameRun(row[row.count - 1], lines[next])
                        // Giờ, "Đã xem" và trạng thái gửi tính theo ảnh cuối của hàng.
                        bubble(row[row.count - 1], album: row, first: first, last: last).padding(.top, first ? 6 : 0)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .background(Theme.canvas)
            }
            if !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(suggestions, id: \.self) { name in
                            Button("@\(name)") {
                                draft = Mentions.complete(draft, with: name)
                                typingFocused = true
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 6)
                }
            }
            if let typing = model.typing[peer.id] {
                Text("\(chat?.name(of: typing.user) ?? peer.display_name) đang gõ…")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            if model.uploading > 0 {
                ProgressView("Đang tải file lên…").controlSize(.small).padding(.horizontal, 12)
            }
            if editingId != nil {
                HStack {
                    Label("Đang sửa tin", systemImage: "pencil").font(.caption.bold())
                    Spacer()
                    Button { stopEditing() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
            if let replying {
                HStack {
                    Image(systemName: "arrowshape.turn.up.left")
                    VStack(alignment: .leading) {
                        Text("Trả lời \(replying.kind == .mine ? "chính bạn" : replying.sender.flatMap { chat?.name(of: $0) } ?? peer.display_name)").font(.caption.bold())
                        Text(replying.text).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Button { replyingId = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
            if chat?.left == true {
                Text("Bạn không còn trong nhóm này").foregroundStyle(.secondary).padding(8)
            } else if readOnly {
                Text("Chỉ trưởng và phó nhóm được gửi tin").foregroundStyle(.secondary).padding(8)
            }
            if let started = recorder.started {
                HStack {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text("Đang ghi âm")
                    Text(started, style: .timer).monospacedDigit()
                    Spacer()
                    Button("Huỷ") { _ = recorder.stop(keep: false) }
                    Button("Gửi") {
                        if let voice = recorder.stop(keep: true) {
                            model.sendVoice(voice.data, name: voice.name, to: peer)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 6)
            }
            composer
        }
        if showingInfo {
            Divider()
            InfoPanel(
                model: model, peer: peer,
                openMedia: { showingMedia = true }, openMembers: { showingGroup = true },
                openProfile: openProfile, openNumber: { showingNumber = true })
        }
        }
        .background(Theme.panel)
        // Đổi hội thoại thì bỏ bản đang ghi.
        .onAppear { draft = chat?.draft ?? "" }
        .onDisappear {
            _ = recorder.stop(keep: false)
            let (text, id, session) = (editingId == nil ? draft : savedDraft, peer.id, model.session)
            model.perform { try await session?.setDraft(text, peerId: id) }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.sendFiles(urls, to: peer) }
        }
        .sheet(item: $viewing) { ImageViewer(model: model, chatId: peer.id, lineId: $0.id) }
        // Chỉ tính là đã đọc khi cửa sổ đang được dùng.
        .onChange(of: chat?.unread, initial: true) { markRead() }
        .onChange(of: windowState) { markRead() }
        .sheet(isPresented: $showingNumber) { safetySheet }
        .sheet(isPresented: $showingGroup) { GroupSheet(model: model, groupId: peer.id) }
        .sheet(isPresented: $showingProfile) { ProfileSheet(model: model, user: peer) }
        .sheet(isPresented: $showingMedia) { MediaSheet(model: model, chatId: peer.id) }
        .sheet(isPresented: $creatingPoll) { NewPollSheet(model: model, group: peer) }
        // Kéo file từ Finder vào khung chat để gửi.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
            guard chat?.left != true, !readOnly, !isBlocked, !files.isEmpty else { return false }
            model.sendFiles(files, to: peer)
            return true
        }
        .sheet(item: $forwarding) { ForwardSheet(model: model, line: $0) }
    }

    func markRead() {
        guard windowState != .inactive, chat?.unread != nil else { return }
        model.perform { try await model.session?.markRead(peer.id) }
    }

    func act(_ work: @escaping (Session) async throws -> Void) { model.update(work) }

}
