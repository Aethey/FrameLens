import SwiftUI

enum SettingsPane: CaseIterable, Hashable {
    case agent
    case capture

    var title: String {
        switch self {
        case .agent: L10n.agentTitle
        case .capture: L10n.settingsCaptureTab
        }
    }

    var symbol: String {
        switch self {
        case .agent: "sparkles"
        case .capture: "viewfinder"
        }
    }
}

struct SettingsView: View {
    let controller: FrameLensController

    private let rowInset: CGFloat = 14
    private let iconWidth: CGFloat = 22
    private let labelSpacing: CGFloat = 9

    var body: some View {
        NavigationSplitView {
            List(selection: selectedPane) {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    HStack(spacing: 8) {
                        WindowSidebarIcon(symbol: pane.symbol)
                        Text(pane.title)
                    }
                    .padding(.vertical, 3)
                    .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 174, max: 210)
        } detail: {
            WindowPage {
                Text(controller.settingsPane.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                switch controller.settingsPane {
                case .agent: agentSection
                case .capture: captureSection
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var selectedPane: Binding<SettingsPane?> {
        Binding(
            get: { controller.settingsPane },
            set: { if let pane = $0 { controller.settingsPane = pane } }
        )
    }

    private var agentSection: some View {
        let agents = controller.agents
        return VStack(alignment: .leading, spacing: 14) {
            WindowSurface {
                row(L10n.agentProviderLabel, symbol: "sparkles") {
                    Picker(L10n.agentProviderLabel, selection: Binding(
                        get: { agents.provider },
                        set: { agents.select($0) }
                    )) {
                        ForEach(AgentProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(agents.connection.isBusy)
                } details: {}
            }
            if agents.provider.command != nil {
                cliSection
                AgentCLIModelEditor(agents: agents)
                    .id(agents.provider)
            } else {
                AgentAPIEditor(agents: agents)
                    .id(agents.provider)
            }
        }
    }

    private var cliSection: some View {
        let agents = controller.agents
        return WindowSurface {
            row(L10n.settingsConnectionStatus, symbol: "link") {
                HStack(spacing: 7) {
                    if agents.connection.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Text(agents.connection.title)
                        .foregroundStyle(.secondary)
                }
            } details: {
                if let detail = agents.connection.detail {
                    caption(detail).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if agents.connection.isBusy {
                        Button {
                            agents.connectionTask?.cancel()
                        } label: {
                            Label(L10n.cancel, systemImage: "xmark")
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            agents.connectCLI()
                        } label: {
                            Label(L10n.agentConnect, systemImage: "arrow.right.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            controller.chooseAgentCLI()
                        } label: {
                            Label(L10n.agentChooseCLI, systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var captureSection: some View {
        WindowSurface {
            row(L10n.settingsShortcut, symbol: "keyboard") {
                Picker(L10n.settingsShortcut, selection: Binding(
                    get: { controller.shortcut },
                    set: { controller.setShortcut($0) }
                )) {
                    ForEach(CaptureShortcut.allCases) { shortcut in
                        Text(shortcut.title).tag(shortcut)
                    }
                }
                .labelsHidden()
                .fixedSize()
            } details: {
                if let issue = controller.shortcutIssue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                caption(L10n.settingsCaptureInstructions)
            }

            Divider().padding(.leading, rowInset + iconWidth + labelSpacing)

            row(L10n.settingsScreenRecording, symbol: "display") {
                if controller.screenPermission {
                    Label(L10n.settingsPermissionGranted, systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        controller.requestScreenPermission()
                    } label: {
                        Label(L10n.capturePermission, systemImage: "lock.open")
                    }
                    .buttonStyle(.bordered)
                }
            } details: {
                if !controller.screenPermission {
                    caption(L10n.settingsPermissionRestart)
                }
            }
        }
    }

    private func row<Control: View, Details: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder control: () -> Control,
        @ViewBuilder details: () -> Details
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                alignedLabel(title, symbol: symbol)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                control()
            }
            .frame(minHeight: 23)

            VStack(alignment: .leading, spacing: 6, content: details)
                .padding(.leading, iconWidth + labelSpacing)
        }
        .padding(.horizontal, rowInset)
        .padding(.vertical, 12)
    }

    private func alignedLabel(_ title: String, symbol: String) -> some View {
        HStack(alignment: .center, spacing: labelSpacing) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: iconWidth, height: 22)
                .accessibilityHidden(true)
            Text(title)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AgentCLIModelEditor: View {
    let agents: AgentSettings
    let provider: AgentProvider
    @State private var model: String
    @State private var effort: AgentEffort
    @State private var issue: String?

    init(agents: AgentSettings) {
        self.agents = agents
        provider = agents.provider
        _model = State(initialValue: agents.cliModel)
        _effort = State(initialValue: agents.effort)
    }

    var body: some View {
        WindowSurface {
            VStack(alignment: .leading, spacing: 12) {
                AgentModelFields(
                    provider: provider, model: $model, effort: $effort,
                    presets: provider == .codex ? agents.codexModels : AgentModelOption.claude,
                    automaticallyLoads: provider == .codex && !agents.connection.isBusy,
                    loadModels: provider == .codex ? { try await agents.listModels(for: .codex) } : nil
                )
                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button(L10n.agentSaveModelOptions, action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(agents.connection.isBusy || (model == agents.cliModel && effort == agents.effort))
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(14)
        }
    }

    private func save() {
        guard agents.provider == provider else { return }
        do {
            try agents.saveCLI(model: model, effort: effort)
            model = agents.cliModel
            effort = agents.effort
            issue = nil
        } catch {
            issue = (error as? AgentError)?.localizedDescription ?? L10n.agentErrorStart
        }
    }
}

private struct AgentAPIEditor: View {
    let agents: AgentSettings
    let provider: AgentProvider
    @State private var address: String
    @State private var model: String
    @State private var effort: AgentEffort
    @State private var key = ""
    @State private var credentialRevision = 0
    @State private var issue: String?

    init(agents: AgentSettings) {
        self.agents = agents
        provider = agents.provider
        _address = State(initialValue: agents.apiAddress)
        _model = State(initialValue: agents.apiModel)
        _effort = State(initialValue: agents.effort)
    }

    var body: some View {
        WindowSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(L10n.settingsConnectionStatus, systemImage: "link")
                    Spacer()
                    Text(agents.connection.title).foregroundStyle(.secondary)
                }
                if case .failed(let message) = agents.connection, issue == nil {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }

                if provider == .customAPI {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.agentAPIEndpoint)
                        TextField(L10n.agentAPIEndpoint, text: $address, prompt: Text(L10n.agentAPIEndpointHint))
                    }
                }

                AgentModelFields(
                    provider: provider, model: $model, effort: $effort,
                    automaticallyLoads: provider == .gemini ? agents.hasSavedAPIKey : !address.isEmpty && address == agents.apiAddress,
                    loadModels: { [address, key] in try await agents.listModels(for: provider, address: address, key: key) }
                )
                .id(address)
                .id(credentialRevision)

                VStack(alignment: .leading, spacing: 4) {
                    Text(provider == .gemini ? L10n.agentAPIKey : L10n.agentAPIKeyOptional)
                    SecureField(
                        L10n.agentAPIKey,
                        text: $key,
                        prompt: Text(hasSavedKey ? L10n.agentKeySaved : L10n.agentAPIKey)
                    )
                }

                Text(provider == .gemini ? L10n.agentGeminiHelp : L10n.agentCustomAPIHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if hasSavedKey {
                        Button(L10n.agentRemoveAPIKey, action: removeKey)
                            .buttonStyle(.bordered)
                    }
                    Spacer()
                    Button(L10n.agentSaveAPI, action: save)
                        .buttonStyle(.borderedProminent)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(14)
        }
    }

    private var hasSavedKey: Bool {
        agents.hasSavedAPIKey && (provider == .gemini || address == agents.apiAddress)
    }

    private func save() {
        guard agents.provider == provider else { return }
        do {
            let credentialsChanged = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            try agents.saveAPI(address: address, model: model, key: key, effort: effort)
            address = agents.apiAddress
            model = agents.apiModel
            effort = agents.effort
            key = ""
            if credentialsChanged { credentialRevision += 1 }
            issue = nil
        } catch {
            issue = (error as? AgentError)?.localizedDescription ?? L10n.agentErrorStart
        }
    }

    private func removeKey() {
        do {
            try agents.removeAPIKey()
            key = ""
            credentialRevision += 1
            issue = nil
        } catch {
            issue = (error as? AgentError)?.localizedDescription ?? L10n.agentErrorStart
        }
    }
}

private struct AgentModelFields: View {
    let provider: AgentProvider
    @Binding var model: String
    @Binding var effort: AgentEffort
    var presets: [AgentModelOption] = []
    var automaticallyLoads = false
    var loadModels: (() async throws -> [AgentModelOption])?
    @State private var fetched: [AgentModelOption]?
    @State private var refreshCount = 0
    @State private var loading = false
    @State private var catalogIssue: String?

    init(
        provider: AgentProvider, model: Binding<String>, effort: Binding<AgentEffort>,
        presets: [AgentModelOption] = [], automaticallyLoads: Bool = false,
        loadModels: (() async throws -> [AgentModelOption])?
    ) {
        self.provider = provider
        _model = model
        _effort = effort
        self.presets = presets
        self.automaticallyLoads = automaticallyLoads
        self.loadModels = loadModels
    }

    private var choices: [AgentModelOption] { fetched ?? presets }

    private var allowedEfforts: [AgentEffort] {
        AgentModelOptions.efforts(for: provider, model: model, catalog: choices)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label(L10n.agentModel, systemImage: "cpu")
                HStack(spacing: 8) {
                    TextField(
                        L10n.agentAPIModel, text: $model,
                        prompt: Text(provider.command == nil ? L10n.agentAPIModel : L10n.agentModelDefault)
                    )
                    modelMenu
                }
            }
            HStack(spacing: 8) {
                Label(L10n.agentReasoningEffort, systemImage: "brain")
                Spacer(minLength: 8)
                Picker(L10n.agentReasoningEffort, selection: $effort) {
                    ForEach(allowedEfforts) { value in Text(value.title).tag(value) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(allowedEfforts.count == 1)
            }
            if let catalogIssue {
                Text(catalogIssue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: automaticallyLoads || refreshCount > 0 ? refreshCount : nil) {
            guard automaticallyLoads || refreshCount > 0, let loadModels else {
                loading = false
                return
            }
            loading = true
            fetched = nil
            catalogIssue = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let models = try await loadModels()
                try Task.checkCancellation()
                fetched = models
                if models.isEmpty { catalogIssue = L10n.agentModelListUnavailable }
            } catch {
                guard !Task.isCancelled else { return }
                if let error = error as? AgentError, error.requiresSetup, !isMissingModelList(error) {
                    catalogIssue = error.localizedDescription
                } else {
                    catalogIssue = L10n.agentModelListUnavailable
                }
            }
        }
        .onChange(of: allowedEfforts, initial: true) { _, options in
            if !options.contains(effort) { effort = .automatic }
        }
    }

    private var modelMenu: some View {
        Menu {
            if provider.command != nil {
                modelChoice(id: "", title: L10n.agentModelDefault)
            }
            ForEach(choices) { option in modelChoice(id: option.id, title: option.title) }
            if loadModels != nil {
                if !choices.isEmpty || provider.command != nil { Divider() }
                Button(L10n.agentReloadModels, systemImage: "arrow.clockwise") { refreshCount += 1 }
                    .disabled(loading)
            }
        } label: {
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Label(L10n.agentChooseModel, systemImage: "list.bullet")
                    .labelStyle(.iconOnly)
            }
        }
        .help(L10n.agentChooseModel)
        .accessibilityLabel(Text(L10n.agentChooseModel))
    }

    private func modelChoice(id: String, title: String) -> some View {
        Button {
            model = id
        } label: {
            if model == id {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func isMissingModelList(_ error: AgentError) -> Bool {
        if case .httpStatus(404) = error { return true }
        return false
    }
}
