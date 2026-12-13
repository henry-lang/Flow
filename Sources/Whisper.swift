import CWhisper
import Foundation

enum TranscriptionError: LocalizedError {
    case model, decode

    var errorDescription: String? {
        switch self {
        case .model: "Could not load the bundled transcription model."
        case .decode: "Could not transcribe this recording."
        }
    }
}

actor Whisper {
    private final class Model {
        let context: OpaquePointer

        init?(url: URL, useGPU: Bool) {
            var options = whisper_context_default_params()
            options.use_gpu = useGPU
            guard let context = url.withUnsafeFileSystemRepresentation({
                whisper_init_from_file_with_params($0, options)
            }) else { return nil }
            self.context = context
        }

        deinit { whisper_free(context) }
    }

    private var model: Model?

    func load(from url: URL) throws {
        if model != nil { return }
        whisper_log_set({ _, _, _ in }, nil)
        guard let model = Model(url: url, useGPU: true) ?? Model(url: url, useGPU: false) else {
            throw TranscriptionError.model
        }
        self.model = model
    }

    func transcribe(_ clip: AudioClip) throws -> String {
        guard let model else { throw TranscriptionError.model }
        var samples = try clip.whisperSamples()
        guard Self.hasAudibleSamples(samples) else { return "" }
        // Give brief utterances enough trailing context for the decoder.
        let minimumSamples = Int(AudioClip.whisperRate)
        if samples.count < minimumSamples {
            samples.append(contentsOf: repeatElement(0, count: minimumSamples - samples.count))
        }

        guard let sampleCount = Int32(exactly: samples.count) else { throw TranscriptionError.decode }

        var options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        options.n_threads = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount)))
        options.print_progress = false
        options.print_realtime = false
        options.print_timestamps = false
        options.print_special = false
        options.no_timestamps = true
        options.no_context = true
        options.suppress_nst = true

        // "auto" selects the spoken language and continues decoding in that language.
        let result = "auto".withCString { language in
            options.language = language
            return samples.withUnsafeBufferPointer {
                whisper_full(model.context, options, $0.baseAddress, sampleCount)
            }
        }
        guard result == 0 else { throw TranscriptionError.decode }

        return (0..<whisper_full_n_segments(model.context))
            .compactMap { whisper_full_get_segment_text(model.context, $0) }
            .map { String(cString: $0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func hasAudibleSamples(_ samples: [Float]) -> Bool {
        let window = 1_600
        guard samples.count >= window else { return false }
        let minimumMeanSquare: Float = 0.0025 * 0.0025
        return stride(from: 0, through: samples.count - window, by: window).contains { start in
            samples[start..<(start + window)].reduce(Float(0)) { $0 + $1 * $1 }
                > minimumMeanSquare * Float(window)
        }
    }
}
