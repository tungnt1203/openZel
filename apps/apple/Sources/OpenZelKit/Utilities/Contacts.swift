import Foundation

/// Xếp danh bạ kiểu Việt Nam: theo tên gọi (chữ cuối), rồi tới cả họ tên.
public enum Contacts {
    public struct Group: Identifiable {
        public let id: String
        public let users: [User]
    }

    private static let locale = Locale(identifier: "vi_VN")
    /// Chữ cái tiếng Việt riêng; các chữ có dấu thanh thì gộp về chữ gốc.
    private static let letters = Array("AĂÂBCDĐEÊFGHIJKLMNOÔƠPQRSTUƯVWXYZ")

    static func letter(of name: String) -> String {
        guard let first = givenName(name).first.map(String.init) else { return "#" }
        // Bỏ dấu thanh (huyền, sắc, hỏi, ngã, nặng), giữ dấu mũ, trăng, móc.
        let tones: Set<Unicode.Scalar> = ["\u{300}", "\u{301}", "\u{309}", "\u{303}", "\u{323}"]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: first.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !tones.contains($0) })
        let plain = String(scalars).precomposedStringWithCanonicalMapping.uppercased(with: locale)
        return plain.count == 1 && letters.contains(Character(plain)) ? plain : "#"
    }

    private static func givenName(_ name: String) -> String {
        name.split(separator: " ").last.map(String.init) ?? ""
    }

    public static func grouped(_ users: [User]) -> [Group] {
        func before(_ a: String, _ b: String) -> Bool {
            a.compare(b, options: [.caseInsensitive], range: nil, locale: locale) == .orderedAscending
        }
        let byLetter = Dictionary(grouping: users) { letter(of: $0.display_name) }
        func order(_ key: String) -> Int { key.first.flatMap(letters.firstIndex(of:)) ?? letters.count }
        return byLetter.keys.sorted { order($0) < order($1) }.map { key in
            Group(id: key, users: byLetter[key]!.sorted {
                let (a, b) = (givenName($0.display_name), givenName($1.display_name))
                if before(a, b) { return true }
                if before(b, a) { return false }
                return before($0.display_name, $1.display_name)
            })
        }
    }
}
