import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

final class HotkeyService: ObservableObject, @unchecked Sendable {
    static let shared = HotkeyService()

    var onPress: ((TimeInterval) -> Void)?
    var onRelease: ((TimeInterval) -> Void)?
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
    private var pressedCode: CGKeyCode?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var watchdog: Timer?
    private var registeredKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    @Published private(set) var backupRegistered = false

    // A registered shortcut receives only this chord, even without a keyboard monitor.
    private func registerBackup() {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        guard InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                    nil, &id) == noErr, id.signature == 0x59415054, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let service = Unmanaged<HotkeyService>.fromOpaque(context).takeUnretainedValue()
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            service.transition(down: down, code: CGKeyCode(kVK_ANSI_Y), time: GetEventTime(event))
            return noErr
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        let id = EventHotKeyID(signature: 0x59415054, id: 1)
        backupRegistered = RegisterEventHotKey(UInt32(kVK_ANSI_Y), UInt32(controlKey | cmdKey),
                                              id, target, 0, &registeredKey) == noErr
    }

    private func transition(down: Bool, code: CGKeyCode, time: TimeInterval) {
        if down {
            guard !currentlyPressed else { return }
            pressedCode = code
            setPressed(true)
            dispatch { self.onPress?(time) }
        } else {
            guard currentlyPressed, pressedCode == code else { return }
            setPressed(false)
            dispatch { self.onRelease?(time) }
        }
    }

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

        startEventMonitors(global: tap == nil && (trusted || canListen))
        registerBackup()

        tapRunning = tap != nil || globalMonitor != nil || backupRegistered
        startWatchdog()
        if !trusted && !canListen {
            lastError = "The selected shortcut is local until macOS grants keyboard access."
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
        if let registeredKey { UnregisterEventHotKey(registeredKey) }
        if let handler { RemoveEventHandler(handler) }
        registeredKey = nil
        handler = nil
        backupRegistered = false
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
            guard let self else { return }
            self.reenableTapIfNeeded()
            // Recover a lost key-up after an event tap timeout or app switch.
            if self.tap != nil, let key = self.pressedCode, key != kVK_ANSI_Y, self.currentlyPressed,
               !CGEventSource.keyState(.hidSystemState, key: key) {
                self.setPressed(false)
                self.onRelease?(ProcessInfo.processInfo.systemUptime)
            }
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

    private func startEventMonitors(global: Bool) {
        stopEventMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        if global {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                self?.handleNSEvent(event)
            }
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
        // A working tap already receives these events before AppKit.
        if let tap, CGEvent.tapIsEnabled(tap: tap) { return }
        guard let cgEvent = event.cgEvent else { return }
        _ = handle(event: cgEvent, type: cgEvent.type)
    }

    func handle(event: CGEvent, type: CGEventType) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenableTapIfNeeded()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let timestamp = Double(event.timestamp) / 1_000_000_000

        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return Unmanaged.passUnretained(event) }
        if type == .keyDown, keyCode == kVK_Escape, currentlyPressed || isEscapeEnabled {
            setPressed(false)
            dispatch { self.onCancel?() }
            return nil
        }

        let match = matches(keyCode: keyCode, flags: flags, type: type)
        switch match {
        case .ignore:
            return Unmanaged.passUnretained(event)
        case .press, .release:
            transition(down: match == .press, code: CGKeyCode(keyCode), time: timestamp)
            return Unmanaged.passUnretained(event)
        }
    }

    private func dispatch(_ work: @escaping () -> Void) {
        // Never start the audio engine or query Accessibility inside an event tap.
        DispatchQueue.main.async(execute: work)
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
        if !value { pressedCode = nil }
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
        let sides: UInt64 = flag == .maskAlternate ? 0x60 : (flag == .maskShift ? 0x06 : 0x18)
        let down = flags.rawValue & sides == 0 ? flags.contains(flag) : flags.contains(deviceBit)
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
