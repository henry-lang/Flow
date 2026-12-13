import AppKit
import AVFoundation
import Carbon.HIToolbox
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

        try checkHoldGestures()
        try checkDirectTyping()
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

    private static func checkHoldGestures() throws {
        var gesture = HoldGesture()
        let function = UInt16(kVK_Function)
        let control = UInt16(kVK_Control)
        let rightControl = UInt16(kVK_RightControl)

        try check(gesture.flagsChanged(keyCode: function, flags: .function) == .press, "Fn did not start.")
        try check(gesture.flagsChanged(keyCode: function, flags: []) == .release, "Fn did not finish.")
        try check(gesture.flagsChanged(keyCode: control, flags: .control) == .press, "Control did not start.")
        try check(gesture.interrupt() == .cancel, "A Control chord did not cancel.")
        try check(gesture.flagsChanged(keyCode: control, flags: []) == nil, "A Control chord inserted.")
        try check(gesture.flagsChanged(keyCode: rightControl, flags: .control) == .press, "Right Control did not start.")
        try check(gesture.flagsChanged(keyCode: rightControl, flags: []) == .release, "Right Control did not finish.")
        try check(gesture.flagsChanged(keyCode: function, flags: [.function, .shift]) == nil, "A modified Fn started.")
        try check(gesture.flagsChanged(keyCode: function, flags: .shift) == nil, "A modified Fn inserted.")
        try check(gesture.flagsChanged(keyCode: function, flags: .function) == .press, "Fn did not start on a second hold.")
        try check(gesture.flagsChanged(keyCode: control, flags: [.function, .control]) == .cancel, "Two modifiers did not cancel.")
        try check(gesture.flagsChanged(keyCode: function, flags: .control) == nil, "Partial release began a recording.")
        try check(gesture.flagsChanged(keyCode: control, flags: []) == nil, "Release after a chord inserted.")
        print("Fn and Control hold, release, and shortcut cancellation verified.")
    }

    @MainActor
    private static func checkDirectTyping() throws {
        _ = NSApplication.shared
        let text = "Local dictation 👋 expands beyond one chunk."
        let chunks = TextTarget.typingChunks(for: text)
        try check(chunks.count > 1 && chunks.allSatisfy { !$0.isEmpty && $0.count <= 20 }, "Invalid Unicode event size.")
        try check(TextTarget.typingChunks(for: "One\r\nTwo\tThree").flatMap { $0 } == Array("One Two Three".utf16),
                  "A keyboard event could submit a form or move focus.")

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        field.string = "Before Replace after"
        field.setSelectedRange(NSRange(location: 7, length: 7))
        for chunk in chunks {
            guard let event = TextTarget.unicodeEvents(for: chunk)?.first,
                  let keyDown = NSEvent(cgEvent: event) else {
                throw Failure(reason: "Could not create a Unicode key event.")
            }
            field.keyDown(with: keyDown)
        }
        try check(field.string == "Before " + text + " after", "Unicode entry did not replace only the selection.")
        print("Clipboard-free Unicode entry verified in an isolated macOS text view.")
    }
}
