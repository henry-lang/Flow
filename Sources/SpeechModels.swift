import AppKit
import Observation
import os

@MainActor
@Observable
final class SpeechModels {
    private(set) var installed: Set<SpeechModel> = []
    private(set) var downloading: SpeechModel?
    var failedToLoad: Set<SpeechModel> = []
    var loading: SpeechModel?
    var active: SpeechModel?
    var canSwitch = false
    var message: String?

    func refresh() {
        installed = Set(SpeechModel.allCases.filter { $0.availableURL() != nil })
    }

    func download(_ model: SpeechModel) async {
        guard downloading == nil, !installed.contains(model) || failedToLoad.contains(model) else { return }
        downloading = model
        message = nil
        defer {
            refresh()
            downloading = nil
        }
        let request = UUID()
        let requestFile = model.installRequestFile(for: request)
        defer { try? FileManager.default.removeItem(at: requestFile) }
        do {
            try FileManager.default.createDirectory(at: SpeechModel.directory, withIntermediateDirectories: true)
            try Data().write(to: requestFile, options: .atomic)
            // Launch Services starts the downloader outside Flow's network-denied process.
            let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/FlowModelInstaller.app")
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.createsNewApplicationInstance = true
            let installer = try await NSWorkspace.shared.open([model.installerURL(for: request)], withApplicationAt: helper,
                                                               configuration: configuration)
            while !installer.isTerminated {
                try await Task.sleep(for: .milliseconds(400))
            }
            guard model.availableURL() != nil else { throw URLError(.cannotCreateFile) }
            failedToLoad.remove(model)
        } catch {
            Logger(subsystem: "local.offlinedictation.Dictation", category: "ModelInstaller")
                .error("Model installation failed: \(error.localizedDescription, privacy: .public)")
            message = "Couldn’t download \(model.name). Check your connection and available storage, then try again."
        }
    }
}
