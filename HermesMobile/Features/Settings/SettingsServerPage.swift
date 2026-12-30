import SwiftData
import SwiftUI

struct SettingsServerPage: View {
    @Bindable var authManager: AuthManager
    let account: ServerAccount
    private let target: SettingsTarget?
    let onDefaultProfileSelected: (DefaultProfileSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var displayName: String
    @State private var initials: String
    @State private var colorHex: String
    @State private var isConfirmingRemove = false
    @State private var isConfirmingSignOut = false
    @State private var isRemoving = false
    @State private var webui: WebuiServerSettingsModel?
    @State private var hermesConnection: BotConnection?
    @State private var didLoadHermesConnection = false
    @State private var profileServing: HermesProfileServing?
    @State private var moveRequest: MoveToHermesRequest?
    @State private var showsMCPServers = true

    init(
        authManager: AuthManager,
        account: ServerAccount,
        onDefaultProfileSelected: @escaping (DefaultProfileSelection) -> Void,
        target: SettingsTarget? = nil
    ) {
        self.authManager = authManager
        self.account = account
        self.target = target
        self.onDefaultProfileSelected = onDefaultProfileSelected
        _displayName = State(initialValue: account.displayName)
        _initials = State(initialValue: account.initials)
        _colorHex = State(initialValue: account.headerLogoColorHex)
        if account.id == authManager.activeServerID, account.kind == .webui, let server = URL(string: account.urlString) {
            _webui = State(initialValue: WebuiServerSettingsModel(server: server))
        }
    }

    private var server: URL? { URL(string: account.urlString) }
    private var isActive: Bool { account.id == authManager.activeServerID }
    private var hasOtherServers: Bool { authManager.servers.count > 1 }
    private var hostFallback: String { server?.serverLabel ?? account.urlString }
    private var activeHermesServer: URL? { isActive && account.kind == .hermes ? server : nil }

    var body: some View {
        let page = AppList {
            Section {
                ServerIdentityEditor(
                    displayName: $displayName,
                    initials: $initials,
                    colorHex: $colorHex,
                    fallbackName: hostFallback,
                    allowsCollapse: true
                )

                if !isActive {
                    Button("Switch to This Server", systemImage: "arrow.left.arrow.right") {
                        authManager.switchActiveServer(to: account)
                    }
                }
            }

            if let webui {
                WebuiServerSections(authManager: authManager, model: webui)
            } else if let server = activeHermesServer {
                hermesSections(server: server)
            } else {
                inactiveServerSection
            }

            if account.kind == .webui {
                MoveToHermesSection(authManager: authManager, account: account, request: $moveRequest)
            }

            accountSections
        }
        .settingsPage(displayName.isEmpty ? hostFallback : displayName)
        .modifier(SettingsTargetScroll(target: reachableTarget, isReady: didLoadHermesConnection))
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: displayName) { persistIdentity() }
        .onChange(of: initials) { persistIdentity() }
        .onChange(of: colorHex) { persistIdentity() }
        .task {
            guard let server = activeHermesServer else { return }
            hermesConnection = try? BotConnectionStore().load(server: server)
            didLoadHermesConnection = true
            let updates = HermesUpdateModel.for(server: server)
            updates.onUpdated = { version in
                authManager.hermesServerUpdated(server: server, to: version)
            }
            await updates.appear()
        }
        .task(id: hermesConnection?.id) {
            guard let server = activeHermesServer, let hermesConnection else { return }
            let read = await ProfileServingSection.read(connection: hermesConnection, server: server)
            guard !Task.isCancelled else { return }
            profileServing = read
        }
        .onAppear { updateMCPServersRow() }
        .onChange(of: authManager.activeServer?.serverVersion) { updateMCPServersRow() }
        .onChange(of: activeHermesServer.map { HermesUpdateModel.for(server: $0).isWorking }) { updateMCPServersRow() }
        .onDisappear {
            if let server = activeHermesServer { HermesUpdateModel.for(server: server).leaveSettings() }
        }
        .sheet(item: $moveRequest) { MoveToHermesSheet(auth: authManager, sourceID: account.id, entry: $0.entry) }
        .alert(removeAlertTitle, isPresented: $isConfirmingRemove) {
            Button("Cancel", role: .cancel) {}
            Button(removeButtonTitle, role: .destructive) {
                Task { await remove() }
            }
        } message: {
            Text(removeAlertMessage)
        }
        .alert("Sign out of this server?", isPresented: $isConfirmingSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                Task {
                    if let server { try? CacheStore.clearCache(for: server, in: modelContext) }
                    await authManager.signOut()
                    dismiss()
                }
            }
        } message: {
            Text("Deletes this server's saved sign-in and shows its sign-in form.")
        }

        if let webui {
            page.webuiServerPresentations(webui, onDefaultProfileSelected: onDefaultProfileSelected)
        } else {
            page
        }
    }

    @ViewBuilder
    private func hermesSections(server: URL) -> some View {
        Section {
            LabeledContent(String(localized: "URL")) {
                Text(account.urlString)
                    .forcedLeftToRight()
                    .textSelection(.enabled)
            }

            NavigationLink {
                BotConnectionView(server: server) { authManager.hermesSignInSaved(server: server) }
            } label: {
                LabeledContent {
                    Text(hermesConnection?.username ?? "")
                } label: {
                    SettingsLabel(title: String(localized: "Hermes connection"), systemImage: "person.badge.key")
                }
            }

            if let version = account.serverVersion {
                LabeledContent(String(localized: "Version"), value: version)
            }

            HermesUpdateCallout(model: HermesUpdateModel.for(server: server), version: account.serverVersion,
                                gateway: account.hermesGateway)
        } header: {
            Text("Server")
        } appFooter: {
            if hermesConnection?.hasNoCredentials == true {
                OpenDashboardWarning()
            }
        }
        .id(SettingsTarget.connection)

        if let hermesConnection {
            ProfileServingSection(serving: profileServing, connection: hermesConnection, server: server) {
                profileServing = nil
            }

            Section("Hermes") {
                NavigationLink {
                    HermesDefaultModelView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Default Model"), systemImage: "cpu")
                }

                NavigationLink {
                    HermesProvidersView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Providers"), systemImage: "cloud")
                }

                NavigationLink {
                    APIKeysView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "API Keys"), systemImage: "key")
                }

                NavigationLink {
                    PluginsView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Plugins"), systemImage: "puzzlepiece.extension")
                }

                if showsMCPServers {
                    NavigationLink {
                        MCPServersView(connection: hermesConnection, server: server)
                    } label: {
                        SettingsLabel(title: String(localized: "MCP Servers"), systemImage: "server.rack")
                    }
                }

                NavigationLink {
                    ConnectedAppsView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Connected Apps"), systemImage: "app.connected.to.app.below.fill")
                }

                NavigationLink {
                    MessagingAccessView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Messaging Access"), systemImage: "person.2")
                }

                NavigationLink {
                    DeviceAccessView(connection: hermesConnection, server: server)
                } label: {
                    SettingsLabel(title: String(localized: "Device Access"), systemImage: "iphone")
                }
            }
            .id(SettingsTarget.hermes)

            Section(String(localized: "Sessions")) {
                NavigationLink {
                    ArchivedSessionsView(server: server, hermes: .saved(hermesConnection, server: server, profile: nil))
                } label: {
                    SettingsLabel(title: String(localized: "Archived Sessions"), systemImage: "archivebox")
                }

                SettingsToggle(SessionRowDisplaySettings.showMessageCountKey, default: true, "Message Count", systemImage: "number")
                SettingsToggle(SessionRowDisplaySettings.showWorkspaceKey, default: true, "Workspace", systemImage: "folder")
                SettingsToggle(SessionRowDisplaySettings.showCronSessionsKey, default: true,
                               "Cron Sessions", systemImage: "clock.arrow.2.circlepath")
                SettingsToggle(SessionRowDisplaySettings.showCliSessionsKey(for: server), default: true,
                               "CLI and Messaging Sessions", systemImage: "terminal")
            }
            .id(SettingsTarget.sessions)
        }

        MainPageSettingsSection(includesWebuiEntries: false)
            .id(SettingsTarget.mainPage)
        BotScreenToggleSection(server: server)
            .id(SettingsTarget.screen)

        if hermesConnection != nil {
            OfflineDataSection(server: server)
                .id(SettingsTarget.offline)
        }
    }

    @ViewBuilder
    private var inactiveServerSection: some View {
        Section {
            LabeledContent(String(localized: "URL")) {
                Text(account.urlString)
                    .forcedLeftToRight()
                    .textSelection(.enabled)
            }

            LabeledContent(String(localized: "Status")) {
                SettingsStatusPill(label: String(localized: "Inactive"))
            }

            if let server {
                NavigationLink {
                    BotConnectionView(server: server) { authManager.hermesSignInSaved(server: server) }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Hermes connection"),
                        systemImage: account.kind == .hermes ? "person.badge.key" : "bell.badge",
                        note: account.kind == .hermes ? nil : String(localized: "Needed for notifications and Bots.")
                    )
                }
            }
        } header: {
            Text("Server")
        }
    }

    private var reachableTarget: SettingsTarget? {
        guard hermesConnection == nil, let target, [.hermes, .sessions, .offline].contains(target) else { return target }
        return .connection
    }

    @ViewBuilder
    private var accountSections: some View {
        if activeHermesServer != nil {
            Section {
                Button(String(localized: "Sign Out of This Server"), role: .destructive) {
                    isConfirmingSignOut = true
                }
            }
            .id(SettingsTarget.signOut)
        }

        Section {
            Button(role: .destructive) {
                isConfirmingRemove = true
            } label: {
                if isRemoving {
                    ProgressView()
                } else {
                    Text(removeButtonTitle)
                }
            }
            .disabled(isRemoving)
        }
        .id(SettingsTarget.removeServer)
    }

    private func updateMCPServersRow() {
        guard let server = activeHermesServer else { return }
        showsMCPServers = HermesConnections.shared.reportsMCPHealth(server: server)
    }

    private func persistIdentity() {
        authManager.updateServerIdentity(
            account,
            displayName: displayName,
            initials: initials,
            headerLogoColorHex: colorHex
        )
    }

    private func remove() async {
        let wasActive = isActive
        isRemoving = true
        await authManager.removeServer(account)
        if !wasActive {
            isRemoving = false
            dismiss()
        }
    }

    private var signsOut: Bool { isActive && account.kind == .webui }

    private var removeButtonTitle: String {
        signsOut ? String(localized: "Sign Out of This Server") : String(localized: "Remove Server")
    }

    private var removeAlertTitle: String {
        if signsOut { return String(localized: "Sign out of this server?") }
        if moveRemovalMessage != nil { return String(localized: "Remove \(displayName.isEmpty ? hostFallback : displayName)?") }
        return String(localized: "Remove this server?")
    }

    private var moveRemovalMessage: String? {
        MoveToHermesRemoval.message(for: account, servers: authManager.servers)
    }

    private var removeAlertMessage: String {
        guard let moved = moveRemovalMessage else { return usualRemovalMessage }
        return signsOut || isActive || account.kind == .hermes ? usualRemovalMessage + " " + moved : moved
    }

    private var usualRemovalMessage: String {
        if signsOut {
            return hasOtherServers
                ? String(localized: "You'll switch to another configured server. Sign in again to use this one.")
                : String(localized: "You'll return to onboarding and need the server URL and password to sign back in.")
        }
        if isActive { return activeHermesRemovalText }
        return String(localized: "This removes the server and its saved settings on this device. Your active server is unaffected.")
    }

    private var activeHermesRemovalText: String {
        hasOtherServers
            ? String(localized: "Removes this server, its saved sign-in and its Bot data on this device, then switches to another configured server.")
            : String(localized: "Removes this server, its saved sign-in and its Bot data on this device, then returns to onboarding.")
    }
}

private struct MoveToHermesSection: View {
    @Bindable var authManager: AuthManager
    let account: ServerAccount
    @Binding var request: MoveToHermesRequest?
    private let notices = MoveToHermesNotices.shared

    var body: some View {
        Section {
            if let notice = notices.card(forSource: account.id, in: authManager.servers) {
                status(notice)
            } else {
                if let host = savedHost {
                    LabeledContent(String(localized: "Hermes host"), value: String(localized: "\(host) (saved sign-in)"))
                }
                Button(String(localized: "Move to Hermes…")) { request = MoveToHermesRequest(entry: .start) }
            }
        } header: {
            Text("Move to Hermes")
        } appFooter: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let notice = notices.card(forSource: account.id, in: authManager.servers) {
            if case .moved = notice.stage {
                Text(notice.report.map {
                    String(localized: "Last counted \($0.recordedAt.formatted(date: .abbreviated, time: .omitted)). Sending here too can split a conversation.")
                } ?? String(localized: "Sending here too can split a conversation."))
            }
        } else {
            Text("Moving brings chats, pins and drafts to Hermes.")
        }
    }

    private var savedHost: String? {
        guard let url = URL(string: account.id),
              let saved = try? BotConnectionStore(keychain: authManager.keychain).load(server: url) else { return nil }
        let id = MoveToHermesRunner.destinationID(for: saved)
        if let configured = authManager.servers.first(where: { $0.id == id }) { return MoveToHermesModel.name(configured) }
        return saved.name.isEmpty ? (saved.address.host ?? saved.address.absoluteString) : saved.name
    }

    @ViewBuilder
    private func status(_ notice: MoveToHermesNotice) -> some View {
        let destination = MoveToHermesModel.name(notice.destination)
        let counts = notice.inHermes.flatMap { inHermes in notice.total.map { String(localized: "\(inHermes) of \($0) in \(destination)") } }
        switch notice.stage {
        case .running:
            Text("Moving to \(destination)")
        case .paused(let canResume):
            LabeledContent(String(localized: "Paused"), value: counts ?? "")
            if canResume { Button(String(localized: "Resume")) { request = MoveToHermesRequest(entry: .resume) } }
            Button(String(localized: "Details")) { request = MoveToHermesRequest(entry: .details) }
        case .finished:
            LabeledContent(String(localized: "Finished"), value: counts ?? "")
            Button(String(localized: "See Report")) { request = MoveToHermesRequest(entry: .details) }
        case .moved:
            LabeledContent(String(localized: "Moved to"), value: destination)
            LabeledContent(String(localized: "May be only here"), value: onlyHere(notice.report))
            Button(String(localized: "Copy Missing Chats Again…")) { request = MoveToHermesRequest(entry: .copyMissingAgain) }
        }
    }

    private func onlyHere(_ report: MovedWebuiReport?) -> String {
        guard let remaining = report?.remaining, let unchecked = report?.unchecked else { return String(localized: "Not counted") }
        return String(localized: "\(remaining + unchecked) chats")
    }
}

private struct MoveToHermesRequest: Identifiable {
    let entry: MoveToHermesEntry
    var id: String { "\(entry)" }
}

private struct BotScreenToggleSection: View {
    @AppStorage private var isEnabled: Bool
    private let server: URL

    init(server: URL) {
        self.server = server
        _isEnabled = AppStorage(wrappedValue: false, BotScreenSettings.key(for: server))
    }

    var body: some View {
        Section {
            Toggle(isOn: $isEnabled) {
                SettingsLabel(title: String(localized: "Bot Screen (beta)"), systemImage: "display")
            }
        } appFooter: {
            Text("Watch and control this host's screen. Anyone with this server's login could do the same.")
        }
        .onChange(of: isEnabled) {
            if !isEnabled { Task { await ScreenHolds.handBackAll(server: server) } }
        }
    }
}
