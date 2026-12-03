import Foundation

/// Nội dung nằm trong phần mã hoá. Server không thấy. Xem docs/03.
enum Content: Equatable {
    case text(String)
    /// Loại hoặc phiên bản do app mới hơn gửi.
    case unsupported

    private struct Wire: Codable {
        let v: Int
        let type: String
        var text: String?
    }

    private struct Header: Decodable {
        let v: Int
        let type: String
    }

    func encoded() throws -> Data {
        guard case .text(let text) = self else { throw APIError("unsupported_content") }
        return try JSONEncoder().encode(Wire(v: 1, type: "text", text: text))
    }

    init(decoding data: Data) {
        let decoder = JSONDecoder()
        // Chỉ đọc `v` và `type` trước: loại mới có thể dùng trường khác kiểu.
        guard let header = try? decoder.decode(Header.self, from: data) else {
            // Bản trước gửi chuỗi UTF-8 trần.
            self = .text(String(decoding: data, as: UTF8.self))
            return
        }
        if header.v == 1, header.type == "text",
           let text = (try? decoder.decode(Wire.self, from: data))?.text {
            self = .text(text)
        } else {
            self = .unsupported
        }
    }

    /// Chữ hiện trong khung chat.
    var display: String {
        switch self {
        case .text(let text): text
        case .unsupported: "Tin này cần phiên bản app mới hơn để xem"
        }
    }
}
