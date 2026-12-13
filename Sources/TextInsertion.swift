import AppKit
import Carbon.HIToolbox

@MainActor
struct TextTarget {
    private let pid: pid_t
    private let element: AXUIElement
    private let application: AXUIElement

    init?() {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        pid = app.processIdentifier
        application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        guard let element = Self.attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        self.element = (element as! AXUIElement)
        guard canInsert() else { return nil }
    }

    var screen: NSScreen? {
        guard let position = Self.attribute(element, kAXPositionAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(),
              let primary = NSScreen.screens.first else { return NSScreen.main }
        var point = CGPoint.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point) else { return NSScreen.main }
        let location = CGPoint(x: point.x, y: primary.frame.maxY - point.y - 1)
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main
    }

    func canInsert() -> Bool {
        guard stillFocused(),
              (Self.attribute(element, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              (Self.attribute(element, kAXEnabledAttribute) as? Bool) != false else { return false }

        let role = Self.attribute(element, kAXRoleAttribute) as? String
        return role == kAXTextFieldRole || role == kAXTextAreaRole ||
            Self.attribute(element, kAXSelectedTextRangeAttribute) != nil ||
            Self.attribute(element, "AXEditableAncestor") != nil
    }

    func insert(_ text: String) async -> Bool {
        guard canInsert() else { return false }

        var settable = DarwinBoolean(false)
        let attribute = kAXSelectedTextAttribute as CFString
        if AXUIElementIsAttributeSettable(element, attribute, &settable) == .success, settable.boolValue {
            let result = AXUIElementSetAttributeValue(element, attribute, text as CFString)
            if result == .success { return true }
            // An app that timed out may already have applied the edit.
            if result != .attributeUnsupported && result != .notImplemented { return false }
        }

        let chunks = Self.typingChunks(for: text)
        guard !chunks.isEmpty, Self.canTypeUsingCurrentInputSource else { return false }
        for (index, chunk) in chunks.enumerated() {
            guard !Task.isCancelled, stillFocused(),
                  let events = Self.unicodeEvents(for: chunk) else { return false }
            for event in events { event.postToPid(pid) }
            if index < chunks.count - 1 { try? await Task.sleep(for: .milliseconds(3)) }
        }
        return true
    }

    private func stillFocused() -> Bool {
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focus = Self.attribute(application, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(element, focus)
    }

    static func unicodeEvents(for chunk: [UniChar]) -> [CGEvent]? {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
        }
        return [down, up]
    }

    static func typingChunks(for text: String) -> [[UniChar]] {
        // Quartz stores up to 20 UTF-16 code units. Keep line breaks and control
        // characters away from the keyboard path so dictation cannot submit a form.
        let cleaned = String(text.map { character in
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            return character.isNewline || isControl ? " " : character
        })
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        for scalar in cleaned.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if current.count + units.count > 20 {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: units)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static var canTypeUsingCurrentInputSource: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() == kTISTypeKeyboardLayout
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }
}
