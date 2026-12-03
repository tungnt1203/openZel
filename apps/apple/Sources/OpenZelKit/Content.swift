import Foundation

/// Nội dung nằm trong phần mã hoá. Server không thấy. Xem docs/03.
enum Content: Equatable {
    case text(String)
    /// "Đã xem" tới `seq` này.
    case read(Int)
    case file(FileRef)
    /// Loại hoặc phiên bản do app mới hơn gửi.
    case unsupported

    private struct Wire: Codable {
        let v: Int
        let type: String
        var text: String?
        var seq: Int?
        var file: FileRef?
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
        case ("text", let text?, _): self = .text(text)
        case ("read", _, let seq?): self = .read(seq)
        case ("file", _, _) where wire?.file != nil: self = .file(wire!.file!)
        default: self = .unsupported
        }
    }

    var file: FileRef? {
        if case .file(let file) = self { file } else { nil }
    }

    /// Chữ hiện trong khung chat.
    var display: String {
        switch self {
        case .text(let text): text
        case .read: ""
        case .file(let file): file.name
        case .unsupported: "Tin này cần phiên bản app mới hơn để xem"
        }
    }
}
