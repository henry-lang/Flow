import Foundation

struct DictationUsage: Codable {
    var count = 0
    var words = 0

    mutating func add(_ text: String) {
        var wordCount = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            wordCount += 1
        }
        count += 1
        words += wordCount
    }

    static func dayKey(for date: Date, in timeZone: TimeZone = .autoupdatingCurrent) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateSeparator: .dash, timeZone: timeZone).year().month().day())
    }
}

struct UsageStats {
    struct Day: Identifiable {
        let date: Date
        var dictations = DictationUsage()
        var meetings = 0
        var meetingDuration: TimeInterval = 0

        var id: Date { date }
        var sessions: Int { dictations.count + meetings }
    }

    struct Week: Identifiable {
        let start: Date
        let days: [Day]

        var id: Date { start }
        var dictations: Int { days.reduce(0) { $0 + $1.dictations.count } }
        var meetings: Int { days.reduce(0) { $0 + $1.meetings } }
    }

    let calendar: Calendar
    let days: [Day]
    let weeks: [Week]

    var dictations: Int { days.reduce(0) { $0 + $1.dictations.count } }
    var words: Int { days.reduce(0) { $0 + $1.dictations.words } }
    var meetings: Int { days.reduce(0) { $0 + $1.meetings } }
    var meetingDuration: TimeInterval { days.reduce(0) { $0 + $1.meetingDuration } }
    var activeDays: Int { days.count { $0.sessions > 0 } }

    init(entries: [LibraryEntry], unsavedDictations: [String: DictationUsage],
         now: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 1
        self.calendar = calendar

        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today).map(calendar.startOfDay(for:)) ?? now
        let dates = (-364...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            .map(calendar.startOfDay(for:))
        var byDate: [Date: Day] = [:]
        for date in dates {
            byDate[date] = Day(date: date,
                dictations: unsavedDictations[DictationUsage.dayKey(for: date, in: timeZone)] ?? DictationUsage())
        }
        for entry in entries where entry.createdAt >= (dates.first ?? today) && entry.createdAt < tomorrow {
            let date = calendar.startOfDay(for: entry.createdAt)
            switch entry.kind {
            case .transcript:
                byDate[date]?.dictations.add(entry.excerpt)
            case .meeting where entry.duration > 0:
                byDate[date]?.meetings += 1
                byDate[date]?.meetingDuration += entry.duration
            case .meeting:
                break
            }
        }

        days = dates.compactMap { byDate[$0] }
        let byWeek = Dictionary(grouping: days) { calendar.dateInterval(of: .weekOfYear, for: $0.date)?.start ?? $0.date }
        weeks = byWeek.keys.sorted().map { Week(start: $0, days: byWeek[$0] ?? []) }
    }
}
