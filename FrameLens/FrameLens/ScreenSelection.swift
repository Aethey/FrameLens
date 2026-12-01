import AppKit
import Carbon
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

nonisolated struct CaptureRegion: Sendable {
    let displayID: CGDirectDisplayID
    // AppKit selection view coordinates, measured in points from the display's top-left.
    let rect: CGRect

    var isLargeEnough: Bool {
        !rect.isNull && !rect.isInfinite && rect.width >= 10 && rect.height >= 10
    }

    func windowRect(in displayFrame: CGRect) -> CGRect {
        CGRect(
            x: displayFrame.minX + rect.minX,
            y: displayFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

nonisolated struct CapturedImage: Sendable {
    let png: Data
    let width: Int
    let height: Int
}

nonisolated enum ScreenCaptureError: LocalizedError {
    case displayUnavailable
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .displayUnavailable: L10n.captureDisplayUnavailable
        case .encodingFailed: L10n.captureEncodingFailed
        }
    }
}

actor ScreenCapture {
    func image(in region: CaptureRegion) async throws -> CapturedImage {
        let (filter, config) = try await Self.configuration(for: region, maxPixelSize: 4_096)
        config.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ) else {
            throw ScreenCaptureError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenCaptureError.encodingFailed }
        return CapturedImage(png: data as Data, width: image.width, height: image.height)
    }

    nonisolated static func configuration(
        for region: CaptureRegion, maxPixelSize: CGFloat, onScreenWindowsOnly: Bool = true
    ) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenWindowsOnly)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw ScreenCaptureError.displayUnavailable
        }
        try Task.checkCancellation()

        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApplication = content.applications.filter { $0.processID == pid }
        let filter = SCContentFilter(display: display, excludingApplications: ownApplication, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = region.rect
        let pixelScale = CGFloat(filter.pointPixelScale)
        let pixelWidth = region.rect.width * pixelScale
        let pixelHeight = region.rect.height * pixelScale
        let scale = min(1, maxPixelSize / max(pixelWidth, pixelHeight))
        config.width = max(1, Int((pixelWidth * scale).rounded()))
        config.height = max(1, Int((pixelHeight * scale).rounded()))
        return (filter, config)
    }
}

extension NSScreen {
    var captureDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

final class AccessoryPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(frame: CGRect, level: NSWindow.Level, shadow: Bool) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isFloatingPanel = true
        hidesOnDeactivate = false
        self.level = level
        hasShadow = shadow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isRestorable = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape), let onEscape,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            onEscape()
            return
        }
        super.sendEvent(event)
    }
}

final class ScreenSelection {
    private var panels: [AccessoryPanel] = []
    private(set) var isDragging = false

    func show(
        onSelect: @escaping (CaptureRegion) -> Void,
        onCancel: @escaping () -> Void
    ) -> Bool {
        let pointer = NSEvent.mouseLocation
        var keyPanel: AccessoryPanel?
        for screen in NSScreen.screens {
            guard let displayID = screen.captureDisplayID else { continue }
            let panel = AccessoryPanel(frame: screen.frame, level: .popUpMenu, shadow: false)
            panel.onEscape = onCancel
            let surface = SelectionSurface(frame: CGRect(origin: .zero, size: screen.frame.size))
            surface.onStart = { [weak self] in self?.isDragging = true }
            surface.onFinish = { rect in onSelect(CaptureRegion(displayID: displayID, rect: rect)) }
            panel.contentView = surface
            panels.append(panel)
            if screen.frame.contains(pointer) { keyPanel = panel }
        }
        for panel in panels { panel.orderFrontRegardless() }
        (keyPanel ?? panels.first)?.makeKey()
        return !panels.isEmpty
    }

    func dismiss() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        isDragging = false
    }
}

private final class SelectionSurface: NSView {
    private var start: CGPoint?
    private var selection = CGRect.null
    var onStart: (() -> Void)?
    var onFinish: ((CGRect) -> Void)?

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        start = point(for: event)
        onStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        updateSelection(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        updateSelection(with: event)
        guard let start else { return }
        onFinish?(selection.isNull ? CGRect(origin: start, size: .zero) : selection)
        self.start = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let mask = NSBezierPath(rect: bounds)
        if !selection.isEmpty { mask.appendRect(selection) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.24).setFill()
        mask.fill()
        if !selection.isEmpty {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let outline = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    private func updateSelection(with event: NSEvent) {
        guard let start else { return }
        let end = point(for: event)
        selection = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(start.x - end.x),
            height: abs(start.y - end.y)
        ).integral.intersection(bounds)
    }

    private func point(for event: NSEvent) -> CGPoint {
        let location = convert(event.locationInWindow, from: nil)
        return CGPoint(
            x: min(max(location.x, bounds.minX), bounds.maxX),
            y: min(max(location.y, bounds.minY), bounds.maxY)
        )
    }
}
