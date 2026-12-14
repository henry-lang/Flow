import AppKit
import AVFoundation
import AudioToolbox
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
        try check(arguments.count == 6, "Expected speech, meeting and bundled cleanup model paths.")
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
        let smallModel = URL(fileURLWithPath: arguments[1])
        try await whisper.load(from: smallModel, verifying: .small)
        do {
            try await whisper.load(from: smallModel.appendingPathExtension("missing"), verifying: .base)
            throw Failure(reason: "A missing replacement model was accepted.")
        } catch TranscriptionError.model {}
        let silence = try await whisper.transcribe(AudioClip(samples: Array(repeating: 0, count: 16_000), sampleRate: 16_000))
        try check(silence.isEmpty, "Silence produced a transcript.")
        try check(Whisper.hasAudibleSamples(Array(repeating: 0.04, count: 3_200)),
                  "An audible recording under 300 ms was discarded.")
        try check(!Whisper.hasAudibleSamples(Array(repeating: 0, count: 3_200)),
                  "A brief silent recording reached the decoder.")
        let transcript = try await whisper.transcribe(clip)
        try check(transcript.lowercased().contains("what your country can do for you"), "Unexpected transcript: \(transcript)")
        let automatic = try await whisper.transcribe(clip, language: .automatic)
        try check(automatic.lowercased().contains("fellow americans"), "Automatic language detection failed.")
        print("Forced English and automatic on-device transcription verified.")

        let helper = URL(fileURLWithPath: arguments[4])
        let localModel = BundledCleanupModel(executable: helper, model: URL(fileURLWithPath: arguments[5]))
        let probe = Process()
        probe.executableURL = helper
        probe.arguments = ["--probe-sandbox"]
        try probe.run()
        probe.waitUntilExit()
        try check(probe.terminationStatus == 0, "Cleanup helper can open a network connection.")
        try await checkCleanup(using: localModel)
        try checkHoldGestures()
        try checkDirectTyping()
        try checkLibraryAndMixer()
        try checkUsageStats()
        let resources = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let sample = resources.appending(path: "two-speakers.wav")
        if FileManager.default.fileExists(atPath: sample.path) {
            let file = try AVAudioFile(forReading: sample)
            let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: audio)
            let frames = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
            let turns = try SpeakerDiarizer.analyze(frames,
                segmentation: resources.appending(path: "segmentation.onnx"),
                embedding: resources.appending(path: "embedding.onnx"))
            let labels = Set(turns.map(\.speaker))
            try check(labels.count == 2, "Expected two speakers in the reference recording, got \(labels.count).")
            let lines = try await whisper.transcribeTimed(frames)
            let identified = Set(lines.compactMap { SpeakerDiarizer.speaker(for: $0, among: turns) })
            try check(identified == labels, "Transcript timestamps did not label both speakers.")
            print("Two anonymous speakers identified and assigned to timestamped lines offline.")
        } else {
            print("Run scripts/setup-meetings --test to fetch the two-speaker fixture.")
        }
    }

    private static func checkCleanup(using model: BundledCleanupModel) async throws {
        let original = "Um, I, I, think we we can, um, start now,, please."
        let plan = CleanupPlan(text: original)
        try check(plan.result() == "I think we can start now, please.", "Basic cleanup changed the wording or left a stumble.")
        let quotes = #"She said "um" and added that that example had had time to work."#
        try check(CleanupPlan(text: quotes).result(approved: [1, 2, 3, 4]) == quotes,
                  "Cleanup changed quoted or grammatical repetition.")
        try check(CleanupPlan(text: "I need to I need to see the plan.").result() == "I need to see the plan.",
                  "Cleanup missed a clearly repeated phrase.")
        try check(CleanupPlan(text: "Um.").result().isEmpty, "Filler-only speech should insert nothing.")
        try check(CleanupPlan(text: "Use 0..10 and remember https://example.org/a.").result() ==
                  "Use 0..10 and remember https://example.org/a.", "Cleanup changed a code range or URL.")
        let optional = "I, can finish the first draft."
        try check(CleanupPlan(text: optional).result(approved: [1, 99]) == "I can finish the first draft.",
                  "Model proposals were not constrained to known deletions.")
        let cleaned = await DictationCleanup.clean(optional, using: model)
        try check(cleaned == "I can finish the first draft.", "Bundled model did not select the faulty comma.")
        let repeated = await DictationCleanup.clean("Send the invoice invoice on Monday.", using: model)
        try check(repeated == "Send the invoice on Monday.", "Bundled model did not select the accidental repeat.")
        let verbatim = "Write down one one two."
        let kept = await DictationCleanup.clean(verbatim, using: model)
        try check(kept == verbatim, "Cleanup changed a dictated number.")
        let absent = BundledCleanupModel(executable: nil, model: nil)
        let fallback = await DictationCleanup.clean(original, using: absent)
        try check(fallback == plan.result(), "Missing model broke rule-based cleanup.")
        let formattingCases = [
            ("we shipped it. the team is ready! should we go? yes.",
             "We shipped it. The team is ready! Should we go? Yes."),
            ("Use 2.5 and call Dr. smith. then visit https://rift.co. we can start.",
             "Use 2.5 and call Dr. smith. Then visit https://rift.co. We can start."),
            ("HenryAtRift.co, Ava at mail dot rift dot co, and jo @ rift.co.",
             "henry@rift.co, ava@mail.rift.co, and jo@rift.co."),
            ("Email Henry at Rift.co. then check the website at rift.co.",
             "Email henry@rift.co. Then check the website at rift.co."),
            ("find us at rift dot co.", "Find us at rift dot co."),
            ("Here are some things we need to work on. We need to stabilize the product, create the growth engine, cut down on the team size.",
             "Here are some things we need to work on:\n• Stabilize the product\n• Create the growth engine\n• Cut down on the team size"),
            ("Here are two priorities: fix the import and test the release. we start Monday.",
             "Here are two priorities:\n• Fix the import\n• Test the release\n\nWe start Monday."),
            ("Here are the tasks, pay $1,000, call Jordan, and email the team.",
             "Here are the tasks:\n• Pay $1,000\n• Call Jordan\n• Email the team"),
            ("We bought apples, pears, and oranges.", "We bought apples, pears, and oranges."),
        ]
        for (input, expected) in formattingCases {
            let result = await DictationCleanup.clean(input, using: absent)
            try check(result == expected, "Expected \(expected.debugDescription); got \(result.debugDescription).")
        }
        print("Bundled cleanup model and its offline sandbox verified.")
    }

    @MainActor
    private static func checkLibraryAndMixer() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = TranscriptLibrary(directory: root)
        try library.recordDictation("A local library entry.", saveTranscript: true)
        let id = UUID()
        let date = Date.now.addingTimeInterval(1)
        try library.save(LibraryEntry(id: id, kind: .meeting, createdAt: date, title: "Meeting", duration: 0.1))
        let reopened = TranscriptLibrary(directory: root)
        try check(reopened.entries.first?.id == id && reopened.entries.last?.excerpt == "A local library entry.",
                  "Library entries did not survive reopening.")
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let sampleText = "A local library entry.\nWith a line break."
        try check(TranscriptClipboard.copy(sampleText, to: clipboard), "Explicit transcript copy failed.")
        try check(clipboard.string(forType: .string) == sampleText, "Copy changed the transcript.")
        try check(!TranscriptClipboard.copy("", to: clipboard), "An empty transcript cleared the clipboard.")
        let writer = try MeetingFileWriter(url: reopened.audioURL(for: id), inputRate: 48_000)
        let buffers = AudioBufferList.allocate(maximumBuffers: 2)
        defer { buffers.unsafeMutablePointer.deallocate() }
        buffers.count = 2
        var microphone = Array(repeating: Float(0.2), count: 4_800)
        var system = Array(repeating: Float(0.3), count: 4_800)
        microphone.withUnsafeMutableBufferPointer { mic in
            system.withUnsafeMutableBufferPointer { speaker in
                buffers[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 19_200, mData: mic.baseAddress)
                buffers[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 19_200, mData: speaker.baseAddress)
                writer.append(UnsafePointer(buffers.unsafeMutablePointer))
            }
        }
        let duration = try writer.finish()
        try check(abs(duration - 0.1) < 0.001, "Recording duration was incorrect.")
        let audio = try AVAudioFile(forReading: reopened.audioURL(for: id))
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 2_000)!
        try audio.read(into: buffer)
        try check(audio.processingFormat.sampleRate == 16_000 && buffer.frameLength > 500,
                  "The saved meeting audio format was incorrect.")
        try check(abs(buffer.floatChannelData![0][500] - 0.5) < 0.02,
                  "The saved meeting audio lost either the microphone or system channel.")
        print("Local library reopening and two-input audio recording verified.")
    }

    @MainActor
    private static func checkUsageStats() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = TranscriptLibrary(directory: root)
        let timeZone = TimeZone.autoupdatingCurrent
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 20))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let firstDay = calendar.date(byAdding: .day, value: -364, to: now)!
        let tooOld = calendar.date(byAdding: .day, value: -365, to: now)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        try library.recordDictation("A saved transcript.", saveTranscript: true, at: firstDay)
        try library.recordDictation("An older transcript.", saveTranscript: true, at: tooOld)
        try library.recordDictation("A future transcript.", saveTranscript: true, at: tomorrow)
        let privateText = "Words stay private!"
        try library.recordDictation(privateText, saveTranscript: false, at: now)
        try library.recordDictation("Two more", saveTranscript: false, at: now)
        try library.save(LibraryEntry(id: UUID(), kind: .meeting, createdAt: yesterday, title: "Meeting", duration: 90))
        try library.save(LibraryEntry(id: UUID(), kind: .meeting, createdAt: now, title: "Incomplete"))

        let reopened = TranscriptLibrary(directory: root)
        try check(reopened.loadError == nil && reopened.entries.count == 5,
                  "Daily counts appeared as transcript entries or prevented the library from reopening.")
        let usageFile = try Data(contentsOf: root.appending(path: "Usage.plist"))
        try check(usageFile.range(of: Data(privateText.utf8)) == nil, "An unsaved transcript was written to the usage file.")
        let counts = reopened.unsavedDictations.values.first
        try check(counts?.count == 2 && counts?.words == 5, "Unsaved dictation totals did not survive reopening.")
        let stats = UsageStats(entries: reopened.entries, unsavedDictations: reopened.unsavedDictations,
                               now: now, timeZone: timeZone)
        try check(stats.days.count == 365 && stats.days.first?.date == calendar.startOfDay(for: firstDay),
                  "The activity calendar lost a day or started outside its 365-day window.")
        try check(stats.activeDays == 3 && stats.dictations == 3 && stats.words == 8,
                  "Daily activity did not combine saved and unsaved dictations correctly.")
        try check(stats.meetings == 1 && stats.meetingDuration == 90 && stats.weeks.last?.meetings == 1 &&
                  stats.weeks.last?.dictations == 2, "Weekly activity or meeting totals were incorrect.")
        print("Daily and weekly usage verified, including private dictation counts.")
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
        try check(gesture.otherInput() == .otherInput(.control), "A Control shortcut did not report other input.")
        try check(flags(ctrl, [], 3_050) == .release(.control, tapped: false), "A Control shortcut tried to lock.")
        try check(flags(fn, [.function, .shift], 4_000) == nil, "A modified Fn started.")
        try check(flags(fn, .shift, 4_100) == nil, "A modified Fn inserted.")
        try check(flags(fn, .function, 5_000) == .press(.function), "Fn did not start on a second hold.")
        try check(flags(ctrl, [.function, .control], 5_100) == .otherInput(.function), "A second modifier did not report other input.")
        try check(flags(fn, .control, 5_150) == .release(.function, tapped: false), "Releasing Fn with Control down lost the release.")
        try check(flags(ctrl, [], 5_200) == nil, "Releasing the second modifier produced another action.")

        try check(flags(fn, .function, 6_000) == .press(.function), "Fn did not start before a window switch.")
        try check(gesture.otherInput() == .otherInput(.function), "A click did not report other input.")
        try check(gesture.otherInput() == nil, "Another click interrupted the same hold twice.")
        try check(flags(fn, [], 6_500) == .release(.function, tapped: false), "Clicking lost the Fn release.")

        try check(flags(ctrl, .control, 7_000) == .press(.control), "Control did not start before switching apps.")
        try check(flags(UInt16(kVK_Command), [.control, .command], 7_300) == .otherInput(.control),
                  "Command-Tab did not report other input.")
        try check(flags(ctrl, .command, 7_500) == .release(.control, tapped: false),
                  "Switching apps lost the Control release.")
        try check(flags(fn, .function, 8_000) == .press(.function), "Fn did not start after switching apps.")
        try check(gesture.reset() == .cancel(.function), "A lost keyboard listener did not cancel the hold.")
        print("Control taps, held dictation across other input, and keyboard listener cancellation verified.")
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

        let list = "Here are the things:\n• First item\n• Second item\n\nNext paragraph"
        let listChunks = TextTarget.typingChunks(for: list, preservingLineBreaks: true)
        try check(listChunks.allSatisfy { $0.first != 10 && $0.count <= 20 }, "A line break began a keyboard event.")
        field.string = ""
        field.setSelectedRange(NSRange(location: 0, length: 0))
        for chunk in listChunks {
            guard let event = TextTarget.unicodeEvents(for: chunk)?.first,
                  let keyDown = NSEvent(cgEvent: event) else {
                throw Failure(reason: "Could not create a multiline key event.")
            }
            field.keyDown(with: keyDown)
        }
        try check(field.string == list, "Unicode entry lost the list formatting.")
        print("Clipboard-free Unicode entry verified in an isolated macOS text view.")
    }
}
