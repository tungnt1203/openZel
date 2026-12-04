import AppKit
import SwiftUI

@main
struct OpenZelApp: App {
    @State private var model = AppModel()

    init() {
        // Chạy từ `swift run` (chưa đóng gói .app) vẫn hiện cửa sổ và nhận bàn phím.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("openZel") {
            Group {
                if model.session == nil {
                    LoginView(model: model)
                } else {
                    MainView(model: model).environment(model)
                }
            }
            .frame(minWidth: 860, minHeight: 560)
            .tint(Theme.accent)
            #if DEBUG
            .task { await Snapshot.runIfAsked(model) }
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
    }
}
