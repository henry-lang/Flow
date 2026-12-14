import AppKit
import os

@main
@MainActor
final class ModelInstaller: NSObject, NSApplicationDelegate {
    private var installing = false

    static func main() {
        let app = NSApplication.shared
        let installer = ModelInstaller()
        app.delegate = installer
        withExtendedLifetime(installer) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            try? await Task.sleep(for: .seconds(10))
            if !installing { NSApp.terminate(nil) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !installing, let url = urls.first, url.scheme == "flow-model-install",
              let id = url.host, let model = SpeechModel(rawValue: id),
              let request = UUID(uuidString: url.lastPathComponent), url == model.installerURL(for: request) else { return }
        // Only accept requests that Flow has prepared on this Mac.
        do {
            try FileManager.default.removeItem(at: model.installRequestFile(for: request))
        } catch {
            return
        }
        installing = true
        Task {
            await Self.install(model)
            application.terminate(nil)
        }
    }

    nonisolated private static func install(_ model: SpeechModel) async {
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 2 * 60 * 60
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let (download, response) = try await session.download(from: model.downloadURL)
            defer { try? FileManager.default.removeItem(at: download) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            guard try model.verify(at: download) else { throw URLError(.cannotDecodeContentData) }

            let files = FileManager.default
            try files.createDirectory(at: SpeechModel.directory, withIntermediateDirectories: true)
            let staged = SpeechModel.directory.appending(path: ".\(UUID().uuidString).download")
            defer { try? files.removeItem(at: staged) }
            try files.moveItem(at: download, to: staged)
            let destination = model.installedURL()
            guard rename(staged.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            Logger(subsystem: "local.offlinedictation.Dictation", category: "ModelInstaller")
                .error("Model download failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
