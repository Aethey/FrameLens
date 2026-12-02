import AppKit
import Carbon
import Observation
import SwiftUI

@Observable
final class FrameLensController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private enum CaptureDestination {
        case initial(CaptureCardState)
        case addition(CaptureCardState)
        case attachment(CaptureCardState)
        case replacement(CaptureCardState)

        var card: CaptureCardState {
            switch self {
            case .initial(let card), .addition(let card), .attachment(let card), .replacement(let card): card
            }
        }

        var recovery: CaptureCardState.Recovery {
            if case .attachment = self { return .reattach }
            return .reselect
        }
    }

    private struct CaptureWork {
        let id: UUID
        let destination: CaptureDestination
        let task: Task<Void, Never>
        let timeout: Task<Void, Never>
    }

    private struct RecordingWork {
        enum Phase {
            case starting, active, finishing
            case interrupted(String?)
        }

        let session: RegionRecording
        let task: Task<Void, Never>
        var timeout: Task<Void, Never>?
        var phase: Phase = .starting
        var highlight: RecordingHighlight? = nil
    }

    @ObservationIgnored private(set) lazy var agents = AgentSettings(log: log)
    private(set) var screenPermission = false
    private(set) var shortcut = CaptureShortcut(
        rawValue: UserDefaults.standard.string(forKey: "captureShortcut") ?? ""
    ) ?? .optionS
    private(set) var shortcutIssue: String?
    private(set) var historyStore: HistoryStore?
    private(set) var historyIssue: String?
    private(set) var historyExportIssue: String?
    private(set) var isExportingHistory = false
    var settingsPane: SettingsPane = .agent

    var historyStorageDirectory: URL { log.directory.deletingLastPathComponent() }

    @ObservationIgnored private let log = DebugLog()
    @ObservationIgnored private let hotkey = GlobalShortcut()
    @ObservationIgnored private let capture = ScreenCapture()
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var captureMenuItem: NSMenuItem?
    @ObservationIgnored private var recordingMenuItem: NSMenuItem?
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private var historyWindow: NSWindow?
    @ObservationIgnored private var selection: ScreenSelection?
    @ObservationIgnored private var selectionDestination: CaptureDestination?
    @ObservationIgnored private var card: CaptureCardState?
    @ObservationIgnored private var cardWindow: CaptureCardWindow?
    @ObservationIgnored private var captureWork: CaptureWork?
    @ObservationIgnored private var selectionRemovalTask: Task<Void, Never>?
    @ObservationIgnored private var recordingWork: RecordingWork?
    @ObservationIgnored private var recordingObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var requests: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var historyExportTask: Task<Void, Never>?
    @ObservationIgnored private var shortcutHeld = false
    @ObservationIgnored private var selectionUsesShortcut = false
    @ObservationIgnored private var requestedScreenPermission = false
    @ObservationIgnored private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.info("app.started", details: ProcessInfo.processInfo.operatingSystemVersionString)
        RecordedClip.removeAbandonedClips()
        prepareHistory()
        installMenu()
        observeRecordingInterruptions()
        hotkey.onEvent = { [weak self] pressed in self?.handleShortcut(pressed) }
        hotkey.onEscape = { [weak self] in
            guard let self else { return }
            if self.cardWindow?.closeScreenshotPreview() != true { self.dismissCard() }
        }
        setShortcut(shortcut)
        refreshScreenPermission()
        agents.onReady = { [weak self] in
            guard let self, let card = self.card, case .failure(_, .connect) = card.phase else { return }
            self.show(.ready, in: card)
        }
        agents.refresh()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !refreshScreenPermission() {
            interruptRecording(reason: "permission_revoked", message: L10n.recordingPermissionRequired)
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        stopSelection(reason: "displays_changed", message: L10n.captureDisplayChanged)
        if let captureWork {
            interruptCapture(captureWork, message: L10n.captureDisplayChanged, reason: "displays_changed")
        }
        interruptRecording(reason: "displays_changed", message: L10n.captureDisplayChanged)
        cardWindow?.place()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        let pending = Array(requests.values) + (agents.connectionTask.map { [$0] } ?? [])
            + (recordingWork.map { [$0.task] } ?? [])
            + (historyExportTask.map { [$0] } ?? [])
        terminating = true
        stopSelection(reason: "app_quit", restoreCard: false)
        interruptRecording(reason: "app_quit")
        dismissCard()
        if pending.isEmpty {
            historyStore?.retryPendingWrites()
            return .terminateNow
        }

        for task in pending { task.cancel() }
        Task {
            for task in pending { await task.value }
            historyStore?.retryPendingWrites()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.stop()
        for observer in recordingObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        log.info("app.stopped")
    }

    func setInterfaceLanguage(_ language: AppLanguage) {
        guard AppLocalization.shared.language != language else { return }
        AppLocalization.shared.select(language)
        settingsWindow?.title = L10n.settingsWindow
        historyWindow?.title = L10n.historyWindow
        installMenu()
        log.info("app.language_changed", details: "language=\(language.rawValue)")
    }

    func setShortcut(_ value: CaptureShortcut) {
        let status = hotkey.register(value)
        if status != noErr {
            let fallback = hotkey.shortcut.map { L10n.shortcutContinue($0.title) } ?? L10n.shortcutMenuFallback
            shortcutIssue = L10n.shortcutUnavailable(value.title, fallback)
            log.error("shortcut.registration_failed", details: "shortcut=\(value.rawValue) status=\(status)")
            return
        }
        stopSelection(reason: "shortcut_changed")
        shortcutHeld = false
        shortcut = value
        shortcutIssue = nil
        UserDefaults.standard.set(value.rawValue, forKey: "captureShortcut")
        updateRecordingMenu()
        log.info("shortcut.registered", details: "shortcut=\(value.rawValue)")
    }

    func requestScreenPermission(openSettingsIfNeeded: Bool = true) {
        if refreshScreenPermission() { return }
        requestedScreenPermission = true
        let granted = CGRequestScreenCaptureAccess()
        screenPermission = granted || CGPreflightScreenCaptureAccess()
        log.info("capture.permission_requested", details: "granted=\(screenPermission)")
        if !screenPermission, openSettingsIfNeeded,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    private func refreshScreenPermission() -> Bool {
        screenPermission = CGPreflightScreenCaptureAccess()
        return screenPermission
    }

    func prepareHistory() {
        if let historyStore {
            historyStore.retryPendingWrites()
            return
        }
        do {
            let store = try HistoryStore(directory: historyStorageDirectory, log: log)
            let interrupted = try store.recoverInterrupted { discardRecordingFrames(for: $0) }
            historyStore = store
            historyIssue = nil
            log.info("history.opened")
            for id in interrupted {
                log.info("request.interrupted", requestID: id)
            }
        } catch {
            historyIssue = L10n.historyDatabaseDetails
            log.error("history.open_failed", details: DebugLog.code(for: error))
        }
    }

    func showHistoryStorage() {
        historyExportIssue = NSWorkspace.shared.open(historyStorageDirectory) ? nil : L10n.settingsStorageOpenFailed
    }

    func chooseHistoryExportFolder() {
        guard !isExportingHistory, !terminating, let settingsWindow else { return }
        historyExportIssue = nil
        prepareHistory()
        guard let historyStore else {
            historyExportIssue = historyIssue ?? L10n.historyDatabaseError
            return
        }

        let panel = NSOpenPanel()
        panel.message = L10n.historyExportChooseFolder
        panel.prompt = L10n.historyExport
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        isExportingHistory = true
        panel.beginSheetModal(for: settingsWindow) { [weak self] response in
            guard let self else { return }
            guard response == .OK, !self.terminating, let directory = panel.url else {
                self.isExportingHistory = false
                return
            }
            self.historyExportTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.historyExportTask = nil
                    self.isExportingHistory = false
                }
                do {
                    let exported = try await historyStore.export(to: directory)
                    if !self.terminating { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                } catch is CancellationError {
                    return
                } catch HistoryExportError.empty {
                    self.historyExportIssue = L10n.historyEmpty
                } catch {
                    self.historyExportIssue = L10n.historyExportFailed(error.localizedDescription)
                    self.log.error("history.export_failed", details: DebugLog.code(for: error))
                }
            }
        }
    }

    func chooseAgentCLI() {
        let provider = agents.provider
        guard provider.command != nil, agents.connectionTask == nil, !terminating, let settingsWindow else { return }
        let panel = NSOpenPanel()
        panel.message = L10n.agentPickerMessage(provider.title)
        panel.prompt = L10n.selectFile
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.beginSheetModal(for: settingsWindow) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.agents.setExecutable(url, for: provider)
        }
    }

    func cancelRequest(_ id: UUID) {
        guard let request = requests[id], !request.isCancelled else { return }
        log.info("request.cancellation_requested", requestID: id)
        request.cancel()
    }

    func sendHistoryMessage(
        _ note: String, conversationID: UUID, history: [ChatTurn],
        png: Data?, reference: ScreenshotReference?
    ) -> String? {
        guard !terminating else { return L10n.historyInterruptedReason }
        guard let store = historyStore else { return historyIssue ?? L10n.historyDatabaseError }
        let input: ChatInput
        do {
            input = try ChatInput(
                action: .followUp, firstAction: history.first?.input.action ?? .followUp,
                png: png, note: note, screenshotReference: reference
            ).resolvingSelectionMentions(in: history)
        } catch {
            return error.localizedDescription
        }

        let provider = agents.provider
        let revision = agents.revision
        let agent: any ScreenshotAgent
        do {
            agent = try agents.readyAgent()
        } catch {
            if let error = error as? AgentError { agents.reportSetupIssue(error, revision: revision) }
            return (error as? AgentError)?.localizedDescription ?? L10n.agentErrorExecute
        }

        let requestID = UUID()
        let request = ScreenshotRequest(
            id: requestID, conversationID: conversationID, input: input, history: history, codexThreadID: nil
        )
        let record = AnalysisRecord(id: requestID, conversationID: conversationID, input: input, provider: provider)
        do {
            try store.insert(record)
        } catch {
            log.error("history.insert_failed", requestID: requestID, details: DebugLog.code(for: error))
            return L10n.historySaveRequestFailed
        }

        log.info("request.started", requestID: requestID, details: "agent=\(provider.rawValue) source=history")
        requests[requestID] = Task { [weak self] in
            guard let self else { return }
            defer { self.requests.removeValue(forKey: requestID) }
            do {
                try Task.checkCancellation()
                let reply = try await agent.answer(request)
                try Task.checkCancellation()
                self.agents.reportSuccess(revision: revision)
                let saved = self.finish(record, as: .completed, result: reply.text, codexThreadID: reply.codexThreadID)
                self.log.info("request.completed", requestID: requestID, details: "source=history saved=\(saved)")
            } catch {
                if Task.isCancelled || error is CancellationError {
                    let saved = self.finish(record, as: .cancelled)
                    self.log.info("request.cancelled", requestID: requestID, details: "source=history saved=\(saved)")
                    return
                }
                let agentError = error as? AgentError
                if let agentError { self.agents.reportSetupIssue(agentError, revision: revision) }
                let saved = self.finish(record, as: .failed, error: agentError?.localizedDescription ?? L10n.agentErrorExecute)
                let code = agentError?.logCode ?? DebugLog.code(for: error)
                self.log.error("request.failed", requestID: requestID, details: "source=history reason=\(code) saved=\(saved)")
            }
        }
        return nil
    }

    func openHistoryAgentSettings() { showSettings(.agent) }

    private func installMenu() {
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        captureMenuItem = add(L10n.captureRegion, symbol: "viewfinder", action: #selector(captureFromMenu), to: menu)
        recordingMenuItem = add(L10n.recordingRegion, symbol: "record.circle", action: #selector(recordFromMenu), to: menu)
        add(L10n.historyMenu, symbol: "clock.arrow.circlepath", action: #selector(openHistory), to: menu)
        add(L10n.settingsMenu, symbol: "gearshape", action: #selector(openSettings), key: ",", to: menu)
        add(L10n.menuOpenLogs, symbol: "doc.text", action: #selector(openLogs), to: menu)
        menu.addItem(.separator())
        add(L10n.menuQuit, symbol: "power", action: #selector(quit), key: "q", to: menu)
        item.menu = menu
        statusItem = item
        updateRecordingMenu()
    }

    @discardableResult
    private func add(
        _ title: String,
        symbol: String,
        action: Selector,
        key: String = "",
        to menu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        item.preferredImageVisibility = .visible
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func captureFromMenu() {
        Task { beginSelection(usesShortcut: false) }
    }

    @objc private func recordFromMenu() {
        Task {
            guard let work = recordingWork else {
                beginSelection(usesShortcut: false, recording: true)
                return
            }
            stopOrCancelRecording(in: work.phase)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === captureMenuItem { return recordingWork == nil }
        if menuItem === recordingMenuItem, let work = recordingWork {
            switch work.phase {
            case .starting, .active: return true
            case .finishing, .interrupted: return false
            }
        }
        return true
    }

    private func updateRecordingMenu() {
        let (key, modifiers): (String, NSEvent.ModifierFlags) = switch hotkey.shortcut {
        case .optionS?: ("s", .option)
        case .optionX?: ("x", .option)
        case .controlShift4?: ("4", [.control, .shift])
        case nil: ("", [])
        }
        let (title, symbol, canStop): (String, String, Bool) = switch recordingWork?.phase {
        case .starting?: (L10n.recordingCancel, "xmark.circle", true)
        case .active?: (L10n.recordingStop, "stop.circle", true)
        case .finishing?, .interrupted(_)?: (L10n.recordingFinishing, "stop.circle", false)
        case nil: (L10n.recordingRegion, "record.circle", false)
        }
        captureMenuItem?.keyEquivalent = recordingWork == nil ? key : ""
        captureMenuItem?.keyEquivalentModifierMask = modifiers
        recordingMenuItem?.title = title
        recordingMenuItem?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        recordingMenuItem?.keyEquivalent = canStop ? key : ""
        recordingMenuItem?.keyEquivalentModifierMask = modifiers
        let statusSymbol = recordingWork == nil ? "viewfinder" : "record.circle"
        let statusLabel = recordingWork == nil ? L10n.appName : title
        statusItem?.button?.image = NSImage(systemSymbolName: statusSymbol, accessibilityDescription: statusLabel)
        statusItem?.button?.toolTip = statusLabel
    }

    @objc private func openHistory() {
        prepareHistory()
        if historyWindow == nil {
            historyWindow = makeWindow(
                title: L10n.historyWindow,
                size: CGSize(width: 980, height: 650),
                minimum: CGSize(width: 730, height: 490),
                root: HistoryWindowContent(controller: self)
            )
        }
        present(historyWindow)
    }

    @objc private func openSettings() {
        refreshScreenPermission()
        if settingsWindow == nil {
            settingsWindow = makeWindow(
                title: L10n.settingsWindow,
                size: CGSize(width: 710, height: 450),
                minimum: CGSize(width: 600, height: 382),
                root: SettingsView(controller: self)
            )
        }
        present(settingsWindow)
    }

    private func showSettings(_ pane: SettingsPane) {
        settingsPane = pane
        openSettings()
    }

    @objc private func openLogs() {
        log.info("logs.opened")
        if !NSWorkspace.shared.open(log.file) {
            let alert = NSAlert()
            alert.messageText = L10n.logsOpenFailed
            alert.informativeText = L10n.logsOpenHelp
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func makeWindow<Content: View>(
        title: String, size: CGSize, minimum: CGSize, root: Content
    ) -> NSWindow {
        let content = root
            .background {
                WindowGlassBackdrop()
                    .ignoresSafeArea(.container, edges: .top)
            }
            .environment(\.colorScheme, .dark)
            .frameLensLocale()
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.setContentSize(size)
        window.contentMinSize = minimum
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func handleShortcut(_ pressed: Bool) {
        if pressed {
            guard !shortcutHeld else { return }
            shortcutHeld = true
            if let work = recordingWork {
                stopOrCancelRecording(in: work.phase)
                return
            }
            beginSelection(usesShortcut: true)
        } else {
            shortcutHeld = false
            if selectionUsesShortcut, selection?.isDragging == false {
                stopSelection(reason: "shortcut_released")
            }
        }
    }

    private func beginSelection(
        usesShortcut: Bool, attachingTo target: CaptureCardState? = nil, recording: Bool = false
    ) {
        guard selection == nil, captureWork == nil, selectionRemovalTask == nil, recordingWork == nil,
              !terminating, card?.openingCodex != true else { return }
        if let target {
            guard card === target, !target.turns.isEmpty, !target.chatControlsDisabled else { return }
        }
        let destination: CaptureDestination? = recording ? nil : screenshotDestination(attachingTo: target)
        if !refreshScreenPermission() {
            if !requestedScreenPermission { requestScreenPermission(openSettingsIfNeeded: false) }
            guard screenPermission else {
                log.info("capture.permission_needed")
                if let destination, destination.card.hasMedia {
                    showCaptureFailure(L10n.capturePermissionRequired, for: destination, recovery: .permission)
                } else {
                    showSettings(.capture)
                }
                return
            }
        }
        if usesShortcut, !shortcutHeld { return }

        cardWindow?.suspendForSelection()
        let selection = ScreenSelection(mode: recording ? .recording : .screenshot)
        self.selection = selection
        selectionDestination = destination
        selectionUsesShortcut = usesShortcut
        let shown = selection.show(
            onSelect: { [weak self, weak selection] result in
                guard let self, let selection, self.selection === selection else { return }
                self.selectionCompleted(result)
            },
            onCancel: { [weak self, weak selection] reason in
                guard let self, let selection, self.selection === selection else { return }
                self.stopSelection(reason: reason.rawValue)
            }
        )
        if shown {
            let source = recording ? "recording" : (target != nil ? "chat" : (usesShortcut ? "shortcut" : "menu"))
            log.info("selection.started", details: "source=\(source)")
        } else {
            stopSelection(reason: "no_display", message: L10n.captureDisplayUnavailable)
            log.error("selection.no_display")
        }
    }

    private func screenshotDestination(attachingTo target: CaptureCardState?) -> CaptureDestination? {
        if let target { return .attachment(target) }
        guard let card else { return nil }
        if !card.chatControlsDisabled {
            if !card.turns.isEmpty { return .attachment(card) }
            if card.nextSelectionNumber > 1 { return .addition(card) }
        }
        return .replacement(card)
    }

    private func stopSelection(reason: String? = nil, message: String? = nil, restoreCard: Bool = true) {
        guard let selection else { return }
        let destination = selectionDestination
        let recording = selection.mode == .recording
        selection.dismiss()
        self.selection = nil
        selectionDestination = nil
        selectionUsesShortcut = false
        if let reason {
            log.info("selection.closed", details: "reason=\(reason)")
            guard restoreCard else { return }
            if let card, let message, recording {
                showRecordingFailure(message, region: card.region)
            } else if let destination, let message {
                showCaptureFailure(message, for: destination, recovery: destination.recovery)
            } else {
                cardWindow?.restoreAfterSelection()
            }
        }
    }

    private func selectionCompleted(_ result: ScreenSelection.Result) {
        guard selection != nil else { return }
        let pendingDestination = selectionDestination
        stopSelection()
        switch result {
        case .recording(let region):
            if region.isLargeEnough {
                startRecording(in: region)
            } else {
                showRecordingFailure(L10n.captureTooSmall, region: region)
            }
        case .screenshot(let lasso):
            let destination: CaptureDestination
            if let pendingDestination {
                guard card === pendingDestination.card else { return }
                destination = pendingDestination
            } else {
                let newCard = CaptureCardState(region: lasso.region)
                destination = .initial(newCard)
                presentCard(newCard)
            }
            captureSelection(lasso, for: destination)
        }
    }

    private func startRecording(in region: CaptureRegion) {
        let session = RegionRecording(region: region)
        let task = Task { [weak self] in
            let result: Result<RecordedClip, Error>
            do {
                let clip = try await session.record { [weak self] in self?.recordingStarted(session) }
                result = .success(clip)
            } catch {
                result = .failure(error)
            }
            self?.finishRecording(session, result: result)
        }
        recordingWork = RecordingWork(session: session, task: task, timeout: recordingTimeout(for: session))
        updateRecordingMenu()
        log.info("recording.starting", details: "display=\(region.displayID)")
    }

    private func recordingStarted(_ session: RegionRecording) {
        guard let work = recordingWork, work.session === session, case .starting = work.phase else { return }
        guard let highlight = RecordingHighlight(region: session.region) else {
            interruptRecording(reason: "display_unavailable", message: L10n.captureDisplayUnavailable)
            return
        }
        work.timeout?.cancel()
        recordingWork?.timeout = nil
        recordingWork?.phase = .active
        recordingWork?.highlight = highlight
        updateRecordingMenu()
        log.info("recording.started")
    }

    private func stopOrCancelRecording(in phase: RecordingWork.Phase) {
        switch phase {
        case .starting: interruptRecording(reason: "cancelled")
        case .active: stopRecording()
        case .finishing, .interrupted: break
        }
    }

    private func stopRecording() {
        guard let work = recordingWork else { return }
        work.highlight?.dismiss()
        recordingWork?.highlight = nil
        recordingWork?.phase = .finishing
        recordingWork?.timeout = recordingTimeout(for: work.session)
        updateRecordingMenu()
        work.session.stop()
    }

    private func recordingTimeout(for session: RegionRecording) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.recordingWork?.session === session else { return }
            self.interruptRecording(reason: "timeout", message: L10n.recordingTimedOut)
        }
    }

    private func interruptRecording(reason: String, message: String? = nil) {
        guard let work = recordingWork else { return }
        if case .interrupted = work.phase { return }
        recordingWork?.phase = .interrupted(message)
        work.timeout?.cancel()
        work.highlight?.dismiss()
        recordingWork?.highlight = nil
        work.task.cancel()
        updateRecordingMenu()
        log.info("recording.interrupted", details: "reason=\(reason)")
    }

    private func finishRecording(_ session: RegionRecording, result: Result<RecordedClip, Error>) {
        guard let work = recordingWork, work.session === session else { return }
        work.timeout?.cancel()
        work.highlight?.dismiss()
        recordingWork = nil
        updateRecordingMenu()
        guard !terminating else { return }

        if case .interrupted(let message) = work.phase {
            if let message {
                showRecordingFailure(message, region: session.region)
            } else {
                cardWindow?.restoreAfterSelection()
            }
            return
        }
        switch result {
        case .success(let clip):
            log.info("recording.completed")
            dismissCard()
            let newCard = CaptureCardState(region: session.region, recording: clip)
            newCard.phase = .ready
            presentCard(newCard)
        case .failure(let error):
            log.error("recording.failed", details: DebugLog.code(for: error))
            let message = refreshScreenPermission()
                ? (error as? ScreenRecordingError)?.localizedDescription
                    ?? (error as? ScreenCaptureError)?.localizedDescription ?? L10n.recordingFailed
                : L10n.recordingPermissionRequired
            showRecordingFailure(message, region: session.region)
        }
    }

    private func showRecordingFailure(_ message: String, region: CaptureRegion) {
        if let card {
            if card.hasMedia || card.chatControlsDisabled {
                card.chatIssue = .init(message: message, recovery: .reselectRecording)
            } else {
                card.phase = .failure(message, .reselectRecording)
            }
            cardWindow?.restoreAfterSelection()
        } else {
            let failedCard = CaptureCardState(region: region)
            failedCard.phase = .failure(message, .reselectRecording)
            presentCard(failedCard)
        }
    }

    private func observeRecordingInterruptions() {
        let center = NSWorkspace.shared.notificationCenter
        recordingObservers = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.interruptRecording(reason: "workspace_suspended", message: L10n.recordingInterrupted)
                }
            }
        }
    }

    private func captureSelection(_ lasso: CaptureLasso, for destination: CaptureDestination) {
        let id = UUID()
        let capture = self.capture
        let region = lasso.region
        let (previous, number): (CapturedImage?, Int) = switch destination {
        case .initial(let card): (nil, card.nextSelectionNumber)
        case .addition(let card): (card.image, card.nextSelectionNumber)
        case .attachment(let card): (card.attachment, card.nextSelectionNumber)
        case .replacement: (nil, 1)
        }
        log.info(
            "capture.started",
            details: "capture=\(destination.card.captureID) attempt=\(id) display=\(region.displayID) points=\(region.rect.width)x\(region.rect.height)"
        )
        let task = Task { [weak self] in
            do {
                let image = try await capture.image(in: lasso, addingTo: previous, number: number)
                try Task.checkCancellation()
                self?.finishCapture(id, region: region, result: .success(image))
            } catch {
                self?.finishCapture(id, region: region, result: .failure(error))
            }
        }
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, let work = self.captureWork, work.id == id else { return }
            self.interruptCapture(work, message: L10n.captureTimedOut, reason: "timeout")
        }
        captureWork = CaptureWork(id: id, destination: destination, task: task, timeout: timeout)
    }

    private func finishCapture(_ id: UUID, region: CaptureRegion, result: Result<CapturedImage, Error>) {
        guard let work = captureWork, work.id == id, card === work.destination.card else { return }
        captureWork = nil
        work.timeout.cancel()
        let target = work.destination.card
        switch result {
        case .success(let image):
            log.info(
                "capture.completed",
                details: "capture=\(target.captureID) attempt=\(id) pixels=\(image.width)x\(image.height) bytes=\(image.png.count)"
            )
            switch work.destination {
            case .initial:
                target.setDraftScreenshot(image)
                show(.ready, in: target)
            case .addition:
                target.setDraftScreenshot(image)
                target.chatIssue = nil
                target.phase = .ready
                cardWindow?.restoreAfterSelection()
            case .attachment:
                target.setDraftScreenshot(image, isFollowUp: true)
                target.chatIssue = nil
                cardWindow?.restoreAfterSelection()
            case .replacement:
                dismissCard()
                let newCard = CaptureCardState(region: region)
                newCard.setDraftScreenshot(image)
                newCard.phase = .ready
                presentCard(newCard)
            }
        case .failure(let error):
            log.error("capture.failed", details: "attempt=\(id) error=\(DebugLog.code(for: error))")
            let granted = refreshScreenPermission()
            let message = granted ? (error as? ScreenCaptureError)?.localizedDescription ?? L10n.captureFailed
                : L10n.capturePermissionRequired
            showCaptureFailure(message, for: work.destination, recovery: granted ? work.destination.recovery : .permission)
        }
    }

    private func removeDraftSelections(_ numbers: Set<Int>, from card: CaptureCardState, isFollowUp: Bool) {
        guard self.card === card, isFollowUp == !card.turns.isEmpty,
              selection == nil, captureWork == nil, selectionRemovalTask == nil, !terminating, !card.chatControlsDisabled,
              let previous = isFollowUp ? card.attachment : card.image else { return }
        let removed = numbers.intersection(previous.selections.map(\.number))
        guard !removed.isEmpty else { return }

        let identifiers = removed.sorted().map(String.init).joined(separator: ",")
        let context = "capture=\(card.captureID) selections=\(identifiers)"
        log.info("selection.remove_started", details: context)
        card.removingSelections = true
        let capture = self.capture
        selectionRemovalTask = Task { [weak self, weak card] in
            guard let self, let card else { return }
            defer {
                if self.card === card {
                    card.removingSelections = false
                    self.selectionRemovalTask = nil
                }
            }

            do {
                let image = try await capture.removingSelections(removed, from: previous)
                try Task.checkCancellation()
                guard self.card === card, !self.terminating else { return }
                card.setDraftScreenshot(image, isFollowUp: isFollowUp)
                card.chatIssue = nil
                self.cardWindow?.closeScreenshotPreview()
                self.cardWindow?.place()
                self.log.info("selection.remove_completed", details: "\(context) remaining=\(image?.selections.count ?? 0)")
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.log.info("selection.remove_cancelled", details: context)
                    return
                }
                self.log.error("selection.remove_failed", details: "\(context) error=\(DebugLog.code(for: error))")
                guard self.card === card, !self.terminating else { return }
                card.chatIssue = .init(message: L10n.captureRemoveSelectionFailed)
                self.cardWindow?.place()
            }
        }
    }

    private func interruptCapture(_ work: CaptureWork, message: String, reason: String) {
        captureWork = nil
        work.timeout.cancel()
        work.task.cancel()
        log.error("capture.interrupted", details: "attempt=\(work.id) reason=\(reason)")
        showCaptureFailure(message, for: work.destination, recovery: work.destination.recovery)
    }

    private func showCaptureFailure(
        _ message: String, for destination: CaptureDestination, recovery: CaptureCardState.Recovery
    ) {
        let target = destination.card
        guard card === target else { return }
        if case .working = target.phase {
            target.chatIssue = .init(message: message, recovery: recovery)
        } else if target.hasMedia {
            target.chatIssue = .init(message: message, recovery: recovery)
        } else {
            target.phase = .failure(message, recovery)
        }
        cardWindow?.restoreAfterSelection()
    }

    private func presentCard(_ card: CaptureCardState) {
        let close: () -> Void = { [weak self, weak card] in
            guard let self, let card, self.card === card else { return }
            self.dismissCard()
        }
        let view = CaptureCardView(
            card: card,
            onRun: { [weak self, weak card] action in
                guard let card else { return }
                self?.run(action, from: card)
            },
            onClose: close,
            onCancel: { [weak self] in self?.cancelRequest($0) },
            onAttach: { [weak self, weak card] in
                guard let card else { return }
                self?.beginSelection(usesShortcut: false, attachingTo: card)
            },
            onRemoveSelections: { [weak self, weak card] numbers, isFollowUp in
                guard let card else { return }
                self?.removeDraftSelections(numbers, from: card, isFollowUp: isFollowUp)
            },
            onPreviewScreenshot: { [weak self, weak card] image in
                guard let self, let card, self.card === card else { return }
                self.cardWindow?.showScreenshotPreview(image)
            },
            onOpenCodex: { [weak self, weak card] in
                guard let card else { return }
                self?.openCodex(from: card)
            },
            pendingHistoryWrite: { [weak self] id in
                self?.historyStore?.pendingOutcome(for: id) != nil
            },
            onRetryHistory: { [weak self] in self?.historyStore?.retryPendingWrites() },
            onEdit: { [weak self, weak card] in
                guard let card else { return }
                self?.show(.ready, in: card)
            },
            onConnect: { [weak self] in
                self?.showSettings(.agent)
            },
            onReselect: { [weak self] in self?.beginSelection(usesShortcut: false) },
            onReselectRecording: { [weak self] in self?.beginSelection(usesShortcut: false, recording: true) },
            onPermission: { [weak self, weak card] in
                guard let self, let card, self.card === card else { return }
                self.requestScreenPermission()
                guard self.screenPermission else { return }
                if !card.hasMedia {
                    self.beginSelection(usesShortcut: false)
                } else {
                    card.chatIssue = nil
                    self.cardWindow?.place()
                }
            }
        )
        self.card = card
        let window = CaptureCardWindow(card: card, view: view, onClose: close) { [weak self] enabled in
            self?.setBackgroundEscape(enabled) ?? false
        }
        cardWindow = window
        window.place()
    }

    private func setBackgroundEscape(_ enabled: Bool) -> Bool {
        let status = hotkey.setEscapeEnabled(enabled)
        if status != noErr {
            log.error("shortcut.escape_update_failed", details: "enabled=\(enabled) status=\(status)")
        }
        return status == noErr
    }

    private func show(_ phase: CaptureCardState.Phase, in card: CaptureCardState) {
        guard self.card === card else { return }
        card.phase = phase
        cardWindow?.place()
    }

    private func showRequestIssue(_ message: String, recovery: CaptureCardState.Recovery, in card: CaptureCardState) {
        guard self.card === card else { return }
        if card.turns.isEmpty, card.recording == nil {
            show(.failure(message, recovery), in: card)
        } else {
            card.chatIssue = .init(message: message, recovery: recovery)
            show(card.turns.isEmpty ? .ready : .result, in: card)
        }
    }

    private func dismissCard() {
        selectionRemovalTask?.cancel()
        selectionRemovalTask = nil
        if let work = captureWork {
            captureWork = nil
            work.task.cancel()
            work.timeout.cancel()
            log.info("capture.cancelled", details: "attempt=\(work.id)")
        }
        if let card {
            if card.openingCodex { requests[card.captureID]?.cancel() }
            if case .working(.analyzeRecording, let id, _) = card.phase { cancelRequest(id) }
        }
        cardWindow?.dismiss()
        cardWindow = nil
        card = nil
    }

    private func run(_ action: ScreenshotAction, from card: CaptureCardState) {
        guard self.card === card, selection == nil, captureWork == nil, !terminating, !card.chatControlsDisabled else { return }
        let isFollowUp = action == .followUp
        if let text = cardWindow?.commitDraft(isFollowUp: isFollowUp) {
            if isFollowUp { card.followUp = text } else { card.note = text }
        }
        let draft = isFollowUp ? card.followUp : card.note
        let note = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        let recording = action == .analyzeRecording ? card.recording : nil
        let screenshot: CapturedImage?
        switch action {
        case .followUp:
            guard card.route != nil, note != nil || card.attachment != nil else { return }
            screenshot = card.attachment
        case .analyzeRecording:
            guard card.turns.isEmpty, recording != nil else { return }
            screenshot = nil
        case .analyze, .translate:
            guard card.turns.isEmpty, let image = card.image else { return }
            screenshot = image
        }
        let history = card.turns
        let input: ChatInput
        do {
            input = try ChatInput(
                action: action, firstAction: history.first?.input.action ?? action,
                png: screenshot?.png, note: note, selections: screenshot?.selections ?? []
            ).resolvingSelectionMentions(in: history)
        } catch {
            card.chatIssue = .init(message: error.localizedDescription)
            cardWindow?.place()
            return
        }
        card.chatIssue = nil
        prepareHistory()
        guard let store = historyStore else {
            showRequestIssue(historyIssue ?? L10n.historyDatabaseError, recovery: .retry(action), in: card)
            return
        }
        let provider = card.route?.provider ?? agents.provider
        let refreshedAPI = card.route.flatMap { agents.refreshAPI(for: $0.agent) }
        let usingCurrentSettings = refreshedAPI != nil || (provider.command != nil && provider == agents.provider)
        let revision = usingCurrentSettings
            ? agents.revision
            : card.route?.revision ?? agents.revision
        let requestID = UUID()
        let conversationID = card.captureID
        let threadID = card.codexThreadID
        let record = AnalysisRecord(id: requestID, conversationID: conversationID, input: input, provider: provider, capture: screenshot)
        do {
            try store.insert(record)
        } catch {
            log.error("history.insert_failed", requestID: requestID, details: DebugLog.code(for: error))
            showRequestIssue(L10n.historySaveRequestFailed, recovery: .retry(action), in: card)
            return
        }

        let agent: Result<any ScreenshotAgent, Error> = Result {
            if let refreshedAPI { return refreshedAPI }
            if let route = card.route {
                if provider.command == nil { return route.agent }
                guard let local = agents.localAgent(for: provider) else { throw AgentError.missingCLI }
                return local
            }
            return try agents.readyAgent()
        }
        card.preparingRecordingFrames = recording != nil
        show(.working(action, requestID, provider), in: card)
        log.info(
            "request.started", requestID: requestID,
            details: "agent=\(provider.rawValue) action=\(action.rawValue) capture=\(card.captureID)"
        )
        let clock = ContinuousClock()
        let started = clock.now
        requests[requestID] = Task { [weak self, weak card] in
            guard let self else { return }
            defer {
                card?.preparingRecordingFrames = false
                self.requests.removeValue(forKey: requestID)
            }
            do {
                try Task.checkCancellation()
                let activeAgent = try agent.get()
                var input = input
                if let recording {
                    input.frames = try await recording.sampleFrames()
                    card?.preparingRecordingFrames = false
                }
                try Task.checkCancellation()
                let request = ScreenshotRequest(
                    id: requestID, conversationID: conversationID, input: input,
                    history: history, codexThreadID: threadID
                )
                let reply = try await activeAgent.answer(request)
                try Task.checkCancellation()
                self.agents.reportSuccess(revision: revision)
                let saved = self.finish(record, as: .completed, result: reply.text, codexThreadID: reply.codexThreadID)
                self.log.info(
                    "request.completed", requestID: requestID,
                    details: "agent=\(provider.rawValue) elapsed=\(started.duration(to: clock.now)) characters=\(reply.text.count) saved=\(saved)"
                )
                if let card, self.card === card {
                    card.route = CaptureChatRoute(provider: provider, revision: revision, agent: activeAgent)
                    card.codexThreadID = reply.codexThreadID
                    card.importedThreadID = nil
                    input.referencedSelections = []
                    card.turns.append(ChatTurn(id: requestID, input: input, answer: reply.text))
                    card.followUp = ""
                    card.setDraftScreenshot(nil, isFollowUp: true)
                    self.show(.result, in: card)
                }
            } catch {
                if provider == .codex { self.discardRecordingFrames(for: requestID) }
                if Task.isCancelled || error is CancellationError {
                    let saved = self.finish(record, as: .cancelled)
                    self.log.info("request.cancelled", requestID: requestID, details: "agent=\(provider.rawValue) saved=\(saved)")
                    if let card { self.show(isFollowUp ? .result : .ready, in: card) }
                    return
                }
                let agentError = error as? AgentError
                let code = agentError?.logCode ?? DebugLog.code(for: error)
                let message = agentError?.localizedDescription
                    ?? (error as? ScreenRecordingError)?.localizedDescription ?? L10n.agentErrorExecute
                let recovery: CaptureCardState.Recovery = agentError?.requiresSetup == true ? .connect : .retry(action)
                if let agentError { self.agents.reportSetupIssue(agentError, revision: revision) }
                let saved = self.finish(record, as: .failed, error: message)
                self.log.error(
                    "request.failed", requestID: requestID,
                    details: "agent=\(provider.rawValue) reason=\(code) elapsed=\(started.duration(to: clock.now)) saved=\(saved)"
                )
                if let card, self.card === card {
                    if let agentError, case .codexThreadUnavailable = agentError {
                        card.codexThreadID = nil
                        card.importedThreadID = nil
                    }
                    self.showRequestIssue(message, recovery: recovery, in: card)
                }
            }
        }
    }

    private func discardRecordingFrames(for requestID: UUID) {
        do {
            try FileManager.default.removeItem(at: CodexChat.recordingFrames(for: requestID))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            log.error("recording.frames_cleanup_failed", requestID: requestID, details: DebugLog.code(for: error))
        }
    }

    private func openCodex(from card: CaptureCardState) {
        guard self.card === card, selection == nil, captureWork == nil, !card.turns.isEmpty,
              !card.chatControlsDisabled, !terminating else { return }
        if let draft = cardWindow?.commitDraft(isFollowUp: true) { card.followUp = draft }
        card.chatIssue = nil
        if let threadID = card.codexThreadID ?? card.importedThreadID {
            openCodexThread(threadID, from: card)
            return
        }
        guard NSWorkspace.shared.urlForApplication(toOpen: CodexChat.desktopURL) != nil else {
            card.chatIssue = .init(message: L10n.chatCodexUnavailable)
            log.error("chat.codex.open_failed", details: "capture=\(card.captureID) reason=no_handler")
            return
        }
        guard let cli = try? agents.codexCLI() else {
            card.chatIssue = .init(message: L10n.chatCodexCLIRequired, recovery: .connect)
            log.error("chat.codex.import_failed", details: "capture=\(card.captureID) reason=cli_missing")
            return
        }
        let id = card.captureID
        let turns = card.turns
        card.openingCodex = true
        log.info("chat.codex.import_started", details: "capture=\(id) turns=\(turns.count)")
        requests[id] = Task { [weak self, weak card] in
            guard let self else { return }
            defer {
                card?.openingCodex = false
                self.requests.removeValue(forKey: id)
            }
            do {
                let threadID = try await CodexChat.importTranscript(turns, conversationID: id, using: cli)
                try Task.checkCancellation()
                guard let card, self.card === card, !self.terminating else { return }
                card.importedThreadID = threadID
                card.openingCodex = false
                self.openCodexThread(threadID, from: card)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.log.info("chat.codex.import_cancelled", details: "capture=\(id)")
                    return
                }
                let agentError = error as? AgentError
                let importError = error as? CodexServerError
                if let importError, case .rejected(_, -32601) = importError {
                    card?.chatIssue = .init(message: L10n.agentErrorIncompatible, recovery: .connect)
                } else {
                    card?.chatIssue = .init(message: agentError?.localizedDescription ?? L10n.chatCodexImportFailed)
                }
                let code = importError?.logCode ?? agentError?.logCode ?? DebugLog.code(for: error)
                self.log.error("chat.codex.import_failed", details: "capture=\(id) reason=\(code)")
            }
        }
    }

    private func openCodexThread(_ threadID: String, from card: CaptureCardState) {
        if let message = launchCodexThread(threadID, conversationID: card.captureID) {
            card.chatIssue = .init(message: message)
            return
        }
        if card.attachment == nil, card.followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dismissCard()
        }
    }

    func launchCodexThread(_ threadID: String, conversationID: UUID?) -> String? {
        let detail = conversationID.map { "capture=\($0)" } ?? "source=history"
        guard let link = CodexChat.openURL(for: threadID) else {
            log.error("chat.codex.open_failed", details: "\(detail) reason=invalid_thread_id")
            return L10n.chatCodexOpenFailed
        }
        guard NSWorkspace.shared.urlForApplication(toOpen: link) != nil else {
            log.error("chat.codex.open_failed", details: "\(detail) reason=no_handler")
            return L10n.chatCodexUnavailable
        }
        guard NSWorkspace.shared.open(link) else {
            log.error("chat.codex.open_failed", details: "\(detail) reason=launch_failed")
            return L10n.chatCodexOpenFailed
        }
        log.info("chat.codex.open_dispatched", details: "\(detail) thread=\(threadID)")
        return nil
    }

    private func finish(
        _ record: AnalysisRecord,
        as status: RequestStatus,
        result: String? = nil,
        error: String? = nil,
        codexThreadID: String? = nil
    ) -> Bool {
        guard let store = historyStore else { return false }
        do {
            try store.finish(record, outcome: AnalysisOutcome(
                status: status, result: result, error: error, codexThreadID: codexThreadID
            ))
            return true
        } catch {
            log.error("history.update_failed", requestID: record.id, details: DebugLog.code(for: error))
            return false
        }
    }
}
