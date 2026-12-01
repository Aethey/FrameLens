import Foundation

nonisolated enum AgentEffort: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: L10n.agentEffortAutomatic
        case .none: L10n.agentEffortNone
        case .minimal: L10n.agentEffortMinimal
        case .low: L10n.agentEffortLow
        case .medium: L10n.agentEffortMedium
        case .high: L10n.agentEffortHigh
        case .xhigh: L10n.agentEffortExtraHigh
        case .max: L10n.agentEffortMax
        }
    }

    var timeoutSeconds: Int {
        switch self {
        case .automatic, .none, .minimal, .low: 90
        case .medium: 120
        case .high: 180
        case .xhigh, .max: 300
        }
    }
}

nonisolated struct AgentModelOption: Identifiable, Sendable {
    let id: String
    let title: String
    var efforts: [AgentEffort]? = nil
    var defaultEffort: AgentEffort? = nil
    var isDefault = false

    static let claude: [AgentModelOption] = [
        AgentModelOption(id: "sonnet", title: "Claude Sonnet"),
        AgentModelOption(id: "opus", title: "Claude Opus"),
        AgentModelOption(id: "haiku", title: "Claude Haiku"),
        AgentModelOption(id: "fable", title: "Claude Fable"),
    ]
}

nonisolated enum AgentModelOptions {
    static func efforts(for provider: AgentProvider, model: String, catalog: [AgentModelOption] = []) -> [AgentEffort] {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let levels: [AgentEffort]
        switch provider {
        case .codex:
            let entry = catalog.first { model.isEmpty ? $0.isDefault : $0.id.lowercased() == model }
            levels = entry?.efforts ?? [.none, .minimal, .low, .medium, .high, .xhigh, .max]
        case .claude:
            if ["claude-3", "claude-haiku-4", "claude-sonnet-4-5", "claude-sonnet-4-0", "claude-opus-4-0", "claude-opus-4-1"]
                .contains(where: { model.hasPrefix($0) }) {
                levels = []
            } else if model.hasPrefix("claude-opus-4-6") || model.hasPrefix("claude-sonnet-4-6") {
                levels = [.low, .medium, .high, .max]
            } else {
                levels = [.low, .medium, .high, .xhigh, .max]
            }
        case .gemini:
            levels = GeminiThinking(model: model)?.efforts ?? []
        case .customAPI:
            levels = [.none, .minimal, .low, .medium, .high, .xhigh, .max]
        }
        return [.automatic] + AgentEffort.allCases.filter { $0 != .automatic && levels.contains($0) }
    }
}

nonisolated enum GeminiThinking {
    case levels([AgentEffort])
    case budget(canDisable: Bool)

    init?(model: String) {
        let model = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        switch model {
        case let id where id.hasPrefix("gemini-2.5-pro"):
            self = .budget(canDisable: false)
        case let id where id.hasPrefix("gemini-2.5-flash") && !id.contains("-image") && !id.contains("-tts"):
            self = .budget(canDisable: true)
        case let id where id.hasPrefix("gemini-3.1-flash-lite-image"):
            self = .levels([.minimal, .high])
        case let id where id.hasPrefix("gemini-3-pro"):
            self = .levels([.low, .high])
        case let id where id.hasPrefix("gemini-4-neon") || id.hasPrefix("gemini-4-hydrogen"):
            self = .levels([.low, .medium, .high, .xhigh])
        case let id where ["gemini-3.1-pro", "gemini-3.8-flash", "gemini-4-argon", "gemini-4-carbon"]
            .contains(where: { id.hasPrefix($0) }):
            self = .levels([.low, .medium, .high])
        case let id where [
            "gemini-3-flash", "gemini-3.1-flash-lite", "gemini-3.5-flash", "gemini-3.6-flash", "gemini-robotics-er-2",
        ]
            .contains(where: { id.hasPrefix($0) }):
            self = .levels([.minimal, .low, .medium, .high])
        default:
            return nil
        }
    }

    var efforts: [AgentEffort] {
        switch self {
        case .levels(let levels): levels
        case .budget(let canDisable): canDisable ? [.none, .low, .medium, .high] : [.low, .medium, .high]
        }
    }

    func configuration(for effort: AgentEffort) throws -> [String: Any] {
        guard efforts.contains(effort) else { throw AgentError.invalidEffort }
        switch self {
        case .levels:
            return ["thinkingLevel": effort.rawValue]
        case .budget:
            let budgets: [AgentEffort: Int] = [.none: 0, .low: 1_024, .medium: 4_096, .high: 16_384]
            guard let budget = budgets[effort] else { throw AgentError.invalidEffort }
            return ["thinkingBudget": budget]
        }
    }
}
