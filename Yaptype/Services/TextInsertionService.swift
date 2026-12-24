import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

enum TextInsertionError: LocalizedError {
    case emptyText
    case pasteFailed

    var errorDescription: String? {
        switch self {
        case .emptyText: "Nothing to insert."
        case .pasteFailed: "Yaptype could not paste into the focused app. Check Accessibility permission."
        }
    }
}

@MainActor
final class TextInsertionService {
    private var targetApp: NSRunningApplication?
    private var targetElement: AXUIElement?
    func rememberTarget() {
        targetApp = NSWorkspace.shared.frontmostApplication.flatMap { isYaptype($0) ? nil : $0 }
        targetElement = targetApp == nil || !AXIsProcessTrusted() ? nil : copyFocusedElement()
    }

    func rememberEmptyField() -> Bool {
        rememberTarget()
        guard let field = targetElement, let role = field.copyString(kAXRoleAttribute),
              role == kAXTextFieldRole || role == kAXTextAreaRole,
              field.copyString(kAXValueAttribute) == "" else { return false }
        return true
    }

    func insert(_ text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TextInsertionError.emptyText }

        try Task.checkCancellation()
        guard AXIsProcessTrusted(), let app = targetApp, !app.isTerminated else {
            throw TextInsertionError.pasteFailed
        }
        let pid = app.processIdentifier
        // Avoid sending a modified paste while the stop shortcut is still held.
        for _ in 0..<40 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if flags.intersection([.maskControl, .maskCommand, .maskAlternate, .maskShift]).isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try validateFocus(pid)
        if let element = copyFocusedElement(),
           element.copyString(kAXRoleAttribute) == kAXTextFieldRole ||
           element.copyString(kAXRoleAttribute) == kAXTextAreaRole {
            var writable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
               writable.boolValue, let before = element.copyString(kAXValueAttribute) {
                try validateFocus(pid)
                if writeSelectedText(element, trimmed) {
                    // Chromium can acknowledge an AX write without editing the field.
                    // Retry only when the same readable field stayed unchanged.
                    for _ in 0..<6 {
                        try await Task.sleep(for: .milliseconds(50))
                        guard let after = element.copyString(kAXValueAttribute) else { return }
                        if after != before || before.contains(trimmed) { return }
                    }
                    try validateFocus(pid)
                }
            }
        }
        try await insertWithClipboard(trimmed, pid: pid)
    }

    private func validateFocus(_ pid: pid_t) throws {
        try Task.checkCancellation()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw TextInsertionError.pasteFailed
        }
        let focused = copyFocusedElement()
        if let targetElement, focused.map({ CFEqual($0, targetElement) }) != true {
            throw TextInsertionError.pasteFailed
        }
        if let focused {
            var owner: pid_t = 0
            guard AXUIElementGetPid(focused, &owner) == .success, owner == pid,
                  focused.copyString(kAXSubroleAttribute) != kAXSecureTextFieldSubrole else {
                throw TextInsertionError.pasteFailed
            }
        }
    }

    private func copyFocusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard status == .success, let focusedRef else { return nil }
        return (focusedRef as! AXUIElement)
    }

    @discardableResult
    private func writeSelectedText(_ element: AXUIElement, _ text: String) -> Bool {
        let status = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        return status == .success
    }

    private func insertWithClipboard(_ text: String, pid: pid_t) async throws {
        guard CGPreflightPostEventAccess() else { throw TextInsertionError.pasteFailed }
        let field = copyFocusedElement()
        let before = field?.copyString(kAXValueAttribute)
        let pasteboard = NSPasteboard.general
        let initialOwner = pasteboard.changeCount
        let snapshot = snapshotPasteboard(pasteboard)
        try validateFocus(pid)

        guard initialOwner == pasteboard.changeCount else { throw TextInsertionError.pasteFailed }
        pasteboard.clearContents()
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        guard pasteboard.setString(text, forType: .string) else {
            restorePasteboard(pasteboard, items: snapshot)
            throw TextInsertionError.pasteFailed
        }

        let changeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == changeCount {
                restorePasteboard(pasteboard, items: snapshot)
            }
        }
        try validateFocus(pid)
        guard changeCount == pasteboard.changeCount else { throw TextInsertionError.pasteFailed }
        try postPaste()
        // Keep ownership until the destination has consumed the paste.
        try await Task.sleep(for: .milliseconds(450))
        if let field, let before, !before.contains(text),
           let after = field.copyString(kAXValueAttribute), after == before,
           let role = field.copyString(kAXRoleAttribute),
           role == kAXTextFieldRole || role == kAXTextAreaRole {
            throw TextInsertionError.pasteFailed
        }
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        pasteboard.pasteboardItems?.map { item in
            var encoded: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    encoded[type] = data
                }
            }
            return encoded
        } ?? []
    }

    private func restorePasteboard(
        _ pasteboard: NSPasteboard,
        items: [[NSPasteboard.PasteboardType: Data]]
    ) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { encoded -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in encoded {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }

    private func postPaste() throws {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyCode = CGKeyCode(kVK_ANSI_V)
        guard
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            throw TextInsertionError.pasteFailed
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func isYaptype(_ app: NSRunningApplication) -> Bool {
        app.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || app.bundleIdentifier == Bundle.main.bundleIdentifier
    }

}

private extension AXUIElement {
    func copyString(_ attribute: String) -> String? {
        var ref: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(self, attribute as CFString, &ref)
        guard status == .success else { return nil }
        return ref as? String
    }
}
