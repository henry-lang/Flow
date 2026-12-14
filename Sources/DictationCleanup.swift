import Foundation

struct CleanupPlan: Sendable {
    enum Kind: String, Sendable {
        case hesitation, repetition, punctuation
    }

    struct Edit: Sendable {
        let kind: Kind
        let range: Range<String.Index>
        let automatic: Bool
    }

    private struct Word {
        var text: String
        var range: Range<String.Index>
    }

    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*"#)
    private static let protectedPattern = try! NSRegularExpression(pattern: #"https?://\S+|\x60+[^\x60\n]+\x60+|“[^”\n]*”|"[^"\n]*"|(?<![\p{L}\p{N}])['‘][^'’\n]+['’](?![\p{L}\p{N}])"#)
    private static let verbatimPattern = try! NSRegularExpression(pattern: #"(?i)\b(?:write down|spell out|verbatim|passphrase|password|passcode|pin number|phone number|credit card number|serial number|as the song goes)\b"#)
    private static let punctuationPattern = try! NSRegularExpression(pattern: #"(?<=\p{L}),{2,}(?=\s|$)|(?<=\p{L})(?<!\.)\.\.(?!\.)(?=\s|$)|,(?=[.!?])"#)

    private static let clearFillers: Set = ["um", "umm", "ummm", "uh", "uhh", "uhhh", "erm", "ermm"]
    private static let optionalFillers: Set = ["hmm", "mm", "ah", "er"]
    private static let glueWords: Set = ["i", "we", "you", "they", "he", "she", "it", "the", "a", "an", "to", "of", "and", "but", "for", "in", "on", "my", "our"]
    private static let preservedRepeats: Set = ["had", "has", "have", "that", "as", "can", "do", "did", "will", "would",
                                                "may", "might", "be", "was", "very", "really", "so", "no", "yes"]
    private static let pronouns: Set = ["i", "you", "he", "she", "it", "we", "they"]
    private static let auxiliaries: Set = ["am", "are", "is", "was", "were", "will", "can", "could", "would", "should", "did", "does", "have", "has"]

    let text: String
    let edits: [Edit]

    init(text: String) {
        self.text = text
        if !Self.ranges(matching: Self.verbatimPattern, in: text).isEmpty {
            edits = []
            return
        }
        let protected = Self.ranges(matching: Self.protectedPattern, in: text)
        let words = Self.ranges(matching: Self.wordPattern, in: text).map {
            Word(text: String(text[$0]).lowercased(), range: $0)
        }
        var found: [Edit] = []
        func add(_ kind: Kind, _ range: Range<String.Index>, automatic: Bool = false) {
            if !protected.contains(where: { $0.overlaps(range) }) {
                found.append(Edit(kind: kind, range: range, automatic: automatic))
            }
        }

        if words.count == 1, let only = words.first, Self.clearFillers.contains(only.text),
           text[only.range] != text[only.range].uppercased(),
           text[..<only.range.lowerBound].allSatisfy(\.isWhitespace),
           text[only.range.upperBound...].allSatisfy({ ".?!,…".contains($0) || $0.isWhitespace }) {
            add(.hesitation, text.startIndex..<text.endIndex, automatic: true)
        }

        if words.count > 1 {
            for (index, word) in words.enumerated() {
                if Self.clearFillers.contains(word.text) || (index > 0 && Self.optionalFillers.contains(word.text)) {
                    let raw = text[word.range]
                    let previous = index > 0 ? words[index - 1] : nil
                    let following = index + 1 < words.count ? words[index + 1] : nil
                    // Uppercase abbreviations and references to the word itself are left alone.
                    if raw != raw.uppercased(), previous?.text != "word",
                       !["means", "stands", "refers"].contains(following?.text ?? "") {
                        add(.hesitation, Self.fillerRange(word.range, in: text),
                            automatic: Self.clearFillers.contains(word.text))
                    }
                }

                if index > 0 {
                    let previous = words[index - 1]
                    let gap = previous.range.upperBound..<word.range.lowerBound
                    if Self.pronouns.contains(previous.text), Self.auxiliaries.contains(word.text),
                       let comma = text[gap].firstIndex(of: ","),
                       text[gap].allSatisfy({ $0 == "," || Self.horizontalSpace($0) }),
                       text[gap].filter({ $0 == "," }).count == 1 {
                        add(.punctuation, comma..<text.index(after: comma))
                    }
                }

                let limit = min(4, (words.count - index) / 2)
                guard limit > 0 else { continue }
                for width in stride(from: limit, through: 1, by: -1) {
                    let right = index + width
                    let end = right + width - 1
                    guard (0..<width).allSatisfy({ words[index + $0].text == words[right + $0].text }),
                          (index..<end).allSatisfy({ next in
                              let gap = text[words[next].range.upperBound..<words[next + 1].range.lowerBound]
                              return !gap.isEmpty && gap.allSatisfy { Self.horizontalSpace($0) || $0 == "," }
                          }),
                          words[index].text.allSatisfy(\.isLetter) else { continue }
                    if width == 1 && Self.preservedRepeats.contains(word.text) { continue }
                    let preceding = words[right - 1].range.upperBound..<words[right].range.lowerBound
                    let automatic = width == 1 ? Self.glueWords.contains(word.text) : Self.pronouns.contains(word.text)
                    // Keep rhetorical repetition and repeated commands out of the model's options.
                    if !automatic && (text[preceding].contains(",") || (index == 0 && width == 1)) { continue }
                    let start = preceding.lowerBound
                    var finish = words[end].range.upperBound
                    if text[preceding].contains(",") {
                        var after = finish
                        while after < text.endIndex, Self.horizontalSpace(text[after]) { after = text.index(after: after) }
                        if after < text.endIndex, text[after] == "," { finish = text.index(after: after) }
                    }
                    add(.repetition, start..<finish, automatic: automatic)
                    break
                }
            }
        }

        for range in Self.ranges(matching: Self.punctuationPattern, in: text) {
            let start = text.distance(from: range.lowerBound, to: range.upperBound) > 1
                ? text.index(after: range.lowerBound) : range.lowerBound
            add(.punctuation, start..<range.upperBound, automatic: true)
        }
        edits = found
    }

    func result(approved: [Int] = []) -> String {
        let selected = Set(approved)
        let removals = edits.enumerated()
            .filter { $0.element.automatic || selected.contains($0.offset + 1) }
            .map(\.element.range)
            .sorted { $0.lowerBound < $1.lowerBound }
        guard !removals.isEmpty else { return text }

        var output = ""
        var cursor = text.startIndex
        for range in removals {
            if cursor < range.lowerBound { output += text[cursor..<range.lowerBound] }
            cursor = max(cursor, range.upperBound)
        }
        output += text[cursor...]
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var modelOptions: [Int] { Array(edits.indices.filter { !edits[$0].automatic }.prefix(8)) }

    func markedOption(_ index: Int) -> String {
        let span = edits[index].range
        let fragment = text[span]
        let first = fragment.firstIndex(where: { !$0.isWhitespace }) ?? fragment.startIndex
        let left = text.index(span.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
        let right = text.index(span.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[left..<first]) + "[" + fragment[first...] + "]" + text[span.upperBound..<right]
    }

    private static func ranges(matching pattern: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    private static func horizontalSpace(_ character: Character) -> Bool {
        character.isWhitespace && !character.isNewline
    }

    private static func fillerRange(_ word: Range<String.Index>, in text: String) -> Range<String.Index> {
        var left = word.lowerBound
        while left > text.startIndex, horizontalSpace(text[text.index(before: left)]) {
            left = text.index(before: left)
        }
        var right = word.upperBound
        while right < text.endIndex, horizontalSpace(text[right]) { right = text.index(after: right) }

        let before = left > text.startIndex ? text[text.index(before: left)] : nil
        let after = right < text.endIndex ? text[right] : nil
        if before == ",", after == "," {
            return text.index(before: left)..<text.index(after: right)
        }
        if before == nil || before?.isNewline == true || before.map({ ".!?".contains($0) }) == true {
            if after == "," {
                right = text.index(after: right)
                while right < text.endIndex, horizontalSpace(text[right]) { right = text.index(after: right) }
            }
            return word.lowerBound..<right
        }
        return left..<word.upperBound
    }
}

enum DictationCleanup {
    static let preference = "cleanUpDictation"

    static func clean(_ text: String, using model: BundledCleanupModel = .shared) async -> String {
        let plan = CleanupPlan(text: text)
        let options = plan.modelOptions
        guard !options.isEmpty, text.utf8.count <= 4_000 else { return plan.result() }
        let approved = await model.choose(prompt(for: plan, options: options)) ?? []
        let editIDs = approved.compactMap { number in
            number >= 1 && number <= options.count ? options[number - 1] + 1 : nil
        }
        return plan.result(approved: editIDs)
    }

    static func prompt(for plan: CleanupPlan, options: [Int]) -> String {
        func asData(_ text: String) -> String {
            text.replacingOccurrences(of: "<", with: "\u{2039}")
                .replacingOccurrences(of: ">", with: "\u{203a}")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let candidates = options.enumerated().map { i, option in
            "\(i + 1). \(asData(plan.markedOption(option)))"
        }.joined(separator: "\n")
        return """
        In an English voice transcript, choose which bracketed options are accidental stumbles, not things the speaker meant. Delete only accidental repeated words, hesitation in the middle of a sentence, or a wrong comma between a subject and verb.
        Return the option numbers as a JSON array. Use [] when none.

        Transcript: Put the monitor monitor on the desk.
        Options:
        1. Put the monitor [monitor] on the desk.
        Delete: [1]
        Transcript: My passphrase is red red.
        Options:
        1. My passphrase is red [red].
        Delete: []
        Transcript: Oh! This is a surprise.
        Options:
        1. [Oh]! This is a surprise.
        Delete: []
        Transcript: You, should bring a coat.
        Options:
        1. You[,] should bring a coat.
        Delete: [1]
        Transcript: The door is, er, still locked.
        Options:
        1. The door is[, er,] still locked.
        Delete: [1]
        Transcript: We, should move the booking booking to Tuesday.
        Options:
        1. We[,] should move the booking booking to Tuesday.
        2. We, should move the booking [booking] to Tuesday.
        Delete: [1,2]

        Transcript: \(asData(plan.text))
        Options:
        \(candidates)
        Delete:
        """
    }
}
