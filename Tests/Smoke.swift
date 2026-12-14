import AppKit
import AVFoundation
import Darwin

private struct Failure: Error {
    let reason: String
}

private func check(_ condition: Bool, _ reason: String) throws {
    guard condition else { throw Failure(reason: reason) }
}

@main
struct Smoke {
    @MainActor
    static func main() async throws {
        let arguments = CommandLine.arguments
        try check(arguments.count == 3, "Expected model and sample paths.")
        try denyNetworkAccess()
        try checkNetworkDenial()

        let wav = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[2]))
        let frameCount = AVAudioFrameCount(wav.length)
        let buffer = AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: frameCount)!
        try wav.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        // Exercise the same 48 kHz to 16 kHz path that the built-in microphone uses.
        let raw = samples.flatMap { [$0, $0, $0] }
        let clip = AudioClip(samples: raw, sampleRate: 48_000)
        let converted = try clip.whisperSamples()
        try check(abs(samples.count - converted.count) <= 1, "Resampling changed the audio duration.")

        let whisper = Whisper()
        try await whisper.load(from: URL(fileURLWithPath: arguments[1]))
        let silence = try await whisper.transcribe(AudioClip(samples: Array(repeating: 0, count: 16_000), sampleRate: 16_000))
        try check(silence.isEmpty, "Silence produced a transcript.")
        let transcript = try await whisper.transcribe(clip)
        try check(transcript.lowercased().contains("what your country can do for you"), "Unexpected transcript: \(transcript)")
        print("On-device transcript verified: \(transcript)")

        try await checkClipboard()
    }

    private static func checkNetworkDenial() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd == -1 {
            try check(errno == EPERM || errno == EACCES, "Unexpected socket error.")
        } else {
            defer { close(fd) }
            var endpoint = sockaddr_in(
                sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                sin_port: UInt16(9).bigEndian, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
                sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
            )
            let result = withUnsafePointer(to: &endpoint) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try check(result == -1 && (errno == EPERM || errno == EACCES), "Socket connect was not blocked.")
        }
        print("Network access denied by macOS.")
    }

    @MainActor
    private static func checkClipboard() async throws {
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }

        let richType = NSPasteboard.PasteboardType("local.offlinedictation.test")
        let original = NSPasteboardItem()
        original.setString("Previous copy", forType: .string)
        original.setData(Data([1, 2, 3]), forType: richType)
        clipboard.writeObjects([original])

        let paste = PasteSession(text: "Local transcript", pasteboard: clipboard)
        try check(paste != nil, "Could not stage the paste.")
        try check(clipboard.string(forType: .string) == "Local transcript", "The transcript is unavailable.")
        let didRead = await paste?.finish()
        try check(didRead == true, "Paste read was missed.")
        try check(clipboard.string(forType: .string) == "Previous copy", "The previous text was lost.")
        try check(clipboard.data(forType: richType) == Data([1, 2, 3]), "The previous clipboard format was lost.")

        let secondPaste = PasteSession(text: "Second transcript", pasteboard: clipboard)
        try check(secondPaste != nil, "Could not stage a second paste.")
        clipboard.clearContents()
        clipboard.setString("New copy", forType: .string)
        _ = await secondPaste?.finish()
        try check(clipboard.string(forType: .string) == "New copy", "A newer copy was overwritten.")
        print("Clipboard restoration verified.")
    }
}
