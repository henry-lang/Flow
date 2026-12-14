import AppKit
import Carbon.HIToolbox
import os

@MainActor
struct PasteTarget {
    private let pid: pid_t
    private let focusedElement: AXUIElement

    init?() {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let focus = Self.focus(in: app.processIdentifier) else { return nil }
        pid = app.processIdentifier
        focusedElement = focus
    }

    func canPaste() -> Bool {
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return false
        }
        guard let focus = Self.focus(in: pid), CFEqual(focusedElement, focus) else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(focus, kAXSubroleAttribute as CFString, &subrole)
        return (subrole as? String) != kAXSecureTextFieldSubrole
    }

    func paste(_ transcript: String) async -> Bool {
        guard canPaste(), let key = pasteKey(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
              let paste = PasteSession(text: transcript, pasteboard: .general) else { return false }

        guard canPaste() else {
            paste.restore()
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return await paste.finish()
    }

    private static func focus(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }
}

// Resolve the active layout's Command-V, including layouts that change under Command.
private func pasteKey() -> CGKeyCode? {
    let sources = [
        TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
        TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    ]
    for case let source? in sources {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for key in UInt16(0)..<128 {
                var state: UInt32 = 0
                var length = 0
                var characters: [UniChar] = [0, 0, 0, 0]
                let status = UCKeyTranslate(
                    layout, key, UInt16(kUCKeyActionDisplay), UInt32(cmdKey) >> 8,
                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &state, characters.count, &length, &characters
                )
                if status == noErr && length == 1 && characters[0] == 118 { return key }
            }
            return nil
        }
    }
    return nil
}

private let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

// A promised string lets the app restore the clipboard once a paste reader requests it.
final class PasteSession {
    private final class Promise: NSObject, NSPasteboardItemDataProvider {
        let text: String
        let wasRead = OSAllocatedUnfairLock(initialState: false)

        init(_ text: String) { self.text = text }

        func pasteboard(
            _ pasteboard: NSPasteboard?,
            item: NSPasteboardItem,
            provideDataForType type: NSPasteboard.PasteboardType
        ) {
            item.setString(text, forType: type)
            wasRead.withLock { $0 = true }
        }
    }

    private let promise: Promise
    private let pasteboard: NSPasteboard
    private let original: [NSPasteboardItem]
    private let changeCount: Int

    @MainActor
    init?(text: String, pasteboard: NSPasteboard) {
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny { return nil }
        let originalCount = pasteboard.changeCount
        var original: [NSPasteboardItem] = []
        if let items = pasteboard.pasteboardItems {
            for existing in items {
                let copy = NSPasteboardItem()
                for type in existing.types {
                    guard let data = existing.data(forType: type), copy.setData(data, forType: type) else {
                        return nil
                    }
                }
                original.append(copy)
            }
        } else if pasteboard.types?.isEmpty == false {
            return nil
        }

        let item = NSPasteboardItem()
        let promise = Promise(text)
        guard item.setData(Data(), forType: transientType), item.setDataProvider(promise, forTypes: [.string]),
              pasteboard.changeCount == originalCount else { return nil }

        self.promise = promise
        self.pasteboard = pasteboard
        self.original = original
        changeCount = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([item]) else {
            restore()
            return nil
        }
    }

    @MainActor
    func finish() async -> Bool {
        let clock = ContinuousClock()
        let start = clock.now
        while pasteboard.changeCount == changeCount, clock.now - start < .seconds(1.5) {
            if clock.now - start >= .milliseconds(350), promise.wasRead.withLock({ $0 }) { break }
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { break }
        }
        restore()
        return promise.wasRead.withLock { $0 }
    }

    @MainActor
    func restore() {
        guard pasteboard.changeCount == changeCount else { return }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        if !original.isEmpty { pasteboard.writeObjects(original) }
    }
}

@MainActor
func copyLocally(_ text: String) -> Bool {
    let pasteboard = NSPasteboard.general
    let item = NSPasteboardItem()
    guard item.setString(text, forType: .string), item.setData(Data(), forType: transientType) else { return false }
    pasteboard.prepareForNewContents(with: .currentHostOnly)
    return pasteboard.writeObjects([item])
}
