import Foundation
import Observation
import SwiftData

nonisolated enum ScreenshotAction: String, Sendable {
    case translate
    case analyze
    case analyzeRecording
    case followUp

    var title: String {
        switch self {
        case .translate: L10n.translate
        case .analyze: L10n.analyze
        case .analyzeRecording: L10n.recordingAnalyze
        case .followUp: L10n.chatFollowUp
        }
    }

    func workingTitle(agent: AgentProvider) -> String {
        switch self {
        case .translate: L10n.agentWorkingTranslate(agent.title)
        case .analyze, .analyzeRecording: L10n.agentWorkingAnalyze(agent.title)
        case .followUp: L10n.chatWorking(agent.title)
        }
    }

    var resultTitle: String {
        switch self {
        case .translate: L10n.translationResult
        case .analyze: L10n.analysisResult
        case .analyzeRecording: L10n.recordingAnalysis
        case .followUp: L10n.chatTitle
        }
    }

    var symbol: String {
        switch self {
        case .translate: "character.bubble"
        case .analyze: "sparkle.magnifyingglass"
        case .analyzeRecording: "video"
        case .followUp: "bubble.left.and.bubble.right"
        }
    }
}

nonisolated enum RequestStatus: String, Sendable {
    case running
    case completed
    case failed
    case cancelled
    case interrupted

    var title: String {
        switch self {
        case .running: L10n.statusRunning
        case .completed: L10n.statusCompleted
        case .failed: L10n.statusFailed
        case .cancelled: L10n.statusCancelled
        case .interrupted: L10n.statusInterrupted
        }
    }
}

nonisolated struct AnalysisOutcome: Sendable {
    let status: RequestStatus
    let result: String?
    let error: String?
    let codexThreadID: String?
    let finishedAt = Date.now
}

@Model
nonisolated final class AnalysisRecord {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var finishedAt: Date?
    var actionCode: String
    var agentCode: String?
    var conversationID: UUID?
    var codexThreadID: String?
    var statusCode: String
    @Attribute(.externalStorage) var screenshot: Data
    @Attribute(.externalStorage) var selectionArchive: Data? = nil
    var note: String?
    var result: String?
    var errorMessage: String?

    var action: ScreenshotAction {
        ScreenshotAction(rawValue: actionCode) ?? .analyze
    }

    var status: RequestStatus {
        RequestStatus(rawValue: statusCode) ?? .interrupted
    }

    var provider: AgentProvider {
        agentCode.flatMap(AgentProvider.init(rawValue:)) ?? .codex
    }

    var historyConversationID: UUID { conversationID ?? id }

    var capturedSelections: [NumberedSelection] {
        guard let selectionArchive else { return [] }
        let decoder = PropertyListDecoder()
        if let selections = try? decoder.decode([NumberedSelection].self, from: selectionArchive) {
            return selections
        }
        let legacyImages = (try? decoder.decode([Data].self, from: selectionArchive)) ?? []
        return legacyImages.enumerated().map { index, png in
            NumberedSelection(number: index + 1, png: png)
        }
    }

    init(id: UUID, conversationID: UUID, input: ChatInput, provider: AgentProvider, capture: CapturedImage? = nil) {
        self.id = id
        createdAt = .now
        self.conversationID = conversationID
        actionCode = input.action.rawValue
        agentCode = provider.rawValue
        statusCode = RequestStatus.running.rawValue
        screenshot = capture?.png ?? Data()
        if let capture {
            selectionArchive = try? PropertyListEncoder().encode(capture.selections)
        }
        note = input.note
    }

    func finish(_ outcome: AnalysisOutcome) {
        statusCode = outcome.status.rawValue
        finishedAt = outcome.finishedAt
        result = outcome.result
        errorMessage = outcome.error
        codexThreadID = outcome.codexThreadID
    }
}

struct HistoryConversation: Identifiable {
    let id: UUID
    let first: AnalysisRecord
    let last: AnalysisRecord
    let records: [AnalysisRecord]

    static func grouped(_ records: [AnalysisRecord]) -> [Self] {
        let grouped = Dictionary(grouping: records, by: \.historyConversationID)
        var seen: Set<UUID> = []
        return records.reversed().compactMap { last in
            let id = last.historyConversationID
            guard seen.insert(id).inserted, let records = grouped[id], let first = records.first else { return nil }
            return Self(id: id, first: first, last: last, records: records)
        }
    }

    var captures: [HistoryCapture] {
        records.enumerated().compactMap { index, record in
            HistoryCapture(record: record, turn: index + 1)
        }
    }
}

struct HistoryCapture: Identifiable {
    struct Pin: Identifiable {
        struct ID: Hashable {
            let recordID: UUID
            let selectionNumber: Int?
        }

        let id: ID
        let png: Data

        var label: String { id.selectionNumber.map { "#\($0)" } ?? L10n.historyOriginalCapture }
    }

    let id: UUID
    let turn: Int
    let screenshot: Data
    let pins: [Pin]

    init?(record: AnalysisRecord, turn: Int) {
        let screenshot = record.screenshot
        guard !screenshot.isEmpty else { return nil }
        let recordID = record.id
        let selections = record.capturedSelections
        id = recordID
        self.turn = turn
        self.screenshot = screenshot
        if !selections.isEmpty {
            pins = selections.map { selection in
                Pin(id: .init(recordID: recordID, selectionNumber: selection.number), png: selection.png)
            }
        } else {
            pins = [Pin(id: .init(recordID: recordID, selectionNumber: nil), png: screenshot)]
        }
    }
}

@Observable
final class HistoryStore {
    let container: ModelContainer
    @ObservationIgnored private let log: DebugLog
    @ObservationIgnored lazy var boardThumbnailLoader: Task<HistoryBoardThumbnailLoader, Never> = {
        let container = self.container
        return Task.detached(priority: .utility) {
            HistoryBoardThumbnailLoader(modelContainer: container)
        }
    }()
    private var pending: [UUID: (record: AnalysisRecord, outcome: AnalysisOutcome)] = [:]

    init(directory: URL, log: DebugLog) throws {
        self.log = log
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let schema = Schema([AnalysisRecord.self])
        let configuration = ModelConfiguration(
            "FrameLens",
            schema: schema,
            url: directory.appendingPathComponent("History.store"),
            cloudKitDatabase: .none
        )
        container = try ModelContainer(for: schema, configurations: [configuration])
        container.mainContext.autosaveEnabled = false
    }

    func recoverInterrupted(onInterrupted: (UUID) -> Void) throws -> [UUID] {
        let running = RequestStatus.running.rawValue
        let records = try container.mainContext.fetch(
            FetchDescriptor<AnalysisRecord>(predicate: #Predicate { $0.statusCode == running })
        )
        for record in records {
            onInterrupted(record.id)
            let outcome = AnalysisOutcome(
                status: .interrupted, result: nil, error: L10n.historyInterruptedReason, codexThreadID: nil
            )
            pending[record.id] = (record, outcome)
        }
        retryPendingWrites()
        return records.map(\.id)
    }

    func insert(_ record: AnalysisRecord) throws {
        container.mainContext.insert(record)
        try save()
    }

    func finish(_ record: AnalysisRecord, outcome: AnalysisOutcome) throws {
        let id = record.id
        record.finish(outcome)
        do {
            try save()
        } catch {
            pending[id] = (record, outcome)
            throw error
        }
    }

    func pendingOutcome(for id: UUID) -> AnalysisOutcome? {
        pending[id]?.outcome
    }

    func status(for record: AnalysisRecord) -> RequestStatus {
        pendingOutcome(for: record.id)?.status ?? record.status
    }

    func completedTurns(_ records: [AnalysisRecord]) -> [ChatTurn] {
        let firstAction = records.first?.action ?? .followUp
        return records.enumerated().compactMap { index, record in
            let outcome = pendingOutcome(for: record.id)
            guard (outcome?.status ?? record.status) == .completed,
                  let answer = outcome?.result ?? record.result else { return nil }
            let screenshot = record.screenshot
            let input = ChatInput(
                action: record.action, firstAction: firstAction,
                png: screenshot.isEmpty ? nil : screenshot, note: record.note,
                screenshotReference: screenshot.isEmpty ? nil : .init(turn: index + 1, selectionNumber: nil),
                selections: record.capturedSelections
            )
            return ChatTurn(id: record.id, input: input, answer: answer)
        }
    }

    func export(to directory: URL) async throws -> URL {
        let records = try container.mainContext.fetch(
            FetchDescriptor<AnalysisRecord>(sortBy: [SortDescriptor(\.createdAt)])
        )
        guard !records.isEmpty else { throw HistoryExportError.empty }

        let date = Date.FormatStyle(date: .abbreviated, time: .standard)
            .locale(AppLocalization.shared.language.locale ?? .current)
        let conversations = HistoryConversation.grouped(records).map { conversation in
            let heading = "\(L10n.chatTitle) · \(conversation.first.createdAt.formatted(date))"
            let turns = conversation.records.enumerated().map { index, record in
                let outcome = pendingOutcome(for: record.id)
                let turn = HistoryExportTurn(
                    id: record.id,
                    heading: "\(L10n.historyCaptureTurn((index + 1).formatted())) · \(record.action.title)",
                    timestamp: record.createdAt.formatted(date),
                    provider: record.provider.title,
                    status: (outcome?.status ?? record.status).title,
                    note: record.note,
                    result: outcome?.result ?? record.result,
                    error: outcome?.error ?? record.errorMessage
                )
                return (record, turn)
            }
            return (heading, turns)
        }
        try Task.checkCancellation()
        let writer = try HistoryExportWriter(
            to: directory, contextLabel: L10n.historyNote, screenshotLabel: L10n.historyScreenshotHeading
        )
        do {
            try await writer.appendMarkdown("# \(L10n.historyWindow)\n\n")
            for (heading, turns) in conversations {
                try await writer.appendMarkdown("## \(heading)\n\n")
                for (record, turn) in turns {
                    try Task.checkCancellation()
                    try await writer.append(turn, screenshot: record.screenshot, selections: record.capturedSelections)
                }
            }
            return try await writer.finish()
        } catch {
            await writer.discard()
            throw error
        }
    }

    func retryPendingWrites() {
        guard !pending.isEmpty else { return }
        for (record, outcome) in pending.values { record.finish(outcome) }
        do {
            try save()
            log.info("history.pending_saved", details: "count=\(pending.count)")
            pending.removeAll()
        } catch {
            log.error("history.pending_save_failed", details: "count=\(pending.count) error=\(DebugLog.code(for: error))")
        }
    }

    private func save() throws {
        do {
            try container.mainContext.save()
        } catch {
            container.mainContext.rollback()
            throw error
        }
    }
}
