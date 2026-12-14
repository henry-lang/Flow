import Charts
import SwiftUI

private let cardInset: CGFloat = 16

struct StatsView: View {
    let entries: [LibraryEntry]
    let unsavedDictations: [String: DictationUsage]

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            StatsDashboard(stats: UsageStats(entries: entries, unsavedDictations: unsavedDictations, now: timeline.date))
        }
    }
}

private struct StatsDashboard: View {
    let stats: UsageStats
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let width = min(max(geometry.size.width - 48, 0), 940)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Stats")
                            .font(.system(size: 34, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Text("Last 365 days")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 3)

                    HStack(spacing: 10) {
                        metric("Dictations", systemImage: "mic", value: stats.dictations.formatted())
                        metric("Words dictated", systemImage: "text.alignleft", value: stats.words.formatted())
                        metric("Meetings", systemImage: "person.2", value: stats.meetings.formatted())
                        metric("Meeting audio", systemImage: "waveform", value: meetingAudio)
                    }

                    StatsCard {
                        ActivityCalendar(stats: stats, width: width - 2 * cardInset)
                    }
                    StatsCard {
                        WeeklyActivity(weeks: Array(stats.weeks.suffix(12)))
                    }

                    Label("Stats stay on this Mac. With transcript saving off, Flow keeps only daily dictation and word counts.",
                          systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: width)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            }
        }
        .background {
            LinearGradient(colors: [.blue.opacity(colorScheme == .dark ? 0.14 : 0.07), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var meetingAudio: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = stats.meetingDuration >= 60 ? [.hour, .minute] : [.second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: stats.meetingDuration.rounded(.down)) ?? "0s"
    }

    private func metric(_ name: String, systemImage: String, value: String) -> some View {
        StatsCard {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text(name)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption.weight(.medium))
            Text(value)
                .font(.system(size: 26, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StatsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(cardInset)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.primary.opacity(0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct ActivityCalendar: View {
    let stats: UsageStats
    let width: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private let gap: CGFloat = 3
    private let weekdayWidth: CGFloat = 29
    private var cell: CGFloat {
        let columns = CGFloat(max(stats.weeks.count, 1))
        return max(3, min(15, (width - weekdayWidth - (columns - 1) * gap) / columns))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Daily activity")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text(stats.activeDays == 1 ? "1 active day" : "\(stats.activeDays.formatted()) active days")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }

        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: gap) {
                ForEach(1...7, id: \.self) { weekday in
                    let name = stats.calendar.shortWeekdaySymbols[weekday - 1]
                    Text([2, 4, 6].contains(weekday) ? name : "")
                        .frame(width: weekdayWidth, height: cell, alignment: .leading)
                }
            }
            .padding(.top, 17)
            .accessibilityHidden(true)

            HStack(spacing: gap) {
                ForEach(stats.weeks) { week in
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear.frame(width: cell, height: 13)
                            .overlay(alignment: .leading) {
                                if let first = week.days.first(where: { stats.calendar.component(.day, from: $0.date) == 1 }) {
                                    Text(first.date, format: .dateTime.month(.abbreviated))
                                        .fixedSize()
                                        .offset(x: week.id == stats.weeks.last?.id ? -17 : 0)
                                }
                            }
                            .accessibilityHidden(true)
                        ZStack(alignment: .topLeading) {
                            ForEach(week.days) { day in
                                dayCell(day)
                                    .offset(y: CGFloat(stats.calendar.component(.weekday, from: day.date) - 1) * (cell + gap))
                            }
                        }
                        .frame(width: cell, height: 7 * cell + 6 * gap, alignment: .topLeading)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Daily dictation and meeting counts")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)

        HStack(spacing: 4) {
            Spacer()
            Text("Less")
            ForEach([0, 1, 2, 4, 8], id: \.self) { count in
                RoundedRectangle(cornerRadius: 2)
                    .fill(shade(for: count))
                    .frame(width: 10, height: 10)
            }
            Text("More")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private func dayCell(_ day: UsageStats.Day) -> some View {
        let date = day.date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        let words = day.dictations.words == 1 ? "1 word" : "\(day.dictations.words.formatted()) words"
        let dictations = day.dictations.count == 1 ? "1 dictation" : "\(day.dictations.count.formatted()) dictations"
        let meetings = day.meetings == 1 ? "1 meeting" : "\(day.meetings.formatted()) meetings"
        let description = "\(date) · \(words) dictated · \(day.sessions == 0 ? "No activity" : "\(dictations), \(meetings)")"
        return RoundedRectangle(cornerRadius: 2)
            .fill(shade(for: day.sessions))
            .frame(width: cell, height: cell)
            .help(description)
            .accessibilityLabel(description)
    }

    private func shade(for count: Int) -> Color {
        let dark = colorScheme == .dark
        switch count {
        case 0: return .primary.opacity(dark ? 0.09 : 0.07)
        case 1: return dark ? Color(red: 0.16, green: 0.33, blue: 0.57) : Color(red: 0.68, green: 0.81, blue: 1)
        case 2...3: return dark ? Color(red: 0.19, green: 0.48, blue: 0.89) : Color(red: 0.37, green: 0.63, blue: 0.98)
        case 4...7: return dark ? Color(red: 0.35, green: 0.65, blue: 1) : Color(red: 0.12, green: 0.44, blue: 0.89)
        default: return dark ? Color(red: 0.65, green: 0.82, blue: 1) : Color(red: 0.09, green: 0.25, blue: 0.63)
        }
    }
}

private struct WeeklyActivity: View {
    let weeks: [UsageStats.Week]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Weekly activity")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("Last 12 weeks")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        let peak = weeks.map { $0.dictations + $0.meetings }.max() ?? 0
        let step = max(1, (peak + 3) / 4)
        let weekLabels = weeks.map { $0.start.formatted(.dateTime.month(.abbreviated).day()) }
        let axisLabels = weekLabels.enumerated().compactMap { index, label in
            index % 3 == 0 || index == weekLabels.count - 1 ? label : nil
        }
        Chart(weeks) { week in
            let label = week.start.formatted(.dateTime.month(.abbreviated).day())
            BarMark(x: .value("Week starting", label),
                    y: .value("Dictations", week.dictations), width: .fixed(16))
                .foregroundStyle(by: .value("Activity", "Dictations"))
            BarMark(x: .value("Week starting", label),
                    y: .value("Meetings", week.meetings), width: .fixed(16))
                .foregroundStyle(by: .value("Activity", "Meetings"))
        }
        .chartForegroundStyleScale(["Dictations": Color.blue, "Meetings": Color.indigo])
        .chartLegend(position: .bottom, alignment: .leading, spacing: 9)
        .chartXScale(domain: weekLabels)
        .chartYScale(domain: 0...(step * 4))
        .chartYAxis {
            AxisMarks(values: Array(stride(from: 0, through: step * 4, by: step))) {
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartXAxis {
            AxisMarks { value in
                if let label = value.as(String.self), axisLabels.contains(label) {
                    AxisValueLabel(anchor: .center) { Text(label) }
                }
            }
        }
        .accessibilityLabel("Dictations and meetings per week")
        .frame(height: 154)
        .overlay(alignment: .center) {
            if peak == 0 {
                Text("Your activity will appear here as you use Flow.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
        }
    }
}
