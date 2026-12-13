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
        try check(Whisper.hasAudibleSamples(Array(repeating: 0.04, count: 3_200)),
                  "An audible recording under 300 ms was discarded.")
        try check(!Whisper.hasAudibleSamples(Array(repeating: 0, count: 3_200)),
                  "A brief silent recording reached the decoder.")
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
        let fn = UInt16(kVK_Function)
        let ctrl = UInt16(kVK_Control)
        let rightCtrl = UInt16(kVK_RightControl)

        func flags(_ key: UInt16, _ modifiers: NSEvent.ModifierFlags, _ ms: UInt64) -> HoldGesture.Action? {
            gesture.flagsChanged(keyCode: key, flags: modifiers, timestamp: ms * 1_000_000)
        }

        try check(flags(fn, .function, 0) == .press(.function), "Fn did not start.")
        try check(flags(fn, [], 50) == .release(.function, tapped: false), "A quick Fn press tried to lock.")
        try check(flags(ctrl, .control, 100) == .press(.control), "Control did not start.")
        try check(flags(ctrl, [], 190) == .release(.control, tapped: true), "A quick Control press did not lock.")
        try check(flags(ctrl, .control, 1_000) == .press(.control), "The second Control tap did not start.")
        try check(flags(ctrl, [], 1_060) == .release(.control, tapped: true), "The second Control tap did not toggle.")
        try check(flags(rightCtrl, .control, 2_000) == .press(.control), "Right Control did not start.")
        try check(flags(rightCtrl, [], 2_700) == .release(.control, tapped: false), "A Control hold tried to lock.")
        try check(flags(ctrl, .control, 3_000) == .press(.control), "Control did not start after a hold.")
        try check(gesture.interrupt() == .cancel(.control), "A Control chord did not cancel.")
        try check(flags(ctrl, [], 3_050) == nil, "A Control chord tried to lock.")
        try check(flags(fn, [.function, .shift], 4_000) == nil, "A modified Fn started.")
        try check(flags(fn, .shift, 4_100) == nil, "A modified Fn inserted.")
        try check(flags(fn, .function, 5_000) == .press(.function), "Fn did not start on a second hold.")
        try check(flags(ctrl, [.function, .control], 5_100) == .cancel(.function), "Two modifiers did not cancel.")
        try check(flags(fn, .control, 5_150) == nil, "Partial release began a recording.")
        try check(flags(ctrl, [], 5_200) == nil, "Release after a chord inserted.")
        print("Control taps, Fn and Control holds, and shortcut cancellation verified.")
    }

    @MainActor
    private static func checkDirectTyping() throws {
        _ = NSApplication.shared
        let text = "Local dictation 👋 expands beyond one chunk."
        let chunks = TextTarget.typingChunks(for: text)
        try check(chunks.count > 1 && chunks.allSatisfy { !$0.isEmpty && $0.count <= 20 }, "Invalid Unicode event size.")
        try check(TextTarget.typingChunks(for: "One\r\nTwo\tThree").flatMap { $0 } == Array("One Two Three".utf16),
                  "A keyboard event could submit a form or move focus.")

        let chromiumTail = TextTarget.typingChunks(for: String(repeating: "x", count: 21))
        try check(chromiumTail.map(\.count) == [19, 2], "Typing sent a lone tail as a separate event.")
        let grapheme = "👍🏽"
        let complex = String(repeating: "x", count: 18) + grapheme + "abc"
        let complexChunks = TextTarget.typingChunks(for: complex)
        try check(complexChunks.count == 2 && String(decoding: complexChunks[1], as: UTF16.self).hasPrefix(grapheme),
                  "Typing split a composed character.")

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
