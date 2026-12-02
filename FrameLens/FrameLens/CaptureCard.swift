import AppKit
import AVFoundation
import AVKit
import Observation
import QuartzCore
import SwiftUI

private let cardRadius: CGFloat = 16
private let captureCardWidth: CGFloat = 374
private let noteHeight: CGFloat = 56
private let glassControlHeight: CGFloat = 26
private let screenshotViewerPadding: CGFloat = 14
private let screenshotViewerSpacing: CGFloat = 10

struct CaptureChatRoute {
    let provider: AgentProvider
    let revision: UInt
    let agent: any ScreenshotAgent
}

@Observable
final class CaptureCardState {
    enum Recovery {
        case retry(ScreenshotAction)
        case connect
        case reselect
        case reselectRecording
        case reattach
        case permission
    }

    struct Issue {
        let message: String
        var recovery: Recovery? = nil
    }

    enum Phase {
        case capturing
        case ready
        case working(ScreenshotAction, UUID, AgentProvider)
        case result
        case failure(String, Recovery)
    }

    let region: CaptureRegion
    let captureID = UUID()
    let recording: RecordedClip?
    let player: AVPlayer?
    private(set) var image: CapturedImage?
    var phase: Phase = .capturing
    var note = ""
    var turns: [ChatTurn] = []
    var followUp = ""
    private(set) var attachment: CapturedImage?
    var chatIssue: Issue?
    var openingCodex = false
    var removingSelections = false
    var preparingRecordingFrames = false
    @ObservationIgnored private(set) var nextSelectionNumber = 1
    @ObservationIgnored var route: CaptureChatRoute?
    @ObservationIgnored var codexThreadID: String?
    @ObservationIgnored var importedThreadID: String?

    var panelSize: CGSize {
        if recording != nil { return CGSize(width: 580, height: turns.isEmpty ? 420 : 604) }
        if !turns.isEmpty { return CGSize(width: 440, height: 476) }
        let height: CGFloat = switch phase {
        case .capturing, .working: 62
        case .ready, .result: image == nil ? 158 : 224
        case .failure: 132
        }
        return CGSize(width: captureCardWidth, height: height + (chatIssue == nil ? 0 : 54))
    }

    var hasMedia: Bool { image != nil || recording != nil }

    var chatControlsDisabled: Bool {
        if case .working = phase { return true }
        return openingCodex || removingSelections
    }

    init(region: CaptureRegion, recording: RecordedClip? = nil) {
        self.region = region
        self.recording = recording
        player = recording.map { AVPlayer(url: $0.url) }
    }

    func setDraftScreenshot(_ screenshot: CapturedImage?, isFollowUp: Bool = false) {
        if let number = screenshot?.selections.last?.number {
            nextSelectionNumber = max(nextSelectionNumber, number + 1)
        }
        if isFollowUp {
            attachment = screenshot
        } else {
            image = screenshot
        }
    }
}

final class CaptureCardWindow: NSObject, NSWindowDelegate {
    private enum Side: Equatable {
        case right, left, below, above
    }

    private let panel: AccessoryPanel
    private let card: CaptureCardState
    private let onBackgroundEscape: (Bool) -> Bool
    private var screenshotPanel: AccessoryPanel?
    private var side: Side?
    private var suspended = false
    private weak var suspendedEditor: NoteTextView?

    init(
        card: CaptureCardState,
        view: CaptureCardView,
        onClose: @escaping () -> Void,
        onBackgroundEscape: @escaping (Bool) -> Bool
    ) {
        self.card = card
        self.onBackgroundEscape = onBackgroundEscape
        panel = AccessoryPanel(
            frame: CGRect(origin: .zero, size: card.panelSize),
            level: .floating,
            shadow: true
        )
        super.init()
        panel.delegate = self
        panel.onEscape = { [weak self] in
            if let self {
                if self.closeScreenshotPreview() { return }
                if let editor = self.panel.firstResponder as? NoteTextView, editor.mentions?.dismiss() == true { return }
            }
            onClose()
        }
        panel.appearance = NSAppearance(named: .darkAqua)

        let material = NSVisualEffectView()
        material.material = .hudWindow
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = cardRadius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true

        let hosting = ClickableHostingView(rootView: view.frameLensLocale())
        hosting.sizingOptions = []
        hosting.frame = material.bounds
        hosting.autoresizingMask = [.width, .height]
        material.addSubview(hosting)
        panel.contentView = material
    }

    func place() {
        guard !suspended else { return }
        let matchingScreen = NSScreen.screens.first { $0.captureDisplayID == card.region.displayID }
        let pointer = NSEvent.mouseLocation
        guard let screen = matchingScreen ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) })
            ?? NSScreen.screens.first else {
            dismiss()
            return
        }
        let anchor = matchingScreen == nil ? CGRect(origin: pointer, size: .zero) : card.region.windowRect(in: screen.frame)
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let size = card.panelSize
        let width = min(size.width, available.width)
        let height = min(size.height, available.height)
        let gap: CGFloat = 10
        let topAlignedY = anchor.maxY - height
        let candidates: [(side: Side, origin: CGPoint)] = [
            (.right, CGPoint(x: anchor.maxX + gap, y: topAlignedY)),
            (.left, CGPoint(x: anchor.minX - width - gap, y: topAlignedY)),
            (.below, CGPoint(x: anchor.minX, y: anchor.minY - height - gap)),
            (.above, CGPoint(x: anchor.minX, y: anchor.maxY + gap)),
        ]
        let fitting = candidates.filter { candidate in
            switch candidate.side {
            case .right: candidate.origin.x + width <= available.maxX
            case .left: candidate.origin.x >= available.minX
            case .below: candidate.origin.y >= available.minY
            case .above: candidate.origin.y + height <= available.maxY
            }
        }
        let placement = fitting.first(where: { $0.side == side }) ?? fitting.first
        side = placement?.side
        let origin = placement?.origin ?? CGPoint(x: available.maxX - width, y: topAlignedY)

        panel.setFrame(
            CGRect(
                x: min(max(origin.x, available.minX), available.maxX - width),
                y: min(max(origin.y, available.minY), available.maxY - height),
                width: width,
                height: height
            ),
            display: true
        )
        panel.invalidateShadow()
        if !panel.isVisible {
            panel.orderFrontRegardless()
            if !panel.isKeyWindow, !onBackgroundEscape(true) {
                panel.makeKey()
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        _ = onBackgroundEscape(false)
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible, !suspended { _ = onBackgroundEscape(true) }
    }

    func showScreenshotPreview(_ image: NSImage) {
        guard panel.isVisible, !suspended, let screen = panel.screen ?? NSScreen.main,
              image.size.width > 0, image.size.height > 0 else { return }
        let available = screen.visibleFrame.insetBy(dx: 28, dy: 28)
        let horizontalPadding = screenshotViewerPadding * 2
        let verticalPadding = horizontalPadding + glassControlHeight + screenshotViewerSpacing
        guard available.width > horizontalPadding, available.height > verticalPadding else { return }
        let scale = min(
            2,
            (available.width - horizontalPadding) / image.size.width,
            (available.height - verticalPadding) / image.size.height
        )
        let width = min(available.width, max(260, ceil(image.size.width * scale + horizontalPadding)))
        let height = min(available.height, max(160, ceil(image.size.height * scale + verticalPadding)))
        let frame = CGRect(x: available.midX - width / 2, y: available.midY - height / 2, width: width, height: height)

        screenshotPanel?.orderOut(nil)
        let preview = AccessoryPanel(frame: frame, level: panel.level, shadow: true)
        let close: () -> Void = { [weak self] in _ = self?.closeScreenshotPreview() }
        preview.appearance = panel.appearance
        preview.delegate = self
        preview.onEscape = close
        let hosting = ClickableHostingView(rootView: CaptureScreenshotViewer(image: image, onClose: close).frameLensLocale())
        hosting.sizingOptions = []
        preview.contentView = hosting
        screenshotPanel = preview
        preview.orderFrontRegardless()
        preview.makeKey()
    }

    @discardableResult
    func closeScreenshotPreview() -> Bool {
        guard let screenshotPanel else { return false }
        let restoreKey = screenshotPanel.isKeyWindow && panel.isVisible && !suspended
        self.screenshotPanel = nil
        screenshotPanel.orderOut(nil)
        if restoreKey { panel.makeKey() }
        return true
    }

    func dismiss() {
        card.player?.pause()
        panel.orderOut(nil)
        closeScreenshotPreview()
        _ = onBackgroundEscape(false)
    }

    func suspendForSelection() {
        suspended = true
        if panel.isKeyWindow, let editor = panel.firstResponder as? NoteTextView {
            editor.unmarkText()
            suspendedEditor = editor
        }
        dismiss()
    }

    func commitDraft(isFollowUp: Bool) -> String? {
        guard let editor = panel.firstResponder as? NoteTextView, editor.isFollowUp == isFollowUp else { return nil }
        editor.unmarkText()
        return editor.string
    }

    func restoreAfterSelection() {
        suspended = false
        place()
        if let editor = suspendedEditor, editor.window === panel, panel.isVisible {
            panel.makeKey()
            panel.makeFirstResponder(editor)
        }
        suspendedEditor = nil
    }
}

private final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct CaptureCardView: View {
    @Bindable var card: CaptureCardState
    let onRun: (ScreenshotAction) -> Void
    let onClose: () -> Void
    let onCancel: (UUID) -> Void
    let onAttach: () -> Void
    let onRemoveSelections: (Set<Int>, Bool) -> Void
    let onPreviewScreenshot: (NSImage) -> Void
    let onOpenCodex: () -> Void
    let pendingHistoryWrite: (UUID) -> Bool
    let onRetryHistory: () -> Void
    let onEdit: () -> Void
    let onConnect: () -> Void
    let onReselect: () -> Void
    let onReselectRecording: () -> Void
    let onPermission: () -> Void

    var body: some View {
        content
            .padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(white: 0.035).opacity(0.91),
                            Color(white: 0.17).opacity(0.86),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if let glowStyle {
                        CaptureGlow(style: glowStyle)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    private var glowStyle: CaptureGlow.Style? {
        switch card.phase {
        case .capturing, .ready: .ready
        case .working: .working
        case .result: .result
        case .failure: nil
        }
    }

    @ViewBuilder
    private var content: some View {
        if let player = card.player {
            recordingConversation(player)
        } else if !card.turns.isEmpty {
            conversation
        } else {
            switch card.phase {
            case .capturing:
                header(L10n.captureInProgress) {}
            case .ready:
                composer
            case .working(let action, let requestID, let agent):
                VStack(alignment: .leading, spacing: 8) {
                    header(action.workingTitle(agent: agent)) {
                        actionButton(L10n.cancel) { onCancel(requestID) }
                    }
                    notice
                }
            case .result:
                conversation
            case .failure(let message, let recovery):
                VStack(alignment: .leading, spacing: 8) {
                    header(message) {}
                    HStack(spacing: 8) {
                        recoveryButton(for: recovery)
                        if card.image != nil {
                            actionButton(L10n.captureEditNote, action: onEdit)
                        }
                    }
                    notice
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            header(L10n.captureNoteTitle) {}
            editor(
                $card.note, hint: L10n.captureNoteHint, label: L10n.captureNoteAccessibility,
                editable: !card.chatControlsDisabled
            )
            notice

            HStack(spacing: 8) {
                if card.image == nil {
                    actionButton(L10n.chatAttachScreenshot, action: onReselect)
                        .disabled(card.chatControlsDisabled)
                }
                Spacer()
                actionButton(ScreenshotAction.translate.title) {
                    onRun(.translate)
                }
                .disabled(card.image == nil || card.chatControlsDisabled)
                actionButton(L10n.chatSend, emphasized: true) {
                    onRun(.analyze)
                }
                .disabled(card.image == nil || card.chatControlsDisabled)
            }
        }
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 9) {
            header(card.turns.first?.input.action.resultTitle ?? L10n.chatTitle) {
                conversationActions
            }
            exchanges.frame(maxHeight: .infinity)
            requestProgress
            notice
            followUpComposer
        }
    }

    private func recordingConversation(_ player: AVPlayer) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            header(card.turns.isEmpty ? L10n.recordingPreview : L10n.recordingAnalysis) {
                conversationActions
            }
            RecordingPlayback(player: player, label: L10n.recordingPreview)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 68, maxHeight: .infinity)
                .background(.black, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            if !card.turns.isEmpty {
                exchanges.frame(minHeight: 64, idealHeight: 150, maxHeight: 164)
            }
            requestProgress
            notice
            if card.turns.isEmpty {
                editor(
                    $card.note, hint: L10n.recordingQuestion, label: L10n.recordingQuestion,
                    editable: !card.chatControlsDisabled
                )
                HStack {
                    Spacer(minLength: 0)
                    let title = retryingAction == .analyzeRecording ? L10n.retry : L10n.chatSend
                    actionButton(title, emphasized: true) { onRun(.analyzeRecording) }
                        .disabled(card.chatControlsDisabled)
                }
            } else {
                followUpComposer
            }
        }
    }

    @ViewBuilder
    private var conversationActions: some View {
        if let answer = card.turns.last?.answer {
            CopyResultButton(text: answer)
                .buttonStyle(CaptureGlassButtonStyle())
            actionButton(card.openingCodex ? L10n.chatOpeningCodex : L10n.chatOpenCodex, action: onOpenCodex)
                .disabled(card.chatControlsDisabled)
        }
    }

    private var exchanges: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(card.turns) { turn in
                        CaptureChatExchange(
                            turn: turn, savePending: pendingHistoryWrite(turn.id),
                            onRetryHistory: onRetryHistory, onPreviewScreenshot: onPreviewScreenshot
                        )
                        .id(turn.id)
                    }
                }
                .padding(10)
            }
            .onChange(of: card.turns.last?.id, initial: true) { _, latest in
                if let latest { proxy.scrollTo(latest, anchor: .top) }
            }
        }
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var requestProgress: some View {
        if case .working(let action, let id, let provider) = card.phase {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(card.preparingRecordingFrames ? L10n.recordingSampling : action.workingTitle(agent: provider))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                actionButton(L10n.cancel) { onCancel(id) }
            }
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let issue = card.chatIssue {
            HStack(spacing: 8) {
                Text(issue.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .help(Text(issue.message))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let recovery = issue.recovery, retryingAction != .followUp, retryingAction != .analyzeRecording {
                    recoveryButton(for: recovery)
                }
            }
        }
    }

    private var retryingAction: ScreenshotAction? {
        if case .retry(let action)? = card.chatIssue?.recovery { return action }
        return nil
    }

    private var followUpComposer: some View {
        VStack(alignment: .leading, spacing: 7) {
            editor(
                $card.followUp, hint: L10n.chatInputHint, label: L10n.chatInputHint,
                editable: !card.chatControlsDisabled, isFollowUp: true
            )
            HStack(spacing: 8) {
                if card.attachment == nil {
                    actionButton(L10n.chatAttachScreenshot, action: onAttach)
                }
                Spacer(minLength: 0)
                actionButton(retryingAction == .followUp ? L10n.retry : L10n.chatSend, emphasized: true) { onRun(.followUp) }
                    .disabled(card.attachment == nil && card.followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(card.chatControlsDisabled)
        }
    }

    private func editor(
        _ text: Binding<String>, hint: String, label: String, editable: Bool = true, isFollowUp: Bool = false
    ) -> some View {
        let capture = isFollowUp ? card.attachment : card.image
        let selections = capture?.selections ?? []
        let references = NumberedSelection.referenceIndex(for: card.turns.flatMap { $0.input.selections } + selections)
        let onRemoveAllSelections: (() -> Void)? = isFollowUp
            ? { onRemoveSelections(Set(selections.map(\.number)), true) }
            : nil
        return CaptureMessageEditor(
            text: text, hint: hint, label: label, editable: editable, isFollowUp: isFollowUp,
            selections: selections, references: references, onPreviewScreenshot: onPreviewScreenshot,
            onAddSelection: isFollowUp ? onAttach : onReselect,
            onRemoveSelection: { onRemoveSelections([$0], isFollowUp) }, onRemoveAllSelections: onRemoveAllSelections
        )
    }

    private func header<Actions: View>(
        _ title: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.headline)
                .frame(minHeight: glassControlHeight, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                actions()
                CaptureCloseButton(action: onClose)
            }
            .frame(height: glassControlHeight)
        }
    }

    private func actionButton(_ title: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(CaptureGlassButtonStyle(emphasized: emphasized))
    }

    @ViewBuilder
    private func recoveryButton(for recovery: CaptureCardState.Recovery) -> some View {
        switch recovery {
        case .retry(let action):
            actionButton(L10n.retry) { onRun(action) }
        case .connect:
            actionButton(L10n.agentOpenSettings, action: onConnect)
        case .reselect:
            actionButton(L10n.captureAgain, action: onReselect)
        case .reselectRecording:
            actionButton(L10n.recordingRegion, action: onReselectRecording)
        case .reattach:
            actionButton(L10n.captureAgain, action: onAttach)
        case .permission:
            actionButton(L10n.capturePermission, action: onPermission)
        }
    }
}

private struct RecordingPlayback: NSViewRepresentable {
    let player: AVPlayer
    let label: String

    func makeNSView(context: Context) -> AVPlayerView {
        let view = ClickablePlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsSharingServiceButton = false
        view.setAccessibilityLabel(label)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        view.setAccessibilityLabel(label)
    }
}

private final class ClickablePlayerView: AVPlayerView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct CaptureChatExchange: View {
    let turn: ChatTurn
    let savePending: Bool
    let onRetryHistory: () -> Void
    let onPreviewScreenshot: (NSImage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Spacer(minLength: 32)
                VStack(alignment: .trailing, spacing: 6) {
                    if let png = turn.input.png {
                        CaptureScreenshotPreview(png: png, width: 180, height: 88, onOpen: onPreviewScreenshot)
                    }
                    if !turn.input.selections.isEmpty {
                        NumberedSelectionRow(selections: turn.input.selections, action: .preview(onPreviewScreenshot))
                    }
                    Text(turn.input.transcriptText)
                        .font(.subheadline)
                        .textSelection(.enabled)
                }
                .padding(8)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            }
            Text(turn.answer)
                .font(.body)
                .lineSpacing(3)
                .textSelection(.enabled)
            if savePending {
                HStack(spacing: 8) {
                    Text(L10n.captureResultSaveFailed)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(L10n.retry, action: onRetryHistory)
                        .buttonStyle(CaptureGlassButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CaptureScreenshotPreview: View {
    let png: Data
    let width: CGFloat
    let height: CGFloat
    let onOpen: (NSImage) -> Void

    var body: some View {
        if let image = NSImage(data: png) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: width, maxHeight: height)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onOpen(image) }
                .help(Text(L10n.captureScreenshotPreviewHelp))
                .accessibilityLabel(Text(L10n.historyScreenshot))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen(image) }
        }
    }
}

private struct CaptureScreenshotViewer: View {
    let image: NSImage
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: screenshotViewerSpacing) {
            HStack {
                Text(L10n.historyScreenshotHeading)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                CaptureCloseButton(action: onClose)
            }
            .frame(height: glassControlHeight)

            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .background { transparencyGrid }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text(L10n.historyScreenshot))
        }
        .padding(screenshotViewerPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
    }

    private var transparencyGrid: some View {
        Canvas(opaque: true) { context, size in
            let tile: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.16)))
            var squares = Path()
            let rows = Int(ceil(size.height / tile))
            let columns = Int(ceil(size.width / tile))
            for row in 0..<rows {
                for column in stride(from: row % 2, to: columns, by: 2) {
                    squares.addRect(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
                }
            }
            context.fill(squares, with: .color(Color(white: 0.22)))
        }
        .accessibilityHidden(true)
    }
}

private struct CaptureCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CaptureCloseMark()
                .stroke(.white.opacity(0.88), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                .frame(width: 8, height: 8)
        }
        .buttonStyle(CaptureGlassButtonStyle(compact: true))
        .help(Text(L10n.captureCloseHelp))
        .accessibilityLabel(Text(L10n.captureClose))
    }
}

struct CaptureGlassButtonStyle: ButtonStyle {
    var emphasized = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, isPressed: configuration.isPressed, emphasized: emphasized, compact: compact)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let emphasized: Bool
        let compact: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = Capsule()
            let hover = isHovered ? 0.06 : 0
            let press = isPressed ? 0.06 : 0
            let fill = (emphasized ? 0.14 : 0.08) + hover + press

            label
                .font(.system(size: 13, weight: emphasized ? .semibold : .medium))
                .foregroundStyle(.white.opacity(0.94))
                .padding(.horizontal, compact ? 0 : 12)
                .frame(minWidth: glassControlHeight, minHeight: glassControlHeight)
                .background {
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(fill), .white.opacity(fill * 0.34)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.25 + hover + press), .white.opacity(0.09 + hover)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: fill)
        }
    }
}

private struct CaptureCloseMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

private struct CaptureGlow: View {
    enum Style: Equatable {
        case ready
        case working
        case result
    }

    let style: Style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion || style == .result {
            rim(angle: .degrees(28))
                .opacity(style == .result ? 0.36 : 1)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let duration: TimeInterval = style == .working ? 4.2 : 9
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration)
                rim(angle: .degrees(cycle * 360 / duration))
            }
        }
    }

    private func rim(angle: Angle) -> some View {
        let isWorking = style == .working
        let shape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        let inset = shape.inset(by: 1)
        let reflectedLight = AngularGradient(
            gradient: Gradient(colors: [
                .white.opacity(0.22),
                .white.opacity(0.68),
                .white.opacity(0.13),
                .white.opacity(0.26),
                .white.opacity(0.48),
                .white.opacity(0.11),
                .white.opacity(0.22),
            ]),
            center: .center,
            angle: angle
        )
        let highlights = AngularGradient(
            gradient: Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.12),
                .init(color: .white, location: 0.21),
                .init(color: .clear, location: 0.32),
                .init(color: .clear, location: 0.61),
                .init(color: .white.opacity(0.75), location: 0.71),
                .init(color: .clear, location: 0.81),
                .init(color: .clear, location: 1),
            ]),
            center: .center,
            angle: .degrees(angle.degrees + 24)
        )
        return ZStack {
            inset.strokeBorder(reflectedLight, lineWidth: 18)
                .blur(radius: 11)
                .opacity(isWorking ? 0.78 : 0.48)
            inset.strokeBorder(reflectedLight, lineWidth: 5)
                .blur(radius: 3)
                .opacity(isWorking ? 0.92 : 0.72)
            inset.strokeBorder(reflectedLight, lineWidth: isWorking ? 2.4 : 1.8)
            inset.strokeBorder(highlights, lineWidth: isWorking ? 1.9 : 1.4)
                .opacity(isWorking ? 0.95 : 0.7)
        }
        .clipShape(shape)
    }
}

private struct CaptureMessageEditor: View {
    @Binding var text: String
    let hint: String
    let label: String
    let editable: Bool
    let isFollowUp: Bool
    let selections: [NumberedSelection]
    let references: [Int: NumberedSelection]
    let onPreviewScreenshot: (NSImage) -> Void
    let onAddSelection: () -> Void
    let onRemoveSelection: (Int) -> Void
    let onRemoveAllSelections: (() -> Void)?
    @State private var mentions = CaptureNoteMentions()

    var body: some View {
        let choices = editable && !text.isEmpty ? mentions.query?.choices(in: references) ?? [] : []
        VStack(alignment: .leading, spacing: 7) {
            if !choices.isEmpty || !selections.isEmpty {
                HStack(spacing: 8) {
                    if !choices.isEmpty {
                        NumberedSelectionRow(selections: choices, action: .choose { _ = mentions.choose($0) })
                    } else {
                        NumberedSelectionRow(
                            selections: selections, action: .preview(onPreviewScreenshot),
                            onRemove: editable ? onRemoveSelection : nil
                        )
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(Text(isFollowUp ? L10n.chatAttachment : L10n.captureSelectionPreview))
                    }
                    if !selections.isEmpty {
                        VStack(alignment: .trailing, spacing: 5) {
                            Button(L10n.captureAddSelection, action: onAddSelection)
                            if let onRemoveAllSelections {
                                Button(L10n.chatRemoveScreenshot, action: onRemoveAllSelections)
                            }
                        }
                        .buttonStyle(CaptureGlassButtonStyle())
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(!editable)
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(.top, 7)
                        .padding(.horizontal, 9)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                CaptureNoteEditor(
                    text: $text, label: label, editable: editable, isFollowUp: isFollowUp,
                    mentions: mentions, references: references
                )
            }
            .frame(height: noteHeight)
            .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

@Observable
private final class CaptureNoteMentions {
    private(set) var query: SelectionMentionQuery?
    @ObservationIgnored weak var editor: NoteTextView?
    @ObservationIgnored var references: [Int: NumberedSelection] = [:]
    @ObservationIgnored private var dismissedQuery: SelectionMentionQuery?

    func update(from editor: NoteTextView) {
        let active = editor.isEditable && !editor.hasMarkedText()
            ? SelectionMentionQuery(text: editor.string, selection: editor.selectedRange())
            : nil
        if active != dismissedQuery { dismissedQuery = nil }
        query = active == dismissedQuery ? nil : active
    }

    func dismiss() -> Bool {
        guard let query, let editor, editor.isEditable,
              SelectionMentionQuery(text: editor.string, selection: editor.selectedRange()) == query,
              !query.choices(in: references).isEmpty else { return false }
        dismissedQuery = query
        self.query = nil
        return true
    }

    func chooseFirst() -> Bool {
        guard let first = query?.choices(in: references).first else { return false }
        return choose(first.number)
    }

    @discardableResult
    func choose(_ number: Int) -> Bool {
        guard references[number] != nil, let query, let editor, editor.isEditable, !editor.hasMarkedText(),
              SelectionMentionQuery(text: editor.string, selection: editor.selectedRange()) == query,
              let edit = query.edit(for: number, in: editor.string), let storage = editor.textStorage else { return false }
        editor.window?.makeKey()
        editor.window?.makeFirstResponder(editor)
        guard editor.shouldChangeText(in: query.range, replacementString: edit.replacement) else { return false }
        storage.replaceCharacters(in: query.range, with: edit.replacement)
        editor.setSelectedRange(edit.caret)
        dismissedQuery = SelectionMentionQuery(text: editor.string, selection: edit.caret)
        self.query = nil
        editor.didChangeText()
        return true
    }
}

private struct CaptureNoteEditor: NSViewRepresentable {
    @Binding var text: String
    let label: String
    let editable: Bool
    let isFollowUp: Bool
    let mentions: CaptureNoteMentions
    let references: [Int: NumberedSelection]

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: captureCardWidth - 26, height: noteHeight))
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let editor = NoteTextView(frame: CGRect(origin: .zero, size: scroll.contentSize))
        editor.isFollowUp = isFollowUp
        editor.isEditable = editable
        editor.mentions = mentions
        mentions.editor = editor
        editor.minSize = CGSize(width: 0, height: noteHeight)
        editor.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = CGSize(width: 9, height: 7)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.selectedTextAttributes = [
            .backgroundColor: NSColor(white: 0.32, alpha: 1),
            .foregroundColor: NSColor.white,
        ]
        editor.setAccessibilityLabel(label)
        editor.string = text
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.text = $text
        mentions.references = references
        if let editor = view.documentView as? NSTextView {
            editor.setAccessibilityLabel(label)
            if editor.isEditable != editable { editor.isEditable = editable }
            if editor.string != text, !editor.hasMarkedText() {
                context.coordinator.applyingExternalText = true
                editor.string = text
                context.coordinator.applyingExternalText = false
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var applyingExternalText = false

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard !applyingExternalText, let editor = notification.object as? NoteTextView else { return }
            text.wrappedValue = editor.string
            editor.mentions?.update(from: editor)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !applyingExternalText, let editor = notification.object as? NoteTextView else { return }
            editor.mentions?.update(from: editor)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertTab(_:)), !textView.hasMarkedText(),
                  let editor = textView as? NoteTextView else { return false }
            return editor.mentions?.chooseFirst() == true
        }
    }
}

private final class NoteTextView: NSTextView {
    var isFollowUp = false
    weak var mentions: CaptureNoteMentions?

    override var needsPanelToBecomeKey: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let window, !window.isKeyWindow { window.makeKey() }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "v" where isEditable: pasteAsPlainText(nil)
        case "x" where isEditable: cut(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

struct CopyResultButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? L10n.copied : L10n.copy) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
        }
        .onChange(of: text) { _, _ in copied = false }
    }
}
