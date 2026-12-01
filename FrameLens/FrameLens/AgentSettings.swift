import AppKit
import Foundation
import Observation

enum AgentConnection {
    case idle
    case checking
    case signingIn
    case connected(String)
    case configured
    case missingCLI
    case needsLogin
    case needsConfiguration
    case failed(String)

    var title: String {
        switch self {
        case .idle: L10n.agentConnectionIdle
        case .checking: L10n.agentConnectionChecking
        case .signingIn: L10n.agentConnectionBrowser
        case .connected: L10n.agentConnectionConnected
        case .configured: L10n.agentConfigured
        case .missingCLI: L10n.agentConnectionMissing
        case .needsLogin: L10n.agentConnectionLogin
        case .needsConfiguration: L10n.agentNeedsConfiguration
        case .failed: L10n.agentConnectionFailed
        }
    }

    var detail: String? {
        switch self {
        case .connected(let detail), .failed(let detail): detail
        case .missingCLI: L10n.agentInstalledHint
        default: nil
        }
    }

    var isBusy: Bool {
        switch self {
        case .checking, .signingIn: true
        default: false
        }
    }
}

@Observable
final class AgentSettings {
    private(set) var provider: AgentProvider
    private(set) var connection: AgentConnection = .idle
    private(set) var hasSavedAPIKey = false
    private(set) var revision: UInt = 0
    private(set) var codexModels: [AgentModelOption] = []
    private var cliModels: [AgentProvider: String]
    private var efforts: [AgentProvider: AgentEffort]
    private var geminiModel: String
    private var customAddress: String
    private var customModel: String

    @ObservationIgnored var onReady: (() -> Void)?
    @ObservationIgnored private(set) var connectionTask: Task<Void, Never>?
    @ObservationIgnored private let log: DebugLog
    @ObservationIgnored private let defaults: UserDefaults

    init(log: DebugLog) {
        let defaults = UserDefaults.standard
        self.defaults = defaults
        self.log = log
        provider = defaults.string(forKey: "agentProvider").flatMap(AgentProvider.init(rawValue:)) ?? .codex
        cliModels = Dictionary(uniqueKeysWithValues: [AgentProvider.codex, .claude].map { kind in
            (kind, defaults.string(forKey: "\(kind.rawValue)Model") ?? "")
        })
        efforts = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { kind in
            let stored = defaults.string(forKey: "\(kind.rawValue)ReasoningEffort")
            return (kind, stored.flatMap(AgentEffort.init(rawValue:)) ?? .automatic)
        })
        geminiModel = defaults.string(forKey: "geminiModel") ?? AgentAPIProfile.defaultGeminiModel
        customAddress = defaults.string(forKey: "customAgentAddress") ?? ""
        customModel = defaults.string(forKey: "customAgentModel") ?? ""
    }

    var apiAddress: String { provider == .customAPI ? customAddress : "" }
    var apiModel: String { provider == .gemini ? geminiModel : customModel }
    var cliModel: String { cliModels[provider] ?? "" }
    var effort: AgentEffort { efforts[provider] ?? .automatic }

    func select(_ provider: AgentProvider) {
        guard self.provider != provider, connectionTask == nil else { return }
        self.provider = provider
        defaults.set(provider.rawValue, forKey: "agentProvider")
        revision &+= 1
        connection = .idle
        hasSavedAPIKey = false
        log.info("agent.selected", details: "agent=\(provider.rawValue)")
        refresh()
    }

    func refresh() {
        if provider.command != nil {
            connectCLI(allowSignIn: false)
        } else {
            refreshAPIConfiguration()
        }
    }

    func connectCLI(allowSignIn: Bool = true) {
        guard provider.command != nil, connectionTask == nil else { return }
        let kind = provider
        guard let agent = localAgent() else {
            connection = .missingCLI
            log.info("agent.cli_not_found", details: "agent=\(kind.rawValue)")
            return
        }

        connection = .checking
        connectionTask = Task { [weak self] in
            guard let self else { return }
            defer { self.connectionTask = nil }
            do {
                if try await agent.isLoggedIn() {
                    self.connected(agent.executable.path)
                    return
                }
                guard allowSignIn else {
                    self.connection = .needsLogin
                    self.log.info("agent.login_required", details: "agent=\(kind.rawValue)")
                    return
                }
                self.connection = .signingIn
                try await agent.signIn()
                self.connected(agent.executable.path)
            } catch is CancellationError {
                self.connection = .idle
                self.log.info("agent.connection_cancelled", details: "agent=\(kind.rawValue)")
            } catch {
                let agentError = error as? AgentError
                self.connection = .failed(agentError?.localizedDescription ?? L10n.agentErrorStart)
                let code = agentError?.logCode ?? DebugLog.code(for: error)
                self.log.error("agent.connection_failed", details: "agent=\(kind.rawValue) reason=\(code)")
            }
        }
    }

    func setExecutable(_ url: URL, for provider: AgentProvider) {
        guard self.provider == provider, provider.command != nil, connectionTask == nil else { return }
        guard AgentCLI.isExecutable(url) else {
            connection = .failed(L10n.agentInvalidExecutable)
            return
        }
        defaults.set(url.path, forKey: executableKey(for: provider))
        if provider == .codex { codexModels = [] }
        revision &+= 1
        log.info("agent.cli_selected", details: "agent=\(provider.rawValue)")
        connectCLI()
    }

    func listModels(for kind: AgentProvider, address: String = "", key: String = "") async throws -> [AgentModelOption] {
        do {
            let models: [AgentModelOption]
            switch kind {
            case .codex:
                let cli = try codexCLI()
                models = try await CodexChat.listModels(using: cli)
                try Task.checkCancellation()
                guard (try? codexCLI().executable) == cli.executable else { throw CancellationError() }
                codexModels = models
            case .claude:
                models = AgentModelOption.claude
            case .gemini, .customAPI:
                models = try await APIScreenshotAgent.listModels(provider: kind, address: address, key: key)
            }
            log.info("agent.models.loaded", details: "agent=\(kind.rawValue) count=\(models.count)")
            return models
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            let code = (error as? CodexServerError)?.logCode ?? (error as? AgentError)?.logCode ?? DebugLog.code(for: error)
            log.error("agent.models.failed", details: "agent=\(kind.rawValue) reason=\(code)")
            throw error
        }
    }

    func saveCLI(model: String, effort: AgentEffort) throws {
        guard provider.command != nil, connectionTask == nil else { return }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.hasPrefix("-"), model.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AgentError.invalidModel
        }
        guard AgentModelOptions.efforts(for: provider, model: model, catalog: codexModels).contains(effort) else {
            throw AgentError.invalidEffort
        }
        cliModels[provider] = model
        defaults.set(model, forKey: "\(provider.rawValue)Model")
        storeEffort(effort)
        revision &+= 1
        log.info("agent.model_configured", details: "agent=\(provider.rawValue) explicit_model=\(!model.isEmpty) effort=\(effort.rawValue)")
        if case .needsConfiguration = connection { connectCLI(allowSignIn: false) }
    }

    func readyAgent() throws -> any ScreenshotAgent {
        if provider.command != nil {
            guard let agent = localAgent() else { throw AgentError.missingCLI }
            return agent
        }
        return APIScreenshotAgent(profile: try apiProfile(), log: log)
    }

    func refreshAPI(for original: any ScreenshotAgent) -> APIScreenshotAgent? {
        guard let original = original as? APIScreenshotAgent, provider == original.profile.provider,
              let profile = try? apiProfile(),
              provider == .gemini || profile.endpoint == original.profile.endpoint else { return nil }
        return APIScreenshotAgent(profile: profile, log: log)
    }

    func codexCLI() throws -> AgentCLI {
        let preferred = defaults.string(forKey: executableKey(for: .codex))
        guard let url = AgentCLI.locate(.codex, preferredPath: preferred) ?? bundledCodexCLI() else {
            throw AgentError.missingCLI
        }
        return AgentCLI(provider: .codex, executable: url, log: log)
    }

    private func bundledCodexCLI() -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: CodexChat.desktopURL),
              let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
              ["com.openai.codex", "com.openai.chat"].contains(identifier),
              let resources = bundle.resourceURL else { return nil }
        return ["codex-cli/bin/codex", "codex"].lazy
            .map { resources.appendingPathComponent($0) }
            .first(where: AgentCLI.isExecutable)
    }

    func saveAPI(address: String, model: String, key: String, effort: AgentEffort) throws {
        let profile = try AgentAPIProfile.make(provider: provider, address: address, model: model, effort: effort)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            guard key.rangeOfCharacter(from: .controlCharacters) == nil else { throw AgentError.apiKeyRejected }
            try AgentKeychain.save(key, for: profile.keyAccount)
        } else if provider == .gemini, try AgentKeychain.key(for: profile.keyAccount) == nil {
            throw AgentError.apiKeyRequired
        }

        if provider == .gemini {
            geminiModel = profile.model
            defaults.set(profile.model, forKey: "geminiModel")
        } else {
            customAddress = profile.endpoint.absoluteString
            customModel = profile.model
            defaults.set(customAddress, forKey: "customAgentAddress")
            defaults.set(customModel, forKey: "customAgentModel")
        }
        storeEffort(effort)
        revision &+= 1
        refreshAPIConfiguration()
        log.info("agent.api_configured", details: "agent=\(provider.rawValue) effort=\(effort.rawValue)")
    }

    func removeAPIKey() throws {
        let profile = try apiProfile()
        try AgentKeychain.remove(for: profile.keyAccount)
        revision &+= 1
        refreshAPIConfiguration()
        log.info("agent.api_key_removed", details: "agent=\(provider.rawValue)")
    }

    func reportSuccess(revision: UInt) {
        guard self.revision == revision, !connection.isBusy else { return }
        if case .connected = connection { return }
        if let agent = localAgent() {
            connected(agent.executable.path)
        } else if provider.command == nil {
            connected(apiModel)
        }
    }

    func reportSetupIssue(_ error: AgentError, revision: UInt) {
        guard self.revision == revision, !connection.isBusy, error.requiresSetup else { return }
        switch error {
        case .missingCLI: connection = .missingCLI
        case .loginRequired: connection = .needsLogin
        case .apiKeyRequired, .invalidModel, .invalidEndpoint, .invalidEffort: connection = .needsConfiguration
        default: connection = .failed(error.localizedDescription)
        }
    }

    private func refreshAPIConfiguration() {
        hasSavedAPIKey = false
        do {
            let profile = try apiProfile()
            hasSavedAPIKey = try AgentKeychain.key(for: profile.keyAccount) != nil
            if provider == .gemini, !hasSavedAPIKey {
                connection = .needsConfiguration
            } else {
                connection = .configured
                onReady?()
            }
        } catch let error as AgentError {
            switch error {
            case .invalidEndpoint, .invalidModel, .invalidEffort: connection = .needsConfiguration
            default:
                connection = .failed(error.localizedDescription)
                log.error("agent.api_configuration_failed", details: "agent=\(provider.rawValue) reason=\(error.logCode)")
            }
        } catch {
            connection = .failed(L10n.agentErrorStart)
            log.error("agent.api_configuration_failed", details: DebugLog.code(for: error))
        }
    }

    private func apiProfile() throws -> AgentAPIProfile {
        try AgentAPIProfile.make(provider: provider, address: apiAddress, model: apiModel, effort: effort)
    }

    private func storeEffort(_ effort: AgentEffort) {
        efforts[provider] = effort
        defaults.set(effort.rawValue, forKey: "\(provider.rawValue)ReasoningEffort")
    }

    func localAgent(for kind: AgentProvider? = nil) -> (any LocalScreenshotAgent)? {
        let kind = kind ?? provider
        let model = cliModels[kind] ?? ""
        let effort = efforts[kind] ?? .automatic
        switch kind {
        case .codex:
            guard let cli = try? codexCLI() else { return nil }
            let catalogEntry = codexModels.first { model.isEmpty ? $0.isDefault : $0.id == model }
            return CodexAgent(
                cli: cli, model: catalogEntry?.id ?? model,
                effort: effort == .automatic ? catalogEntry?.defaultEffort ?? .automatic : effort
            )
        case .claude:
            let preferred = defaults.string(forKey: executableKey(for: .claude))
            guard let executable = AgentCLI.locate(.claude, preferredPath: preferred) else { return nil }
            return ClaudeAgent(
                cli: AgentCLI(provider: .claude, executable: executable, log: log), model: model, effort: effort
            )
        case .gemini, .customAPI: return nil
        }
    }

    private func executableKey(for provider: AgentProvider) -> String {
        "\(provider.rawValue)Executable"
    }

    private func connected(_ detail: String) {
        connection = .connected(detail)
        log.info("agent.connected", details: "agent=\(provider.rawValue)")
        onReady?()
    }
}
