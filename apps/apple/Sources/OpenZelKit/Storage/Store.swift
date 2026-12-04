import CryptoKit
import Foundation
import SQLite3
import Security

public struct ChatLine: Codable, Identifiable, Hashable {
    public enum Kind: String, Codable { case mine, theirs, notice }
    public var id: String
    public var kind: Kind
    public var text: String
    /// `nil` khi tin của mình chưa được server xác nhận.
    public var seq: Int?
    public var failed: String?
    /// Giờ server nhận tin; tin đang gửi dùng giờ của máy. Dữ liệu cũ không có.
    public var date: Date?
    public var file: FileRef?
    public var reply: Quote?
    /// Cảm xúc theo id người thả.
    public var reactions: [String: String]?
    public var recalled: Bool?
    public var poll: Poll?
    public var edited: Bool?
    public var sticker: Bool?
    /// Giờ cần nhắc lại tin này, chỉ trên máy này.
    public var remindAt: Date?
    /// Id người gửi; chỉ ghi trong nhóm.
    public var sender: String?
}

public struct Chat: Codable, Identifiable, Hashable {
    public var peer: User
    public var conversationId: String?
    public var pending = false
    public var lines: [ChatLine] = []
    var lastSeq = 0
    var joined = false
    /// Mã an toàn của nhóm hiện tại, và mã người dùng đã so khớp.
    public var safetyNumber: String?
    public var verifiedNumber: String?
    public var keyChanged: Bool { verifiedNumber != nil && verifiedNumber != safetyNumber }
    /// Số tin đến chưa mở xem. Optional để đọc được dữ liệu của bản trước.
    public var unread: Int?
    /// Người kia đã xem tới `seq` này.
    public var peerReadSeq: Int?
    /// "Đã xem" cuối cùng mình đã gửi.
    var sentReadSeq: Int?
    /// Có nghĩa đây là nhóm; khi đó `peer` mang id và tên nhóm.
    public var members: [GroupMember]?
    /// Id các tin được ghim chung, cũ trước.
    public var pins: [String]?
    public var pinnedLines: [ChatLine] {
        (pins ?? []).compactMap { id in lines.first { $0.id == id && $0.kind != .notice && $0.recalled != true } }
    }
    /// Trong nhóm: mỗi người khác đã xem tới `seq` nào.
    public var reads: [String: Int]?
    /// Tên những người đã xem tới tin có `seq` này.
    public func readers(of seq: Int) -> [String] {
        (members ?? []).filter { (reads?[$0.id] ?? 0) >= seq }.map(\.display_name)
    }
    public var adminsOnly: Bool?
    public var approval: Bool?
    /// Chỉ trưởng và phó nhóm nhận được hai mục này.
    public var linkCode: String?
    public var requests: [JoinRequest]?
    /// Phiên bản ảnh nhóm.
    public var avatar: String?
    public func member(_ userId: String) -> GroupMember? { members?.first { $0.id == userId } }
    /// Nhóm chỉ cho trưởng, phó gửi tin và mình không phải.
    public func isReadOnly(for userId: String) -> Bool { adminsOnly == true && member(userId)?.manages != true }
    /// Mình không còn trong nhóm.
    public var left: Bool?
    public var isGroup: Bool { members != nil }
    public func name(of userId: String) -> String? { members?.first { $0.id == userId }?.display_name }
    /// Ghim và tắt thông báo chỉ áp dụng trên máy này.
    public var pinned: Bool?
    public var muted: Bool?
    /// Chữ đang gõ dở và nhãn phân loại, chỉ trên máy này.
    public var draft: String?
    public var label: String?
    public static let labels = ["Gia đình", "Công việc", "Bạn bè", "Trả lời sau"]
    /// Các tin đã đến giờ nhắc.
    public func reminders(at now: Date) -> [ChatLine] {
        lines.filter { line in line.remindAt.map { $0 <= now } ?? false }
    }
    /// Tin thật gần nhất, bỏ qua thông báo hệ thống.
    public var lastMessage: ChatLine? { lines.last { $0.kind != .notice } }
    public var lastActivity: Date { lines.last { $0.date != nil }?.date ?? .distantPast }
    public var id: String { peer.id }

    /// Các dòng chứa `query`, không phân biệt hoa thường và dấu tiếng Việt.
    public func matches(_ query: String) -> [ChatLine] {
        lines.filter { $0.kind != .notice && Chat.contains($0.text, query) }
    }

    public static func contains(_ text: String, _ query: String) -> Bool {
        // `đ` không phải chữ có dấu theo Unicode nên phải đổi riêng.
        func plain(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: "đ", with: "d")
        }
        return plain(text).contains(plain(query))
    }
}

struct Outgoing: Codable, Equatable {
    let peerId: String
    let clientMsgId: String
    let epoch: UInt64
    let ciphertext: Data
    /// Bản rõ, để mã hoá lại khi khoá nhóm đổi. Dữ liệu cũ không có.
    var content: Data?
}

/// Mọi thứ app cần nhớ. Trạng thái MLS và tin nhắn nằm chung một file,
/// nên mỗi lần ghi là nguyên tử: không lệch nhau khi app bị tắt giữa chừng.
struct Snapshot: Codable {
    var device = Data()
    var deviceId: String?
    var chats: [String: Chat] = [:]
    var outbox: [Outgoing] = []
}

public protocol KeyProvider {
    func key(for userId: String) throws -> SymmetricKey
}

/// Khoá mã hoá file dữ liệu, giữ trong Keychain.
public struct KeychainKeys: KeyProvider {
    public init() {}

    public func key(for userId: String) throws -> SymmetricKey {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "openzel.storage",
            kSecAttrAccount: userId,
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data { return SymmetricKey(data: data) }
        // Chỉ tạo khoá mới khi chắc chắn chưa có, để không làm mất dữ liệu cũ.
        guard status == errSecItemNotFound else { throw APIError("keychain_\(status)") }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let added = SecItemAdd(query.merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw APIError("keychain_\(added)") }
        return key
    }
}

/// Giữ khoá file để một tài khoản không bị mở hai lần cùng lúc.
final class FileLock {
    private var descriptor: Int32
    var held: Bool { descriptor >= 0 }

    init(_ url: URL) throws {
        descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw APIError("storage") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            descriptor = -1
            throw APIError("already_open")
        }
    }

    func release() {
        if held { close(descriptor) }
        descriptor = -1
    }

    deinit { release() }
}

/// Chỉ dùng khi phát triển: khoá nằm trong file cạnh dữ liệu, để không bị Keychain hỏi.
/// Ai đọc được thư mục thì giải mã được, nên bản phát hành phải dùng `KeychainKeys`.
public struct FileKeys: KeyProvider {
    private let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func key(for userId: String) throws -> SymmetricKey {
        let file = directory.appendingPathComponent("\(userId).key")
        if FileManager.default.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            guard data.count == 32 else { throw APIError("storage") }
            return SymmetricKey(data: data)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        guard FileManager.default.createFile(
            atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw APIError("storage") }
        return key
    }
}

/// SQLite, mỗi giá trị được mã hoá bằng AES-GCM và gắn với khoá dòng của nó.
/// Tên khoá không chứa id người chat ở dạng đọc được.
/// Chỉ dùng từ một chỗ tại một thời điểm (`Session.queue`).
final class Store {
    let lock: FileLock
    let directory: URL
    private let key: SymmetricKey
    private var db: OpaquePointer?
    private let legacy: URL
    /// Những gì đang nằm trên đĩa, để chỉ ghi phần đã đổi.
    private var saved = Snapshot()
    private var order: [String: Int] = [:]
    private var nextOrder = 0

    private struct ChatRow: Codable { let chat: Chat }
    private struct LineRow: Codable { let peerId: String; let order: Int; let line: ChatLine }

    init(directory: URL, userId: String, keys: KeyProvider) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        lock = try FileLock(directory.appendingPathComponent("\(userId).lock"))
        key = try keys.key(for: userId)
        legacy = directory.appendingPathComponent("\(userId).bin")
        let file = directory.appendingPathComponent("\(userId).db")
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw APIError("storage") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try execute("PRAGMA synchronous = FULL")
        try execute("PRAGMA secure_delete = ON")
        try execute("CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v BLOB NOT NULL) WITHOUT ROWID")
    }

    deinit { sqlite3_close(db) }

    func load() throws -> Snapshot? {
        var snapshot = Snapshot()
        var lines: [LineRow] = []
        var found = false
        let statement = try prepare("SELECT k, v FROM kv")
        defer { sqlite3_finalize(statement) }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            found = true
            let name = String(cString: sqlite3_column_text(statement, 0))
            let count = Int(sqlite3_column_bytes(statement, 1))
            let sealed = Data(bytes: sqlite3_column_blob(statement, 1), count: count)
            let plain = try AES.GCM.open(
                AES.GCM.SealedBox(combined: sealed), using: key, authenticating: Data(name.utf8))
            let decoder = JSONDecoder()
            if name == "device" {
                snapshot.device = plain
            } else if name == "deviceId" {
                snapshot.deviceId = String(decoding: plain, as: UTF8.self)
            } else if name == "outbox" {
                snapshot.outbox = try decoder.decode([Outgoing].self, from: plain)
            } else if name.hasPrefix("chat:") {
                let chat = try decoder.decode(ChatRow.self, from: plain).chat
                snapshot.chats[chat.id] = chat
            } else {
                let row = try decoder.decode(LineRow.self, from: plain)
                order[name] = row.order
                nextOrder = max(nextOrder, row.order + 1)
                lines.append(row)
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw APIError("storage") }
        if !found { return try migrateLegacy() }
        for row in lines.sorted(by: { $0.order < $1.order }) {
            snapshot.chats[row.peerId]?.lines.append(row.line)
        }
        saved = snapshot
        return snapshot
    }

    /// Bản trước lưu cả trạng thái trong một file mã hoá.
    private func migrateLegacy() throws -> Snapshot? {
        guard FileManager.default.fileExists(atPath: legacy.path) else { return nil }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: legacy))
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: AES.GCM.open(box, using: key))
        try save(snapshot)
        try FileManager.default.removeItem(at: legacy)
        return snapshot
    }

    func save(_ snapshot: Snapshot) throws {
        // Đã đăng xuất thì không được ghi đè lên phiên mở sau.
        guard lock.held else { throw APIError("closed") }
        var order = self.order
        var nextOrder = self.nextOrder
        try execute("BEGIN IMMEDIATE")
        do {
            if snapshot.device != saved.device { try put("device", snapshot.device) }
            if snapshot.deviceId != saved.deviceId, let id = snapshot.deviceId { try put("deviceId", Data(id.utf8)) }
            if snapshot.outbox != saved.outbox { try put("outbox", JSONEncoder().encode(snapshot.outbox)) }
            for (peerId, chat) in snapshot.chats {
                let old = saved.chats[peerId]
                var header = chat
                header.lines = []
                var oldHeader = old
                oldHeader?.lines = []
                if header != oldHeader {
                    try put("chat:\(tag(peerId))", JSONEncoder().encode(ChatRow(chat: header)))
                }
                if chat.lines == old?.lines { continue }
                var before: [String: ChatLine] = [:]
                for line in old?.lines ?? [] { before[lineKey(peerId, line)] = line }
                for line in chat.lines {
                    let name = lineKey(peerId, line)
                    if before.removeValue(forKey: name) == line { continue }
                    if order[name] == nil {
                        order[name] = nextOrder
                        nextOrder += 1
                    }
                    let row = LineRow(peerId: peerId, order: order[name]!, line: line)
                    try put(name, JSONEncoder().encode(row))
                }
                for name in before.keys {
                    try remove(name)
                    order[name] = nil
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        saved = snapshot
        self.order = order
        self.nextOrder = nextOrder
    }

    private func tag(_ value: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key)
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func lineKey(_ peerId: String, _ line: ChatLine) -> String {
        "line:\(tag(peerId)):\(line.kind.rawValue):\(line.id)"
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw APIError("storage") }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw APIError("storage") }
        return statement
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func put(_ name: String, _ plain: Data) throws {
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(name.utf8)).combined!
        let statement = try prepare("INSERT OR REPLACE INTO kv (k, v) VALUES (?1, ?2)")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, Self.transient)
        _ = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw APIError("storage") }
    }

    private func remove(_ name: String) throws {
        let statement = try prepare("DELETE FROM kv WHERE k = ?1")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw APIError("storage") }
    }
}
