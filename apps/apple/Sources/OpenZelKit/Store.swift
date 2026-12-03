import CryptoKit
import Foundation
import Security

public struct ChatLine: Codable, Identifiable, Hashable {
    public enum Kind: String, Codable { case mine, theirs, notice }
    public var id: String
    public var kind: Kind
    public var text: String
    /// `nil` khi tin của mình chưa được server xác nhận.
    public var seq: Int?
    public var failed: String?
}

public struct Chat: Codable, Identifiable, Hashable {
    public var peer: User
    public var conversationId: String?
    public var pending = false
    public var lines: [ChatLine] = []
    var lastSeq = 0
    var joined = false
    public var id: String { peer.id }
}

struct Outgoing: Codable {
    let peerId: String
    let clientMsgId: String
    let epoch: UInt64
    let ciphertext: Data
}

/// Mọi thứ app cần nhớ. Trạng thái MLS và tin nhắn nằm chung một file,
/// nên mỗi lần ghi là nguyên tử: không lệch nhau khi app bị tắt giữa chừng.
struct Snapshot: Codable {
    var device = Data()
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

struct Store {
    private let file: URL
    private let key: SymmetricKey

    init(directory: URL, userId: String, keys: KeyProvider) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("\(userId).bin")
        key = try keys.key(for: userId)
    }

    func load() throws -> Snapshot? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        return try JSONDecoder().decode(Snapshot.self, from: AES.GCM.open(box, using: key))
    }

    func save(_ snapshot: Snapshot) throws {
        let sealed = try AES.GCM.seal(JSONEncoder().encode(snapshot), using: key)
        try sealed.combined!.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
