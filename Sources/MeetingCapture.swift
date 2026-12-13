import AudioToolbox
import CoreAudio
import Foundation

actor MeetingRecorder {
    @available(macOS 14.2, *)
    private final class Session {
        private var tap = AudioObjectID(kAudioObjectUnknown)
        private var aggregate = AudioObjectID(kAudioObjectUnknown)
        private var callback: AudioDeviceIOProcID?
        private var writer: MeetingFileWriter?
        private var running = false

        init(url: URL) throws {
            var microphone = AudioObjectID(kAudioObjectUnknown)
            try Self.read(kAudioHardwarePropertyDefaultInputDevice, from: AudioObjectID(kAudioObjectSystemObject),
                          into: &microphone)
            guard microphone != kAudioObjectUnknown else { throw MeetingError.noMicrophone }
            var microphoneUID = "" as CFString
            try Self.read(kAudioDevicePropertyDeviceUID, from: microphone, into: &microphoneUID)

            var selfProcess = AudioObjectID(kAudioObjectUnknown)
            var pid = ProcessInfo.processInfo.processIdentifier
            var processAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var processSize = UInt32(MemoryLayout<AudioObjectID>.size)
            let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &processAddress,
                UInt32(MemoryLayout<pid_t>.size), &pid, &processSize, &selfProcess)
            let description = CATapDescription(monoGlobalTapButExcludeProcesses:
                status == noErr && selfProcess != kAudioObjectUnknown ? [selfProcess] : [])
            description.name = "Dictation System Audio"
            description.isPrivate = true
            description.muteBehavior = .unmuted

            do {
                try checkAudio(AudioHardwareCreateProcessTap(description, &tap), "start the system audio tap")
                let definition: [String: Any] = [
                    kAudioAggregateDeviceNameKey: "Dictation Meeting Audio",
                    kAudioAggregateDeviceUIDKey: UUID().uuidString,
                    kAudioAggregateDeviceMainSubDeviceKey: microphoneUID,
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceTapAutoStartKey: false,
                    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: microphoneUID]],
                    kAudioAggregateDeviceTapListKey: [[
                        kAudioSubTapUIDKey: description.uuid.uuidString,
                        kAudioSubTapDriftCompensationKey: true
                    ]]
                ]
                try checkAudio(AudioHardwareCreateAggregateDevice(definition as CFDictionary, &aggregate),
                               "combine the microphone and system audio")
                var rate: Float64 = 0
                try Self.read(kAudioDevicePropertyNominalSampleRate, from: aggregate, into: &rate)
                guard rate.isFinite, rate > 0 else { throw MeetingError.unsupportedFormat }

                let writer = try MeetingFileWriter(url: url, inputRate: rate)
                self.writer = writer
                try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&callback, aggregate, nil) {
                    _, input, _, _, _ in writer.append(input)
                }, "connect the recording inputs")
                try checkAudio(AudioDeviceStart(aggregate, callback), "start recording audio")
                running = true
            } catch {
                cleanup()
                throw error
            }
        }

        func finish() throws -> TimeInterval {
            cleanup()
            guard let writer else { throw MeetingError.noAudio }
            return try writer.finish()
        }

        private func cleanup() {
            if running {
                AudioDeviceStop(aggregate, callback)
                running = false
            }
            if let callback {
                AudioDeviceDestroyIOProcID(aggregate, callback)
                self.callback = nil
            }
            if aggregate != kAudioObjectUnknown {
                AudioHardwareDestroyAggregateDevice(aggregate)
                aggregate = kAudioObjectUnknown
            }
            if tap != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tap)
                tap = kAudioObjectUnknown
            }
        }

        deinit { cleanup() }

        private static func read<T>(_ selector: AudioObjectPropertySelector, from object: AudioObjectID,
                                    into value: inout T) throws {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<T>.size)
            let status = withUnsafeMutablePointer(to: &value) { data in
                AudioObjectGetPropertyData(object, &address, 0, nil, &size, data)
            }
            try checkAudio(status, "read the selected audio device")
        }
    }

    // The type is availability-gated, so the rest of Dictation still runs on 14.0.
    private var active: AnyObject?

    func start(url: URL) throws {
        guard #available(macOS 14.2, *) else { throw MeetingError.unavailable }
        guard active == nil else { return }
        active = try Session(url: url)
    }

    func stop() throws -> TimeInterval {
        guard #available(macOS 14.2, *), let session = active as? Session else { throw MeetingError.noAudio }
        active = nil
        return try session.finish()
    }
}

private func checkAudio(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw MeetingError.audio(operation, status) }
}

// Core Audio calls append on its IO thread. The owner calls finish after stopping
// the device and destroying the IO callback, so the writer has one caller at a time.
final class MeetingFileWriter: @unchecked Sendable {
    private let inputRate: Double
    private let storage = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private var output: ExtAudioFileRef?
    private var frames = 0
    private var writeError: OSStatus = noErr

    init(url: URL, inputRate: Double) throws {
        self.inputRate = inputRate
        var fileFormat = AudioStreamBasicDescription(mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
            mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var newFile: ExtAudioFileRef?
        try checkAudio(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &fileFormat, nil,
            AudioFileFlags.eraseFile.rawValue, &newFile), "create the recording")
        guard let newFile else { throw MeetingError.noAudio }
        output = newFile
        var clientFormat = AudioStreamBasicDescription(mSampleRate: inputRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        do {
            try checkAudio(ExtAudioFileSetProperty(newFile, kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat), "configure the recording")
            try checkAudio(ExtAudioFileWriteAsync(newFile, 0, nil), "prepare the recording")
        } catch {
            ExtAudioFileDispose(newFile)
            output = nil
            throw error
        }
    }

    func append(_ input: UnsafePointer<AudioBufferList>) {
        guard let output, writeError == noErr else { return }
        let streams = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var count = 8192
        var activeInputs = 0
        for stream in streams where stream.mData != nil && stream.mNumberChannels > 0 {
            count = min(count, Int(stream.mDataByteSize) / (MemoryLayout<Float>.stride * Int(stream.mNumberChannels)))
            activeInputs += 1
        }
        guard count > 0, activeInputs > 0 else { return }
        for index in 0..<count { storage[index] = 0 }
        for stream in streams where stream.mNumberChannels > 0 {
            guard let data = stream.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let channels = Int(stream.mNumberChannels)
            for index in 0..<count {
                var value: Float = 0
                for channel in 0..<channels { value += data[index * channels + channel] }
                storage[index] += value / Float(channels)
            }
        }
        for index in 0..<count { storage[index] = max(-1, min(1, storage[index])) }
        var buffer = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1,
            mDataByteSize: UInt32(count * MemoryLayout<Float>.stride), mData: storage))
        writeError = ExtAudioFileWriteAsync(output, UInt32(count), &buffer)
        if writeError == noErr { frames += count }
    }

    func finish() throws -> TimeInterval {
        if let output {
            let status = ExtAudioFileDispose(output)
            self.output = nil
            try checkAudio(status, "save the recording")
        }
        try checkAudio(writeError, "write the recording")
        guard frames > 0 else { throw MeetingError.noAudio }
        return Double(frames) / inputRate
    }

    deinit {
        if let output { ExtAudioFileDispose(output) }
        storage.deallocate()
    }
}
