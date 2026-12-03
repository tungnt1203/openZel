import Foundation

/// Tin được trả lời. `from` là id người gửi tin gốc.
public struct Quote: Codable, Hashable, Sendable {
    public var id: String
    public var from: String
    public var text: String
}

/// Nội dung nằm trong phần mã hoá. Server không thấy. Xem docs/03.
enum Content: Equatable {
    case text(String)
    /// "Đã xem" tới `seq` này.
    case read(Int)
    case file(FileRef)
    case reply(String, Quote)
    /// Thả cảm xúc vào tin `target`; `emoji` rỗng là bỏ.
    case react(target: String, emoji: String)
    /// Người gửi thu hồi tin `target` của chính mình.
    case recall(target: String)
    /// Ghim hoặc bỏ ghim tin `target` cho mọi người.
    case pin(target: String, on: Bool)
    /// Loại hoặc phiên bản do app mới hơn gửi.
    case unsupported

    private struct Wire: Codable {
        let v: Int
        let type: String
        var text: String?
        var seq: Int?
        var file: FileRef?
        var reply: Quote?
        var target: String?
        var emoji: String?
        var on: Bool?
    }

    private struct Header: Decodable {
        let v: Int
        let type: String
    }

    func encoded() throws -> Data {
        let wire: Wire
        switch self {
        case .text(let text): wire = Wire(v: 1, type: "text", text: text)
        case .read(let seq): wire = Wire(v: 1, type: "read", seq: seq)
        case .file(let file): wire = Wire(v: 1, type: "file", file: file)
        case .reply(let text, let quote): wire = Wire(v: 1, type: "text", text: text, reply: quote)
        case .react(let target, let emoji): wire = Wire(v: 1, type: "react", target: target, emoji: emoji)
        case .recall(let target): wire = Wire(v: 1, type: "recall", target: target)
        case .pin(let target, let on): wire = Wire(v: 1, type: "pin", target: target, on: on)
        case .unsupported: throw APIError("unsupported_content")
        }
        return try JSONEncoder().encode(wire)
    }

    init(decoding data: Data) {
        let decoder = JSONDecoder()
        // Chỉ đọc `v` và `type` trước: loại mới có thể dùng trường khác kiểu.
        guard let header = try? decoder.decode(Header.self, from: data) else {
            // Bản trước gửi chuỗi UTF-8 trần.
            self = .text(String(decoding: data, as: UTF8.self))
            return
        }
        let wire = header.v == 1 ? try? decoder.decode(Wire.self, from: data) : nil
        switch (header.type, wire?.text, wire?.seq) {
        case ("text", let text?, _): self = wire?.reply.map { .reply(text, $0) } ?? .text(text)
        case ("react", _, _) where wire?.target != nil && wire?.emoji != nil:
            self = .react(target: wire!.target!, emoji: wire!.emoji!)
        case ("pin", _, _) where wire?.target != nil && wire?.on != nil:
            self = .pin(target: wire!.target!, on: wire!.on!)
        case ("recall", _, _) where wire?.target != nil: self = .recall(target: wire!.target!)
        case ("read", _, let seq?): self = .read(seq)
        case ("file", _, _) where wire?.file != nil: self = .file(wire!.file!)
        default: self = .unsupported
        }
    }

    var file: FileRef? {
        if case .file(let file) = self { file } else { nil }
    }

    var quote: Quote? {
        if case .reply(_, let quote) = self { quote } else { nil }
    }

    /// Sửa một tin đã có, không tạo dòng mới.
    var isControl: Bool {
        switch self {
        case .react, .recall, .pin: true
        default: false
        }
    }

    /// Chữ hiện trong khung chat.
    var display: String {
        switch self {
        case .text(let text), .reply(let text, _): text
        case .read, .react, .recall, .pin: ""
        case .file(let file): file.name
        case .unsupported: "Tin này cần phiên bản app mới hơn để xem"
        }
    }
}

/// Chữ thay cho tin đã bị thu hồi.
let recalledText = "Tin nhắn đã được thu hồi"
