import AppKit
import Observation
import SwiftUI

enum DictationPermission: String, CaseIterable, Identifiable {
    case microphone, accessibility, inputMonitoring

    var id: Self { self }

    var name: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    var explanation: String {
        switch self {
        case .microphone: "Capture your voice when you dictate."
        case .accessibility: "Type your words where you’re working."
        case .inputMonitoring: "Recognize Fn and Control in other apps."
        }
    }

    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard"
        }
    }
}

@MainActor
@Observable
final class DictationPermissions {
    static let finishedOnboarding = "finishedOnboarding"

    var granted: Set<DictationPermission> = []
    var needsRelaunch = false
}

@MainActor
struct OnboardingView: View {
    let permissions: DictationPermissions
    let authorize: (DictationPermission) -> Void
    let continueToTour: () -> Void

    private var isReady: Bool {
        permissions.granted.count == DictationPermission.allCases.count && !permissions.needsRelaunch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 13) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Flow")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Give Flow the permissions it needs for dictation.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 0) {
                ForEach(DictationPermission.allCases) { permission in
                    if permission != .microphone { Divider().padding(.leading, 48) }
                    permissionRow(permission)
                }
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }

            Text(permissions.needsRelaunch
                 ? "Quit and reopen Flow to finish enabling the keyboard shortcut."
                 : "macOS asks for system audio access when you record your first meeting.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Spacer()
                if !isReady {
                    Button("Set Up Later", action: continueToTour)
                }
                Button("Continue", action: continueToTour)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isReady)
            }
        }
        .padding(24)
        .frame(width: 482)
    }

    private func permissionRow(_ permission: DictationPermission) -> some View {
        HStack(spacing: 12) {
            Image(systemName: permission.symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(permission.name).fontWeight(.medium)
                Text(permission.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if permissions.granted.contains(permission) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                    .frame(width: 66)
                    .accessibilityLabel("\(permission.name) enabled")
            } else {
                Button("Enable…") { authorize(permission) }
                    .frame(width: 66)
                    .accessibilityLabel("Enable \(permission.name)")
            }
        }
        .padding(12)
    }
}

enum FlowTourStep: Equatable {
    case dictation, meetings, settings

    var pane: LibraryPane {
        switch self {
        case .dictation: .transcripts
        case .meetings: .meetings
        case .settings: .settings
        }
    }

    var title: String {
        switch self {
        case .dictation: "Dictate anywhere"
        case .meetings: "Record a meeting"
        case .settings: "Choose your speech model"
        }
    }

    var explanation: String {
        switch self {
        case .dictation:
            "Click into a text field and hold Fn or Control while you speak. Release to type your words. You’ll find saved dictation here."
        case .meetings:
            "Open Meetings to record your microphone and system audio. Flow turns the recording into a transcript with speaker labels."
        case .settings:
            "Whisper Small is ready to use offline. Open Settings to download a faster or higher-accuracy model and switch anytime between recordings."
        }
    }

    var next: Self? {
        switch self {
        case .dictation: .meetings
        case .meetings: .settings
        case .settings: nil
        }
    }
}

struct TourTargets: PreferenceKey {
    static let defaultValue: [LibraryPane: Anchor<CGRect>] = [:]

    static func reduce(value: inout [LibraryPane: Anchor<CGRect>], nextValue: () -> [LibraryPane: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct FlowTourView: View {
    let step: FlowTourStep
    let target: CGRect
    let advance: () -> Void
    let skip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        let cutout = target.insetBy(dx: -6, dy: -5)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.black.opacity(0.60))
                .overlay(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 7)
                        .frame(width: cutout.width, height: cutout.height)
                        .offset(x: cutout.minX, y: cutout.minY)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .accessibilityHidden(true)

            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(.white.opacity(0.7))
                .frame(width: cutout.width, height: cutout.height)
                .offset(x: cutout.minX, y: cutout.minY)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 11) {
                Text(step.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isTitleFocused)
                Text(step.explanation)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Skip Tour", action: skip).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(step.next == nil ? "Done" : "Next", action: advance)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 3)
            }
            .padding(16)
            .frame(width: 303)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.quaternary) }
            .shadow(color: .black.opacity(0.23), radius: 14, y: 5)
            .offset(x: cutout.maxX + 13, y: max(12, cutout.minY - 9))
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: cutout)
        .onChange(of: step, initial: true) { _, _ in isTitleFocused = true }
    }
}
