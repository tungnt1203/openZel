import Foundation

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL: \(what)"); exit(1) }
    print("ok: \(what)")
}

let c = "conversation-1"
let a = try Device(userId: "an")
var b = try Device(userId: "binh")
let hello = try a.createGroup(conversationId: c, peerKeyPackage: try b.keyPackage())
try b.join(welcome: hello.message)

let first = try a.encrypt(conversationId: c, plaintext: Data("chao".utf8))
check(try b.process(conversationId: c, message: first) == .application(plaintext: Data("chao".utf8)), "ma hoa va giai ma")

// Ghi trang thai ra file roi doc lai, gia lap khoi dong lai app.
let file = FileManager.default.temporaryDirectory.appendingPathComponent("openzel-spike-\(UUID()).bin")
try b.exportState().write(to: file)
b = try Device.restore(state: try Data(contentsOf: file))
try FileManager.default.removeItem(at: file)
let second = try a.encrypt(conversationId: c, plaintext: Data("lan hai".utf8))
check(try b.process(conversationId: c, message: second) == .application(plaintext: Data("lan hai".utf8)), "khoi dong lai van giai ma duoc")

let new = try Device(userId: "binh")
let join = try new.joinExternal(groupInfo: hello.groupInfo)
check(try a.process(conversationId: c, message: join.message) == .commit, "may moi vao nhom")
let remove = try new.removeOldDevices(conversationId: c)!
check(try a.process(conversationId: c, message: remove.message) == .commit, "xoa may cu")
check(try a.memberCount(conversationId: c) == 2, "nhom con 2 thanh vien")
