import SwiftUI

struct AgentPage: View {
    let agent: HermesAgent
    @Bindable var model: AgentMarketModel
    let server: URL
    let connection: BotConnection
    let onAdded: () -> Void
    let onOpen: (String) -> Void

    @State private var usesModelKey = false
    @State private var newName = ""
    @State private var setupAttempt = 0

    private struct SetupRead: Equatable {
        let agent: HermesAgent
        let attempt: Int
    }

    private var copy: HermesAddedAgent? { model.copy(of: agent) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PluginCatalogImage(url: agent.image, fallback: agent.title, size: nil, cornerRadius: 0, aspectRatio: 4 / 3)
                    .frame(maxWidth: .infinity, maxHeight: 320)
                    .clipped()
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if let copy { AgentSetupSection(agent: agent, copy: copy, model: model, server: server, connection: connection) }
                    if !agent.skills.isEmpty {
                        BotEditorHeading(title: "Skills")
                        list(agent.skills.map { HermesAgent.Item(name: $0, detail: "") })
                    }
                    access
                    if !agent.tasks.isEmpty {
                        BotEditorHeading(title: "Tasks")
                        list(agent.tasks)
                        if copy == nil { footnote(Text("Tasks start paused.")) }
                    }
                    if copy == nil, model.catalog?.offersModelKey == true { modelKeyOption }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .ignoresSafeArea(edges: .top)
        .themedPageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(model.activity != nil)
        .safeAreaInset(edge: .bottom) { primaryButton }
        .task(id: SetupRead(agent: agent, attempt: setupAttempt)) { await model.loadSetup(of: agent) }
        .messageAlert(copy == nil ? "Couldn't Add Agent" : "Couldn't Open Chat", message: $model.failure)
        .alert("Name This Agent", isPresented: Binding(isPresenting: $model.namePrompt), presenting: model.namePrompt) { _ in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Add") { add(named: newName) }
                .disabled(!BotProfileName.isValid(BotProfileName.slug(from: newName)))
        } message: { Text("A bot named “\($0.title)” already exists on this Hermes.") }
        .onChange(of: agent) { usesModelKey = false }
        .onChange(of: model.namePrompt) { if model.namePrompt != nil { newName = "" } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: agent.title).font(AppFont.title2(weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(verbatim: [agent.tier.title, agent.maintainer].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(AppFont.footnote()).foregroundStyle(.appSecondary)
            Text(verbatim: agent.job)
            if !agent.limits.isEmpty {
                Text(verbatim: agent.limits).font(AppFont.subheadline()).foregroundStyle(.appSecondary)
            }
            if agent.tier == .community, copy == nil {
                PluginWarningRow(level: .strong, text: String(localized: "Nous reviewed this listing at this commit. It still runs on your host with the same access as Hermes. Install only what you trust."))
            }
            if model.isTooNew(agent) {
                PluginWarningRow(level: .strongest, text: String(localized: "Needs Hermes \(String(agent.requiresHermes.drop { !$0.isNumber }))"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 16)
    }

    private var access: some View {
        Group {
            BotEditorHeading(title: "Access")
            BotEditorGroup {
                fact(String(localized: "Tools"), model.tools(of: agent).map { $0.map(Self.toolName) })
                fact(String(localized: "Connects to"), agent.apps)
                fact(String(localized: "Plugins"), agent.plugins)
                fact(String(localized: "Needs key"), agent.keys)
                ForEach(agent.servers, id: \.name) { server in
                    fact(String(localized: "MCP server"), [server.name, server.detail].filter { !$0.isEmpty })
                }
            }
            if model.hasUnreadSetup {
                Button("Try Again") { setupAttempt += 1 }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(model.activity != nil)
                    .padding(.top, 10)
            }
        }
    }

    @ViewBuilder private func fact(_ title: String, _ values: [String]?) -> some View {
        if values?.isEmpty != true {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(AppFont.footnote()).foregroundStyle(.appSecondary)
                Text(verbatim: values?.formatted(.list(type: .and, width: .narrow)) ?? (model.hasUnreadSetup ? String(localized: "Unavailable") : "…"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .accessibilityElement(children: .combine)
        }
    }

    private func list(_ items: [HermesAgent.Item]) -> some View {
        BotEditorGroup {
            ForEach(items.indices, id: \.self) { index in
                if index > 0 { Divider().padding(.leading, 16) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: items[index].name)
                    if !items[index].detail.isEmpty {
                        Text(verbatim: items[index].detail).font(AppFont.footnote()).foregroundStyle(.appSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var modelKeyOption: some View {
        Group {
            BotEditorHeading(title: "Model")
            BotEditorGroup {
                Toggle("Use my model key", isOn: $usesModelKey).padding(16)
            }
            .disabled(model.activity != nil)
            footnote(Text("Copies your model’s key to this agent. Its tools may be able to read it."))
        }
    }

    private func footnote(_ text: Text) -> some View {
        text.font(AppFont.footnote()).foregroundStyle(.appSecondary).padding(.horizontal, 12).padding(.top, 7)
    }

    private var primaryButton: some View {
        Button {
            if let copy { Task { await open(copy) } } else { add(named: nil) }
        } label: {
            Text(buttonTitle).font(AppFont.headline()).frame(maxWidth: 580, minHeight: 32)
        }
        .buttonStyle(.appProminent).buttonBorderShape(.capsule)
        .disabled(model.activity != nil || copy == nil && model.isTooNew(agent))
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.appMaterial(.bar))
    }

    private var buttonTitle: LocalizedStringKey {
        switch model.activity {
        case .adding: "Adding…"
        case .opening: "Opening…"
        case nil: copy == nil ? "Add" : "Open Chat"
        }
    }

    private func add(named name: String?) {
        Task {
            guard let copy = await model.add(agent, title: name, usesModelKey: usesModelKey) else { return }
            let hasChat = await model.prepareChat(with: copy)
            onAdded()
            if hasChat, !model.needsSetup(copy) { onOpen(copy.profile) }
        }
    }

    private func open(_ copy: HermesAddedAgent) async {
        if await model.prepareChat(with: copy) { onOpen(copy.profile) }
    }

    private static func toolName(_ id: String) -> String {
        id.replacingOccurrences(of: "_", with: " ")
    }
}

private struct AgentSetupSection: View {
    let agent: HermesAgent
    let copy: HermesAddedAgent
    let model: AgentMarketModel
    let server: URL
    let connection: BotConnection

    var body: some View {
        let warnings = model.warnings[copy.profile] ?? []
        let lacksPlugins = model.lacksPlugins.contains(copy.profile)
        let missing = model.missingKeys[copy.profile] ?? .init()
        if !warnings.isEmpty || !missing.isEmpty || !agent.apps.isEmpty || !agent.plugins.isEmpty {
            BotEditorHeading(title: "Setup")
            BotEditorGroup {
                ForEach(warnings, id: \.self, content: warningRow)
                if lacksPlugins { warningRow(String(localized: "This agent needs its plugins installed before it can work.")) }
                if !warnings.isEmpty || !missing.forProviders.isEmpty {
                    link("Providers", missing.forProviders, "cloud") {
                        HermesProvidersView(connection: connection, server: server, profile: copy.profile)
                    }
                }
                if !missing.others.isEmpty {
                    link("API Keys", missing.others, "key") {
                        APIKeysView(connection: connection, server: server, profile: copy.profile)
                    }
                }
                if !agent.apps.isEmpty {
                    link("Connected Apps", agent.apps, "app.connected.to.app.below.fill") {
                        ConnectedAppsView(connection: connection, server: server, profile: copy.profile)
                    }
                }
                if !agent.plugins.isEmpty {
                    link("Plugins", agent.plugins, "puzzlepiece.extension") {
                        PluginsView(connection: connection, server: server, profile: copy.profile)
                    }
                }
            }
            .disabled(model.activity != nil)
        }
    }

    private func warningRow(_ text: String) -> some View {
        PluginWarningRow(level: .strong, text: text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private func link(_ title: LocalizedStringKey, _ names: [String], _ systemImage: String,
                      @ViewBuilder destination: () -> some View) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                Image(systemName: systemImage).foregroundStyle(.appSecondary).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if !names.isEmpty {
                        Text(verbatim: names.formatted(.list(type: .and, width: .narrow)))
                            .font(AppFont.footnote()).foregroundStyle(.appSecondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 11).padding(.horizontal, 16).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
