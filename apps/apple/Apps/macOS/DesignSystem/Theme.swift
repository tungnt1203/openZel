import AppKit
import SwiftUI

/// Màu dùng chung, tự đổi theo giao diện sáng hoặc tối.
enum Theme {
    static let accent = Color(red: 0, green: 0.41, blue: 1)
    static let rail = LinearGradient(
        colors: [Color(red: 0, green: 0.45, blue: 1), Color(red: 0, green: 0.33, blue: 0.86)],
        startPoint: .top, endPoint: .bottom)
    static let panel = dynamic(light: 0xFFFFFF, dark: 0x1E1F22)
    static let canvas = dynamic(light: 0xEBECF0, dark: 0x141517)
    static let field = dynamic(light: 0xEBECF0, dark: 0x2C2E33)
    static let selected = dynamic(light: 0xE5EFFF, dark: 0x1F3354)
    static let hover = dynamic(light: 0xF1F2F4, dark: 0x292B2F)
    static let mine = dynamic(light: 0xDBEBFF, dark: 0x20406B)
    static let theirs = dynamic(light: 0xFFFFFF, dark: 0x2A2C30)

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Nút biểu tượng vuông, sáng nền khi rê chuột.
struct IconButton: View {
    let icon: String
    let title: String
    var active = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(active ? Theme.accent : .primary.opacity(0.75))
                .frame(width: 32, height: 30)
                .background(
                    active ? Theme.selected : hovering && enabled ? Theme.hover : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
