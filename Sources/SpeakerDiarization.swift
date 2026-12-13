import CSherpa
import Foundation

struct SpeakerTurn: Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let speaker: Int
}

enum MeetingError: LocalizedError {
    case noMicrophone, unavailable, unsupportedFormat, noAudio, diarization
    case audio(String, Int32)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "Allow Dictation to use the microphone in System Settings."
        case .unavailable: "System audio recording requires macOS 14.2 or later."
        case .unsupportedFormat: "The selected audio device format is unsupported."
        case .noAudio: "No audio was captured. Check microphone and system audio permissions in System Settings."
        case .diarization: "The local speaker model could not analyze this recording."
        case let .audio(operation, code): "Could not \(operation) (Core Audio error \(code)). Check system audio recording access."
        }
    }
}

enum SpeakerDiarizer {
    static func analyze(_ audio: [Float], segmentation: URL, embedding: URL) throws -> [SpeakerTurn] {
        guard let count = Int32(exactly: audio.count), count > 0,
              FileManager.default.fileExists(atPath: segmentation.path),
              FileManager.default.fileExists(atPath: embedding.path) else { throw MeetingError.diarization }

        let engine = segmentation.withUnsafeFileSystemRepresentation { segmentationPath in
            embedding.withUnsafeFileSystemRepresentation { embeddingPath in
                "cpu".withCString { cpu in
                    var config = SherpaOnnxOfflineSpeakerDiarizationConfig()
                    config.segmentation.pyannote.model = segmentationPath
                    config.segmentation.provider = cpu
                    config.segmentation.num_threads = 3
                    config.embedding.model = embeddingPath
                    config.embedding.provider = cpu
                    config.embedding.num_threads = 3
                    config.clustering.num_clusters = -1
                    config.clustering.threshold = 0.5
                    config.min_duration_on = 0.25
                    config.min_duration_off = 0.45
                    return SherpaOnnxCreateOfflineSpeakerDiarization(&config)
                }
            }
        }
        guard let engine else { throw MeetingError.diarization }
        defer { SherpaOnnxDestroyOfflineSpeakerDiarization(engine) }
        guard SherpaOnnxOfflineSpeakerDiarizationGetSampleRate(engine) == 16_000,
              let result = audio.withUnsafeBufferPointer({
                  SherpaOnnxOfflineSpeakerDiarizationProcess(engine, $0.baseAddress, count)
              }) else { throw MeetingError.diarization }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result) }

        let countOfSegments = Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
        guard countOfSegments > 0 else { return [] }
        guard let segments = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else {
            throw MeetingError.diarization
        }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroySegment(segments) }

        var labels: [Int32: Int] = [:]
        return UnsafeBufferPointer(start: segments, count: countOfSegments).compactMap { segment in
            guard segment.start.isFinite, segment.end.isFinite, segment.end > segment.start, segment.speaker >= 0 else {
                return nil
            }
            let speaker = labels[segment.speaker] ?? (labels.count + 1)
            labels[segment.speaker] = speaker
            return SpeakerTurn(start: Double(segment.start), end: Double(segment.end), speaker: speaker)
        }
    }

    static func speaker(for line: TranscriptLine, among turns: [SpeakerTurn]) -> Int? {
        var durations: [Int: TimeInterval] = [:]
        for turn in turns where turn.end > line.time && turn.start < line.end {
            let overlap = min(turn.end, line.end) - max(turn.start, line.time)
            durations[turn.speaker, default: 0] += overlap
        }
        return durations.max {
            $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
        }?.key
    }
}
