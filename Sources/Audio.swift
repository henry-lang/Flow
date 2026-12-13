import AVFoundation
import os

struct AudioClip: Sendable {
    static let whisperRate = 16_000.0
    static let maximumSeconds = 90

    var samples: [Float]
    let sampleRate: Double

    func whisperSamples() throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard sampleRate != Self.whisperRate else { return samples }
        guard let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let destination = AVAudioFormat(standardFormatWithSampleRate: Self.whisperRate, channels: 1),
              let converter = AVAudioConverter(from: source, to: destination),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8_192),
              let output = AVAudioPCMBuffer(
                pcmFormat: destination,
                frameCapacity: AVAudioFrameCount(ceil(Double(samples.count) * Self.whisperRate / sampleRate)) + 256
              ) else { throw AudioError.conversion }

        // A pull may request less than the entire recording. Feed it in frame-sized pieces.
        var offset = 0
        var issue: NSError?
        let status = converter.convert(to: output, error: &issue) { requested, inputStatus in
            let count = min(Int(requested), Int(input.frameCapacity), samples.count - offset)
            guard count > 0 else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            samples.withUnsafeBufferPointer {
                input.floatChannelData![0].update(from: $0.baseAddress!.advanced(by: offset), count: count)
            }
            input.frameLength = AVAudioFrameCount(count)
            offset += count
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, offset == samples.count, output.frameLength > 0,
              let data = output.floatChannelData?[0] else {
            if let issue { throw issue }
            throw AudioError.conversion
        }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}

enum AudioError: LocalizedError {
    case input, conversion

    var errorDescription: String? {
        switch self {
        case .input: "No microphone input is available."
        case .conversion: "Could not prepare the microphone audio."
        }
    }
}

@MainActor
final class Microphone {
    private let engine = AVAudioEngine()
    private let buffer = OSAllocatedUnfairLock(initialState: [Float]())
    private let level = OSAllocatedUnfairLock(initialState: Float(0))
    private var sampleRate = 0.0

    var inputRMS: Float { level.withLock { $0 } }
    private var isRecording = false

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw AudioError.input
        }

        sampleRate = format.sampleRate
        let limit = Int(sampleRate * Double(AudioClip.maximumSeconds))
        buffer.withLock { $0.removeAll(keepingCapacity: true) }

        let tapFrames = AVAudioFrameCount((format.sampleRate * 0.1).rounded(.up))
        input.installTap(onBus: 0, bufferSize: tapFrames, format: format) { @Sendable [buffer, level] audio, _ in
            guard let channels = audio.floatChannelData else { return }
            let rms = buffer.withLockUnchecked { samples -> Float in
                let count = min(Int(audio.frameLength), limit - samples.count)
                guard count > 0 else { return 0 }
                let channelCount = Int(audio.format.channelCount)
                let start = samples.count
                if channelCount == 1 {
                    samples.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
                } else {
                    for frame in 0..<count {
                        let sum = (0..<channelCount).reduce(Float(0)) { $0 + channels[$1][frame] }
                        samples.append(sum / Float(channelCount))
                    }
                }
                let energy = samples[start...].reduce(Float(0)) { $0 + $1 * $1 }
                return sqrt(energy / Float(count))
            }
            level.withLock { $0 = rms }
        }

        do {
            try engine.start()
            isRecording = true
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() -> AudioClip {
        if isRecording {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isRecording = false
        }
        return AudioClip(samples: buffer.withLockUnchecked { samples in
            var captured: [Float] = []
            swap(&samples, &captured)
            return captured
        }, sampleRate: sampleRate)
    }
}
