import SwiftUI

enum SettingsPane: CaseIterable, Hashable {
    case general
    case agent
    case capture

    var title: String {
        switch self {
        case .general: L10n.settingsGeneralTab
        case .agent: L10n.agentTitle
        case .capture: L10n.settingsCaptureTab
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .agent: "sparkles"
        case .capture: "viewfinder"
        }
    }
}

struct SettingsView: View {
    let controller: FrameLensController

    @State private var hoveredPane: SettingsPane?

    private let rowInset: CGFloat = 14
    private let iconWidth: CGFloat = 22
    private let labelSpacing: CGFloat = 9

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 150, ideal: 174, max: 210)
        } detail: {
            WindowPage {
                Text(controller.settingsPane.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                switch controller.settingsPane {
                case .general: generalSection
                case .agent: agentSection
                case .capture: captureSection
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(WindowGlass.highlight)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(SettingsPane.allCases, id: \.self) { pane in
                sidebarButton(pane)
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(WindowGlass.panel.opacity(0.52))
    }

    private func sidebarButton(_ pane: SettingsPane) -> some View {
        let selected = controller.settingsPane == pane
        let hovered = hoveredPane == pane
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return Button {
            controller.settingsPane = pane
        } label: {
            HStack(spacing: 8) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? WindowGlass.highlight : WindowGlass.muted)
                    .frame(width: 21)
                    .accessibilityHidden(true)
                Text(pane.title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.primary : WindowGlass.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    shape.fill(
                        LinearGradient(
                            colors: [WindowGlass.panelRaised, WindowGlass.panel],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                } else if hovered {
                    shape.fill(WindowGlass.panelRaised.opacity(0.55))
                }
            }
            .overlay {
                if selected {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [WindowGlass.highlight.opacity(0.45), WindowGlass.edge],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { entered in
            if entered {
                hoveredPane = pane
            } else if hoveredPane == pane {
                hoveredPane = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            WindowSurface {
                row(L10n.settingsLanguage, symbol: "globe") {
                    Picker(L10n.settingsLanguage, selection: Binding(
                        get: { AppLocalization.shared.language },
                        set: { controller.setInterfaceLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } details: {}
            }
            WindowSurface {
                row(L10n.settingsStorageLocation, symbol: "externaldrive") {
                    if controller.isExportingHistory {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Text(L10n.historyExport))
                    }
                } details: {
                    caption((controller.historyStorageDirectory.path as NSString).abbreviatingWithTildeInPath)
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        Button(L10n.settingsShowStorageInFinder) { controller.showHistoryStorage() }
                            .buttonStyle(CaptureGlassButtonStyle())
                        Button(L10n.historyExport + "…") { controller.chooseHistoryExportFolder() }
                            .buttonStyle(CaptureGlassButtonStyle(emphasized: true))
                            .disabled(controller.isExportingHistory)
                    }

                    if let issue = controller.historyExportIssue {
                        caption(issue)
                    }
                }
            }
        }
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
                        .foregroundStyle(WindowGlass.muted)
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
                        .buttonStyle(CaptureGlassButtonStyle())
                    } else {
                        Button {
                            agents.connectCLI()
                        } label: {
                            Label(L10n.agentConnect, systemImage: "arrow.right.circle")
                        }
                        .buttonStyle(CaptureGlassButtonStyle(emphasized: true))
                        Button {
                            controller.chooseAgentCLI()
                        } label: {
                            Label(L10n.agentChooseCLI, systemImage: "folder")
                        }
                        .buttonStyle(CaptureGlassButtonStyle())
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
                        .foregroundStyle(WindowGlass.muted)
                }
                caption(L10n.settingsCaptureInstructions)
            }

            Rectangle()
                .fill(WindowGlass.edge)
                .frame(height: 1)
                .padding(.leading, rowInset + iconWidth + labelSpacing)
                .padding(.trailing, rowInset)
                .accessibilityHidden(true)

            row(L10n.settingsScreenRecording, symbol: "display") {
                if controller.screenPermission {
                    Label(L10n.settingsPermissionGranted, systemImage: "checkmark")
                        .foregroundStyle(WindowGlass.highlight)
                } else {
                    Button {
                        controller.requestScreenPermission()
                    } label: {
                        Label(L10n.capturePermission, systemImage: "lock.open")
                    }
                    .buttonStyle(CaptureGlassButtonStyle())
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
                .foregroundStyle(WindowGlass.highlight)
                .frame(width: iconWidth, height: 22)
                .accessibilityHidden(true)
            Text(title)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(WindowGlass.muted)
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
                        .foregroundStyle(WindowGlass.muted)
                }
                HStack {
                    Spacer()
                    Button(L10n.agentSaveModelOptions, action: save)
                        .buttonStyle(CaptureGlassButtonStyle(emphasized: true))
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
                    SettingsFieldLabel(title: L10n.settingsConnectionStatus, symbol: "link")
                    Spacer()
                    Text(agents.connection.title).foregroundStyle(WindowGlass.muted)
                }
                if case .failed(let message) = agents.connection, issue == nil {
                    Text(message).font(.caption).foregroundStyle(WindowGlass.muted)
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
                    .foregroundStyle(WindowGlass.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(WindowGlass.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if hasSavedKey {
                        Button(L10n.agentRemoveAPIKey, action: removeKey)
                            .buttonStyle(CaptureGlassButtonStyle())
                    }
                    Spacer()
                    Button(L10n.agentSaveAPI, action: save)
                        .buttonStyle(CaptureGlassButtonStyle(emphasized: true))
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
                SettingsFieldLabel(title: L10n.agentModel, symbol: "cpu")
                HStack(spacing: 8) {
                    TextField(
                        L10n.agentAPIModel, text: $model,
                        prompt: Text(provider.command == nil ? L10n.agentAPIModel : L10n.agentModelDefault)
                    )
                    modelMenu
                }
            }
            HStack(spacing: 8) {
                SettingsFieldLabel(title: L10n.agentReasoningEffort, symbol: "brain")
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
                    .foregroundStyle(WindowGlass.muted)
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

private struct SettingsFieldLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(WindowGlass.highlight)
        }
    }
}
