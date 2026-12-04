import Foundation

/// Cách hiện giờ, ngày và gộp tin trong danh sách và khung chat.
public enum Timeline {
    /// Hai tin cùng người, cùng ngày, cách nhau dưới 5 phút thì gộp thành một cụm.
    public static func sameRun(_ first: ChatLine, _ second: ChatLine, calendar: Calendar = .current) -> Bool {
        guard first.kind != .notice, first.kind == second.kind, first.sender == second.sender,
              let a = first.date, let b = second.date
        else { return false }
        return calendar.isDate(a, inSameDayAs: b) && abs(b.timeIntervalSince(a)) < 5 * 60
    }

    /// Gộp các ảnh liền nhau cùng cụm thành một hàng. Ảnh có cảm xúc hay nhắc hẹn đứng riêng
    /// để các dấu đó không bị che.
    public static func albums(_ lines: [ChatLine], calendar: Calendar = .current) -> [[ChatLine]] {
        func plain(_ line: ChatLine) -> Bool {
            line.file?.isImage == true && line.reactions == nil && line.remindAt == nil && line.failed == nil
        }
        return lines.reduce(into: []) { rows, line in
            if let last = rows.last?.last, plain(last), plain(line), sameRun(last, line, calendar: calendar) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
    }

    /// Chỉ nhận link web: link kiểu khác trong tin của người lạ có thể mở app trên máy.
    public static func links(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()),
                  let range = Range(match.range, in: text)
            else { return nil }
            return (range, url)
        }
    }

    /// `true` nếu `line` mở đầu một ngày mới so với tin có giờ liền trước.
    public static func startsDay(_ line: ChatLine, after previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let date = line.date else { return false }
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous)
    }

    public static func dayLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Hôm nay" }
        if days == 1 { return "Hôm qua" }
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        return String(format: "%02d/%02d/%d", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
    }

    public static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    public static func lastSeen(_ date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "Vừa truy cập" }
        if minutes < 60 { return "Hoạt động \(minutes) phút trước" }
        if minutes < 24 * 60 { return "Hoạt động \(minutes / 60) giờ trước" }
        return "Hoạt động \(minutes / (24 * 60)) ngày trước"
    }

    /// Cột giờ trong danh sách hội thoại: hôm nay hiện giờ, còn lại hiện ngày.
    public static func listLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let label = dayLabel(date, now: now, calendar: calendar)
        if label == "Hôm nay" { return time(date, calendar: calendar) }
        if label == "Hôm qua" { return label }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? String(label.prefix(5)) : label
    }
}
