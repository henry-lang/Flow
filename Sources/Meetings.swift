import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class Meetings {
    enum State: Equatable {
        case idle, starting, recording, saving, analyzing(UUID, String)
    }

    private let library: TranscriptLibrary
    private let whisper: Whisper
    private let recorder = MeetingRecorder()
    @ObservationIgnored var onStateChange: (() -> Void)?
    private(set) var state = State.idle {
        didSet { onStateChange?() }
    }
    private(set) var activeEntry: LibraryEntry?
    private(set) var newestID: UUID?
    var errorMessage: String?

    var isUsingMicrophone: Bool {
        switch state {
        case .starting, .recording, .saving: true
        case .idle, .analyzing: false
        }
    }

    init(library: TranscriptLibrary, whisper: Whisper) {
        self.library = library
        self.whisper = whisper
    }

    func isWorking(on id: UUID) -> Bool {
        if case let .analyzing(entryID, _) = state { return entryID == id }
        return activeEntry?.id == id
    }

    func start() async {
        guard state == .idle else { return }
        errorMessage = nil
        state = .starting
        var draft: LibraryEntry?
        do {
            let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
            let allowed = if authorization == .notDetermined {
                await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                authorization == .authorized
            }
            guard allowed else { throw MeetingError.noMicrophone }
            let id = UUID()
            let url = library.audioURL(for: id)
            let entry = LibraryEntry(id: id, kind: .meeting, createdAt: .now, title: "Meeting")
            draft = entry
            try await recorder.start(url: url)
            try library.save(entry)
            activeEntry = entry
            newestID = id
            state = .recording
        } catch {
            let duration = try? await recorder.stop()
            if var draft, let duration, duration > 0 {
                draft.duration = duration
                if (try? library.save(draft)) != nil { newestID = draft.id }
            } else if let draft {
                try? FileManager.default.removeItem(at: library.audioURL(for: draft.id))
            }
            state = .idle
            errorMessage = error.localizedDescription
        }
    }

    func stop() async {
        guard state == .recording, var entry = activeEntry else { return }
        state = .saving
        do {
            entry.duration = try await recorder.stop()
            activeEntry = nil
            try library.save(entry)
            await analyze(entry)
        } catch {
            activeEntry = nil
            state = .idle
            errorMessage = error.localizedDescription
        }
    }

    func finishBeforeQuit() async {
        guard state == .recording, var entry = activeEntry else { return }
        state = .saving
        defer {
            activeEntry = nil
            state = .idle
        }
        do {
            entry.duration = try await recorder.stop()
            try library.save(entry)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func retry(_ entry: LibraryEntry) async {
        guard state == .idle, entry.kind == .meeting,
              library.entries.contains(where: { $0.id == entry.id }) else { return }
        await analyze(entry)
    }

    private func analyze(_ original: LibraryEntry) async {
        var entry = original
        let language = TranscriptionLanguage.selected
        errorMessage = nil
        state = .analyzing(entry.id, "Identifying speakers…")

        let url = library.audioURL(for: entry.id)
        let resources = Bundle.main.resourceURL
        do {
            guard let resources else { throw MeetingError.diarization }
            let (samples, turns) = try await Task.detached(priority: .userInitiated) {
                let samples = try Self.readAudio(at: url)
                let turns = try SpeakerDiarizer.analyze(samples,
                    segmentation: resources.appending(path: "segmentation.onnx"),
                    embedding: resources.appending(path: "embedding.onnx"))
                return (samples, turns)
            }.value
            var lines: [TranscriptLine] = []
            let rate = AudioClip.whisperRate
            var start = 0
            while start < samples.count {
                let ideal = min(start + Int(29 * rate), samples.count)
                // Prefer the end of a speaker turn near a chunk boundary.
                let boundary = turns.map { Int($0.end * rate) }.last {
                    $0 > ideal - Int(2 * rate) && $0 <= ideal
                }
                let end = ideal == samples.count ? ideal : (boundary ?? ideal)
                let progress = Int(Double(start) / Double(samples.count) * 100)
                state = .analyzing(entry.id, "Transcribing… \(progress)%")
                let offset = Double(start) / rate
                for local in try await whisper.transcribeTimed(Array(samples[start..<end]), language: language) {
                    var line = TranscriptLine(time: local.time + offset, end: local.end + offset, text: local.text)
                    line.speaker = SpeakerDiarizer.speaker(for: line, among: turns)
                    lines.append(line)
                }
                start = end
            }
            entry.duration = Double(samples.count) / rate
            entry.lines = lines
            entry.analyzed = true
            try library.save(entry)
        } catch {
            errorMessage = error.localizedDescription
        }
        state = .idle
    }

    nonisolated private static func readAudio(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else { throw MeetingError.noAudio }
        guard file.processingFormat.sampleRate == AudioClip.whisperRate, file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536),
              let length = Int32(exactly: file.length), let channel = buffer.floatChannelData?[0] else {
            throw MeetingError.unsupportedFormat
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(length))
        while file.framePosition < file.length {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        guard !samples.isEmpty else { throw MeetingError.noAudio }
        return samples
    }
}
