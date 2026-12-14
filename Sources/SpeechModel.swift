import CryptoKit
import Foundation

enum SpeechModel: String, CaseIterable, Identifiable, Sendable {
    case base, small, turbo

    static let preference = "speechModel"
    static let directory = URL.applicationSupportDirectory
        .appending(path: "Dictation/Models", directoryHint: .isDirectory)
    private static let release = URL(string:
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/")!

    var id: Self { self }

    var name: String {
        switch self {
        case .base: "Whisper Base"
        case .small: "Whisper Small"
        case .turbo: "Whisper Large V3 Turbo"
        }
    }

    var summary: String {
        switch self {
        case .base: "Faster, smaller download"
        case .small: "Balanced · Included with Flow"
        case .turbo: "Highest accuracy · Uses more memory"
        }
    }

    private var filename: String {
        switch self {
        case .base: "ggml-base-q5_1.bin"
        case .small: "ggml-small-q5_1.bin"
        case .turbo: "ggml-large-v3-turbo-q5_0.bin"
        }
    }

    var byteCount: Int64 {
        switch self {
        case .base: 59_707_625
        case .small: 190_085_487
        case .turbo: 574_041_195
        }
    }

    private var sha256: String {
        switch self {
        case .base: "422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898"
        case .small: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        case .turbo: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        }
    }

    var downloadURL: URL { Self.release.appending(path: filename) }

    func installerURL(for request: UUID) -> URL {
        URL(string: "flow-model-install://\(rawValue)/\(request.uuidString)")!
    }

    func installRequestFile(for request: UUID) -> URL {
        Self.directory.appending(path: ".\(rawValue)-\(request.uuidString).request")
    }

    func installedURL(in directory: URL = Self.directory) -> URL {
        directory.appending(path: filename)
    }

    func availableURL(bundle: Bundle = .main, directory: URL = Self.directory) -> URL? {
        if self == .small, let bundled = bundle.url(forResource: filename, withExtension: nil),
           hasExpectedSize(at: bundled) { return bundled }
        let file = installedURL(in: directory)
        return hasExpectedSize(at: file) ? file : nil
    }

    func hasExpectedSize(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && values?.fileSize == Int(byteCount)
    }

    func verify(at url: URL) throws -> Bool {
        guard hasExpectedSize(at: url) else { return false }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == sha256
    }
}
