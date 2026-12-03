import AppKit
import SwiftData
import SwiftUI

struct HistoryWindowContent: View {
    let controller: FrameLensController

    var body: some View {
        if let store = controller.historyStore {
            HistoryRecordsView(store: store, controller: controller)
                .modelContainer(store.container)
        } else {
            ContentUnavailableView {
                Label(L10n.historyUnavailable, systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(controller.historyIssue ?? L10n.historyDatabaseError)
            } actions: {
                Button(L10n.retry) { controller.prepareHistory() }
                    .buttonStyle(CaptureGlassButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct HistoryRecordsView: View {
    @Query(sort: \AnalysisRecord.createdAt) private var records: [AnalysisRecord]
    @State private var conversationID: UUID?
    @State private var initialRecordID: UUID?
    @State private var selectedDay: Date?
    @State private var drafts: [UUID: String] = [:]
    let store: HistoryStore
    let controller: FrameLensController

    var body: some View {
        let conversations = HistoryConversation.grouped(records)
        if let conversationID, let conversation = conversations.first(where: { $0.id == conversationID }) {
            HistoryConversationView(
                conversation: conversation, captures: conversation.captures, draft: draft(for: conversationID),
                initialRecordID: initialRecordID, store: store, controller: controller,
                onBack: { self.conversationID = nil }
            )
            .id(conversationID)
        } else {
            HistorySessionBoard(
                conversations: conversations, selectedDay: $selectedDay, store: store,
                onOpen: { id, recordID in
                    initialRecordID = recordID
                    conversationID = id
                },
                openSettings: controller.openHistoryAgentSettings
            )
        }
    }

    private func draft(for id: UUID) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }
}

private struct HistorySessionBoard: View {
    private struct Activity: Identifiable {
        let conversation: HistoryConversation
        let record: AnalysisRecord
        var id: UUID { conversation.id }
    }

    let conversations: [HistoryConversation]
    @Binding var selectedDay: Date?
    let store: HistoryStore
    let onOpen: (UUID, UUID?) -> Void
    let openSettings: () -> Void

    @State private var calendarIsOpen = false
    private let calendar = Calendar.autoupdatingCurrent
    private let columns = [GridItem(.adaptive(minimum: 210), spacing: 22, alignment: .top)]

    var body: some View {
        let byDay = activitiesByDay
        VStack(spacing: 0) {
            heading
            Divider().overlay(WindowGlass.edge)

            boardContents(byDay)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: 16))
                .background { HistoryBoardSurface() }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func boardContents(_ byDay: [Date: [Activity]]) -> some View {
        if byDay.isEmpty {
            let isFiltered = selectedDay != nil
            ContentUnavailableView {
                Label(
                    isFiltered ? L10n.historyCalendarEmptyDay : L10n.historyEmpty,
                    systemImage: isFiltered ? "calendar" : "clock.arrow.circlepath"
                )
            } description: {
                if !isFiltered { Text(L10n.historyEmptyDescription) }
            }
        } else {
            daySections(byDay)
                .id(selectedDay)
        }
    }

    private var heading: some View {
        HStack {
            Text(L10n.historyMenu)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            calendarControls
            HistoryAgentSettingsButton(action: openSettings)
        }
        .frame(maxWidth: 920)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .frame(height: 58)
    }

    private var calendarControls: some View {
        HStack(spacing: 5) {
            Button {
                calendarIsOpen.toggle()
            } label: {
                if let selectedDay {
                    Label {
                        Text(selectedDay, format: .dateTime.year().month(.abbreviated).day())
                    } icon: {
                        Image(systemName: "calendar")
                    }
                } else {
                    Label(L10n.historyCalendar, systemImage: "calendar")
                }
            }
            .buttonStyle(CaptureGlassButtonStyle(emphasized: selectedDay != nil))
            .help(L10n.historyCalendar)
            .popover(isPresented: $calendarIsOpen, arrowEdge: .top) {
                HistoryCalendar(calendar: calendar, availableDays: availableDays, selectedDay: selectedDay) { day in
                    selectedDay = day
                    calendarIsOpen = false
                }
            }

            if selectedDay != nil {
                Button {
                    selectedDay = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(CaptureGlassButtonStyle(compact: true))
                .help(L10n.historyCalendarShowAll)
                .accessibilityLabel(Text(L10n.historyCalendarShowAll))
            }
        }
    }

    private var availableDays: Set<Date> {
        Set(conversations.lazy.flatMap(\.records).map { calendar.startOfDay(for: $0.createdAt) })
    }

    private var activitiesByDay: [Date: [Activity]] {
        if let selectedDay {
            let activities = conversations.compactMap { conversation -> Activity? in
                guard let record = conversation.records.last(where: {
                    calendar.isDate($0.createdAt, inSameDayAs: selectedDay)
                }) else { return nil }
                return Activity(conversation: conversation, record: record)
            }.sorted { $0.record.createdAt > $1.record.createdAt }
            return activities.isEmpty ? [:] : [calendar.startOfDay(for: selectedDay): activities]
        }

        let activities = conversations.map { Activity(conversation: $0, record: $0.last) }
        return Dictionary(grouping: activities) { calendar.startOfDay(for: $0.record.createdAt) }
    }

    private func daySections(_ byDay: [Date: [Activity]]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 21) {
                ForEach(byDay.keys.sorted(by: >), id: \.self) { day in
                    Section {
                        ForEach(byDay[day, default: []]) { activity in
                            sessionCard(activity)
                        }
                    } header: {
                        dayHeading(day)
                    }
                }
            }
            .frame(maxWidth: 920)
            .padding(.horizontal, 26)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func dayHeading(_ day: Date) -> some View {
        HStack(spacing: 13) {
            Text(day, format: .dateTime.year().month(.abbreviated).day().weekday(.abbreviated))
                .font(.caption.weight(.semibold))
                .foregroundStyle(WindowGlass.highlight)
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(LinearGradient(
                    colors: [WindowGlass.highlight.opacity(0.27), .clear],
                    startPoint: .leading, endPoint: .trailing
                ))
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 9)
    }

    private func sessionCard(_ activity: Activity) -> HistorySessionCard {
        let record = activity.record
        let outcome = store.pendingOutcome(for: record.id)
        let status = outcome?.status ?? record.status
        let title = activity.conversation.displayTitle
        let snippet = [outcome?.result, outcome?.error, record.result, record.errorMessage, record.note]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != title }

        return HistorySessionCard(
            thumbnailKey: HistoryBoardThumbnailKey(conversationID: activity.id, lastRecordID: activity.conversation.last.id),
            thumbnailLoader: store.boardThumbnailLoader,
            title: title, snippet: snippet ?? "\(record.action.title) · \(record.provider.title)",
            timestamp: record.createdAt, status: status == .completed ? nil : status.title,
            onOpen: { onOpen(activity.id, selectedDay == nil ? nil : record.id) }
        )
    }
}

private struct HistoryConversationView: View {
    let conversation: HistoryConversation
    let captures: [HistoryCapture]
    @Binding var draft: String
    let initialRecordID: UUID?
    let store: HistoryStore
    let controller: FrameLensController
    let onBack: () -> Void

    @State private var focusedPinID: HistoryCapture.Pin.ID?
    @State private var target: HistoryMessageTarget?
    @State private var composerIssue: String?
    @State private var previewPin: HistoryCapture.Pin?
    @State private var focusAfterPreview: HistoryCapture.Pin.ID?
    @State private var draftSelection: TextSelection?
    @State private var dismissedMention: SelectionMentionQuery?
    @FocusState private var composerFocused: Bool

    private var isWorking: Bool { conversation.records.contains { store.status(for: $0) == .running } }
    private var question: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var focusedCapture: HistoryCapture? { captures.first { $0.id == focusedPinID?.recordID } }
    private var focusedPin: HistoryCapture.Pin? { focusedCapture?.pins.first { $0.id == focusedPinID } }

    private var mentionQuery: SelectionMentionQuery? {
        guard !isWorking else { return nil }
        if let draftSelection {
            guard case .selection(let range) = draftSelection.indices, range.isEmpty else { return nil }
            return SelectionMentionQuery(text: draft, caret: range.lowerBound)
        }
        return SelectionMentionQuery(text: draft, caret: draft.endIndex)
    }

    private var mentionReferences: [Int: NumberedSelection] {
        let completed = Set(conversation.records.filter { store.status(for: $0) == .completed }.map(\.id))
        let selections = captures.filter { completed.contains($0.id) }.flatMap(\.pins).compactMap { pin in
            pin.id.selectionNumber.map { NumberedSelection(number: $0, png: pin.png) }
        }
        return NumberedSelection.referenceIndex(for: selections)
    }

    var body: some View {
        GeometryReader { geometry in
            let previewWidth = min(840, max(520, geometry.size.width - 52))
            let previewHeight = min(580, max(330, geometry.size.height - 48))
            content.sheet(item: $previewPin, onDismiss: finishPreview) { pin in
                HistoryScreenshotPreview(pin: pin) {
                    focusAfterPreview = pin.id
                    previewPin = nil
                }
                .frame(width: previewWidth, height: previewHeight)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            heading
            Divider().overlay(WindowGlass.edge)
            conversationPanel
        }
    }

    private var heading: some View {
        HStack(spacing: 11) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(CaptureGlassButtonStyle(compact: true))
            .help(L10n.historyMenu)
            .accessibilityLabel(Text(L10n.historyMenu))

            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(conversation.first.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(WindowGlass.muted)
            }

            Spacer(minLength: 8)

            HistoryAgentSettingsButton(action: controller.openHistoryAgentSettings)
        }
        .padding(.horizontal, 16)
        .frame(height: 55)
    }

    private var composer: some View {
        let query = mentionQuery
        let active = query == dismissedMention ? nil : query
        let choices = active?.choices(in: mentionReferences) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            referenceChip

            if let composerIssue {
                Text(composerIssue)
                    .font(.caption)
                    .foregroundStyle(WindowGlass.muted)
            }

            if let active, !choices.isEmpty {
                NumberedSelectionRow(selections: choices, action: .choose { _ = chooseMention($0, query: active) })
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField(L10n.chatInputHint, text: $draft, selection: $draftSelection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...4)
                    .padding(.vertical, 8)
                    .focused($composerFocused)
                    .onChange(of: draft) { _, _ in composerIssue = nil }
                    .onKeyPress(.tab, phases: .down) { press in
                        guard press.modifiers.isEmpty, let active, let first = choices.first else { return .ignored }
                        return chooseMention(first.number, query: active) ? .handled : .ignored
                    }
                    .onKeyPress(.escape) {
                        guard let active, !choices.isEmpty else { return .ignored }
                        dismissedMention = active
                        return .handled
                    }

                Text(controller.agents.provider.title)
                    .font(.caption2)
                    .foregroundStyle(WindowGlass.muted)
                    .lineLimit(1)
                    .padding(.bottom, 8)

                Button(action: send) {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(CaptureGlassButtonStyle(emphasized: true, compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .help(L10n.chatSend)
                .accessibilityLabel(Text(L10n.chatSend))
                .disabled(isWorking || question.isEmpty)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(WindowGlass.finish, in: .rect(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(composerFocused ? WindowGlass.highlight.opacity(0.54) : WindowGlass.edge)
                .allowsHitTesting(false)
        }
        .onChange(of: query) { _, current in
            if dismissedMention != current { dismissedMention = nil }
        }
    }

    private func chooseMention(_ number: Int, query: SelectionMentionQuery) -> Bool {
        guard mentionQuery == query, let edit = query.edit(for: number, in: draft) else { return false }
        var updated = draft
        updated.replaceSubrange(edit.target, with: edit.replacement)
        guard let caret = Range(edit.caret, in: updated)?.lowerBound else { return false }
        draft = updated
        draftSelection = TextSelection(insertionPoint: caret)
        dismissedMention = SelectionMentionQuery(text: updated, caret: caret)
        composerFocused = true
        return true
    }

    @ViewBuilder
    private var referenceChip: some View {
        if let capture = focusedCapture, let pin = focusedPin {
            let label = captures.count == 1 ? pin.label : "\(L10n.historyCaptureTurn(capture.turn.formatted())) · \(pin.label)"
            HStack(spacing: 6) {
                Label(label, systemImage: "photo")
                    .lineLimit(1)
                Button {
                    focusedPinID = nil
                    target = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 15, height: 15)
                }
                .buttonStyle(.borderless)
                .help(L10n.historyClearSelection)
                .accessibilityLabel(Text(L10n.historyClearSelection))
            }
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(WindowGlass.panelRaised, in: .rect(cornerRadius: 5))
        }
    }

    private var conversationPanel: some View {
        VStack(spacing: 0) {
            transcript

            composer
                .frame(maxWidth: 650)
                .padding(.horizontal, 22)
                .padding(.top, 9)
                .padding(.bottom, 15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transcript: HistoryTranscript {
        let capturesByRequest = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0) })
        return HistoryTranscript(
            records: conversation.records, captures: capturesByRequest, target: target, initialRecordID: initialRecordID,
            focusedPinID: focusedPinID, store: store, controller: controller, onOpenImage: { previewPin = $0 }
        )
    }

    private func focus(_ id: HistoryCapture.Pin.ID) {
        focusedPinID = id
        target = HistoryMessageTarget(recordID: id.recordID)
        composerFocused = true
    }

    private func finishPreview() {
        guard let id = focusAfterPreview else { return }
        focusAfterPreview = nil
        focus(id)
    }

    private func send() {
        let note = question
        guard !isWorking, !note.isEmpty else { return }
        let history = store.completedTurns(conversation.records)
        let answeredIDs = Set(history.map(\.id))
        let capture = focusedCapture ?? captures.last(where: { !answeredIDs.contains($0.id) })
        let pin = focusedPin
        let reference = capture.map { ScreenshotReference(turn: $0.turn, selectionNumber: pin?.id.selectionNumber) }

        composerIssue = controller.sendHistoryMessage(
            note, conversationID: conversation.id, history: history,
            png: pin?.png ?? capture?.screenshot, reference: reference
        )
        if composerIssue == nil {
            draft = ""
            draftSelection = nil
        }
    }
}

private struct HistoryAgentSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
        }
        .buttonStyle(CaptureGlassButtonStyle(compact: true))
        .help(L10n.settingsMenu)
        .accessibilityLabel(Text(L10n.settingsMenu))
    }
}

private extension HistoryConversation {
    var displayTitle: String {
        let firstQuestion = first.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return firstQuestion.isEmpty ? first.action.resultTitle : firstQuestion
    }
}

private struct HistoryMessageTarget: Equatable {
    let recordID: UUID
    let activation = UUID()
}

private struct HistoryTranscript: View {
    let records: [AnalysisRecord]
    let captures: [UUID: HistoryCapture]
    let target: HistoryMessageTarget?
    let initialRecordID: UUID?
    let focusedPinID: HistoryCapture.Pin.ID?
    let store: HistoryStore
    let controller: FrameLensController
    let onOpenImage: (HistoryCapture.Pin) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(records, id: \.id) { record in
                        message(for: record)
                            .id(record.id)
                    }
                }
                .frame(maxWidth: 650, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: target, initial: true) { previous, next in
                if let next {
                    proxy.scrollTo(next.recordID, anchor: .top)
                } else if previous == nil, let initialRecordID {
                    proxy.scrollTo(initialRecordID, anchor: .top)
                } else if let last = records.last {
                    proxy.scrollTo(last.id, anchor: records.count == 1 ? .top : .bottom)
                }
            }
            .onChange(of: records.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func message(for record: AnalysisRecord) -> HistoryMessage {
        let recordID = record.id
        let conversationID = record.historyConversationID
        return HistoryMessage(
            record: record,
            capture: captures[recordID],
            focusedPinID: focusedPinID,
            isFocused: target?.recordID == recordID,
            outcome: store.pendingOutcome(for: recordID),
            onOpenImage: onOpenImage,
            onCancel: { controller.cancelRequest(recordID) },
            onRetrySave: store.retryPendingWrites,
            onOpenCodex: { threadID in
                controller.launchCodexThread(threadID, conversationID: conversationID)
            }
        )
    }
}

private struct HistoryMessage: View {
    let record: AnalysisRecord
    let capture: HistoryCapture?
    let focusedPinID: HistoryCapture.Pin.ID?
    let isFocused: Bool
    let outcome: AnalysisOutcome?
    let onOpenImage: (HistoryCapture.Pin) -> Void
    let onCancel: () -> Void
    let onRetrySave: () -> Void
    let onOpenCodex: (String) -> String?
    @State private var codexIssue: String?

    private var status: RequestStatus { outcome?.status ?? record.status }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            metadata
            userContent
            reply
            saveNotice
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isFocused ? WindowGlass.panel : .clear, in: .rect(cornerRadius: 9))
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(WindowGlass.highlight.opacity(0.46), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button(L10n.historyRequestID(record.id.uuidString)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(record.id.uuidString, forType: .string)
            }
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            Text(record.action.title)
                .fontWeight(.medium)
            if let capture {
                Text(L10n.historyCaptureTurn(capture.turn.formatted()))
            }
            Spacer(minLength: 5)
            Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                .monospacedDigit()
        }
        .font(.caption2)
        .foregroundStyle(WindowGlass.muted)
        .lineLimit(1)
        .help(L10n.historyRequestID(record.id.uuidString))
    }

    @ViewBuilder
    private var userContent: some View {
        if record.note?.isEmpty == false || capture != nil {
            HStack {
                Spacer(minLength: 28)
                VStack(alignment: .trailing, spacing: 8) {
                    if let note = record.note, !note.isEmpty { questionBubble(note) }
                    if let capture {
                        HistoryMessageImages(pins: capture.pins, focusedPin: focusedPinID, onOpen: onOpenImage)
                    }
                }
            }
        }
    }

    private func questionBubble(_ note: String) -> some View {
        Text(note)
            .font(.body.weight(.medium))
            .lineSpacing(2)
            .textSelection(.enabled)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(WindowGlass.finish, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(WindowGlass.rim, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(record.provider.title)
                    .fontWeight(.semibold)
                if status != .completed { Text(status.title) }
            }
            .font(.caption)
            .foregroundStyle(WindowGlass.muted)

            if let result = outcome?.result ?? record.result {
                Text(result)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                replyActions(result)
            } else if let error = outcome?.error ?? record.errorMessage {
                Text(error)
                    .font(.callout)
                    .textSelection(.enabled)
            } else if status == .running {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.statusProcessing)
                        .font(.callout)
                    Spacer(minLength: 2)
                    Button(L10n.cancel, action: onCancel)
                        .controlSize(.small)
                }
            }

            if let codexIssue {
                Text(codexIssue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func replyActions(_ result: String) -> some View {
        HStack(spacing: 11) {
            CopyResultButton(text: result)
            if let threadID = outcome?.codexThreadID ?? record.codexThreadID {
                Button(L10n.chatOpenCodex) { codexIssue = onOpenCodex(threadID) }
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private var saveNotice: some View {
        if outcome != nil {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L10n.historyUpdatePending)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(L10n.retry, action: onRetrySave)
                    .buttonStyle(.borderless)
            }
            .font(.caption)
        }
    }
}
