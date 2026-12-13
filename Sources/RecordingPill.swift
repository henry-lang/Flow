import AppKit

@MainActor
final class RecordingPill {
    private let panel: NSPanel
    private let waveform: WaveformView
    private var animation: Task<Void, Never>?

    init() {
        let size = NSSize(width: 144, height: 36)
        let frame = NSRect(origin: .zero, size: size)
        waveform = WaveformView(frame: frame)
        panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = waveform
        panel.setAccessibilityLabel("Dictation is listening")
    }

    func show(on screen: NSScreen?, microphone: Microphone) {
        guard let screen = screen ?? NSScreen.screens.first else { return }
        let workArea = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: (workArea.midX - panel.frame.width / 2).rounded(),
            y: workArea.minY + 14
        ))
        waveform.reset()
        panel.orderFrontRegardless()
        animation?.cancel()
        animation = Task { [weak waveform, weak microphone] in
            while !Task.isCancelled, let waveform, let microphone {
                waveform.update(rms: microphone.inputRMS)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func hide() {
        animation?.cancel()
        animation = nil
        panel.orderOut(nil)
    }
}

@MainActor
final class WaveformView: NSView {
    private static let barCount = 15
    private var levels = Array(repeating: CGFloat(0), count: barCount)

    func reset() {
        levels = Array(repeating: 0, count: Self.barCount)
        needsDisplay = true
    }

    func update(rms: Float) {
        let db = 20 * log10(max(rms, 0.0001))
        let level = CGFloat(min(1, max(0, (db + 52) / 40)))
        // Ease down from peaks between audio buffers while keeping the attack immediate.
        levels.append(max(level, (levels.last ?? 0) * 0.73))
        levels.removeFirst()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(srgbRed: 0.055, green: 0.055, blue: 0.062, alpha: 1).setFill()
        capsule.fill()
        NSColor(white: 1, alpha: 0.15).setStroke()
        capsule.lineWidth = 1
        capsule.stroke()

        let barWidth: CGFloat = 3
        let pitch: CGFloat = 6
        let middle = CGFloat(levels.count - 1) / 2
        for (index, level) in levels.enumerated() {
            let distance = CGFloat(index) - middle
            let envelope = 1 - abs(distance) / (middle + 1) * 0.73
            let height = 3 + 22 * level * envelope
            let bar = NSRect(x: bounds.midX + distance * pitch - barWidth / 2,
                             y: bounds.midY - height / 2, width: barWidth, height: height)
            NSColor(white: 1, alpha: 0.64 + 0.36 * envelope).setFill()
            NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }
}
