import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

final class HotkeyService: ObservableObject, @unchecked Sendable {
    static let shared = HotkeyService()

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private var escapeEnabled = false

    @Published private(set) var isPressed = false
    @Published private(set) var tapRunning = false
    @Published var lastError: String?

    var hasEventTap: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return tap != nil
    }

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var preset: HotkeyPreset = .rightOption
    private let stateLock = NSLock()
    private var pressed = false
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var watchdog: Timer?

    func start(preset: HotkeyPreset) {
        stop()
        self.preset = preset
        lastError = nil

        let mask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let trusted = AXIsProcessTrusted()
        let canListen = CGPreflightListenEventAccess()

        // The tap must live on the main run loop. A background-thread tap
        // often only receives keys while Yaptype is the front app.
        if trusted {
            _ = installTap(location: .cghidEventTap, options: .defaultTap, mask: mask, pointer: pointer)
                || installTap(location: .cgSessionEventTap, options: .defaultTap, mask: mask, pointer: pointer)
        }
        if tap == nil, canListen {
            _ = installTap(location: .cghidEventTap, options: .listenOnly, mask: mask, pointer: pointer)
                || installTap(location: .cgSessionEventTap, options: .listenOnly, mask: mask, pointer: pointer)
        }

        // Keep NSEvent monitors even when a tap exists. A listen-only tap
        // can sit there without seeing keys in other apps; the global
        // monitor is what makes Right Option work in Docs and Cursor.
        startEventMonitors()

        tapRunning = tap != nil || globalMonitor != nil
        if tap != nil {
            startWatchdog()
        }
        if !trusted {
            lastError = "Yaptype can only hear the hotkey inside its own window until Accessibility is granted for /Applications/Yaptype.app."
        }
    }

    private func installTap(
        location: CGEventTapLocation,
        options: CGEventTapOptions,
        mask: Int,
        pointer: UnsafeMutableRawPointer
    ) -> Bool {
        guard let created = CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: options,
            eventsOfInterest: CGEventMask(mask),
            callback: hotkeyEventCallback,
            userInfo: pointer
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)

        stateLock.lock()
        tap = created
        runLoopSource = source
        stateLock.unlock()
        return true
    }

    func stop() {
        watchdog?.invalidate()
        watchdog = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        stateLock.lock()
        tap = nil
        runLoopSource = nil
        stateLock.unlock()
        tapRunning = false
        stopEventMonitors()
        setPressed(false)
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.reenableTapIfNeeded()
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func reenableTapIfNeeded() {
        guard let tap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func startEventMonitors() {
        stopEventMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
            return event
        }
    }

    private func stopEventMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        globalMonitor = nil
        localMonitor = nil
    }

    private func handleNSEvent(_ event: NSEvent) {
        guard let cgEvent = event.cgEvent else { return }
        _ = handle(event: cgEvent, type: cgEvent.type)
    }

    fileprivate func handle(event: CGEvent, type: CGEventType) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenableTapIfNeeded()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        if type == .keyDown, keyCode == kVK_Escape, currentlyPressed || isEscapeEnabled {
            setPressed(false)
            dispatch { self.onCancel?() }
            return nil
        }

        switch matches(keyCode: keyCode, flags: flags, type: type) {
        case .ignore:
            return Unmanaged.passUnretained(event)
        case .press:
            if !currentlyPressed {
                setPressed(true)
                dispatch { self.onPress?() }
            }
            return Unmanaged.passUnretained(event)
        case .release:
            if currentlyPressed {
                setPressed(false)
                dispatch { self.onRelease?() }
            }
            return Unmanaged.passUnretained(event)
        }
    }

    private func dispatch(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func setEscapeEnabled(_ value: Bool) {
        stateLock.lock()
        escapeEnabled = value
        stateLock.unlock()
    }

    private var currentlyPressed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pressed
    }

    private var isEscapeEnabled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return escapeEnabled
    }

    private func setPressed(_ value: Bool) {
        stateLock.lock()
        pressed = value
        stateLock.unlock()
        dispatch { self.isPressed = value }
    }

    private enum Match {
        case ignore, press, release
    }

    private func matches(keyCode: Int, flags: CGEventFlags, type: CGEventType) -> Match {
        switch preset {
        case .rightOption:
            return modifierMatch(type: type, keyCode: keyCode, expected: 61, flag: .maskAlternate, flags: flags)
        case .leftOption:
            return modifierMatch(type: type, keyCode: keyCode, expected: 58, flag: .maskAlternate, flags: flags)
        case .rightShift:
            return modifierMatch(type: type, keyCode: keyCode, expected: 60, flag: .maskShift, flags: flags)
        case .rightCommand:
            return modifierMatch(type: type, keyCode: keyCode, expected: 54, flag: .maskCommand, flags: flags)
        case .functionF5:
            guard keyCode == kVK_F5 else { return .ignore }
            if type == .keyDown { return .press }
            if type == .keyUp { return .release }
            return .ignore
        case .controlSpace:
            guard keyCode == kVK_Space else { return .ignore }
            let hasControl = flags.contains(.maskControl)
            if type == .keyDown, hasControl { return .press }
            if type == .keyUp { return .release }
            return .ignore
        }
    }

    private func modifierMatch(
        type: CGEventType,
        keyCode: Int,
        expected: Int,
        flag: CGEventFlags,
        flags: CGEventFlags
    ) -> Match {
        guard type == .flagsChanged, keyCode == expected else { return .ignore }
        let deviceBit: CGEventFlags = {
            switch expected {
            case 61: CGEventFlags(rawValue: 0x00000040) // right Option
            case 58: CGEventFlags(rawValue: 0x00000020) // left Option
            case 60: CGEventFlags(rawValue: 0x00000004) // right Shift
            case 54: CGEventFlags(rawValue: 0x00000010) // right Command
            default: flag
            }
        }()
        let down = flags.contains(deviceBit) || flags.contains(flag)
        return down ? .press : .release
    }
}

private func hotkeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let service = Unmanaged<HotkeyService>.fromOpaque(userInfo).takeUnretainedValue()
    return service.handle(event: event, type: type)
}
