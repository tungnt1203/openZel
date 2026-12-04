import AppKit

/// Hỏi lại trước một việc khó hoàn tác. Nút mặc định (Enter) là "Huỷ".
@MainActor
func confirmed(_ title: String, _ message: String, action: String) -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "Huỷ")
    alert.addButton(withTitle: action).hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
}
