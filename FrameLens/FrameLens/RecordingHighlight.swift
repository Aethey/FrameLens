import AppKit
import CoreGraphics
import QuartzCore

final class RecordingHighlight {
    private let panel: AccessoryPanel

    init?(region: CaptureRegion) {
        guard let screen = NSScreen.screens.first(where: { $0.captureDisplayID == region.displayID }) else { return nil }
        let outline = region.windowRect(in: screen.frame).insetBy(dx: -2, dy: -2)
            .intersection(screen.frame.insetBy(dx: 2, dy: 2))
        guard !outline.isEmpty else { return nil }

        let margin: CGFloat = 8
        let frame = outline.insetBy(dx: -margin, dy: -margin)
        panel = AccessoryPanel(frame: frame, level: .popUpMenu, shadow: false)
        panel.ignoresMouseEvents = true

        let surface = NSView(frame: CGRect(origin: .zero, size: frame.size))
        surface.wantsLayer = true
        let edge = CAShapeLayer()
        edge.frame = surface.bounds
        edge.contentsScale = screen.backingScaleFactor
        edge.path = CGPath(roundedRect: surface.bounds.insetBy(dx: margin, dy: margin),
                           cornerWidth: 4, cornerHeight: 4, transform: nil)
        edge.fillColor = NSColor.clear.cgColor
        edge.strokeColor = NSColor(red: 0.89, green: 0.94, blue: 1, alpha: 0.83).cgColor
        edge.lineWidth = 1.4
        edge.shadowColor = NSColor(white: 0.08, alpha: 1).cgColor
        edge.shadowOffset = .zero
        edge.shadowRadius = 3.5
        edge.shadowOpacity = 0.65
        edge.opacity = 0.64

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.43
            pulse.toValue = 0.9
            pulse.duration = 1.65
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            edge.add(pulse, forKey: "recordingPulse")
        }

        surface.layer?.addSublayer(edge)
        panel.contentView = surface
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
