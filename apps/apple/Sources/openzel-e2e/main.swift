// Kiểm thử đầu cuối: hai client Swift thật qua server thật.
// Cần server chạy sẵn. Không dùng Keychain, dữ liệu ghi vào thư mục tạm.
import CryptoKit
import Foundation
import OpenZelKit

struct FixedKey: KeyProvider {
    let value = SymmetricKey(size: .bits256)
    func key(for userId: String) throws -> SymmetricKey { value }
}

func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL"): \(what)")
    if !ok { exit(1) }
}

let server = URL(string: ProcessInfo.processInfo.environment["OPENZEL_URL"] ?? "http://127.0.0.1:8080")!
let root = FileManager.default.temporaryDirectory.appendingPathComponent("openzel-e2e-\(UUID())")
let keys = FixedKey()

func newPhone() -> String { "+1" + String(format: "%010d", Int.random(in: 0..<10_000_000_000)) }

func signIn(_ phone: String, _ folder: String) async throws -> Session {
    let session = try await Session.login(
        server: server, phone: phone, password: "mat-khau-thu",
        directory: root.appendingPathComponent(folder), keys: keys)
    try await session.connect()
    return session
}

func texts(_ session: Session, _ peer: String) async -> [String] {
    await session.chats().first { $0.id == peer }?.lines.filter { $0.kind != .notice }.map(\.text) ?? []
}

/// Chờ tin đẩy tới, tối đa 5 giây.
func eventually(_ what: String, _ condition: () async -> Bool) async {
    for _ in 0..<50 {
        if await condition() { return check(true, what) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    check(false, what)
}

let (phoneA, phoneB) = (newPhone(), newPhone())
try await Session.register(server: server, phone: phoneA, password: "mat-khau-thu", name: "An")
try await Session.register(server: server, phone: phoneB, password: "mat-khau-thu", name: "Binh")
var a = try await signIn(phoneA, "a")
var b = try await signIn(phoneB, "b")
let bUser = try await a.find(phone: phoneB)

try await a.send("chao Binh", to: bUser)
await eventually("B nhan tin realtime") { await texts(b, a.me.id) == ["chao Binh"] }
check(await b.chats().first?.pending == true, "nguoi la nam o tin nhan cho")
try await b.send("chao An", to: a.me)
await eventually("A nhan tra loi") { await texts(a, bUser.id) == ["chao Binh", "chao An"] }

// B tat app, A gui, B mo lai tren cung may.
await b.logout()
for i in 1...3 { try await a.send("offline \(i)", to: bUser) }
b = try await signIn(phoneB, "b")
await eventually("nhan bu dung thu tu sau khi mo lai") {
    await texts(b, a.me.id) == ["chao Binh", "chao An", "offline 1", "offline 2", "offline 3"]
}

// B dang nhap may moi.
let newB = try await signIn(phoneB, "b2")
try await Task.sleep(for: .milliseconds(500))
try await a.sync()
try await a.send("gui may moi", to: bUser)
await eventually("may moi nhan duoc") { await texts(newB, a.me.id) == ["gui may moi"] }
try await newB.send("tu may moi", to: a.me)
await eventually("A nhan tu may moi") { await texts(a, bUser.id).last == "tu may moi" }

// Dang nhap lai may cu: duoc coi la may moi, giu lich su.
b = try await signIn(phoneB, "b")
try await a.sync()
try await a.send("ve may cu", to: bUser)
await eventually("may cu vao lai, giu lich su") {
    let lines = await texts(b, a.me.id)
    return lines.first == "chao Binh" && lines.last == "ve may cu"
}

// File du lieu tren may khong doc duoc.
let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "bin" }
check(!files.isEmpty && files.allSatisfy {
    (try? Data(contentsOf: $0))?.range(of: Data("chao Binh".utf8)) == nil
}, "du lieu tren may da ma hoa")

try await b.block(a.me.id)
try await a.send("bi chan", to: bUser)
check(await a.chats().first?.lines.last?.failed == "cannot_send", "bi chan thi tin bao loi")
try FileManager.default.removeItem(at: root)
print("XONG")
exit(0)
