import AppKit
import Carbon.HIToolbox

@MainActor
struct TextTarget {
    enum Result: String {
        case inserted, sent, focusChanged, inputSource, unavailable, unconfirmed

        var message: String? {
            switch self {
            case .inserted, .sent: nil
            case .focusChanged: "Original text field lost focus"
            case .inputSource: "This input method blocked direct typing"
            case .unavailable: "Could not enter text here"
            case .unconfirmed: "The editor did not confirm the insertion"
            }
        }
    }

    private enum Focus { case matches, changed, unavailable }

    private struct EditorPosition {
        var selection: CFRange?
        var length: Int?

        func differs(from before: Self) -> Bool {
            if let selection, let old = before.selection,
               selection.location != old.location || selection.length != old.length { return true }
            if let length, let old = before.length { return length != old }
            return false
        }
    }

    private let pid: pid_t
    private let element: AXUIElement
    private let application: AXUIElement
    private let prefersTyping: Bool

    init?() {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        pid = app.processIdentifier
        application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)

        guard let focus = Self.elementAttribute(application, kAXFocusedUIElementAttribute),
              let field = Self.editableField(for: focus) else { return nil }
        element = field
        // Web editors implement edits in the renderer. Send them normal text input.
        prefersTyping = app.bundleIdentifier == "com.openai.codex" ||
            Self.attribute(field, "AXDOMIdentifier") != nil ||
            Self.attribute(field, "AXDOMClassList") != nil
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

    func insert(_ text: String) async -> Result {
        guard await waitForFocus() else { return .focusChanged }

        let plainKeyboard = Self.canTypeUsingCurrentInputSource
        let hasLineBreaks = text.contains("\n")
        let before = editorPosition()
        if !prefersTyping || !plainKeyboard || hasLineBreaks {
            var settable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            if AXUIElementIsAttributeSettable(element, attribute, &settable) == .success, settable.boolValue {
                guard await waitForFocus() else { return .focusChanged }
                let result = AXUIElementSetAttributeValue(element, attribute, text as CFString)
                if result == .success { return await checkInsertion(after: before) }
                // A timed-out edit may have reached the editor. Sending it again can duplicate it.
                if result == .cannotComplete { return .unconfirmed }
            }
        }

        guard plainKeyboard else { return .inputSource }
        let chunks = Self.typingChunks(for: text, preservingLineBreaks: hasLineBreaks)
        guard !chunks.isEmpty else { return .unavailable }
        for (index, chunk) in chunks.enumerated() {
            guard !Task.isCancelled, await waitForFocus() else { return .focusChanged }
            guard let events = Self.unicodeEvents(for: chunk) else { return .unavailable }
            for event in events { event.postToPid(pid) }
            if index < chunks.count - 1 { try? await Task.sleep(for: .milliseconds(8)) }
        }
        return await checkInsertion(after: before)
    }

    private func focusState() -> Focus {
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return .changed
        }
        guard let focus = Self.elementAttribute(application, kAXFocusedUIElementAttribute) else { return .unavailable }
        if CFEqual(element, focus) { return .matches }
        if let field = Self.editableField(for: focus), CFEqual(element, field) { return .matches }
        return .changed
    }

    private func waitForFocus() async -> Bool {
        for attempt in 0..<4 {
            guard !Task.isCancelled else { return false }
            switch focusState() {
            case .matches: return true
            case .changed: return false
            case .unavailable:
                if attempt < 3 { try? await Task.sleep(for: .milliseconds(45)) }
            }
        }
        return false
    }

    private func checkInsertion(after before: EditorPosition) async -> Result {
        guard before.selection != nil || before.length != nil else { return .sent }
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(60))
            guard focusState() == .matches else { return .sent }
            let after = editorPosition()
            if after.differs(from: before) { return .inserted }
            if after.selection == nil && after.length == nil { return .sent }
        }
        return .unconfirmed
    }

    private func editorPosition() -> EditorPosition {
        EditorPosition(selection: caretRange(), length: Self.attribute(element, kAXNumberOfCharactersAttribute) as? Int)
    }

    private func caretRange() -> CFRange? {
        guard let value = Self.attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        return range
    }

    private static func editableField(for focus: AXUIElement) -> AXUIElement? {
        guard (attribute(focus, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              (attribute(focus, kAXEnabledAttribute) as? Bool) != false else { return nil }
        let field = elementAttribute(focus, "AXEditableAncestor") ?? focus
        let role = attribute(field, kAXRoleAttribute) as? String
        guard (attribute(field, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              (attribute(field, kAXEnabledAttribute) as? Bool) != false,
              role == kAXTextFieldRole || role == kAXTextAreaRole ||
                attribute(field, kAXSelectedTextRangeAttribute) != nil || !CFEqual(field, focus) else { return nil }
        return field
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

    static func typingChunks(for text: String, preservingLineBreaks: Bool = false) -> [[UniChar]] {
        // Quartz stores up to 20 UTF-16 code units.
        var chunks: [[[UniChar]]] = []
        var current: [[UniChar]] = []
        var length = 0
        let maximum = 20

        func append(_ units: [UniChar]) {
            if length + units.count > maximum {
                chunks.append(current)
                current = []
                length = 0
            }
            current.append(units)
            length += units.count
        }

        for character in text {
            // Keep a line feed behind printable text in the same event so it is inserted as text.
            if preservingLineBreaks, character == "\n", let previous = current.last, previous.count < maximum {
                current.removeLast()
                length -= previous.count
                append(previous + [10])
                continue
            }
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            let units = character.isNewline || isControl ? [UInt16(32)] : Array(character.utf16)
            if units.count <= maximum {
                append(units)
            } else {
                for scalar in character.unicodeScalars { append(Array(String(scalar).utf16)) }
            }
        }

        // Chromium may route a one-character event through physical-key shortcuts.
        if current.count == 1, let previous = chunks.indices.last, chunks[previous].count > 2,
           let last = chunks[previous].last, last.count + length <= maximum {
            current.insert(chunks[previous].removeLast(), at: 0)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.map { $0.flatMap { $0 } }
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

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = attribute(element, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }
}
