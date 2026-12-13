import AppKit
import Carbon.HIToolbox

struct HoldGesture {
    enum Action: Equatable { case press, release, cancel }

    private static let triggers: NSEvent.ModifierFlags = [.function, .control]
    private static let modifiers: NSEvent.ModifierFlags = [.function, .control, .shift, .option, .command]
    private var held: NSEvent.ModifierFlags?
    private var interrupted = false

    mutating func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Action? {
        let flags = flags.intersection(Self.modifiers)
        if interrupted {
            interrupted = !flags.intersection(Self.triggers).isEmpty
            return nil
        }

        if let held {
            if !flags.contains(held) {
                self.held = nil
                interrupted = !flags.intersection(Self.triggers).isEmpty
                return flags.isEmpty ? .release : .cancel
            }
            return flags == held ? nil : interrupt()
        }

        let trigger: NSEvent.ModifierFlags
        switch Int(keyCode) {
        case kVK_Function: trigger = .function
        case kVK_Control, kVK_RightControl: trigger = .control
        default: return nil
        }
        guard flags.contains(trigger) else { return nil }
        guard flags == trigger else {
            interrupted = true
            return nil
        }
        held = trigger
        return .press
    }

    mutating func interrupt() -> Action? {
        guard held != nil else { return nil }
        held = nil
        interrupted = true
        return .cancel
    }
}

@MainActor
final class Hotkey {
    static let label = "Hold Fn or Control"

    private let action: @MainActor (HoldGesture.Action) -> Void
    private var gesture = HoldGesture()
    private var global: Any?
    private var local: Any?

    init?(action: @escaping @MainActor (HoldGesture.Action) -> Void) {
        self.action = action
        // Observe shortcut use without consuming Fn, Control, or their chords.
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) else { return nil }
        self.global = global
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    func unregister() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
    }

    private func handle(_ event: NSEvent) {
        let change = if event.type == .flagsChanged {
            gesture.flagsChanged(keyCode: event.keyCode, flags: event.modifierFlags)
        } else {
            gesture.interrupt()
        }
        if let change { action(change) }
    }
}
