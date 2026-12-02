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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

private struct HistoryRecordsView: View {
    @Query(sort: \AnalysisRecord.createdAt) private var records: [AnalysisRecord]
    @State private var conversationID: UUID?
    @State private var drafts: [UUID: String] = [:]
    let store: HistoryStore
    let controller: FrameLensController

    var body: some View {
        let conversations = HistoryConversation.grouped(records)
        if let conversationID, let conversation = conversations.first(where: { $0.id == conversationID }) {
            HistoryConversationView(
                conversation: conversation, captures: conversation.captures, draft: draft(for: conversationID),
                store: store, controller: controller, onBack: { self.conversationID = nil }
            )
            .id(conversationID)
        } else {
            HistoryConversationList(
                conversations: conversations, store: store,
                onOpen: { conversationID = $0 }, openSettings: controller.openHistoryAgentSettings
            )
        }
    }

    private func draft(for id: UUID) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }
}

private struct HistoryConversationList: View {
    let conversations: [HistoryConversation]
    let store: HistoryStore
    let onOpen: (UUID) -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()

            if conversations.isEmpty {
                ContentUnavailableView {
                    Label(L10n.historyEmpty, systemImage: "clock.arrow.circlepath")
                } description: {
                    Text(L10n.historyEmptyDescription)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                daySections
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var heading: some View {
        HStack {
            Text(L10n.historyMenu)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            HistoryAgentSettingsButton(action: openSettings)
        }
        .frame(maxWidth: 740)
        .padding(.horizontal, 27)
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var daySections: some View {
        let calendar = Calendar.autoupdatingCurrent
        let byDay = Dictionary(grouping: conversations) { calendar.startOfDay(for: $0.last.createdAt) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(byDay.keys.sorted(by: >), id: \.self) { day in
                    daySection(day, conversations: byDay[day, default: []])
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, 21)
            .padding(.vertical, 19)
            .frame(maxWidth: .infinity)
        }
    }

    private func daySection(_ day: Date, conversations: [HistoryConversation]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(day, format: .dateTime.year().month(.abbreviated).day().weekday(.abbreviated))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 9)
                .accessibilityAddTraits(.isHeader)

            LazyVStack(spacing: 2) {
                ForEach(conversations) { conversation in
                    HistoryConversationRow(
                        conversation: conversation, outcome: store.pendingOutcome(for: conversation.last.id),
                        onOpen: { onOpen(conversation.id) }
                    )
                }
            }
        }
    }
}

private struct HistoryConversationView: View {
    let conversation: HistoryConversation
    let captures: [HistoryCapture]
    @Binding var draft: String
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
            Divider()
            HStack(spacing: 0) {
                if !captures.isEmpty {
                    HistoryPinBoard(captures: captures, focusedPin: focusedPinID) { previewPin = $0 }
                        .frame(width: 248)
                    Divider()
                }
                conversationPanel
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var heading: some View {
        HStack(spacing: 11) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .help(L10n.historyMenu)
            .accessibilityLabel(Text(L10n.historyMenu))

            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(conversation.first.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.bottom, 8)

                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(isWorking || question.isEmpty ? Color.secondary.opacity(0.58) : Color.primary)
                        .frame(width: 28, height: 29)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .help(L10n.chatSend)
                .accessibilityLabel(Text(L10n.chatSend))
                .disabled(isWorking || question.isEmpty)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.028), in: .rect(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(.primary.opacity(composerFocused ? 0.22 : 0.075))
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
            .background(.primary.opacity(0.065), in: .rect(cornerRadius: 5))
        }
    }

    private var conversationPanel: some View {
        VStack(spacing: 0) {
            Text(L10n.historyConversationList)
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: 650, alignment: .leading)
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity)
                .frame(height: 44)

            transcript

            composer
                .frame(maxWidth: 650)
                .padding(.horizontal, 22)
                .padding(.top, 9)
                .padding(.bottom, 15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var transcript: HistoryTranscript {
        let turns = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0.turn) })
        return HistoryTranscript(
            records: conversation.records, captureTurns: turns, target: target, store: store, controller: controller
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
        .buttonStyle(.borderless)
        .help(L10n.settingsMenu)
        .accessibilityLabel(Text(L10n.settingsMenu))
    }
}

private struct HistoryConversationRow: View {
    let conversation: HistoryConversation
    let outcome: AnalysisOutcome?
    let onOpen: () -> Void
    @State private var isHovered = false

    private var status: RequestStatus { outcome?.status ?? conversation.last.status }

    private var subtitle: String {
        let preview = outcome?.result ?? outcome?.error ?? conversation.last.result ?? conversation.last.errorMessage
        let text = preview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty { return text }
        return "\(conversation.first.action.title) · \(conversation.last.provider.title)"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                thumbnail

                VStack(alignment: .leading, spacing: 4) {
                    Text(conversation.displayTitle)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(conversation.last.createdAt, format: .dateTime.hour().minute())
                    if status != .completed { Text(status.title) }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(.primary.opacity(isHovered ? 0.05 : 0), in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var thumbnail: some View {
        let imageRecord = conversation.records.first { !$0.screenshot.isEmpty }
        return HistoryThumbnail(data: imageRecord?.screenshot, fallbackSymbol: conversation.first.action.symbol)
            .id(imageRecord?.id)
            .frame(width: 62, height: 43)
            .clipShape(.rect(cornerRadius: 6))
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
    let captureTurns: [UUID: Int]
    let target: HistoryMessageTarget?
    let store: HistoryStore
    let controller: FrameLensController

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
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: target, initial: true) { _, next in
                if let next {
                    proxy.scrollTo(next.recordID, anchor: .top)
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
            captureTurn: captureTurns[recordID],
            isFocused: target?.recordID == recordID,
            outcome: store.pendingOutcome(for: recordID),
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
    let captureTurn: Int?
    let isFocused: Bool
    let outcome: AnalysisOutcome?
    let onCancel: () -> Void
    let onRetrySave: () -> Void
    let onOpenCodex: (String) -> String?
    @State private var codexIssue: String?

    private var status: RequestStatus { outcome?.status ?? record.status }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            metadata

            if let note = record.note, !note.isEmpty { questionBubble(note) }
            reply
            saveNotice
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(isFocused ? 0.045 : 0), in: .rect(cornerRadius: 9))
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
            if let captureTurn {
                Text(L10n.historyCaptureTurn(captureTurn.formatted()))
            }
            Spacer(minLength: 5)
            Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                .monospacedDigit()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help(L10n.historyRequestID(record.id.uuidString))
    }

    private func questionBubble(_ note: String) -> some View {
        HStack {
            Spacer(minLength: 28)
            Text(note)
                .font(.body.weight(.medium))
                .lineSpacing(2)
                .textSelection(.enabled)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(.primary.opacity(0.065), in: .rect(cornerRadius: 10))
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
            .foregroundStyle(.secondary)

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
