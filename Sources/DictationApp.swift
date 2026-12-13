import AppKit
import AVFoundation
import os
import SwiftUI

@MainActor
final class DictationApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase: Equatable { case loading, ready, recording, transcribing, unavailable }

    private enum Setup: String {
        case accessibility, inputMonitoring, listenerUnavailable, microphone, ready
    }

    private let logger = Logger(subsystem: "local.offlinedictation.Dictation", category: "Setup")
    private let dictationLog = Logger(subsystem: "local.offlinedictation.Dictation", category: "Dictation")
    private let whisper = Whisper()
    private let library = TranscriptLibrary()
    private lazy var meetings = Meetings(library: library, whisper: whisper)
    private var libraryWindow: NSWindow?
    private let pill = RecordingPill()
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let accessibility = NSMenuItem(
        title: "Enable Accessibility…", action: #selector(requestAccessibility), keyEquivalent: ""
    )
    private let inputMonitoring = NSMenuItem(
        title: "Enable Input Monitoring…", action: #selector(requestInputMonitoring), keyEquivalent: ""
    )
    private let microphonePermission = NSMenuItem(
        title: "Enable Microphone…", action: #selector(requestMicrophone), keyEquivalent: ""
    )
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    private var phase = Phase.loading
    private var detail = "Loading local model…"
    private var hasWarning = false
    private var hotkey: Hotkey?
    private var setup = Setup.accessibility {
        didSet {
            if oldValue != setup { logger.notice("Permissions and keyboard listener: \(self.setup.rawValue, privacy: .public)") }
        }
    }
    private var microphone: Microphone?
    private var target: TextTarget?
    private var permissionCheck: Task<Void, Never>?
    private var pendingStart: Task<Void, Never>?
    private var armedKey: HoldGesture.Key?
    private var isLocked = false
    private var recordingLimit: Task<Void, Never>?
    private var processing: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        accessibility.target = self
        inputMonitoring.target = self
        microphonePermission.target = self
        let quit = NSMenuItem(title: "Quit Dictation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        for row in [status, accessibility, inputMonitoring, microphonePermission, .separator(), quit] { menu.addItem(row) }
        item.button?.target = self
        item.button?.action = #selector(showLibraryOrMenu)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        meetings.onStateChange = { [weak self] in
            guard let self else { return }
            self.updateMenuBarIcon()
        }

        show(.loading, detail)
        beginPermissionCheck()
        logger.notice("Startup setup: \(self.setup.rawValue, privacy: .public)")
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

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openLibrary()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch meetings.state {
        case .starting, .saving:
            return .terminateCancel
        case .recording:
            Task {
                await meetings.finishBeforeQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        default:
            return .terminateNow
        }
    }

    @objc private func showLibraryOrMenu() {
        if let button = item.button, NSApp.currentEvent?.type == .rightMouseUp {
            menu.popUp(positioning: nil, at: .zero, in: button)
        } else {
            openLibrary()
        }
    }

    private func openLibrary() {
        if libraryWindow == nil {
            let content = LibraryView(library: library, meetings: meetings,
                beginMeeting: { [weak self] in self?.beginMeeting() },
                authorizeAccessibility: { [weak self] in self?.requestAccessibility() },
                authorizeMicrophone: { [weak self] in self?.requestMicrophone() },
                authorizeInput: { [weak self] in self?.requestInputMonitoring() },
                showAudioSettings: { [weak self] in self?.openPrivacySettings("Privacy_ScreenCapture") })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Dictation"
            let controller = NSHostingController(rootView: content)
            controller.sizingOptions = []
            window.contentViewController = controller
            window.contentMinSize = NSSize(width: 730, height: 450)
            window.setContentSize(NSSize(width: 900, height: 610))
            window.isReleasedWhenClosed = false
            window.center()
            libraryWindow = window
        }
        NSApp.activate()
        libraryWindow?.makeKeyAndOrderFront(nil)
    }

    private func beginMeeting() {
        guard phase == .ready || phase == .unavailable else {
            meetings.errorMessage = "Finish dictation before starting a meeting recording."
            return
        }
        disarm()
        Task { await meetings.start() }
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
        updatePermissions()
    }

    private func refreshMenu() {
        status.title = detail
        status.isEnabled = false
        accessibility.isHidden = setup != .accessibility
        inputMonitoring.isHidden = setup != .inputMonitoring && setup != .listenerUnavailable
        microphonePermission.isHidden = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func updatePermissions() {
        let previous = setup
        if AXIsProcessTrusted() {
            if hotkey?.isActive != true {
                removeHotkey()
                hotkey = Hotkey { [weak self] in self?.handle($0) }
            }

            if hotkey?.isActive != true {
                setup = CGPreflightListenEventAccess() ? .listenerUnavailable : .inputMonitoring
            } else {
                setup = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .ready : .microphone
            }
        } else {
            setup = .accessibility
            removeHotkey()
        }

        if phase == .ready, setup != previous {
            showReady()
        } else {
            refreshMenu()
        }
    }

    private func removeHotkey() {
        guard let hotkey else { return }
        hotkey.unregister()
        self.hotkey = nil
        disarm()
        if phase == .recording { stopRecording(insert: false) }
    }

    private func beginPermissionCheck() {
        permissionCheck?.cancel()
        updatePermissions()
        guard setup != .ready else { return }
        permissionCheck = Task { [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                self.updatePermissions()
                if self.setup == .ready { break }
            }
        }
    }

    private func showReady() {
        switch setup {
        case .accessibility:
            show(.ready, "Dictation needs Accessibility access.", warning: true)
        case .inputMonitoring:
            show(.ready, "Dictation needs Input Monitoring for Fn and Control.", warning: true)
        case .listenerUnavailable:
            show(.ready, "Keyboard listener unavailable. Quit and reopen Dictation.", warning: true)
        case .microphone:
            show(.ready, "Enable the microphone to dictate.", warning: true)
        case .ready:
            show(.ready, Hotkey.label)
        }
    }

    private func show(_ phase: Phase, _ detail: String, warning: Bool = false) {
        self.phase = phase
        self.detail = detail
        self.hasWarning = warning
        updateMenuBarIcon()
        refreshMenu()
    }

    private func updateMenuBarIcon() {
        let meetingRecording = meetings.state == .recording
        let symbol: String
        if meetingRecording {
            symbol = "record.circle.fill"
        } else {
            switch phase {
            case .recording: symbol = "record.circle.fill"
            case .loading, .transcribing: symbol = "hourglass"
            case .ready, .unavailable: symbol = hasWarning ? "exclamationmark.circle" : "waveform"
            }
        }

        let description = "Dictation · \(meetingRecording ? "Meeting recording" : detail)"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.contentTintColor = phase == .recording || meetingRecording ? .systemRed : nil
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
    }

    private func handle(_ action: HoldGesture.Action) {
        if isLocked {
            if action == .release(.control, tapped: true) { stopRecording(insert: true) }
            return
        }

        switch action {
        case .press(let key):
            guard phase == .ready, setup == .ready, !meetings.isUsingMicrophone else { return }
            armedKey = key
            // Give ordinary keyboard chords time to cancel before activating the microphone.
            pendingStart = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled else { return }
                self?.pendingStart = nil
                self?.startRecording(locked: false)
            }
        case .release(let key, let tapped):
            guard armedKey == key else { return }
            disarm()
            if tapped, key == .control {
                if phase == .recording {
                    lockRecording()
                } else if phase == .ready {
                    startRecording(locked: true)
                }
            } else if phase == .recording {
                stopRecording(insert: true)
            }
        case .cancel(let key):
            guard armedKey == key else { return }
            disarm()
            if phase == .recording { stopRecording(insert: false) }
        }
    }

    private func disarm() {
        armedKey = nil
        pendingStart?.cancel()
        pendingStart = nil
    }

    private func lockRecording() {
        isLocked = true
        recordingLimit?.cancel()
        recordingLimit = nil
        pill.lock()
        show(.recording, "Listening. Tap Control to finish.")
    }

    private func startRecording(locked: Bool) {
        guard !meetings.isUsingMicrophone else { return }
        guard let target = TextTarget() else {
            showFailure("Focus an editable text field", reason: "noEditableTarget")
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
        if locked {
            lockRecording()
            return
        }

        recordingLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self else { return }
            self.stopRecording(insert: false)
            self.showFailure("Recording reached the 90-second limit", reason: "recordingLimit")
        }
    }

    private func stopRecording(insert: Bool) {
        guard let microphone else { return }
        isLocked = false
        disarm()
        recordingLimit?.cancel()
        recordingLimit = nil
        let target = self.target
        self.target = nil
        self.microphone = nil
        let clip = microphone.stop()
        guard insert else {
            pill.hide()
            dictationLog.notice("Dictation canceled by another input.")
            showReady()
            return
        }
        guard let target, target.canFinishRecording() else {
            showFailure("Original text field lost focus", reason: "targetChangedAtRelease")
            return
        }

        show(.transcribing, "Transcribing locally…")
        pill.showLoading()
        processing = Task {
            defer { processing = nil }
            do {
                let text = try await whisper.transcribe(clip)
                guard !Task.isCancelled else { return }
                guard !text.isEmpty else {
                    showFailure("No speech detected", reason: "emptyTranscript")
                    return
                }
                if UserDefaults.standard.object(forKey: "saveDictations") as? Bool ?? true {
                    do {
                        try library.saveDictation(text)
                    } catch {
                        dictationLog.error("Could not save the local transcript.")
                    }
                }
                await pill.fadeBeforeInsertion()
                guard !Task.isCancelled else { return }
                let result = await target.insert(text)
                if let message = result.message {
                    showFailure(message, reason: result.rawValue)
                } else {
                    dictationLog.notice("Dictation result: \(result.rawValue, privacy: .public)")
                    pill.hide()
                    showReady()
                }
            } catch {
                showFailure("Could not transcribe this recording", reason: "decodeError")
            }
        }
    }

    private func showFailure(_ message: String, reason: String) {
        dictationLog.notice("Dictation result: \(reason, privacy: .public)")
        show(.ready, message, warning: true)
        pill.showStatus(message, dismissAfter: .seconds(2))
    }

    @objc private func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacySettings("Privacy_Accessibility") }
        beginPermissionCheck()
    }

    @objc private func requestInputMonitoring() {
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        if hotkey?.isActive != true { openPrivacySettings("Privacy_ListenEvent") }
        beginPermissionCheck()
    }

    private func openPrivacySettings(_ pane: String) {
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(settings)
        }
    }

    @objc private func requestMicrophone() {
        Task {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .denied, .restricted:
                openPrivacySettings("Privacy_Microphone")
            default: break
            }
            beginPermissionCheck()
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
