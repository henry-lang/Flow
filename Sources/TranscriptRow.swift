import SwiftUI

struct TranscriptRow: View {
    let entry: LibraryEntry

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var copied = false
    @State private var pulse = 0
    @State private var reset: Task<Void, Never>?

    private var canCopy: Bool { entry.kind == .transcript && !entry.excerpt.isEmpty }
    private var showsAction: Bool { canCopy && (hovering || copied) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
                .font(.body.weight(.medium))
                .lineLimit(1)
            Text(entry.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
            if !entry.excerpt.isEmpty && entry.kind == .meeting {
                Text(entry.excerpt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.trailing, showsAction ? 41 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            if canCopy {
                copyAction
                    .opacity(showsAction ? 1 : 0)
                    .offset(x: showsAction || reduceMotion ? 0 : 4)
                    .allowsHitTesting(showsAction)
                    .accessibilityHidden(!showsAction)
            }
        }
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.18)) { hovering = inside }
        }
        .contextMenu {
            if canCopy { Button("Copy Transcript", systemImage: "doc.on.doc", action: copy) }
        }
        .onDisappear { reset?.cancel() }
    }

    private var copyAction: some View {
        HStack(spacing: 5) {
            Rectangle()
                .fill(.secondary.opacity(0.30))
                .frame(width: 1, height: 19)

            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace, options: .speed(2)))
                    .symbolEffect(.bounce, options: .nonRepeating.speed(2), value: reduceMotion ? 0 : pulse)
                    .frame(width: 28, height: 28)
                    .background {
                        if copied {
                            Circle()
                                .fill(.green.opacity(0.16))
                                .padding(1)
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.45).combined(with: .opacity))
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copy Transcript")
            .accessibilityLabel(copied ? "Transcript copied" : "Copy Transcript")
        }
    }

    private func copy() {
        guard canCopy, TranscriptClipboard.copy(entry.lines.map(\.text).joined(separator: "\n")) else { return }
        reset?.cancel()
        withAnimation(reduceMotion ? .easeOut(duration: 0.08) : .spring(response: 0.16, dampingFraction: 0.76)) {
            copied = true
            pulse &+= 1
        }
        reset = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.12)) { copied = false }
        }
    }
}
