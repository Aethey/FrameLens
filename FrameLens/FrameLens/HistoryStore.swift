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

enum RequestStatus: String {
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

struct AnalysisOutcome {
    let status: RequestStatus
    let result: String?
    let error: String?
    let codexThreadID: String?
    let finishedAt = Date.now
}

@Model
final class AnalysisRecord {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var finishedAt: Date?
    var actionCode: String
    var agentCode: String?
    var conversationID: UUID?
    var codexThreadID: String?
    var statusCode: String
    @Attribute(.externalStorage) var screenshot: Data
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

    init(id: UUID, conversationID: UUID, input: ChatInput, provider: AgentProvider) {
        self.id = id
        createdAt = .now
        self.conversationID = conversationID
        actionCode = input.action.rawValue
        agentCode = provider.rawValue
        statusCode = RequestStatus.running.rawValue
        screenshot = input.png ?? Data()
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

@Observable
final class HistoryStore {
    let container: ModelContainer
    @ObservationIgnored private let log: DebugLog
    private var pending: [UUID: (record: AnalysisRecord, outcome: AnalysisOutcome)] = [:]

    init(log: DebugLog) throws {
        self.log = log
        let directory = log.directory.deletingLastPathComponent()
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
