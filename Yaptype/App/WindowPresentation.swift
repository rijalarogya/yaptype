import AppKit
import SwiftUI

enum YaptypeWindows {
    static let id = "main"
    static let openNotification = Notification.Name("yaptype.openMainWindow")

    @MainActor
    static func requestOpen() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if bringMainToFront() { return }
        NotificationCenter.default.post(name: openNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            _ = bringMainToFront()
        }
    }

    @MainActor
    @discardableResult
    static func bringMainToFront() -> Bool {
        guard let window = mainWindow() else { return false }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window.isVisible
    }

    @MainActor
    static func tagMainWindow(_ window: NSWindow?) {
        guard let window, isMainInterface(window) || window.styleMask.contains(.titled) else { return }
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.title = "Yaptype"
        window.isReleasedWhenClosed = false
    }

    @MainActor
    static func mainWindow() -> NSWindow? {
        let windows = NSApp.windows.filter { isMainInterface($0) }
        return windows.first(where: \.isKeyWindow)
            ?? windows.first(where: \.isVisible)
            ?? windows.first
    }

    @MainActor
    static func isMainInterface(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if window.level != .normal { return false }
        if window.styleMask.contains(.nonactivatingPanel) { return false }

        let identifier = window.identifier?.rawValue ?? ""
        if identifier == id || identifier.contains("main-Window") || identifier.hasSuffix("-main") {
            return true
        }
        if window.title == "Yaptype" {
            return true
        }

        return false
    }
}

struct OpenMainWindowListener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: YaptypeWindows.openNotification)) { _ in
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: YaptypeWindows.id)
                DispatchQueue.main.async {
                    YaptypeWindows.bringMainToFront()
                }
            }
    }
}
