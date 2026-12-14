import CWhisper
import Foundation

enum TranscriptionLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case automatic = "auto"

    static let preference = "transcriptionLanguage"

    static var selected: Self {
        UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .english
    }

    var label: String {
        switch self {
        case .english: "English"
        case .automatic: "Auto Detect"
        }
    }
}

enum TranscriptionError: LocalizedError {
    case model, decode

    var errorDescription: String? {
        switch self {
        case .model: "Could not load the transcription model."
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
    private var modelURL: URL?

    func load(from url: URL, verifying expectedModel: SpeechModel? = nil) throws {
        if modelURL == url { return }
        if let expectedModel, try !expectedModel.verify(at: url) { throw TranscriptionError.model }
        whisper_log_set({ _, _, _ in }, nil)
        guard let model = Model(url: url, useGPU: true) ?? Model(url: url, useGPU: false) else {
            throw TranscriptionError.model
        }
        self.model = model
        modelURL = url
    }

    func transcribe(_ clip: AudioClip, language: TranscriptionLanguage = .selected) throws -> String {
        try decode(clip.whisperSamples(), timestamps: false, language: language).map(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func transcribeTimed(_ samples: [Float], language: TranscriptionLanguage = .selected) throws -> [TranscriptLine] {
        try decode(samples, timestamps: true, language: language)
    }

    private func decode(_ input: [Float], timestamps: Bool, language: TranscriptionLanguage) throws -> [TranscriptLine] {
        guard let model else { throw TranscriptionError.model }
        guard Self.hasAudibleSamples(input) else { return [] }
        var samples = input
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
        options.no_timestamps = !timestamps
        options.no_context = true
        options.suppress_nst = true

        let result = language.rawValue.withCString { code in
            options.language = code
            options.detect_language = false
            options.translate = false
            return samples.withUnsafeBufferPointer {
                whisper_full(model.context, options, $0.baseAddress, sampleCount)
            }
        }
        guard result == 0 else { throw TranscriptionError.decode }

        let duration = Double(input.count) / AudioClip.whisperRate
        return (0..<whisper_full_n_segments(model.context)).compactMap { segment in
            guard let segmentText = whisper_full_get_segment_text(model.context, segment) else { return nil }
            let raw = String(cString: segmentText)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let text = timestamps ? trimmed : raw
            let start = max(0, min(duration, Double(whisper_full_get_segment_t0(model.context, segment)) / 100))
            let end = max(start, min(duration, Double(whisper_full_get_segment_t1(model.context, segment)) / 100))
            return TranscriptLine(time: start, end: end, text: text)
        }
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
