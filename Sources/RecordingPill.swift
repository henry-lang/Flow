import AppKit

@MainActor
final class RecordingPill {
    private static let size = NSSize(width: 116, height: 30)

    private let panel: NSPanel
    private let waveform: WaveformView
    private var animation: Task<Void, Never>?
    private var display: NSScreen?

    init() {
        let frame = NSRect(origin: .zero, size: Self.size)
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
        display = screen ?? NSScreen.main
        waveform.reset()
        present(width: Self.size.width, label: "Dictation is listening")
        animation = Task { [weak waveform, weak microphone] in
            while !Task.isCancelled, let waveform, let microphone {
                waveform.update(rms: microphone.inputRMS)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func lock() {
        waveform.isLocked = true
        panel.setAccessibilityLabel("Dictation locked. Tap Control to finish.")
    }

    func showStatus(_ message: String, dismissAfter delay: Duration? = nil) {
        waveform.message = message
        let width = (message as NSString).size(withAttributes: WaveformView.messageStyle).width
        present(width: max(Self.size.width, ceil(width) + 24), label: message)
        if let delay {
            animation = Task { [weak self] in
                try? await Task.sleep(for: delay)
                if !Task.isCancelled { self?.hide() }
            }
        }
    }

    private func present(width: CGFloat, label: String) {
        animation?.cancel()
        animation = nil
        guard let display = display ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let workArea = display.visibleFrame
        panel.setContentSize(NSSize(width: width, height: Self.size.height))
        panel.setFrameOrigin(NSPoint(x: (workArea.midX - width / 2).rounded(), y: workArea.minY + 14))
        panel.setAccessibilityLabel(label)
        panel.orderFrontRegardless()
    }

    func hide() {
        animation?.cancel()
        animation = nil
        panel.orderOut(nil)
        display = nil
    }
}

@MainActor
final class WaveformView: NSView {
    static let messageStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white
    ]

    private static let barCount = 15
    var message: String? { didSet { needsDisplay = true } }
    var isLocked = false
    private var lockProgress: CGFloat = 0
    private var levels = Array(repeating: CGFloat(0), count: barCount)

    func reset() {
        message = nil
        isLocked = false
        lockProgress = 0
        levels = Array(repeating: 0, count: Self.barCount)
        needsDisplay = true
    }

    func update(rms: Float) {
        let db = 20 * log10(max(rms, 0.0001))
        let level = CGFloat(min(1, max(0, (db + 52) / 40)))
        // Ease down from peaks between audio buffers while keeping the attack immediate.
        levels.append(max(level, (levels.last ?? 0) * 0.73))
        levels.removeFirst()
        if isLocked { lockProgress += (1 - lockProgress) * 0.3 }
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

        if let message {
            let text = message as NSString
            let size = text.size(withAttributes: Self.messageStyle)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                      withAttributes: Self.messageStyle)
            return
        }

        if lockProgress > 0 { drawLock() }

        let barWidth: CGFloat = 2.5
        let pitch: CGFloat = 5
        let middle = CGFloat(levels.count - 1) / 2
        for (index, level) in levels.enumerated() {
            let distance = CGFloat(index) - middle
            let envelope = 1 - abs(distance) / (middle + 1) * 0.73
            let height = 2.5 + 18 * level * envelope
            let bar = NSRect(x: bounds.midX + 10 * lockProgress + distance * pitch - barWidth / 2,
                             y: bounds.midY - height / 2, width: barWidth, height: height)
            NSColor(white: 1, alpha: 0.64 + 0.36 * envelope).setFill()
            NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }

    private func drawLock() {
        let size = 0.8 + 0.2 * lockProgress
        let x = 17 - (1 - lockProgress) * 2
        let y = bounds.midY
        let shackle = NSBezierPath(roundedRect: NSRect(x: x - 3.1 * size, y: y - 1 * size,
                                                       width: 6.2 * size, height: 7.4 * size),
                                  xRadius: 3 * size, yRadius: 3 * size)
        NSColor(white: 1, alpha: lockProgress).set()
        shackle.lineWidth = 1.4
        shackle.stroke()
        NSBezierPath(roundedRect: NSRect(x: x - 4.5 * size, y: y - 5.3 * size,
                                        width: 9 * size, height: 7 * size),
                     xRadius: 2 * size, yRadius: 2 * size).fill()
    }

}
