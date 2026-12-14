import AVFoundation
import SwiftUI

enum LibraryPane: String, CaseIterable, Identifiable {
    case transcripts = "Transcripts"
    case meetings = "Meetings"
    case stats = "Stats"
    case settings = "Settings"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .transcripts: "text.alignleft"
        case .meetings: "person.2"
        case .stats: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

@MainActor
struct LibraryView: View {
    let library: TranscriptLibrary
    let meetings: Meetings
    let beginMeeting: () -> Void
    let authorizeAccessibility: () -> Void
    let authorizeMicrophone: () -> Void
    let authorizeInput: () -> Void
    let showAudioSettings: () -> Void

    @AppStorage("saveDictations") private var saveDictations = true
    @AppStorage(TranscriptionLanguage.preference) private var language = TranscriptionLanguage.english
    @AppStorage(DictationCleanup.preference) private var cleanUp = true
    @State private var pane: LibraryPane? = .transcripts
    @State private var selection: UUID?
    @State private var deleteError: String?

    private var section: LibraryPane { pane ?? .transcripts }
    private var listed: [LibraryEntry] {
        switch section {
        case .transcripts: library.entries.filter { $0.kind == .transcript }
        case .meetings: library.entries.filter { $0.kind == .meeting }
        case .stats, .settings: []
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(LibraryPane.allCases, selection: $pane) { item in
                Label(item.rawValue, systemImage: item.symbol)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .padding(.top, 5)
            .frame(width: 153)
            .background(.regularMaterial)
            .safeAreaInset(edge: .bottom, alignment: .leading) {
                if meetings.state == .recording {
                    Button {
                        Task { await meetings.stop() }
                    } label: {
                        Label("Stop Recording", systemImage: "stop.circle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
            Divider()

            switch section {
            case .settings:
                settings
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .stats:
                StatsView(entries: library.entries, unsavedDictations: library.unsavedDictations)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .transcripts, .meetings:
                entryList
                    .frame(width: 244)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: pane, initial: true) { _, _ in selection = listed.first?.id }
        .onChange(of: meetings.newestID) { _, id in
            if let id {
                pane = .meetings
                selection = id
            }
        }
        .onChange(of: listed.map(\.id)) { _, ids in
            if selection.map(ids.contains) != true { selection = ids.first }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = deleteError ?? meetings.errorMessage ?? library.loadError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text(message).font(.callout)
                    Spacer()
                    if deleteError != nil || meetings.errorMessage != nil {
                        Button("Dismiss") {
                            if deleteError != nil { deleteError = nil } else { meetings.errorMessage = nil }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(12)
                .background(.bar)
            }
        }
    }

    private var entryList: some View {
        VStack(spacing: 0) {
            if section == .meetings {
                HStack {
                    recordButton
                    Spacer()
                }
                .padding(11)
                Divider()
            }
            List(selection: $selection) {
                ForEach(listed) { entry in
                    TranscriptRow(entry: entry, isSelected: selection == entry.id,
                                  canDelete: !meetings.isWorking(on: entry.id)) {
                        delete(entry)
                    }
                    .tag(entry.id)
                }
            }
            .listStyle(.inset)
            .padding(.top, 5)
            .overlay {
                if listed.isEmpty {
                    Text(section == .meetings ? "No meetings" : "No transcripts")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func delete(_ entry: LibraryEntry) {
        guard !meetings.isWorking(on: entry.id) else { return }
        do {
            try library.delete(entry)
            deleteError = nil
        } catch {
            let item = entry.kind == .meeting ? "meeting" : "transcript"
            deleteError = "The \(item) could not be moved to the Trash. \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let entry = listed.first(where: { $0.id == selection }) {
            EntryDetail(entry: entry, meetings: meetings, audioURL: library.audioURL(for: entry.id))
                .id(entry.id)
        } else {
            ContentUnavailableView(section == .meetings ? "No meeting selected" : "No transcript selected",
                                   systemImage: section.symbol)
        }
    }

    private var recordButton: some View {
        Group {
            if meetings.state == .recording {
                Button {
                    Task { await meetings.stop() }
                } label: {
                    Label("Stop Recording", systemImage: "stop.circle.fill").foregroundStyle(.red)
                }
            } else {
                Button(action: beginMeeting) { Label("Record Meeting", systemImage: "record.circle") }
                    .disabled(meetings.state != .idle)
            }
        }
    }

    private var settings: some View {
        Form {
            Section("Transcription") {
                Picker("Language", selection: $language) {
                    ForEach(TranscriptionLanguage.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                Toggle("Clean up English dictation", isOn: $cleanUp)
                    .disabled(language != .english)
                    .help("Removes fillers and accidental repeats without changing your wording.")
            }
            Section("Library") {
                Toggle("Save dictated transcripts", isOn: $saveDictations)
                    .help("When off, Stats keeps only daily dictation and word counts on this Mac.")
                Button("Show Library in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([library.directory])
                }
            }
            Section("Permissions") {
                Button("Accessibility", action: authorizeAccessibility)
                Button("Microphone", action: authorizeMicrophone)
                Button("Input Monitoring", action: authorizeInput)
                Button("System Audio Recording", action: showAudioSettings)
            }
            Section("Keyboard") {
                LabeledContent("Hold to dictate", value: "Fn or Control")
                LabeledContent("Start or stop hands-free dictation", value: "Tap Control")
            }
            Section {
                Button("Quit Flow") { NSApp.terminate(nil) }
                    .disabled(meetings.state == .starting || meetings.state == .saving)
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct EntryDetail: View {
    let entry: LibraryEntry
    let meetings: Meetings
    let audioURL: URL
    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.title)
                        .font(.system(.title, design: .default).weight(.semibold))
                        .textSelection(.enabled)
                    Text(entry.createdAt, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute())
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if entry.kind == .meeting {
                    meetingControls
                }
                if entry.lines.isEmpty {
                    if entry.analyzed {
                        Text("No speech was detected.").foregroundStyle(.secondary)
                    }
                } else if entry.kind == .transcript {
                    Text(entry.excerpt)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                } else {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 15) {
                                Button(clockText(line.time)) { play(from: line.time) }
                                    .buttonStyle(.plain)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 49, alignment: .leading)
                                VStack(alignment: .leading, spacing: 3) {
                                    if let speaker = line.speaker {
                                        Text("Speaker \(speaker)").font(.caption.weight(.semibold))
                                    }
                                    Text(line.text).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { player?.stop() }
    }

    @ViewBuilder
    private var meetingControls: some View {
        if meetings.state == .recording, meetings.activeEntry?.id == entry.id {
            TimelineView(.periodic(from: entry.createdAt, by: 1)) { time in
                Label(clockText(time.date.timeIntervalSince(entry.createdAt)), systemImage: "record.circle.fill")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.red)
            }
        } else if case let .analyzing(id, message) = meetings.state, id == entry.id {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text(message).foregroundStyle(.secondary)
            }
        } else {
            if FileManager.default.fileExists(atPath: audioURL.path) {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let playing = player?.isPlaying == true
                    HStack(spacing: 9) {
                        Button {
                            if playing {
                                player?.pause()
                                isPlaying = false
                            } else {
                                play(from: player?.currentTime ?? 0)
                            }
                        } label: {
                            Label(playing ? "Pause" : "Play Recording",
                                  systemImage: playing ? "pause.fill" : "play.fill")
                        }
                        Text("\(clockText(player?.currentTime ?? 0)) / \(clockText(player?.duration ?? entry.duration))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .id(isPlaying)
            }
            if !entry.analyzed {
                Button("Transcribe Recording") { Task { await meetings.retry(entry) } }
                    .disabled(meetings.state != .idle)
            }
        }
    }

    private func play(from seconds: TimeInterval) {
        do {
            if player == nil { player = try AVAudioPlayer(contentsOf: audioURL) }
            player?.currentTime = seconds
            isPlaying = player?.play() == true
        } catch {
            meetings.errorMessage = "The recording could not be played. \(error.localizedDescription)"
        }
    }

    private func clockText(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, (value / 60) % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
