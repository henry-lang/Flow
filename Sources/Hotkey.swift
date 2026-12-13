import AppKit
import Carbon.HIToolbox

struct HoldGesture {
    enum Key: Equatable {
        case function, control

        var flag: NSEvent.ModifierFlags { self == .function ? .function : .control }
    }

    enum Action: Equatable {
        case press(Key), release(Key, tapped: Bool), cancel(Key)
    }

    static let tapDurationNanoseconds: UInt64 = 200_000_000

    private static let triggers: NSEvent.ModifierFlags = [.function, .control]
    private static let modifiers: NSEvent.ModifierFlags = [.function, .control, .shift, .option, .command]
    private var held: (key: Key, since: UInt64)?
    private var interrupted = false

    mutating func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags, timestamp: UInt64) -> Action? {
        let flags = flags.intersection(Self.modifiers)
        if interrupted {
            interrupted = !flags.intersection(Self.triggers).isEmpty
            return nil
        }

        if let held {
            if !flags.contains(held.key.flag) {
                self.held = nil
                interrupted = !flags.intersection(Self.triggers).isEmpty
                guard flags.isEmpty else { return .cancel(held.key) }
                let isTap = held.key == .control && timestamp >= held.since &&
                    timestamp - held.since < Self.tapDurationNanoseconds
                return .release(held.key, tapped: isTap)
            }
            return flags == held.key.flag ? nil : interrupt()
        }

        let key: Key
        switch Int(keyCode) {
        case kVK_Function: key = .function
        case kVK_Control, kVK_RightControl: key = .control
        default: return nil
        }
        guard flags.contains(key.flag) else { return nil }
        guard flags == key.flag else {
            interrupted = true
            return nil
        }
        held = (key, timestamp)
        return .press(key)
    }

    mutating func interrupt() -> Action? {
        guard let held else { return nil }
        self.held = nil
        interrupted = true
        return .cancel(held.key)
    }
}

@MainActor
final class Hotkey {
    static let label = "Hold Fn or Control · Tap Control to lock"

    private let action: @MainActor (HoldGesture.Action) -> Void
    private var gesture = HoldGesture()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var mouseMonitors: [Any] = []

    var isActive: Bool {
        tap.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    init?(action: @escaping @MainActor (HoldGesture.Action) -> Void) {
        self.action = action
        // A keyboard-only mask makes denied keyboard access fail registration.
        let events = [CGEventType.flagsChanged, .keyDown]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                MainActor.assumeIsolated {
                    Unmanaged<Hotkey>.fromOpaque(context).takeUnretainedValue().handle(type, event: event)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Accessibility may already cover keyboard events. Try the passive tap first.
        for option in [CGEventTapOptions.listenOnly, .defaultTap] {
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                             options: option, eventsOfInterest: mask,
                                             callback: callback, userInfo: context),
                  let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { continue }
            self.tap = tap
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            if isActive {
                monitorMouse()
                return
            }
            unregister()
        }
        return nil
    }

    func unregister() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    private func handle(_ type: CGEventType, event: CGEvent) {
        let change: HoldGesture.Action?
        switch type {
        case .flagsChanged:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            change = gesture.flagsChanged(keyCode: code, flags: flags, timestamp: event.timestamp)
        case .keyDown:
            change = gesture.interrupt()
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            change = gesture.interrupt()
            gesture = HoldGesture()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        default:
            return
        }

        // Leave the event callback before starting or stopping the microphone.
        deliver(change)
    }

    private func monitorMouse() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.interrupt() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.interrupt()
            return event
        }
        mouseMonitors = [global, local].compactMap { $0 }
    }

    private func interrupt() {
        let change = gesture.interrupt()
        deliver(change)
    }

    private func deliver(_ change: HoldGesture.Action?) {
        guard let change else { return }
        DispatchQueue.main.async { [weak self] in
            if self?.tap != nil { self?.action(change) }
        }
    }
}
