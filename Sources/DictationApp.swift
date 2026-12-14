import AppKit
import AVFoundation

@MainActor
final class DictationApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase: Equatable {
        case loading, ready, requestingMicrophone, recording, transcribing, unavailable
    }

    private let whisper = Whisper()
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let toggle = NSMenuItem(title: "", action: #selector(toggleRecording), keyEquivalent: "")
    private let copy = NSMenuItem(title: "Copy Last Dictation", action: #selector(copyTranscript), keyEquivalent: "")
    private let permission = NSMenuItem(
        title: "Enable Automatic Paste…", action: #selector(requestAccessibility), keyEquivalent: ""
    )
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    private var phase = Phase.loading
    private var detail = "Loading local model…"
    private var hotkey: Hotkey?
    private var microphone: Microphone?
    private var target: PasteTarget?
    private var transcript: String?
    private var recordingLimit: Task<Void, Never>?
    private var processing: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        for row in [toggle, copy, permission] { row.target = self }
        let quit = NSMenuItem(title: "Quit Dictation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        for row in [status, toggle, copy, permission, .separator(), quit] { menu.addItem(row) }
        item.menu = menu

        hotkey = Hotkey { [weak self] in self?.toggleRecording() }
        show(.loading, detail)
        Task {
            do {
                guard let url = Bundle.main.url(forResource: "ggml-small-q5_1", withExtension: "bin") else {
                    throw TranscriptionError.model
                }
                try await whisper.load(from: url)
                if hotkey == nil {
                    show(.ready, "Shortcut unavailable. Start from this menu.", warning: true)
                } else {
                    show(.ready, "Ready")
                }
            } catch {
                show(.unavailable, error.localizedDescription, warning: true)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        recordingLimit?.cancel()
        processing?.cancel()
        _ = microphone?.stop()
        hotkey?.unregister()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let processing else { return .terminateNow }
        Task {
            processing.cancel()
            await processing.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenu()
    }

    private func refreshMenu() {
        let recording = phase == .recording
        let action = recording ? "Stop Dictation" : "Start Dictation"
        toggle.title = hotkey == nil ? action : "\(action)   \(Hotkey.label)"
        toggle.isEnabled = phase == .ready || recording
        status.title = detail
        status.isEnabled = false
        copy.isHidden = transcript == nil
        copy.isEnabled = phase != .transcribing
        permission.isHidden = AXIsProcessTrusted()
        permission.isEnabled = phase == .ready
    }

    private func show(_ phase: Phase, _ detail: String, warning: Bool = false) {
        self.phase = phase
        self.detail = detail
        let symbol: String
        switch phase {
        case .recording: symbol = "record.circle.fill"
        case .loading, .requestingMicrophone, .transcribing: symbol = "hourglass"
        case .ready, .unavailable: symbol = warning ? "exclamationmark.circle" : "waveform"
        }
        let shortcut = hotkey == nil ? "" : " · \(Hotkey.label)"
        let description = "Dictation · \(detail)\(shortcut)"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.contentTintColor = phase == .recording ? .systemRed : nil
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
        refreshMenu()
    }

    @objc private func toggleRecording() {
        switch phase {
        case .ready:
            let target = PasteTarget()
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: startRecording(target: target)
            case .notDetermined:
                show(.requestingMicrophone, "Waiting for microphone access…")
                Task {
                    let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                    guard allowed else {
                        show(.ready, "Microphone access is off. Enable it in System Settings.", warning: true)
                        return
                    }
                    // A system permission prompt can move focus. Start fresh on the next shortcut.
                    show(.ready, "Microphone enabled. Start dictation when ready.")
                }
            default:
                show(.ready, "Microphone access is off. Enable it in System Settings.", warning: true)
            }
        case .recording: stopRecording()
        default: break
        }
    }

    private func startRecording(target: PasteTarget?) {
        let microphone = Microphone()
        do {
            try microphone.start()
        } catch {
            show(.ready, error.localizedDescription, warning: true)
            return
        }
        self.target = target
        self.microphone = microphone
        show(.recording, "Listening…")
        recordingLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AudioClip.maximumSeconds))
            guard !Task.isCancelled else { return }
            self?.stopRecording()
        }
    }

    private func stopRecording() {
        guard let microphone else { return }
        recordingLimit?.cancel()
        recordingLimit = nil
        let target = self.target.flatMap { $0.canPaste() ? $0 : nil }
        self.target = nil
        self.microphone = nil
        let clip = microphone.stop()
        show(.transcribing, "Transcribing locally…")
        processing = Task {
            defer { processing = nil }
            do {
                let text = try await whisper.transcribe(clip)
                guard !Task.isCancelled else { return }
                guard !text.isEmpty else {
                    show(.ready, "No speech detected.", warning: true)
                    return
                }
                transcript = text
                let pasted = await target?.paste(text) == true
                if pasted {
                    show(.ready, "Pasted")
                } else {
                    show(.ready, "Ready to copy from the menu.")
                }
            } catch {
                show(.ready, error.localizedDescription, warning: true)
            }
        }
    }

    @objc private func copyTranscript() {
        guard let transcript else { return }
        let copied = copyLocally(transcript)
        if phase == .ready {
            show(.ready, copied ? "Copied" : "Could not copy the transcript.", warning: !copied)
        }
    }

    @objc private func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            show(.ready, "Automatic paste enabled.")
        } else {
            show(.ready, "Allow Dictation under Accessibility in System Settings.", warning: true)
        }
    }
}

@main
struct Main {
    @MainActor
    static func main() {
        do {
            try denyNetworkAccess()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Dictation could not start"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        let application = NSApplication.shared
        let delegate = DictationApp()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
