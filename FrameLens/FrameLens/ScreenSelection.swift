import AppKit
import Carbon
import CoreGraphics
import CoreText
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

nonisolated struct CaptureLasso: @unchecked Sendable {
    let region: CaptureRegion
    let desktopRect: CGRect
    // The capture actor only receives an immutable copy of the finished outline.
    private let outline: CGPath

    init?(displayID: CGDirectDisplayID, displayFrame: CGRect, enclosedArea: CGPath) {
        let displayBounds = CGRect(origin: .zero, size: displayFrame.size)
        let clippedArea = enclosedArea.intersection(CGPath(rect: displayBounds, transform: nil))
        let rect = clippedArea.boundingBoxOfPath.integral.intersection(displayBounds)
        guard !rect.isEmpty, let outline = clippedArea.copy() else { return nil }

        let region = CaptureRegion(displayID: displayID, rect: rect)
        self.region = region
        desktopRect = region.windowRect(in: displayFrame)
        self.outline = outline
    }

    func path(in imageRect: CGRect) -> CGPath? {
        let source = region.rect
        let scaleX = imageRect.width / source.width
        let scaleY = imageRect.height / source.height
        var transform = CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: -scaleY,
            tx: imageRect.minX - source.minX * scaleX,
            ty: imageRect.maxY + source.minY * scaleY
        )
        return outline.copy(using: &transform)
    }
}

nonisolated struct CapturedImage: Sendable {
    fileprivate nonisolated struct Placement: Sendable {
        let selection: NumberedSelection
        let desktopRect: CGRect
        let pixelWidth: Int
    }

    let png: Data
    let width: Int
    let height: Int
    fileprivate let content: CGImage
    fileprivate let desktopRect: CGRect
    fileprivate let placements: [Placement]

    var selections: [NumberedSelection] { placements.map(\.selection) }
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
    private let maxImagePixelSize: CGFloat = 4_096

    func image(in lasso: CaptureLasso, addingTo previous: CapturedImage?, number: Int) async throws -> CapturedImage {
        let (filter, config) = try await Self.configuration(for: lasso.region, maxPixelSize: maxImagePixelSize)
        config.showsCursor = false

        let screenshot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        let desktopRect = previous?.desktopRect.union(lasso.desktopRect) ?? lasso.desktopRect
        let content = try composite(screenshot, in: lasso, over: previous, within: desktopRect)
        let selection = if previous == nil {
            content
        } else {
            try composite(screenshot, in: lasso, over: nil, within: lasso.desktopRect)
        }
        let placement = CapturedImage.Placement(
            selection: NumberedSelection(number: number, png: try encodePNG(selection)),
            desktopRect: lasso.desktopRect, pixelWidth: selection.width
        )
        return try numberedCapture(content, placements: (previous?.placements ?? []) + [placement], within: desktopRect)
    }

    func removingSelections(_ numbers: Set<Int>, from image: CapturedImage) throws -> CapturedImage? {
        let remaining = image.placements.filter { !numbers.contains($0.selection.number) }
        guard remaining.count != image.placements.count else { return image }
        guard !remaining.isEmpty else { return nil }

        let desktopRect = remaining.reduce(CGRect.null) { $0.union($1.desktopRect) }
        let scale = remaining.reduce(CGFloat.zero) { max($0, CGFloat($1.pixelWidth) / $1.desktopRect.width) }
        let (context, transform) = try captureCanvas(for: desktopRect, preferredScale: scale)
        for placement in remaining {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(placement.selection.png as CFData, nil),
                  let crop = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ScreenCaptureError.encodingFailed
            }
            context.draw(crop, in: placement.desktopRect.applying(transform))
        }
        guard let content = context.makeImage() else { throw ScreenCaptureError.encodingFailed }
        return try numberedCapture(content, placements: remaining, within: desktopRect)
    }

    private func numberedCapture(
        _ content: CGImage, placements: [CapturedImage.Placement], within desktopRect: CGRect
    ) throws -> CapturedImage {
        let image = try imageWithSelectionNumbers(content, placements: placements, within: desktopRect)
        return CapturedImage(
            png: try encodePNG(image), width: image.width, height: image.height,
            content: content, desktopRect: desktopRect, placements: placements
        )
    }

    private func encodePNG(_ image: CGImage) throws -> Data {
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ) else {
            throw ScreenCaptureError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenCaptureError.encodingFailed }
        return data as Data
    }

    private func composite(
        _ screenshot: CGImage, in lasso: CaptureLasso, over previous: CapturedImage?, within desktopRect: CGRect
    ) throws -> CGImage {
        let screenshotScale = CGFloat(screenshot.width) / lasso.desktopRect.width
        let previousScale = previous.map { CGFloat($0.content.width) / $0.desktopRect.width } ?? 0
        let (context, transform) = try captureCanvas(for: desktopRect, preferredScale: max(screenshotScale, previousScale))

        if let previous {
            context.draw(previous.content, in: previous.desktopRect.applying(transform))
        }

        let screenshotRect = lasso.desktopRect.applying(transform)
        guard let outline = lasso.path(in: screenshotRect) else { throw ScreenCaptureError.encodingFailed }
        context.addPath(outline)
        context.clip(using: .evenOdd)
        context.draw(screenshot, in: screenshotRect)
        guard let image = context.makeImage() else { throw ScreenCaptureError.encodingFailed }
        return image
    }

    private func imageWithSelectionNumbers(
        _ content: CGImage, placements: [CapturedImage.Placement], within desktopRect: CGRect
    ) throws -> CGImage {
        let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(content.width), height: CGFloat(content.height))
        let transform = pixelTransform(for: desktopRect, width: content.width, height: content.height)
        let regions = placements.map { $0.desktopRect.applying(transform) }
        // Scale numbers with the image so they can still be read in smaller attachments.
        let badgeHeight = max(24, ceil(max(imageBounds.width, imageBounds.height) / 28))
        let gap = max(4, ceil(badgeHeight * 0.18))
        let fontSize = badgeHeight * 0.62
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]

        var occupied = regions
        var canvas = imageBounds
        var badges: [(frame: CGRect, line: CTLine, glyphBounds: CGRect)] = []
        for (region, placement) in zip(regions, placements) {
            try Task.checkCancellation()
            let text = NSAttributedString(string: String(placement.selection.number), attributes: attributes)
            let line = CTLineCreateWithAttributedString(text as CFAttributedString)
            let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let size = CGSize(width: max(badgeHeight, ceil(glyphBounds.width + badgeHeight * 0.55)), height: badgeHeight)
            let frame = numberFrame(near: region, size: size, gap: gap, occupied: occupied, canvas: canvas)
            occupied.append(frame)
            canvas = canvas.union(frame)
            badges.append((frame, line, glyphBounds))
        }

        let bounds = canvas.insetBy(dx: -gap, dy: -gap).integral
        let scale = min(1, maxImagePixelSize / max(bounds.width, bounds.height))
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        let context = try bitmapContext(width: width, height: height)
        context.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.draw(content, in: imageBounds)

        for badge in badges {
            let corner = badge.frame.height / 2
            context.addPath(CGPath(roundedRect: badge.frame, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            context.saveGState()
            context.textMatrix = .identity
            context.textPosition = CGPoint(
                x: badge.frame.midX - badge.glyphBounds.midX,
                y: badge.frame.midY - badge.glyphBounds.midY
            )
            CTLineDraw(badge.line, context)
            context.restoreGState()
        }
        guard let image = context.makeImage() else { throw ScreenCaptureError.encodingFailed }
        return image
    }

    private func numberFrame(
        near region: CGRect, size: CGSize, gap: CGFloat, occupied: [CGRect], canvas: CGRect
    ) -> CGRect {
        func frame(x: CGFloat, y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let top = region.maxY + gap
        let bottom = region.minY - size.height - gap
        let left = region.minX - size.width - gap
        let right = region.maxX + gap
        let trailing = region.maxX - size.width
        let upper = region.maxY - size.height
        let candidates = [
            frame(x: region.minX, y: top), frame(x: trailing, y: top),
            frame(x: right, y: upper), frame(x: left, y: upper),
            frame(x: region.minX, y: bottom), frame(x: trailing, y: bottom),
            frame(x: right, y: region.minY), frame(x: left, y: region.minY),
        ]
        return candidates.first { candidate in
            let clearance = candidate.insetBy(dx: -gap / 2, dy: -gap / 2)
            return !occupied.contains { clearance.intersects($0) }
        } ?? frame(x: region.minX, y: canvas.maxY + gap)
    }

    private func pixelTransform(for desktopRect: CGRect, width: Int, height: Int) -> CGAffineTransform {
        let scaleX = CGFloat(width) / desktopRect.width
        let scaleY = CGFloat(height) / desktopRect.height
        return CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: scaleY,
            tx: -desktopRect.minX * scaleX, ty: -desktopRect.minY * scaleY
        )
    }

    private func captureCanvas(for desktopRect: CGRect, preferredScale: CGFloat) throws -> (CGContext, CGAffineTransform) {
        let scale = min(preferredScale, maxImagePixelSize / max(desktopRect.width, desktopRect.height))
        let width = max(1, Int((desktopRect.width * scale).rounded()))
        let height = max(1, Int((desktopRect.height * scale).rounded()))
        return (
            try bitmapContext(width: width, height: height),
            pixelTransform(for: desktopRect, width: width, height: height)
        )
    }

    private func bitmapContext(width: Int, height: Int) throws -> CGContext {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ScreenCaptureError.encodingFailed }
        context.clear(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.interpolationQuality = .high
        return context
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
    enum Mode {
        case screenshot, recording
    }

    enum Result {
        case screenshot(CaptureLasso)
        case recording(CaptureRegion)
    }

    enum Cancellation: String {
        case escape
        case openStroke = "open_stroke"
    }

    let mode: Mode
    private var panels: [AccessoryPanel] = []
    private(set) var isDragging = false

    init(mode: Mode) {
        self.mode = mode
    }

    func show(
        onSelect: @escaping (Result) -> Void,
        onCancel: @escaping (Cancellation) -> Void
    ) -> Bool {
        let pointer = NSEvent.mouseLocation
        var keyPanel: AccessoryPanel?
        for screen in NSScreen.screens {
            guard let displayID = screen.captureDisplayID else { continue }
            let screenFrame = screen.frame
            let panel = AccessoryPanel(frame: screenFrame, level: .popUpMenu, shadow: false)
            panel.onEscape = { onCancel(.escape) }
            let surface = SelectionSurface(displayID: displayID, displayFrame: screenFrame, mode: mode)
            surface.onStart = { [weak self] in self?.isDragging = true }
            surface.onFinish = onSelect
            surface.onDiscard = { onCancel(.openStroke) }
            panel.contentView = surface
            panels.append(panel)
            if screenFrame.contains(pointer) { keyPanel = panel }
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
    private let displayID: CGDirectDisplayID
    private let displayFrame: CGRect
    private let mode: ScreenSelection.Mode
    private let penWidth: CGFloat = 4
    private var points: [CGPoint] = []
    var onStart: (() -> Void)?
    var onFinish: ((ScreenSelection.Result) -> Void)?
    var onDiscard: (() -> Void)?

    init(displayID: CGDirectDisplayID, displayFrame: CGRect, mode: ScreenSelection.Mode) {
        self.displayID = displayID
        self.displayFrame = displayFrame
        self.mode = mode
        super.init(frame: CGRect(origin: .zero, size: displayFrame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        points = [point(for: event)]
        onStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        updateSelection(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = points.first else { return }
        updateSelection(with: event)
        defer { points.removeAll() }
        switch mode {
        case .screenshot:
            guard let enclosedArea = enclosedArea(),
                  let lasso = CaptureLasso(displayID: displayID, displayFrame: displayFrame, enclosedArea: enclosedArea) else {
                onDiscard?()
                return
            }
            onFinish?(.screenshot(lasso))
        case .recording:
            let rect = recordingRect
            onFinish?(.recording(CaptureRegion(
                displayID: displayID, rect: rect.isEmpty ? CGRect(origin: start, size: .zero) : rect
            )))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let outline: CGPath?
        context.saveGState()
        defer { context.restoreGState() }
        context.beginPath()
        context.addRect(bounds)
        switch mode {
        case .screenshot:
            outline = strokePath
        case .recording:
            let rect = recordingRect
            outline = rect.isEmpty ? nil : CGPath(rect: rect, transform: nil)
            if let outline { context.addPath(outline) }
        }
        context.setFillColor(NSColor.black.withAlphaComponent(0.24).cgColor)
        context.fillPath(using: .evenOdd)
        guard let outline else { return }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch mode {
        case .screenshot:
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.82).cgColor)
            context.setLineWidth(penWidth)
            context.addPath(outline)
            context.strokePath()
            context.setStrokeColor(NSColor(white: 0.55, alpha: 1).cgColor)
            context.setLineWidth(penWidth - 1.25)
            context.addPath(outline)
            context.strokePath()
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.88).cgColor)
            context.setLineWidth(penWidth - 2.75)
        case .recording:
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            context.setLineWidth(1)
        }
        context.addPath(outline)
        context.strokePath()
    }

    private func updateSelection(with event: NSEvent) {
        guard let start = points.first else { return }
        let end = point(for: event)
        switch mode {
        case .screenshot:
            if points.last != end { points.append(end) }
        case .recording:
            points = [start, end]
        }
    }

    private var strokePath: CGPath? {
        guard points.count > 1 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }

    private func enclosedArea() -> CGPath? {
        guard let strokePath, let start = points.first, let end = points.last else { return nil }
        if let area = enclosedArea(inside: strokePath) { return area }

        let physicalSize = CGDisplayScreenSize(displayID)
        // The diagonal gives an approximate scale that also works for rotated displays.
        let physicalDiagonal = hypot(physicalSize.width, physicalSize.height)
        let pointDiagonal = hypot(displayFrame.width, displayFrame.height)
        let tolerance = physicalDiagonal.isFinite && physicalDiagonal > 0 ? 20 * pointDiagonal / physicalDiagonal : 80
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard dx * dx + dy * dy <= tolerance * tolerance else { return nil }

        let closedStroke = CGMutablePath()
        closedStroke.addPath(strokePath)
        closedStroke.closeSubpath()
        return enclosedArea(inside: closedStroke)
    }

    private func enclosedArea(inside stroke: CGPath) -> CGPath? {
        let ink = stroke.copy(strokingWithWidth: penWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let inkBounds = ink.boundingBoxOfPath
        guard !inkBounds.isEmpty else { return nil }

        // Padding leaves an exterior that can connect around every side of the stroke.
        let canvas = CGPath(rect: inkBounds.insetBy(dx: -penWidth, dy: -penWidth), transform: nil)
        let openSpaces = canvas.subtracting(ink)
        let enclosed = CGMutablePath()
        for space in openSpaces.componentsSeparated() where inkBounds.contains(space.boundingBoxOfPath) {
            enclosed.addPath(space)
        }
        return enclosed.isEmpty ? nil : enclosed
    }

    private var recordingRect: CGRect {
        guard let start = points.first, let end = points.last else { return .null }
        return CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(start.x - end.x),
            height: abs(start.y - end.y)
        ).integral.intersection(bounds)
    }

    private func point(for event: NSEvent) -> CGPoint {
        let location = convert(event.locationInWindow, from: nil)
        if mode == .screenshot { return location }
        return CGPoint(
            x: min(max(location.x, bounds.minX), bounds.maxX),
            y: min(max(location.y, bounds.minY), bounds.maxY)
        )
    }
}
