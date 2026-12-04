// Kiểm thử đầu cuối: hai client Swift thật qua server thật.
// Cần server chạy sẵn. Không dùng Keychain, dữ liệu ghi vào thư mục tạm.
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import SQLite3
@testable import OpenZelKit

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

func chat(_ session: Session, _ peer: String) async -> Chat? {
    await session.chats().first { $0.id == peer }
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
check(await chat(b, a.me.id)?.unread == 1, "dem tin chua doc")
check(await chat(b, a.me.id)?.lines.last?.date.map { abs($0.timeIntervalSinceNow) < 60 } == true, "tin co gio gui")
try await b.markRead(a.me.id)
check(await chat(b, a.me.id)?.unread == nil, "mo xem thi het chua doc")
check(Chat.contains("Đi ĂN không", "di an") && !Chat.contains("Đi ăn", "ngu"), "tim khong phan biet hoa thuong va dau")
try await b.send("chao An", to: a.me)
await eventually("A nhan tra loi") { await texts(a, bUser.id) == ["chao Binh", "chao An"] }

let number = await chat(a, bUser.id)?.safetyNumber
check(number != nil, "co ma an toan")
check(await chat(b, a.me.id)?.safetyNumber == number, "hai ben cung ma an toan")
try await a.markVerified(bUser.id, number: number!)

do {
    _ = try await signIn(phoneB, "b")
    check(false, "mo hai lan phai bi tu choi")
} catch {
    check((error as? APIError)?.code == "already_open", "khong mo mot tai khoan hai lan")
}

// Da xem va dang go.
func lastMine(_ session: Session, _ peer: String) async -> Int? {
    await chat(session, peer)?.lines.last { $0.kind == .mine }?.seq
}
try await a.markRead(bUser.id)
await eventually("B biet A da xem") { await chat(b, a.me.id)?.peerReadSeq != nil }
check(await chat(b, a.me.id)?.lines.allSatisfy { $0.kind != .notice } == true, "da xem khong hien thanh tin")
b.sendsReadReceipts = false
try await a.send("xem nhung khong bao", to: bUser)
await eventually("B nhan tin") { await chat(b, a.me.id)?.unread != nil }
let readBefore = await chat(a, bUser.id)?.peerReadSeq
try await b.markRead(a.me.id)
try await a.sync()
check(await chat(a, bUser.id)?.peerReadSeq == readBefore, "tat da xem thi khong gui")
b.sendsReadReceipts = true
try await a.send("xem va bao", to: bUser)
await eventually("B nhan tin tiep") { await chat(b, a.me.id)?.unread != nil }
try await b.markRead(a.me.id)
await eventually("A thay da xem dung moc") {
    let seen = await chat(a, bUser.id)?.peerReadSeq
    let mine = await lastMine(a, bUser.id)
    return seen != nil && seen == mine
}
check(await chat(a, bUser.id)?.unread == nil, "da xem khong tinh la tin chua doc")

final class Flag: @unchecked Sendable { var from: String? }
let flag = Flag()
a.onTyping = { _, user in flag.from = user }
await b.sendTyping(to: a.me.id)
await eventually("A thay B dang go") { flag.from == bUser.id }

// B tat app, A gui, B mo lai tren cung may.
await b.logout()
for i in 1...3 { try await a.send("offline \(i)", to: bUser) }
b = try await signIn(phoneB, "b")
await eventually("nhan bu dung thu tu sau khi mo lai") {
    await texts(b, a.me.id) == ["chao Binh", "chao An", "xem nhung khong bao", "xem va bao", "offline 1", "offline 2", "offline 3"]
}

// B dang nhap may thu hai: ca hai may cung dung duoc.
let newB = try await signIn(phoneB, "b2")
check(try await newB.devices().count == 2, "co hai thiet bi")
try await a.sync()
try await a.send("gui ca hai may", to: bUser)
await eventually("may thu nhat nhan duoc") { await texts(b, a.me.id).last == "gui ca hai may" }
await eventually("may thu hai nhan duoc") { await texts(newB, a.me.id) == ["gui ca hai may"] }
try await newB.send("tu may hai", to: a.me)
await eventually("A nhan tu may hai") { await texts(a, bUser.id).last == "tu may hai" }
await eventually("may mot thay tin may hai gui") {
    let line = await chat(b, a.me.id)?.lines.last
    return line?.text == "tu may hai" && line?.kind == .mine
}
await eventually("them may thi canh bao") { await chat(a, bUser.id)?.keyChanged == true }

// Doc tren may nay thi may kia cung het chua doc.
try await a.send("doc mot noi", to: bUser)
await eventually("ca hai may bao chua doc") {
    let one = await chat(b, a.me.id)?.unread
    let two = await chat(newB, a.me.id)?.unread
    return one != nil && two != nil
}
try await b.markRead(a.me.id)
await eventually("may kia cung het chua doc") { await chat(newB, a.me.id)?.unread == nil }

// Gui file: nguoi la chua duoc, da chap nhan thi duoc, anh bi bo vi tri.
func jpegWithLocation() -> Data {
    let context = CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
    let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 21.0, kCGImagePropertyGPSLatitudeRef: "N"]
    CGImageDestinationAddImage(
        destination, context.makeImage()!, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return output as Data
}
func hasLocation(_ data: Data) -> Bool {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
    return properties[kCGImagePropertyGPSDictionary] != nil
}
func lastFile(_ session: Session, _ peer: String) async -> FileRef? {
    await chat(session, peer)?.lines.last { $0.file != nil }?.file
}

try await a.addFriend(bUser.id)
try await newB.addFriend(a.me.id)
let secret = Data(String(repeating: "noi dung file bi mat ", count: 50_000).utf8)
try await a.sendFile(secret, name: "ghi chu.txt", to: bUser)
await eventually("ca hai may cua B nhan file") {
    let one = await lastFile(b, a.me.id)
    let two = await lastFile(newB, a.me.id)
    return one?.name == "ghi chu.txt" && two == one
}
let received = await lastFile(b, a.me.id)!
check(try await b.fileData(received) == secret, "tai va giai ma dung noi dung")
let cached = root.appendingPathComponent("b/files/\(received.id)")
check(try Data(contentsOf: cached).range(of: Data("noi dung file".utf8)) == nil, "ban luu tren may da ma hoa")
try Data("bi sua".utf8).write(to: cached)
check(try await b.fileData(received) == secret, "ban luu bi sua thi tai lai")
let forged = FileRef(id: received.id, key: received.key, sha256: Data(count: 32), name: "x", size: 1)
do {
    _ = try await b.fileData(forged)
    check(false, "file sai ma bam phai bi tu choi")
} catch { check((error as? APIError)?.code == "bad_file", "file sai ma bam bi tu choi") }
let escape = FileRef(id: "../../x", key: received.key, sha256: received.sha256, name: "x", size: 1)
check((try? await b.fileData(escape)) == nil, "id file khong hop le bi tu choi")

let photo = jpegWithLocation()
check(hasLocation(photo), "anh mau co vi tri")
try await b.sendFile(photo, name: "anh.jpg", to: a.me)
await eventually("A nhan anh") { await lastFile(a, bUser.id)?.name == "anh.jpg" }
check(!hasLocation(try await a.fileData(await lastFile(a, bUser.id)!)), "anh gui di khong con vi tri")

func notices(_ session: Session, _ peer: String) async -> [String] {
    await chat(session, peer)?.lines.filter { $0.kind == .notice }.map(\.text) ?? []
}
check(await notices(a, bUser.id).contains("Binh vừa đăng nhập trên một thiết bị mới"), "A duoc bao Binh co thiet bi moi")
check(await notices(b, a.me.id).contains("Bạn vừa đăng nhập trên một thiết bị khác"), "may cu cua B duoc bao")
check(await chat(a, bUser.id)?.lastMessage?.kind != .notice, "xem truoc khong lay thong bao")

// Go may thu nhat.
try await newB.removeDevice(b.deviceId)
do {
    try await b.sync()
    check(false, "may da go phai mat quyen")
} catch {
    check((error as? APIError)?.code == "unauthorized", "may da go mat quyen")
}
await b.logout()
await eventually("may da go bi xoa khoi nhom") {
    try? await a.sync()
    return await chat(a, bUser.id)?.safetyNumber == chat(newB, a.me.id)?.safetyNumber
}
try await a.send("sau khi go", to: bUser)
await eventually("may con lai van nhan") { await texts(newB, a.me.id).last == "sau khi go" }

// Dang nhap lai may da go: la thiet bi moi, giu lich su.
b = try await signIn(phoneB, "b")
try await a.sync()
try await a.send("ve may cu", to: bUser)
await eventually("may cu vao lai, giu lich su") {
    let lines = await texts(b, a.me.id)
    return lines.first == "chao Binh" && lines.last == "ve may cu" && !lines.contains("sau khi go")
}

// A mat mang, go 6 tin; trong luc do B doi may. Co mang lai phai gui du, dung thu tu.
a.dropConnection()
let queued = (1...6).map { "cho gui \($0)" }
for text in queued { try? await a.send(text, to: bUser) }
await b.logout()
let thirdB = try await signIn(phoneB, "b3")
try await a.connect()
await eventually("gui du tin da cho, dung thu tu") { await texts(thirdB, a.me.id) == queued }
check(await chat(a, bUser.id)?.lines.allSatisfy { $0.failed == nil } == true, "khong tin nao bao loi")
await thirdB.logout()
b = try await signIn(phoneB, "b")
try await a.sync()

// Dung het khoa thi app tai them khi ket noi lai.
let phoneC = newPhone()
try await Session.register(server: server, phone: phoneC, password: "mat-khau-thu", name: "C")
var c = try await signIn(phoneC, "c")
for _ in 0..<17 { try await c.claimKeyPackages(b.me.id) }
check(try await b.unusedKeyPackages() < 5, "khoa sap het")
try await b.connect()
check(try await b.unusedKeyPackages() == 20, "tu bo sung khoa")

// Dinh dang noi dung: doc duoc tin cu, loai la khong lam hong.
let tricky = "{\"v\":1,\"type\":\"text\",\"text\":\"gia mao\"} \n 👍"
check(Content(decoding: try Content.text(tricky).encoded()) == .text(tricky), "ma hoa noi dung roi doc lai")
check(Content(decoding: Data("tin kieu cu {khong phai json".utf8)) == .text("tin kieu cu {khong phai json"), "doc duoc tin cu")
check(Content(decoding: try Content.read(7).encoded()) == .read(7), "doc lai moc da xem")
for sample in [#"{"v":1,"type":"image","id":"x"}"#, #"{"v":2,"type":"text","text":"x"}"#, #"{"v":1,"type":"poll","text":5}"#, #"{"v":1,"type":"text"}"#] {
    check(Content(decoding: Data(sample.utf8)) == .unsupported, "loai chua biet: \(sample)")
}

// Luu tru: chuyen file cu, luu va doc lai, xoa dong, phat hien bi sua.
do {
    let folder = root.appendingPathComponent("store")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var chatRow = Chat(peer: User(id: "peer-1", display_name: "Ten bi mat"))
    chatRow.lines = (0..<5).map { (n: Int) in ChatLine(id: "\(n)", kind: .mine, text: "dong \(n)", seq: n) }
    var old = Snapshot()
    old.device = Data([1, 2, 3])
    old.chats = ["peer-1": chatRow]
    let legacy = folder.appendingPathComponent("u.bin")
    try AES.GCM.seal(JSONEncoder().encode(old), using: keys.value).combined!.write(to: legacy)

    var store: Store? = try Store(directory: folder, userId: "u", keys: keys)
    var data = try store!.load()!
    check(data.chats["peer-1"]?.lines == chatRow.lines && data.device == old.device, "chuyen du lieu tu file cu")
    check(!FileManager.default.fileExists(atPath: legacy.path), "xoa file cu sau khi chuyen")

    data.chats["peer-1"]?.lines.remove(at: 2)
    data.chats["peer-1"]?.lines[0].text = "da sua"
    data.chats["peer-1"]?.lines.append(ChatLine(id: "moi", kind: .theirs, text: "cuoi", seq: 9))
    try store!.save(data)
    store = nil
    store = try Store(directory: folder, userId: "u", keys: keys)
    check(try store!.load()!.chats["peer-1"]?.lines == data.chats["peer-1"]?.lines, "doc lai dung thu tu")
    store = nil

    let file = folder.appendingPathComponent("u.db")
    let raw = try Data(contentsOf: file)
    check(["da sua", "Ten bi mat", "peer-1"].allSatisfy { raw.range(of: Data($0.utf8)) == nil }, "database khong lo noi dung")

    var db: OpaquePointer?
    sqlite3_open(file.path, &db)
    sqlite3_exec(db, "UPDATE kv SET v = (SELECT v FROM kv WHERE k = 'device') WHERE k LIKE 'chat:%'", nil, nil, nil)
    sqlite3_close(db)
    let tampered = try Store(directory: folder, userId: "u", keys: keys)
    check((try? tampered.load()) == nil, "phat hien dong bi trao")
}

// Ten file cua tin nhan thoai.
do {
    func voice(_ name: String) -> Int? {
        FileRef(id: "x", key: Data(), sha256: Data(), name: name, size: 1).voiceSeconds
    }
    check(voice(FileRef.voiceName(seconds: 75)) == 75, "nhan ra tin nhan thoai")
    check(voice("nhac.m4a") == nil && voice("tin-nhan-thoai-xs.m4a") == nil && voice("tin-nhan-thoai--3s.m4a") == nil,
          "file khac khong phai tin thoai")
}

// Gio, ngay va gop tin.
do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
    func at(_ day: Int, _ hour: Int, _ minute: Int, _ month: Int = 12, _ year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    let now = at(3, 15, 0)
    check(Timeline.dayLabel(at(3, 0, 1), now: now, calendar: calendar) == "Hôm nay", "nhan hom nay")
    check(Timeline.dayLabel(at(2, 23, 59), now: now, calendar: calendar) == "Hôm qua", "nhan hom qua")
    check(Timeline.dayLabel(at(1, 8, 0), now: now, calendar: calendar) == "01/12/2026", "nhan ngay cu")
    check(Timeline.listLabel(at(3, 9, 5), now: now, calendar: calendar) == "09:05", "danh sach hien gio")
    check(Timeline.listLabel(at(1, 9, 5), now: now, calendar: calendar) == "01/12", "danh sach hien ngay")
    check(Timeline.listLabel(at(1, 9, 5, 12, 2025), now: now, calendar: calendar) == "01/12/2025", "khac nam hien du")

    func line(_ date: Date, _ kind: ChatLine.Kind = .theirs, _ sender: String? = nil) -> ChatLine {
        ChatLine(id: UUID().uuidString, kind: kind, text: "x", date: date, sender: sender)
    }
    let first = line(at(3, 9, 0))
    check(Timeline.sameRun(first, line(at(3, 9, 4)), calendar: calendar), "gop tin gan nhau")
    check(!Timeline.sameRun(first, line(at(3, 9, 6)), calendar: calendar), "cach xa thi tach")
    check(!Timeline.sameRun(first, line(at(3, 9, 1), .mine), calendar: calendar), "khac nguoi thi tach")
    check(!Timeline.sameRun(first, line(at(3, 9, 1), .theirs, "b"), calendar: calendar), "khac nguoi trong nhom thi tach")
    check(!Timeline.sameRun(line(at(2, 23, 59)), line(at(3, 0, 1)), calendar: calendar), "qua ngay thi tach")
    check(Timeline.startsDay(first, after: nil, calendar: calendar)
        && !Timeline.startsDay(first, after: at(3, 1, 0), calendar: calendar), "vach chia ngay")
}

// Khoa luu trong file (ban debug): doc lai dung khoa, chi chu so huu doc duoc.
do {
    let folder = root.appendingPathComponent("filekeys")
    let first = try FileKeys(directory: folder).key(for: "u")
    check(try FileKeys(directory: folder).key(for: "u") == first, "khoa trong file doc lai dung")
    let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("u.key").path)[.posixPermissions]
    check(mode as? Int == 0o600, "file khoa chi chu so huu doc")
}

// File du lieu tren may khong doc duoc.
let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "db" && !$0.path.contains("/store/") }
check(!files.isEmpty && files.allSatisfy {
    (try? Data(contentsOf: $0))?.range(of: Data("chao Binh".utf8)) == nil
}, "du lieu tren may da ma hoa")

// Tra loi, tha cam xuc, thu hoi, ghim, xoa o may nay.
func line(_ session: Session, _ peer: String, _ id: String) async -> ChatLine? {
    await chat(session, peer)?.lines.first { $0.id == id }
}
try await b.sync()
try await a.send("tin goc", to: bUser)
await eventually("B nhan tin goc") { await texts(b, a.me.id).last == "tin goc" }
let original = await chat(b, a.me.id)!.lines.last!
try await b.send("tra loi tin goc", to: a.me, replyingTo: original)
await eventually("A nhan tra loi co trich dan") {
    let last = await chat(a, bUser.id)?.lines.last
    return last?.reply == Quote(id: original.id, from: a.me.id, text: "tin goc")
}
let unreadBefore = await chat(a, bUser.id)?.unread
let countBefore = await chat(a, bUser.id)?.lines.count
try await b.react("❤️", to: original.id, peer: a.me)
check(await line(b, a.me.id, original.id)?.reactions == [bUser.id: "❤️"], "may gui thay cam xuc")
await eventually("A thay cam xuc") { await line(a, bUser.id, original.id)?.reactions == [bUser.id: "❤️"] }
check(await chat(a, bUser.id)?.lines.count == countBefore, "cam xuc khong thanh dong moi")
check(await chat(a, bUser.id)?.unread == unreadBefore, "cam xuc khong tinh chua doc")
try await b.react("", to: original.id, peer: a.me)
await eventually("bo cam xuc") { await line(a, bUser.id, original.id)?.reactions == nil }

// Nguoi nhan khong thu hoi duoc tin cua nguoi gui.
try await b.recall(original.id, peer: a.me)
try await a.sync()
check(await line(a, bUser.id, original.id)?.text == "tin goc", "khong thu hoi duoc tin cua nguoi khac")
check(await line(b, a.me.id, original.id)?.text == "tin goc", "may goi cung giu nguyen")
try await a.recall(original.id, peer: bUser)
check(await line(a, bUser.id, original.id)?.recalled == true, "thu hoi o may gui")
await eventually("thu hoi o may nhan") {
    let target = await line(b, a.me.id, original.id)
    let quote = await chat(b, a.me.id)?.lines.compactMap(\.reply).last
    return target?.recalled == true && target?.text != "tin goc" && quote?.text == target?.text
}

// Khoa nhom doi trong luc cam xuc va tra loi con cho gui: van giu nguyen loai.
try await a.send("de tha cam xuc", to: bUser)
await eventually("B nhan") { await texts(b, a.me.id).last == "de tha cam xuc" }
let kept = await chat(a, bUser.id)!.lines.last!
a.dropConnection()
try? await a.react("👍", to: kept.id, peer: bUser)
try? await a.send("tra loi luc mat mang", to: bUser, replyingTo: kept)
await b.logout()
let fourthB = try await signIn(phoneB, "b4")
try await a.connect()
await eventually("gui lai tra loi sau khi doi khoa") {
    await chat(fourthB, a.me.id)?.lines.last?.reply?.id == kept.id
}
check(await line(a, bUser.id, kept.id)?.reactions == [a.me.id: "👍"], "cam xuc cho gui van den")
await fourthB.logout()
b = try await signIn(phoneB, "b")
try await a.sync()

try await a.deleteLine(kept.id, peerId: bUser.id)
check(await line(a, bUser.id, kept.id) == nil, "xoa o may nay")
try await a.sync()
check(await line(a, bUser.id, kept.id) == nil, "dong bo khong keo tin da xoa ve")
check(await line(b, a.me.id, kept.id) != nil, "nguoi kia van con")

try await a.send("cho C", to: c.me)
try await a.send("moi hon", to: bUser)
try await a.setPinned(true, peerId: c.me.id)
try await a.setMuted(true, peerId: c.me.id)
check(await a.chats().first?.id == c.me.id, "hoi thoai ghim dung dau")
try await a.sync()
let mutedFlag = await chat(a, c.me.id)?.muted
let pinnedFlag = await chat(a, c.me.id)?.pinned
let ok = mutedFlag == true && pinnedFlag == true
check(ok, "dong bo giu ghim va tat thong bao")
try await a.setPinned(false, peerId: c.me.id)
check(await a.chats().first?.id == bUser.id, "bo ghim thi xep theo thoi gian")

for content in [Content.reply("x", Quote(id: "1", from: "2", text: "y")), .react(target: "1", emoji: "👍"), .recall(target: "1")] {
    check(Content(decoding: try content.encoded()) == content, "doc lai noi dung moi: \(content)")
}

// Chat nhom: tao, nhan, them nguoi, thu hoi, gui file, xoa nguoi.
try await a.addFriend(c.me.id)
try await c.addFriend(a.me.id)
let group = try await a.createGroup(name: "Nhom thu", members: [bUser.id])
try await a.send("chao nhom", to: group)
await eventually("B nhan tin nhom") {
    try? await b.sync()
    return await texts(b, group.id) == ["chao nhom"]
}
check(await chat(b, group.id)?.lines.last?.sender == a.me.id, "tin nhom co nguoi gui")
check(await chat(b, group.id)?.members?.count == 2, "danh sach thanh vien")
try await b.send("chao lai", to: group)
await eventually("A nhan trong nhom") { await texts(a, group.id).last == "chao lai" }

// C dang offline luc duoc them.
await c.logout()
try await a.addMember(c.me.id, to: group.id)
try await a.send("gui luc C offline", to: group)
c = try await signIn(phoneC, "c")
await eventually("C vao nhom") {
    try? await c.sync()
    return await chat(c, group.id)?.members?.count == 3
}
try await a.send("co C roi", to: group)
await eventually("C doc duoc tin moi, khong thay tin cu") {
    try? await c.sync()
    return await texts(c, group.id) == ["gui luc C offline", "co C roi"]
}
await eventually("B cung nhan") { await texts(b, group.id).last == "co C roi" }
let fromA = await chat(c, group.id)!.lines.last!
try await c.recall(fromA.id, peer: group)
try await c.react("👍", to: fromA.id, peer: group)
await eventually("khong thu hoi duoc tin nguoi khac trong nhom") {
    let target = await line(b, group.id, fromA.id)
    return target?.reactions == [c.me.id: "👍"] && target?.recalled != true
}
try await c.sendFile(secret, name: "nhom.txt", to: group)
await eventually("B nhan file nhom") { await lastFile(b, group.id)?.name == "nhom.txt" }
check(try await b.fileData(await lastFile(b, group.id)!) == secret, "B tai duoc file nhom")

// Da xem va dang go trong nhom.
try await b.markRead(group.id)
try await a.send("ai xem roi", to: group)
await eventually("B nhan tin de xem") { await texts(b, group.id).last == "ai xem roi" }
try await b.markRead(group.id)
await eventually("A biet B da xem tin trong nhom") {
    guard let mine = await chat(a, group.id), let seq = mine.lines.last(where: { $0.kind == .mine })?.seq
    else { return false }
    return mine.readers(of: seq) == ["Binh"]
}
final class Typed: @unchecked Sendable { var chat: String?; var user: String? }
let typed = Typed()
a.onTyping = { typed.chat = $0; typed.user = $1 }
await b.sendTyping(to: group.id)
await eventually("A thay B dang go trong nhom") { typed.chat == group.id && typed.user == bUser.id }

// Binh chon.
try await a.createPoll("An gi?", options: ["Pho", "Bun"], in: group)
await eventually("B nhan binh chon") { await chat(b, group.id)?.lines.last?.poll?.options == ["Pho", "Bun"] }
let pollId = await chat(b, group.id)!.lines.last!.id
func poll(_ session: Session) async -> Poll? { await line(session, group.id, pollId)?.poll }
try await b.vote([1, 0, 1], on: pollId, in: group)
try await c.sync()
try await c.vote([1], on: pollId, in: group)
await eventually("moi nguoi thay phieu") {
    let result = await poll(a)
    return result?.count(0) == 1 && result?.count(1) == 2 && result?.votes[bUser.id] == [0, 1]
}
try await b.vote([5], on: pollId, in: group)
try await b.vote([], on: pollId, in: group)
await eventually("bo phieu") {
    let result = await poll(a)
    return result?.count(1) == 1 && result?.votes[bUser.id] == nil
}
do {
    try await a.createPoll("x", options: ["mot"], in: group)
    check(false, "binh chon thieu lua chon phai bi tu choi")
} catch { check((error as? APIError)?.code == "invalid_poll", "binh chon thieu lua chon bi tu choi") }
check(Content(decoding: Data(#"{"v":1,"type":"poll","question":"q","options":["1"]}"#.utf8)) == .unsupported,
      "binh chon sai tu app khac bi bo qua")

// Sua tin.
try await a.send("hen 3 gio", to: group)
await eventually("B nhan tin se sua") { await texts(b, group.id).last == "hen 3 gio" }
let editId = await chat(b, group.id)!.lines.last!.id
try await b.send("ok", to: group, replyingTo: await line(b, group.id, editId))
try await a.sync()
try await a.edit(editId, text: "hen 4 gio", peer: group)
await eventually("B thay tin da sua") {
    let edited = await line(b, group.id, editId)
    return edited?.text == "hen 4 gio" && edited?.edited == true
}
check(await chat(b, group.id)?.lines.last?.reply?.text == "hen 4 gio", "phan trich doi theo")
try await b.edit(editId, text: "bi sua trom", peer: group)
try await a.sync()
check(await line(a, group.id, editId)?.text == "hen 4 gio", "khong sua duoc tin cua nguoi khac")
check(await line(b, group.id, editId)?.text == "hen 4 gio", "may nguoi sua trom cung khong doi")

// Nhap, nhan, nhac hen: chi tren may nay.
try await b.setDraft("dang go do", peerId: group.id)
check(await chat(b, group.id)?.draft == "dang go do", "luu nhap")
try await b.setDraft("  ", peerId: group.id)
check(await chat(b, group.id)?.draft == nil, "nhap trang thi xoa")
try await b.setLabel("Công việc", peerId: group.id)
check(await chat(b, group.id)?.label == "Công việc", "gan nhan")
try await b.setReminder(Date(timeIntervalSinceNow: 60), lineId: editId, peerId: group.id)
check(await chat(b, group.id)?.reminders(at: Date()).isEmpty == true, "chua den gio thi chua nhac")
check(await chat(b, group.id)?.reminders(at: Date(timeIntervalSinceNow: 120)).map(\.id) == [editId], "den gio thi nhac")
try await a.recall(editId, peer: group)
await eventually("thu hoi thi bo nhac va dau da sua") {
    let gone = await line(b, group.id, editId)
    return gone?.recalled == true && gone?.remindAt == nil && gone?.edited == nil
}

// Sticker, link, gop anh.
try await a.sendSticker("🐶", to: group)
await eventually("B nhan sticker") {
    let last = await chat(b, group.id)?.lines.last
    return last?.sticker == true && last?.text == "🐶"
}
let stickerId = await chat(a, group.id)!.lines.last!.id
try await a.edit(stickerId, text: "sua sticker", peer: group)
check(await line(a, group.id, stickerId)?.text == "🐶", "khong sua duoc sticker")
check(Content(decoding: Data(#"{"v":1,"type":"sticker","sticker":"dai qua"}"#.utf8)) == .unsupported,
      "sticker sai bi bo qua")
check(Timeline.links(in: "xem https://example.com/a?b=1 va file:///etc/hosts, ssh://may").map(\.url.absoluteString)
    == ["https://example.com/a?b=1"], "chi nhan link web")
func photo(_ id: String, _ seconds: Double, image: Bool = true) -> ChatLine {
    let file = FileRef(id: id, key: Data(), sha256: Data(), name: image ? "a.jpg" : "a.pdf", size: 1)
    return ChatLine(id: id, kind: .mine, text: "", date: Date(timeIntervalSince1970: 1_000_000 + seconds), file: file)
}
check(Timeline.albums([photo("1", 0), photo("2", 5), photo("3", 9, image: false), photo("4", 12), photo("5", 900)])
    .map { $0.map(\.id) } == [["1", "2"], ["3"], ["4"], ["5"]], "gop anh lien nhau")

// Pho nhom, link vao nhom, duyet, chi truong pho duoc gui.
try await a.setDeputy(true, userId: bUser.id, in: group.id)
await eventually("B thanh pho nhom") { await chat(b, group.id)?.member(bUser.id)?.deputy == true }
try await a.setGroupSettings(group.id, link: true)
let linkCode = await chat(a, group.id)!.linkCode!
check(FriendCode.groupCode(from: FriendCode.groupText(for: linkCode)) == linkCode
    && FriendCode.userId(from: FriendCode.groupText(for: linkCode)) == nil, "link nhom khac ma ket ban")
let phoneStranger = newPhone()
try await Session.register(server: server, phone: phoneStranger, password: "mat-khau-thu", name: "La")
let stranger = try await signIn(phoneStranger, "stranger")
let asked = try await stranger.joinGroup(code: linkCode)
check(asked.pending, "xin vao thi cho duyet")
check(await chat(stranger, group.id) == nil, "chua duyet thi chua thay nhom")
await eventually("pho nhom thay yeu cau") { await chat(b, group.id)?.requests?.map(\.id) == [stranger.me.id] }
try await b.approve(stranger.me.id, in: group.id)
await eventually("duoc duyet thi thay nhom") { await chat(stranger, group.id)?.members?.count ?? 0 > 1 }
try await a.send("chao nguoi moi", to: group)
await eventually("nguoi moi doc duoc tin") { await texts(stranger, group.id).last == "chao nguoi moi" }
try await a.setGroupSettings(group.id, adminsOnly: true)
await eventually("nguoi moi biet khong duoc gui") {
    await chat(stranger, group.id)?.isReadOnly(for: stranger.me.id) == true
}
try await stranger.send("khong duoc gui", to: group)
check(await chat(stranger, group.id)?.lines.last?.failed == "admins_only", "thanh vien thuong bi chan gui")
try await b.send("pho nhom gui duoc", to: group)
await eventually("pho nhom van gui duoc") { await texts(stranger, group.id).last == "pho nhom gui duoc" }
try await a.setGroupSettings(group.id, adminsOnly: false, link: false)
try await b.removeMember(stranger.me.id, from: group.id)
await eventually("pho nhom xoa duoc thanh vien thuong") { await chat(stranger, group.id)?.left == true }
try await a.sync()
try await a.send("sau khi xoa nguoi la", to: group)
await eventually("nhom van gui nhan binh thuong") { await texts(b, group.id).last == "sau khi xoa nguoi la" }

// Anh nhom: truong, pho doi duoc; chi thanh vien xem.
let groupPhoto = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
try await b.setGroupAvatar(groupPhoto, groupId: group.id)
await eventually("A thay anh nhom") { await chat(a, group.id)?.avatar != nil }
let groupPicture = try await a.groupAvatar(group.id)
check(groupPicture.starts(with: [0xFF, 0xD8, 0xFF]), "anh nhom la jpeg")
check((try? await stranger.groupAvatar(group.id)) == nil, "nguoi ngoai khong xem duoc anh nhom")
check((try? await stranger.setGroupAvatar(nil, groupId: group.id)) == nil, "nguoi ngoai khong doi duoc anh nhom")
try await a.setGroupAvatar(nil, groupId: group.id)
await eventually("xoa anh nhom") { await chat(b, group.id)?.avatar == nil }

// Ghim tin chung trong nhom, toi da 3.
func pins(_ session: Session) async -> [String] { await chat(session, group.id)?.pinnedLines.map(\.text) ?? [] }
try await b.pin(fromA.id, on: true, peer: group)
check(await pins(b) == [fromA.text], "may ghim thay tin ghim")
await eventually("nguoi khac thay tin ghim") {
    let one = await pins(a)
    let two = await pins(c)
    return one == [fromA.text] && two == [fromA.text]
}
check(await chat(a, group.id)?.lines.last?.text == "Binh đã ghim một tin nhắn", "co thong bao ghim")
try await b.pin(fromA.id, on: false, peer: group)
await eventually("bo ghim") { await pins(a) == [] }
for text in ["g1", "g2", "g3", "g4"] {
    try await a.send(text, to: group)
    try await a.pin(await chat(a, group.id)!.lines.last { $0.text == text }!.id, on: true, peer: group)
}
check(await pins(a) == ["g2", "g3", "g4"], "chi giu 3 tin ghim moi nhat")
try await a.recall(await chat(a, group.id)!.lines.last { $0.text == "g4" }!.id, peer: group)
await eventually("thu hoi thi het ghim") { await pins(b) == ["g2", "g3"] }

// Nhac ten.
let names = ["An", "An Nhien", "Binh"]
check(Mentions.ranges(in: "@An Nhien oi @An, @Andy a@b", names: names).map(\.name).sorted() == ["An", "An Nhien"],
      "nhan dung ten duoc nhac")
check(Mentions.suggestions(for: "chao @bi", names: names) == ["Binh"], "goi y theo chu dang go")
check(Mentions.suggestions(for: "mail@b", names: names).isEmpty, "email khong phai nhac ten")
check(Mentions.complete("chao @bi", with: "Binh") == "chao @Binh ", "dien ten")
check(Mentions.suggestions(for: "chao @Binh ", names: names).isEmpty, "chon xong thi thoi goi y")
check(Content(decoding: try Content.pin(target: "1", on: false).encoded()) == .pin(target: "1", on: false), "doc lai tin ghim")

try await a.renameGroup(group.id, to: "Ten moi")
await eventually("B thay ten moi") { await chat(b, group.id)?.peer.display_name == "Ten moi" }
try await a.removeMember(c.me.id, from: group.id)
try await a.send("khong co C", to: group)
check(await chat(a, group.id)?.lines.last?.seq != nil, "gui duoc ngay sau khi xoa nguoi")
await eventually("B nhan sau khi xoa C") { await texts(b, group.id).last == "khong co C" }
try await c.sync()
check(await chat(c, group.id)?.left == true, "C biet minh khong con trong nhom")
check(await !texts(c, group.id).contains("khong co C"), "C khong nhan tin moi")
do {
    try await c.send("van gui", to: group)
    check(false, "nguoi bi xoa khong gui duoc")
} catch { check((error as? APIError)?.code == "cannot_send", "nguoi bi xoa khong gui duoc") }

try await a.addMember(c.me.id, to: group.id)
try await c.sync()
try await a.send("C quay lai", to: group)
await eventually("C vao lai doc duoc tin moi") {
    try? await c.sync()
    let all = await texts(c, group.id)
    return all.last == "C quay lai" && !all.contains("khong co C")
}

// Ho so va anh dai dien.
try await a.updateProfile(name: "An Moi", bio: "xin chao", gender: "female", birthday: "2000-01-31")
var seen = try await b.profiles([a.me.id, group.id])
check(seen.count == 1 && seen[0].display_name == "An Moi" && seen[0].birthday == "2000-01-31", "ban be thay ho so")
let big = jpegWithLocation()
try await a.setAvatar(big)
seen = try await b.profiles([a.me.id])
check(seen[0].avatar != nil, "co phien ban anh")
let picture = try await b.avatar(a.me.id)
let pictureSource = CGImageSourceCreateWithData(picture as CFData, nil)!
let pictureInfo = CGImageSourceCopyPropertiesAtIndex(pictureSource, 0, nil) as! [CFString: Any]
check(pictureInfo[kCGImagePropertyPixelWidth] as? Int == 256 && pictureInfo[kCGImagePropertyPixelHeight] as? Int == 256,
      "anh dai dien vuong 256")
check(!hasLocation(picture), "anh dai dien khong con vi tri")
do {
    try await a.setAvatar(Data("khong phai anh".utf8))
    check(false, "file khong phai anh bi tu choi")
} catch { check((error as? APIError)?.code == "invalid_avatar", "file khong phai anh bi tu choi") }
try await a.setAvatar(nil)
seen = try await b.profiles([a.me.id])
check(seen[0].avatar == nil, "xoa anh dai dien")
check((try? await b.avatar(a.me.id)) == nil, "anh da xoa khong tai duoc")
// Anh bia, trang thai hoat dong, ma ket ban, doi mat khau.
try await a.setCover(jpegWithLocation())
let banner = try await b.cover(a.me.id)
let bannerSource = CGImageSourceCreateWithData(banner as CFData, nil)!
let bannerInfo = CGImageSourceCopyPropertiesAtIndex(bannerSource, 0, nil) as! [CFString: Any]
check(bannerInfo[kCGImagePropertyPixelWidth] as? Int == 960 && bannerInfo[kCGImagePropertyPixelHeight] as? Int == 360,
      "anh bia dung co")
check(!hasLocation(banner), "anh bia khong con vi tri")
try await a.setCover(nil)
check((try? await b.cover(a.me.id)) == nil, "xoa anh bia")

try await a.connect()
await eventually("ban be thay dang hoat dong") { (try? await b.profiles([a.me.id]))?.first?.online == true }
try await a.setShowOnline(false)
let hidden = try await b.profiles([a.me.id])[0]
check(!hidden.online && hidden.last_seen == nil && hidden.show_online == nil, "tat thi khong ai thay")
check(try await a.profiles([a.me.id])[0].show_online == false, "minh thay cai dat cua minh")
try await a.setShowOnline(true)
check(Timeline.lastSeen(Date(timeIntervalSinceNow: -30)) == "Vừa truy cập"
    && Timeline.lastSeen(Date(timeIntervalSinceNow: -7200)) == "Hoạt động 2 giờ trước", "nhan lan truy cap cuoi")

let qr = NSMutableData()
let qrOutput = CGImageDestinationCreateWithData(qr, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(qrOutput, FriendCode.qrImage(of: FriendCode.text(for: a.me.id))!, nil)
CGImageDestinationFinalize(qrOutput)
check(FriendCode.texts(inImage: qr as Data).first.flatMap(FriendCode.userId(from:)) == a.me.id, "doc lai ma QR")
check(FriendCode.userId(from: " openzel:user:\(a.me.id) ") == a.me.id
    && FriendCode.userId(from: "openzel:user:../x") == nil, "chi nhan ma dung dang")

do {
    try await a.changePassword(old: "sai-mat-khau", new: "mat-khau-moi")
    check(false, "sai mat khau cu phai bi tu choi")
} catch { check((error as? APIError)?.code == "wrong_password", "sai mat khau cu bi tu choi") }
try await a.changePassword(old: "mat-khau-thu", new: "mat-khau-moi")
check((try? await a.friends()) != nil, "phien dang dung van con")

// Danh ba xep theo ten goi, chu cai tieng Viet.
let contactNames = ["Trần Văn Đức", "Lê Thị Dung", "Phạm Ánh", "Nguyễn An", "Võ Ân", "123"]
let sorted = Contacts.grouped(contactNames.map { User(id: $0, display_name: $0) })
check(sorted.map(\.id) == ["A", "Â", "D", "Đ", "#"], "nhom danh ba theo chu cai: \(sorted.map(\.id))")
check(sorted.first?.users.map(\.display_name) == ["Nguyễn An", "Phạm Ánh"], "trong nhom xep theo ten goi")

// Nhat ky va khoanh khac (khong ma hoa dau cuoi).
try await a.createPost("bai dau tien", images: [jpegWithLocation()])
let feed = try await b.posts()
check(feed.first?.text == "bai dau tien" && feed.first?.image_count == 1, "ban be thay bai")
let postId = feed[0].id
let postPhoto = try await b.postImage(postId, 0)
check(!hasLocation(postPhoto) && postPhoto.count <= 512 * 1024, "anh dang bai khong con vi tri")
try await b.like(true, postId: postId)
try await b.comment("hay qua", postId: postId)
let liked = try await a.posts()[0]
check(liked.likes == 1 && liked.comments == 1 && !liked.liked, "chu bai thay thich va binh luan")
let said = try await a.comments(postId)
check(said.map(\.text) == ["hay qua"] && said[0].date != nil, "doc duoc binh luan")
let news = try await a.activity()
check(news.count == 2 && news.allSatisfy { $0.unread && $0.post_id == postId }, "chu bai duoc bao")
check(news.first?.comment == "hay qua" && news.last?.comment == nil, "phan biet thich va binh luan")
try await a.markActivitySeen(until: news[0].created_at)
check(try await a.activity().allSatisfy { !$0.unread }, "xem roi thi het moi")
check(try await b.post(postId).comments == 1, "mo bai theo id")
check(try await b.posts(author: a.me.id).count == 1, "xem nhat ky rieng mot nguoi")
check(try await b.posts(author: b.me.id).isEmpty, "loc dung nguoi dang")

try await a.createPost("khoanh khac", images: [], moment: true)
check(try await b.posts(moment: true).map(\.text) == ["khoanh khac"], "ban be thay khoanh khac")
check(try await b.posts().map(\.text) == ["bai dau tien"], "khoanh khac khong vao nhat ky")
try await a.deletePost(postId)
check(try await b.posts().isEmpty, "xoa bai")

try await b.block(a.me.id)
try await a.send("bi chan", to: bUser)
check(await chat(a, bUser.id)?.lines.last?.failed == "cannot_send", "bi chan thi tin bao loi")
try FileManager.default.removeItem(at: root)
print("XONG")
exit(0)
