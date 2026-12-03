import Foundation

/// Nhắc tên là chữ `@Tên` ngay trong tin, không đổi giao thức.
public enum Mentions {
    public static let everyone = "Tất cả"

    /// Các đoạn `@Tên` khớp trọn một tên. Tên dài được xét trước, để "An" không ăn vào "An Nhiên".
    public static func ranges(in text: String, names: [String]) -> [(range: Range<String.Index>, name: String)] {
        var found: [(range: Range<String.Index>, name: String)] = []
        for name in Set(names).sorted(by: { $0.count > $1.count }) where !name.isEmpty {
            var start = text.startIndex
            while let range = text.range(of: "@\(name)", range: start..<text.endIndex) {
                start = range.upperBound
                let whole = range.upperBound == text.endIndex
                    || !(text[range.upperBound].isLetter || text[range.upperBound].isNumber)
                if whole && !found.contains(where: { $0.range.overlaps(range) }) { found.append((range, name)) }
            }
        }
        return found
    }

    /// Phần đang gõ sau dấu `@` cuối cùng, nếu đang nhắc tên.
    private static func typing(_ draft: String) -> Range<String.Index>? {
        guard let at = draft.lastIndex(of: "@"),
              at == draft.startIndex || draft[draft.index(before: at)].isWhitespace
        else { return nil }
        return at..<draft.endIndex
    }

    public static func suggestions(for draft: String, names: [String]) -> [String] {
        guard let range = typing(draft) else { return [] }
        let query = String(draft[range].dropFirst())
        // Đã chọn xong một tên thì thôi gợi ý.
        if names.contains(where: { query.hasPrefix("\($0) ") }) { return [] }
        return query.isEmpty ? names : names.filter { Chat.contains($0, query) }
    }

    public static func complete(_ draft: String, with name: String) -> String {
        guard let range = typing(draft) else { return draft }
        return draft.replacingCharacters(in: range, with: "@\(name) ")
    }
}
