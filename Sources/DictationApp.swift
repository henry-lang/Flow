import AppKit
import AVFoundation
import os
import SwiftUI

@MainActor
final class DictationApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSToolbarDelegate {
    private enum Phase: Equatable { case loading, ready, recording, transcribing, unavailable }

    private enum Setup: String {
        case accessibility, inputMonitoring, listenerUnavailable, microphone, ready
    }

    private static let wordmarkItem = NSToolbarItem.Identifier("FlowWordmark")

    private let logger = Logger(subsystem: "local.offlinedictation.Dictation", category: "Setup")
    private let dictationLog = Logger(subsystem: "local.offlinedictation.Dictation", category: "Dictation")
    private let whisper = Whisper()
    private let models = SpeechModels()
    private let permissions = DictationPermissions()
    private let library = TranscriptLibrary()
    private lazy var meetings = Meetings(library: library, whisper: whisper)
    private lazy var libraryWordmark = Bundle.main.image(forResource: "flow-logo")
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
        if let url = Bundle.main.url(forResource: "Flow", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        menu.delegate = self
        menu.autoenablesItems = false
        accessibility.target = self
        inputMonitoring.target = self
        microphonePermission.target = self
        let quit = NSMenuItem(title: "Quit Flow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        for row in [status, accessibility, inputMonitoring, microphonePermission, .separator(), quit] { menu.addItem(row) }
        item.button?.target = self
        item.button?.action = #selector(showLibraryOrMenu)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        meetings.onStateChange = { [weak self] in
            guard let self else { return }
            self.updateMenuBarIcon()
            self.refreshModelAvailability()
        }

        show(.loading, detail)
        models.refresh()
        beginPermissionCheck()
        logger.notice("Startup setup: \(self.setup.rawValue, privacy: .public)")
        let preferred = UserDefaults.standard.string(forKey: SpeechModel.preference).flatMap(SpeechModel.init(rawValue:))
        activateModel(preferred ?? .small, onLaunch: true)
        if !UserDefaults.standard.bool(forKey: DictationPermissions.finishedOnboarding) { openLibrary() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        updatePermissions()
        models.refresh()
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
            let content = LibraryView(library: library, meetings: meetings, models: models, permissions: permissions,
                beginMeeting: { [weak self] in self?.beginMeeting() },
                activateModel: { [weak self] in self?.activateModel($0) },
                authorize: { [weak self] in self?.request($0) },
                showAudioSettings: { [weak self] in self?.openPrivacySettings("Privacy_ScreenCapture") })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Flow"
            if libraryWordmark != nil {
                let toolbar = NSToolbar(identifier: "LibraryToolbar")
                toolbar.delegate = self
                toolbar.displayMode = .iconOnly
                toolbar.centeredItemIdentifiers = [Self.wordmarkItem]
                window.titleVisibility = .hidden
                window.toolbarStyle = .unifiedCompact
                window.toolbar = toolbar
            }
            let controller = NSHostingController(rootView: content)
            controller.sizingOptions = []
            window.contentViewController = controller
            window.contentMinSize = NSSize(width: 730, height: 450)
            window.setContentSize(NSSize(width: 900, height: 610))
            window.isReleasedWhenClosed = false
            window.center()
            libraryWindow = window
        }
        guard let libraryWindow else { return }
        libraryWindow.deminiaturize(nil)
        libraryWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if !NSApp.isActive {
            libraryWindow.orderFrontRegardless()
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.wordmarkItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.wordmarkItem, let image = libraryWordmark else { return nil }

        image.size = NSSize(width: 58, height: 58 * image.size.height / image.size.width)
        image.isTemplate = true
        let wordmark = NSImageView(image: image)
        wordmark.contentTintColor = .labelColor

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Flow"
        item.view = wordmark
        item.isBordered = false
        return item
    }

    private func beginMeeting() {
        Task {
            guard phase == .ready || phase == .unavailable else {
                meetings.errorMessage = phase == .loading
                    ? "Wait for the speech model to finish loading."
                    : "Finish dictation before starting a meeting recording."
                return
            }
            disarm()
            await meetings.start()
        }
    }

    private func refreshModelAvailability() {
        models.canSwitch = (phase == .ready || phase == .unavailable) && meetings.state == .idle
    }

    private func activateModel(_ model: SpeechModel, onLaunch: Bool = false) {
        guard onLaunch || (models.canSwitch && models.active != model) else { return }
        disarm()
        models.loading = model
        models.message = nil
        show(.loading, "Loading \(model.name)…")
        Task {
            defer { models.loading = nil }
            do {
                try await loadModel(model)
            } catch {
                if model != .small, models.installed.contains(model) { models.failedToLoad.insert(model) }
                if onLaunch, model != .small {
                    try? await loadModel(.small)
                }
                if let active = models.active, active != model {
                    models.message = "Couldn’t load \(model.name). Flow is using \(active.name)."
                } else {
                    models.message = "Couldn’t load \(model.name). Choose a different model or try again."
                }
            }
            if models.active == nil {
                show(.unavailable, "Choose a speech model in Settings.", warning: true)
            } else {
                showReady()
            }
        }
    }

    private func loadModel(_ model: SpeechModel) async throws {
        guard let url = model.availableURL() else { throw TranscriptionError.model }
        try await whisper.load(from: url, verifying: model)
        models.failedToLoad.remove(model)
        models.active = model
        UserDefaults.standard.set(model.rawValue, forKey: SpeechModel.preference)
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
        let accessibilityAllowed = AXIsProcessTrusted()
        let microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if accessibilityAllowed {
            if hotkey?.isActive != true {
                removeHotkey()
                hotkey = Hotkey { [weak self] in self?.handle($0) }
            }

            if hotkey?.isActive != true {
                setup = CGPreflightListenEventAccess() ? .listenerUnavailable : .inputMonitoring
            } else {
                setup = microphoneAllowed ? .ready : .microphone
            }
        } else {
            setup = .accessibility
            removeHotkey()
        }
        var granted: Set<DictationPermission> = []
        if microphoneAllowed { granted.insert(.microphone) }
        if accessibilityAllowed { granted.insert(.accessibility) }
        if hotkey?.isActive == true || CGPreflightListenEventAccess() { granted.insert(.inputMonitoring) }
        permissions.granted = granted
        permissions.needsRelaunch = setup == .listenerUnavailable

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
        if phase == .recording { stopRecording(transcribe: false) }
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
            show(.ready, "Flow needs Accessibility access.", warning: true)
        case .inputMonitoring:
            show(.ready, "Flow needs Input Monitoring for Fn and Control.", warning: true)
        case .listenerUnavailable:
            show(.ready, "Keyboard listener unavailable. Quit and reopen Flow.", warning: true)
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
        refreshModelAvailability()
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

        let description = "Flow · \(meetingRecording ? "Meeting recording" : detail)"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.contentTintColor = phase == .recording || meetingRecording ? .systemRed : nil
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
    }

    private func handle(_ action: HoldGesture.Action) {
        if isLocked {
            if action == .release(.control, tapped: true) { stopRecording(transcribe: true) }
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
                stopRecording(transcribe: true)
            }
        case .otherInput(let key):
            // Shortcuts can disarm a pending start, but an active hold still ends on release.
            if phase != .recording, armedKey == key { disarm() }
        case .cancel(let key):
            guard armedKey == key else { return }
            disarm()
            if phase == .recording { stopRecording(transcribe: false) }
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
        show(.recording, "Listening. Release to finish.")
        pill.show(on: target.screen, microphone: microphone)
        if locked {
            lockRecording()
            return
        }

        recordingLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self else { return }
            self.stopRecording(transcribe: false)
            self.showFailure("Recording reached the 90-second limit", reason: "recordingLimit")
        }
    }

    private func stopRecording(transcribe: Bool) {
        guard let microphone else { return }
        isLocked = false
        disarm()
        recordingLimit?.cancel()
        recordingLimit = nil
        let target = self.target
        self.target = nil
        self.microphone = nil
        let clip = microphone.stop()
        guard transcribe else {
            pill.hide()
            dictationLog.notice("Dictation canceled.")
            showReady()
            return
        }
        show(.transcribing, "Transcribing locally…")
        pill.showLoading()
        processing = Task {
            defer { processing = nil }
            do {
                let language = TranscriptionLanguage.selected
                var text = try await whisper.transcribe(clip, language: language)
                guard !Task.isCancelled else { return }
                if language == .english, UserDefaults.standard.object(forKey: DictationCleanup.preference) as? Bool ?? true {
                    text = await DictationCleanup.clean(text)
                }
                guard !Task.isCancelled else { return }
                guard !text.isEmpty else {
                    showFailure("No speech detected", reason: "emptyTranscript")
                    return
                }
                let saveTranscript = UserDefaults.standard.object(forKey: "saveDictations") as? Bool ?? true
                do {
                    try library.recordDictation(text, saveTranscript: saveTranscript)
                } catch {
                    dictationLog.error("Could not save the local dictation history: \(error.localizedDescription)")
                }
                let result = await target?.insert(text) ?? .focusChanged
                guard !Task.isCancelled else { return }
                if result == .focusChanged {
                    guard TranscriptClipboard.copy(text) else {
                        showFailure("Could not copy to clipboard", reason: "clipboardError")
                        return
                    }
                    dictationLog.notice("Dictation copied to clipboard after focus changed.")
                    pill.showStatus("Copied to clipboard", dismissAfter: .seconds(2))
                    showReady()
                } else if let message = result.message {
                    showFailure(message, reason: result.rawValue)
                } else {
                    dictationLog.notice("Dictation result: \(result.rawValue, privacy: .public)")
                    await pill.fadeOut()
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

    private func request(_ permission: DictationPermission) {
        switch permission {
        case .microphone: requestMicrophone()
        case .accessibility: requestAccessibility()
        case .inputMonitoring: requestInputMonitoring()
        }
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
            alert.messageText = "Flow could not start"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        let application = NSApplication.shared
        let delegate = DictationApp()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
