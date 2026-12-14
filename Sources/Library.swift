import AppKit
import Foundation
import Observation

struct TranscriptLine: Codable, Sendable {
    let time: TimeInterval
    let end: TimeInterval
    let text: String
    var speaker: Int?
}

struct LibraryEntry: Identifiable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case transcript, meeting }

    let id: UUID
    let kind: Kind
    let createdAt: Date
    var title: String
    var duration: TimeInterval = 0
    var lines: [TranscriptLine] = []
    var analyzed: Bool = false

    var excerpt: String { lines.first?.text ?? "" }
}

@MainActor
@Observable
final class TranscriptLibrary {
    private(set) var entries: [LibraryEntry] = []
    private(set) var unsavedDictations: [String: DictationUsage] = [:]
    private(set) var loadError: String?
    let directory: URL
    private var usageLoadError: (any Error)?

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory
            .appending(path: "Dictation/Library", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                do {
                    let entry = try JSONDecoder().decode(LibraryEntry.self, from: Data(contentsOf: file))
                    if file.deletingPathExtension().lastPathComponent == entry.id.uuidString {
                        entries.append(entry)
                    }
                } catch {
                    loadError = "Some library entries could not be opened."
                }
            }
            entries.sort { $0.createdAt > $1.createdAt }
        } catch {
            loadError = "The local library could not be opened. \(error.localizedDescription)"
        }
        if FileManager.default.fileExists(atPath: usageURL.path) {
            do {
                unsavedDictations = try PropertyListDecoder().decode([String: DictationUsage].self,
                    from: Data(contentsOf: usageURL))
            } catch {
                usageLoadError = error
                loadError = loadError ?? "The local dictation counts could not be opened."
            }
        }
    }

    func recordDictation(_ text: String, saveTranscript: Bool, at date: Date = .now) throws {
        guard saveTranscript else {
            if let usageLoadError { throw usageLoadError }
            var updated = unsavedDictations
            updated[DictationUsage.dayKey(for: date), default: DictationUsage()].add(text)
            try PropertyListEncoder().encode(updated).write(to: usageURL, options: .atomic)
            unsavedDictations = updated
            return
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        let title = words.prefix(8).joined(separator: " ")
        let line = TranscriptLine(time: 0, end: 0, text: text)
        try save(LibraryEntry(id: UUID(), kind: .transcript, createdAt: date,
                              title: title.isEmpty ? "Dictation" : title, lines: [line], analyzed: true))
    }

    func save(_ entry: LibraryEntry) throws {
        try JSONEncoder().encode(entry).write(to: metadataURL(for: entry.id), options: .atomic)
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
            entries.sort { $0.createdAt > $1.createdAt }
        }
    }

    func delete(_ entry: LibraryEntry) throws {
        let fileManager = FileManager.default
        let audio = audioURL(for: entry.id)
        let metadata = metadataURL(for: entry.id)
        var trashedAudio: NSURL?
        if entry.kind == .meeting, fileManager.fileExists(atPath: audio.path) {
            try fileManager.trashItem(at: audio, resultingItemURL: &trashedAudio)
        }
        do {
            if fileManager.fileExists(atPath: metadata.path) {
                try fileManager.trashItem(at: metadata, resultingItemURL: nil)
            }
        } catch {
            if let trashedAudio {
                try fileManager.moveItem(at: trashedAudio as URL, to: audio)
            }
            throw error
        }
        entries.removeAll { $0.id == entry.id }
    }

    func audioURL(for id: UUID) -> URL {
        directory.appending(path: id.uuidString).appendingPathExtension("caf")
    }

    private var usageURL: URL { directory.appending(path: "Usage.plist") }

    private func metadataURL(for id: UUID) -> URL {
        directory.appending(path: id.uuidString).appendingPathExtension("json")
    }
}

@MainActor
enum TranscriptClipboard {
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard !text.isEmpty else { return false }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item])
    }
}
