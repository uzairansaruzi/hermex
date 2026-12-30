import SwiftUI

struct SettingsView: View {
    @Bindable var authManager: AuthManager
    let server: URL
    let onDefaultProfileSelected: (DefaultProfileSelection) -> Void

    init(
        authManager: AuthManager,
        server: URL,
        onDefaultProfileSelected: @escaping (DefaultProfileSelection) -> Void = { _ in }
    ) {
        self.authManager = authManager
        self.server = server
        self.onDefaultProfileSelected = onDefaultProfileSelected
    }

    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system
    @State private var isPresentingAddServer = false
    @State private var isPushOn = false
    @State private var searchText = ""
    @State private var alarms = DeviceAlarmsModel()

    private var servers: [ServerAccount] {
        authManager.servers.sorted { $0.id == authManager.activeServerID && $1.id != authManager.activeServerID }
    }

    private var preferences: [SettingsPage] { SettingsPage.preferences + (alarms.alarms.isEmpty ? [] : [.alarms]) }

    private var reportsMCPHealth: Bool {
        guard let server = authManager.activeServer.flatMap({ URL(string: $0.urlString) }) else { return false }
        return HermesConnections.shared.reportsMCPHealth(server: server)
    }

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleServers = servers.filter { account in
            query.isEmpty || account.displayName.localizedStandardContains(query)
                || SettingsServerRow.address(of: account).localizedStandardContains(query)
                || String(localized: "Servers").localizedStandardContains(query)
        }
        let addServer = query.isEmpty || String(localized: "Add Server").localizedStandardContains(query)
        let matches = SettingsSearchResult.matches(query, pages: preferences, includesHermes: authManager.activeServer?.kind == .hermes,
                                                   includesMCPServers: reportsMCPHealth,
                                                   includesResponseAlerts: servers.contains { $0.kind == .webui })
        AppList {
            if addServer || !visibleServers.isEmpty {
                Section(String(localized: "Servers")) {
                    ForEach(visibleServers) { account in serverLink(account) }
                    if addServer {
                        Button {
                            isPresentingAddServer = true
                        } label: {
                            Label("Add Server", systemImage: "plus.circle.fill")
                        }
                        .accessibilityHint("Adds another Hermes server.")
                    }
                }
            }

            if query.isEmpty {
                Section {
                    ForEach(preferences, id: \.self) { page in
                        NavigationLink {
                            destination(page)
                        } label: {
                            LabeledContent {
                                pageValue(page)
                            } label: {
                                SettingsDestinationLabel(title: page.title, systemImage: page.systemImage)
                            }
                        }
                    }
                } header: {
                    Text(verbatim: "Hermex")
                }

                Section {
                    NavigationLink {
                        destination(.about)
                    } label: {
                        LabeledContent {
                            Text(SettingsAboutPage.appVersion)
                        } label: {
                            SettingsDestinationLabel(title: SettingsPage.about.title, systemImage: SettingsPage.about.systemImage)
                        }
                    }

                    #if DEBUG
                    NavigationLink {
                        SettingsDeveloperPage()
                    } label: {
                        SettingsDestinationLabel(title: "Developer", systemImage: "hammer")
                    }
                    #endif
                }
            } else if !matches.isEmpty {
                Section {
                    ForEach(matches) { match in
                        NavigationLink {
                            destination(match.page, target: match.target)
                                .environment(\.settingsSearchHighlight, match.title)
                        } label: {
                            SettingsDestinationLabel(
                                title: match.title, systemImage: match.page.systemImage,
                                subtitle: match.target == nil ? nil : match.page.title
                            )
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
            }
        }
        .settingsPage(String(localized: "Settings"))
        .themedPageBackground()
        .overlay {
            if visibleServers.isEmpty, !addServer, matches.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $searchText)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            isPushOn = PushRegistrar.shared?.pairing(for: server) != nil
        }
        .task { await alarms.follow() }
        .sheet(isPresented: $isPresentingAddServer) {
            AddServerView(authManager: authManager)
        }
    }

    private func serverLink(_ account: ServerAccount) -> some View {
        NavigationLink {
            SettingsServerPage(
                authManager: authManager,
                account: account,
                onDefaultProfileSelected: onDefaultProfileSelected
            )
        } label: {
            SettingsServerRow(
                account: account,
                isActive: account.id == authManager.activeServerID,
                movedTo: account.kind == .webui
                    ? authManager.moveRecord(forSource: account.id).map { MoveToHermesModel.name($0.destination) } : nil
            )
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if account.id != authManager.activeServerID {
                Button("Switch to This Server", systemImage: "arrow.left.arrow.right") {
                    authManager.switchActiveServer(to: account)
                }
                .tint(.swipeBackground(.appAccent))
            }
        }
    }

    @ViewBuilder
    private func pageValue(_ page: SettingsPage) -> some View {
        switch page {
        case .appearance:
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(.appAccent))
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(appTheme.title)
            }
        case .notifications:
            HStack(spacing: 8) {
                Text(isPushOn ? String(localized: "Push on") : String(localized: "Push off"))
                if HermexPushUpdateOffers.shared.offer(for: server) != nil {
                    PendingUpdateBadge()
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func destination(_ page: SettingsPage, target: SettingsTarget? = nil) -> some View {
        if page == .server {
            if let account = authManager.activeServer {
                SettingsServerPage(
                    authManager: authManager, account: account,
                    onDefaultProfileSelected: onDefaultProfileSelected,
                    target: target
                )
            }
        } else {
            Group {
                switch page {
                case .appearance: SettingsAppearancePage()
                case .chat: SettingsChatPage()
                case .composer: SettingsComposerPage()
                case .notifications: SettingsNotificationsPage(server: server)
                case .general: SettingsGeneralPage()
                case .alarms: DeviceAlarmsView(model: alarms)
                case .about: SettingsAboutPage(server: authManager.activeServer)
                case .server: EmptyView()
                }
            }
            .modifier(SettingsTargetScroll(target: target))
        }
    }
}

private enum SettingsPage: Hashable {
    case appearance, chat, composer, notifications, general, alarms, about, server

    static let preferences: [Self] = [.appearance, .chat, .composer, .notifications, .general]

    var title: String {
        switch self {
        case .appearance: String(localized: "Appearance")
        case .chat: String(localized: "Chat")
        case .composer: String(localized: "Composer")
        case .notifications: String(localized: "Notifications")
        case .general: String(localized: "General")
        case .alarms: String(localized: "Alarms and Timers")
        case .about: String(localized: "About Hermex")
        case .server: String(localized: "Server")
        }
    }

    var systemImage: String {
        switch self {
        case .appearance: "paintbrush.pointed"
        case .chat: "bubble.left.and.bubble.right"
        case .composer: "keyboard"
        case .notifications: "bell.badge"
        case .general: "gearshape"
        case .alarms: "alarm"
        case .about: "info.circle"
        case .server: "server.rack"
        }
    }
}

enum SettingsTarget: Hashable {
    case colorScheme, theme, accent, layout, text, code, more
    case thinking, messages, readingDirection, approvals
    case sending, dictation, controls
    case push, alerts, haptics, privacy
    case version, diagnostics, support, acknowledgements
    case connection, hermes, sessions, mainPage, screen, offline, signOut, removeServer
}

struct SettingsTargetScroll: ViewModifier {
    let target: SettingsTarget?
    var isReady = true
    @State private var didScroll = false

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: isReady, initial: true) {
                guard isReady, let target, !didScroll else { return }
                didScroll = true
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}

private struct SettingsSearchResult: Identifiable, Hashable {
    let page: SettingsPage
    let target: SettingsTarget?
    let title: String

    var id: Self { self }

    @MainActor static func matches(_ query: String, pages: [SettingsPage], includesHermes: Bool,
                                   includesMCPServers: Bool, includesResponseAlerts: Bool) -> [Self] {
        guard !query.isEmpty else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var results: [Self] = []
        for page in pages + [.about] where words.allSatisfy(page.title.localizedStandardContains) {
            results.append(Self(page: page, target: nil, title: page.title))
        }

        func index(_ page: SettingsPage, _ target: SettingsTarget, _ terms: LocalizedStringResource..., choices: [String] = []) {
            for term in terms {
                let title = String(localized: term)
                let keywords = ([title] + choices).joined(separator: " ")
                if words.allSatisfy(keywords.localizedStandardContains) {
                    results.append(Self(page: page, target: target, title: title))
                }
            }
        }

        index(.appearance, .colorScheme, "Color Scheme", choices: AppTheme.allCases.map(\.title))
        index(.appearance, .theme, "Theme", choices: ColorTheme.allCases.map(\.title))
        index(.appearance, .accent, "Accent", "Tint New Chat & Send")
        index(.appearance, .layout, "Utility Layout")
        index(.appearance, .text, "Text Size")
        index(.appearance, .text, "Font", choices: AppFontFamily.allCases.map(\.title))
        index(.appearance, .code, "Custom Code Size", "Wrap Lines")
        index(.appearance, .more, "Thinking Slider")
        if UIApplication.shared.supportsAlternateIcons { index(.appearance, .more, "App Icon") }
        index(.chat, .thinking, "Thinking & Tools", choices: ThinkingAndToolCards.allCases.map(\.title) + [String(localized: "Reasoning")])
        index(.chat, .thinking, "Fold Finished Turns", "Position after response completes")
        index(.chat, .messages, "Message Timestamps", "Response Speed", "Hide Attachment Paths")
        index(.chat, .readingDirection, "Right-to-Left Chat Layout", choices: ["RTL"])
        index(.chat, .approvals, "Explain approvals in plain words")
        index(.composer, .sending, "Send While Responding", choices: StreamingSendBehavior.allCases.flatMap { [$0.title, $0.settingsDescription, $0.rawValue] })
        index(.composer, .sending, "Dismiss keyboard after sending", "Send with Return")
        index(.composer, .dictation, "Read replies aloud")
        index(.composer, .dictation, "Dictation Provider", choices: ComposerSTTProviderPreference.allCases.map(\.title)
            + [String(localized: "Voice input"), "STT", "microphone", "speech", "transcription"])
        index(.composer, .controls, "Files Button", "Git Actions", "Prompt Cache Timer")
        index(.notifications, .push, "Push · Current server", choices: [
            String(localized: "Push notifications"), String(localized: "Turn on notifications…"),
            String(localized: "Turn off notifications…"), String(localized: "Reply Notifications"),
            String(localized: "Subagent Notifications"), String(localized: "Show Previews"),
            String(localized: "Quiet the Open Chat"), String(localized: "Tasks and Kanban")
        ])
        if includesResponseAlerts { index(.notifications, .alerts, "Response Complete Alerts") }
        index(.notifications, .alerts, "Live Activity Excerpts")
        index(.general, .haptics, "Haptic Feedback")
        if UserDefaults.standard.object(forKey: AppHaptics.isEnabledKey) as? Bool ?? true {
            index(.general, .haptics, "Pulse While Streaming")
        }
        index(.general, .privacy, "Privacy")
        index(.general, .privacy, AppLock.shared.capability.method.settingsTitle, choices: [String(localized: "App lock"), String(localized: "Unlock")])
        index(.about, .version, "Version", "Build")
        index(.about, .diagnostics, "Copy Support Details", "Diagnostics", "Report a Problem")
        index(.about, .support, "Privacy Policy", "Usage Reports", "Support")
        index(.about, .acknowledgements, "Acknowledgements")
        if includesHermes {
            index(.about, .diagnostics, "Troubleshoot with Hermes")
            index(.server, .connection, "Hermes connection", "URL")
            index(.server, .hermes, "Default Model", "Providers", "API Keys", "Plugins", "Connected Apps", "Messaging Access",
                  "Device Access")
            if includesMCPServers { index(.server, .hermes, "MCP Servers") }
            index(.server, .sessions, "Archived Sessions", "Message Count", "Workspace", "Cron Sessions", "CLI and Messaging Sessions")
            index(.server, .mainPage, "Main Page", "Tasks", "Kanban", "Skills", "Memory", "Usage", "Projects")
            index(.server, .screen, "Bot Screen (beta)")
            index(.server, .offline, "Offline Data", "Clear Offline Cache")
            index(.server, .signOut, "Sign Out of This Server")
            index(.server, .removeServer, "Remove Server")
        }
        return results
    }
}

private struct SettingsDestinationLabel: View {
    let title: String
    let systemImage: String
    var subtitle: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.body(weight: .medium))
                if let subtitle {
                    Text(subtitle)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appPrimary)
                .frame(minWidth: 30, minHeight: 30)
                .background(Color(.appText).opacity(0.075), in: .rect(cornerRadius: 9))
        }
    }
}

private struct PendingUpdateBadge: View {
    @ScaledMetric(relativeTo: .body) private var size = 8

    var body: some View {
        Circle()
            .fill(.red)
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel("Plugin update available")
    }
}

private struct SettingsServerRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let account: ServerAccount
    let isActive: Bool
    var movedTo: String?

    private var hostFallback: String {
        URL(string: account.urlString)?.serverLabel ?? account.urlString
    }

    private var name: String {
        account.displayName.isEmpty ? hostFallback : account.displayName
    }

    private var previewInitials: String {
        SessionIdentitySettings.displayInitials(
            displayName: account.displayName,
            storedInitials: account.initials,
            fallbackFullName: hostFallback
        )
    }

    static func address(of account: ServerAccount) -> String {
        guard let url = URL(string: account.urlString), let host = url.host else { return "" }
        return host + (url.port.map { ":\($0)" } ?? "") + url.path
    }

    private var detail: String {
        if let movedTo { return String(localized: "Moved to \(movedTo)") }
        let kind = account.kind == .hermes ? "Hermes" : "webui"
        let address = Self.address(of: account)
        if address.isEmpty || address == name {
            return [kind, account.serverVersion].compactMap { $0 }.joined(separator: " · ")
        }
        return kind + " · " + address
    }

    var body: some View {
        HStack(spacing: 12) {
            ServerAvatarBadge(initials: previewInitials, colorHex: account.headerLogoColorHex, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(AppFont.body(weight: isActive ? .semibold : .medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

                Text(detail)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)

            if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .font(AppFont.title3())
                    .foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens server details to switch, edit, or remove.")
    }

    private var accessibilityLabel: String {
        let base = isActive ? String(localized: "\(name), \(account.urlString), active server") : String(localized: "\(name), \(account.urlString)")
        if let movedTo { return base + ", " + String(localized: "Moved to \(movedTo)") }
        return account.kind == .webui ? base + ", " + String(localized: "legacy webui server") : base
    }
}

#Preview {
    NavigationStack {
        SettingsView(authManager: AuthManager(), server: URL(staticString: "https://webui.example.test"))
    }
}
