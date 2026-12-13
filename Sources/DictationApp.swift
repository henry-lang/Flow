import AppKit
import AVFoundation

@MainActor
final class DictationApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase: Equatable { case loading, ready, recording, transcribing, unavailable }

    private let whisper = Whisper()
    private let pill = RecordingPill()
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let accessibility = NSMenuItem(
        title: "Enable Accessibility…", action: #selector(requestAccessibility), keyEquivalent: ""
    )
    private let microphonePermission = NSMenuItem(
        title: "Enable Microphone…", action: #selector(requestMicrophone), keyEquivalent: ""
    )
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    private var phase = Phase.loading
    private var detail = "Loading local model…"
    private var hotkey: Hotkey?
    private var microphone: Microphone?
    private var target: TextTarget?
    private var permissionCheck: Task<Void, Never>?
    private var pendingStart: Task<Void, Never>?
    private var recordingLimit: Task<Void, Never>?
    private var processing: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        accessibility.target = self
        microphonePermission.target = self
        let quit = NSMenuItem(title: "Quit Dictation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        for row in [status, accessibility, microphonePermission, .separator(), quit] { menu.addItem(row) }
        item.menu = menu

        show(.loading, detail)
        beginPermissionCheck()
        Task {
            do {
                guard let url = Bundle.main.url(forResource: "ggml-small-q5_1", withExtension: "bin") else {
                    throw TranscriptionError.model
                }
                try await whisper.load(from: url)
                showReady()
            } catch {
                show(.unavailable, error.localizedDescription, warning: true)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionCheck?.cancel()
        pendingStart?.cancel()
        recordingLimit?.cancel()
        processing?.cancel()
        _ = microphone?.stop()
        hotkey?.unregister()
        pill.hide()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateHotkey()
        refreshMenu()
    }

    private func refreshMenu() {
        status.title = detail
        status.isEnabled = false
        accessibility.isHidden = AXIsProcessTrusted()
        microphonePermission.isHidden = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func updateHotkey() {
        if AXIsProcessTrusted() {
            if hotkey == nil { hotkey = Hotkey { [weak self] in self?.handle($0) } }
        } else if let hotkey {
            hotkey.unregister()
            self.hotkey = nil
            handle(.cancel)
        }
    }

    private func beginPermissionCheck() {
        permissionCheck?.cancel()
        permissionCheck = Task { [weak self] in
            // Check for the grant while the user is in System Settings.
            for _ in 0..<120 {
                guard !Task.isCancelled, let self else { break }
                self.updateHotkey()
                if self.hotkey != nil {
                    if self.phase == .ready { self.showReady() }
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func showReady() {
        if !AXIsProcessTrusted() {
            show(.ready, "Enable Accessibility to use Fn or Control.", warning: true)
        } else if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            show(.ready, "Enable the microphone to dictate.", warning: true)
        } else if hotkey == nil {
            show(.ready, "Could not register Fn or Control.", warning: true)
        } else {
            show(.ready, Hotkey.label)
        }
    }

    private func show(_ phase: Phase, _ detail: String, warning: Bool = false) {
        self.phase = phase
        self.detail = detail
        let symbol: String
        switch phase {
        case .recording: symbol = "record.circle.fill"
        case .loading, .transcribing: symbol = "hourglass"
        case .ready, .unavailable: symbol = warning ? "exclamationmark.circle" : "waveform"
        }
        let description = "Dictation · \(detail)"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.contentTintColor = phase == .recording ? .systemRed : nil
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
        refreshMenu()
    }

    private func handle(_ action: HoldGesture.Action) {
        switch action {
        case .press:
            guard phase == .ready, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
            // A short grace period lets ordinary modifier chords pass without turning on the microphone.
            pendingStart = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled else { return }
                self?.pendingStart = nil
                self?.startRecording()
            }
        case .release, .cancel:
            pendingStart?.cancel()
            pendingStart = nil
            if phase == .recording { stopRecording(insert: action == .release) }
        }
    }

    private func startRecording() {
        guard let target = TextTarget() else {
            show(.ready, "Focus an editable text field to dictate.", warning: true)
            return
        }
        let microphone = Microphone()
        do {
            try microphone.start()
        } catch {
            show(.ready, error.localizedDescription, warning: true)
            return
        }

        self.target = target
        self.microphone = microphone
        show(.recording, "Listening. Release to insert.")
        pill.show(on: target.screen, microphone: microphone)
        recordingLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AudioClip.maximumSeconds))
            guard !Task.isCancelled, let self else { return }
            self.stopRecording(insert: false)
            self.show(.ready, "Recording reached the 90-second limit.", warning: true)
        }
    }

    private func stopRecording(insert: Bool) {
        guard let microphone else { return }
        pill.hide()
        recordingLimit?.cancel()
        recordingLimit = nil
        let target = self.target
        self.target = nil
        self.microphone = nil
        let clip = microphone.stop()
        guard insert else { showReady(); return }
        guard let target, target.canInsert() else {
            show(.ready, "The original text field is no longer focused.", warning: true)
            return
        }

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
                if await target.insert(text) {
                    showReady()
                } else {
                    show(.ready, "Could not insert into the original text field.", warning: true)
                }
            } catch {
                show(.ready, error.localizedDescription, warning: true)
            }
        }
    }

    @objc private func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options), phase == .ready {
            show(.ready, "Allow Dictation under Accessibility in System Settings.", warning: true)
        }
        beginPermissionCheck()
    }

    @objc private func requestMicrophone() {
        Task {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .denied, .restricted:
                if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(settings)
                }
            default: break
            }
            if phase == .ready { showReady() }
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
