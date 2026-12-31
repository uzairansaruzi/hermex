import AuthenticationServices
import SwiftUI

struct MCPServersView: View {
    @State private var model: HermesMCPHealth
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.scenePhase) private var scenePhase

    init(connection: BotConnection, server: URL) {
        _model = State(initialValue: HermesMCPHealth(http: HermesConnections.shared.connection(for: connection, server: server), server: server))
    }

    var body: some View {
        AppList {
            if let profile = model.profile, model.state != .unsupported {
                ServerProfileRow(profiles: model.profiles, selection: profile) { name in
                    Task { await model.select(name) }
                }
            }
            content
        }
        .settingsPage(String(localized: "MCP Servers"))
        .listSectionSpacing(.compact)
        .task(id: scenePhase == .background) {
            if scenePhase != .background { await model.appear() }
        }
        .refreshable { await model.load() }
        .onDisappear { model.stopSignIn() }
    }

    private func signInState(of server: HermesMCPServer) -> MCPSignInState? {
        if model.signingIn == server.id { return .running }
        switch model.failedSignIns[server.id] {
        case .denied: return .denied
        case .failed(let message): return .failed(message)
        case nil: return model.isSignedIn(server) ? .saved(awaitsReconnect: server.status == .needsSignIn) : nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Load MCP Servers", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
            .listRowBackground(Color.clear)
        case .unsupported:
            ContentUnavailableView("Update Hermes to check MCP servers", systemImage: "server.rack")
                .listRowBackground(Color.clear)
        case .loaded(let servers) where servers.isEmpty:
            ContentUnavailableView("No MCP Servers", systemImage: "server.rack")
                .listRowBackground(Color.clear)
        case .loaded(let servers):
            Section {
                ForEach(servers) { server in
                    MCPServerRow(server: server, status: model.status(of: server), test: model.tests[server.id],
                                 signIn: signInState(of: server), offersSignIn: model.offersSignIn(server),
                                 canSignIn: model.signingIn == nil) {
                        Task { await model.test(server) }
                    } onSignIn: {
                        Task { await model.signIn(server, presenter: .init(webAuthenticationSession, sharing: .shared)) }
                    }
                }
            }
        }
    }
}

private enum MCPSignInState: Equatable {
    case running, denied
    case saved(awaitsReconnect: Bool)
    case failed(String?)

    var title: String? {
        switch self {
        case .running: nil
        case .denied: String(localized: "Sign-in denied")
        case .saved: String(localized: "Sign-in saved", comment: "An MCP server's sign-in succeeded. Shown right under \"Not connected yet\" in the same row, so the two must not contradict each other: this must not read as \"Connected\"")
        case .failed: String(localized: "Sign-in failed")
        }
    }
}

private struct MCPServerRow: View {
    let server: HermesMCPServer
    let status: HermesMCPServer.Status
    let test: HermesMCPHealth.Test?
    let signIn: MCPSignInState?
    let offersSignIn: Bool
    let canSignIn: Bool
    let onTest: () -> Void
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        VStack(alignment: .leading, spacing: 6) {
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: server.name)
                        .font(AppFont.subheadline(weight: .semibold))
                        .foregroundStyle(.appPrimary)
                    MCPSymbolLine(symbol: status.symbol, tint: status.tint) {
                        Text(verbatim: summary)
                            .foregroundStyle(.appSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                if offersSignIn || signIn == .running { signInButton } else { testButton }
            }
            if let signIn { MCPSignInLine(state: signIn) }
            if case .finished(let result) = test { MCPTestResultLine(result: result) }
        }
        .onChange(of: test) {
            if case .finished(let result) = test {
                AccessibilityNotification.Announcement("\(server.name), \(result.title)").post()
            }
        }
        .onChange(of: signIn) {
            if let title = signIn?.title { AccessibilityNotification.Announcement("\(server.name), \(title)").post() }
        }
    }

    private var summary: String {
        [status.title, server.tools.map { String(localized: "\($0) tools") }, server.transport]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var testButton: some View {
        let title: LocalizedStringKey = test == .running ? "Testing…" : "Test"
        return Button(action: onTest) { Text(title) }
            .modifier(MCPRowButtonStyle())
            .disabled(test == .running)
            .accessibilityLabel(Text(title) + Text(verbatim: ", \(server.name)"))
    }

    private var signInButton: some View {
        Button(action: onSignIn) {
            if signIn == .running {
                Text("Signing In…", comment: "Button of an MCP server while its sign-in is in progress. Not the existing \"Sign In…\", which opens a sign-in.")
            } else {
                Text("Sign In")
            }
        }
        .modifier(MCPRowButtonStyle())
        .disabled(!canSignIn)
        .accessibilityLabel(signIn == .running ? Text("Signing in to \(server.name)") : Text("Sign in to \(server.name)"))
    }
}

private struct MCPRowButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .font(AppFont.footnote(weight: .semibold))
    }
}

private struct MCPSignInLine: View {
    let state: MCPSignInState

    var body: some View {
        if let title = state.title {
            switch state {
            case .saved(let awaitsReconnect):
                MCPSymbolLine(symbol: "checkmark", tint: .green) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: title).foregroundStyle(.appPrimary)
                        if awaitsReconnect {
                            Text("Hermes tries to connect within an hour. Restart Hermes to connect now.")
                                .foregroundStyle(.appSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            case .running, .denied, .failed:
                MCPSymbolLine(symbol: "xmark", tint: .red) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: title).foregroundStyle(.appPrimary)
                        if case .failed(let message?) = state { MCPHostError(message: message) }
                    }
                }
            }
        }
    }
}

private struct MCPTestResultLine: View {
    let result: HermesMCPServer.TestResult

    var body: some View {
        switch result {
        case .passed:
            MCPSymbolLine(symbol: "checkmark", tint: .green) { title }
                .accessibilityElement(children: .combine)
        case .failed(let error):
            MCPSymbolLine(symbol: "xmark", tint: .red) {
                VStack(alignment: .leading, spacing: 0) {
                    title
                    if let error { MCPHostError(message: error) }
                }
            }
        }
    }

    private var title: some View {
        Text(verbatim: result.title)
            .foregroundStyle(.appPrimary)
    }
}

private struct MCPHostError: View {
    let message: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isExpanded = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        text
            .lineLimit(isExpanded ? nil : dynamicTypeSize.isAccessibilitySize ? 5 : 3)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
            .background(alignment: .top) {
                text
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .hidden()
                    .accessibilityHidden(true)
            }
        if isExpanded || fullHeight > shownHeight + 1 {
            Button { isExpanded.toggle() } label: {
                Text(isExpanded ? "Show Less" : "Show More")
                    .padding(.vertical, 4)
                    .padding(.trailing, 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
        }
    }

    private var text: some View {
        Text(verbatim: message)
            .foregroundStyle(.appSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MCPSymbolLine<Content: View>: View {
    let symbol: String
    let tint: Color
    @ViewBuilder let content: Content

    @ScaledMetric(relativeTo: .footnote) private var symbolWidth = 16

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(minWidth: symbolWidth)
                .accessibilityHidden(true)
            content
        }
        .font(AppFont.footnote())
    }
}

private extension HermesMCPServer.Status {
    var title: String {
        switch self {
        case .connected: String(localized: "Connected")
        case .failing: String(localized: "Failing")
        case .needsSignIn: String(localized: "Needs sign-in")
        case .awaitingReconnect: String(localized: "Not connected yet", comment: "An MCP server that is signed in but that Hermes hasn't reconnected to. Shown right above \"Sign-in saved\" in the same row, so the two must not contradict each other")
        case .connecting: String(localized: "Connecting")
        case .notStarted: String(localized: "mcp.status.notStarted", defaultValue: "Not started", comment: "An MCP server whose process starts on first use")
        case .disabled: String(localized: "Disabled")
        case .notChecked: String(localized: "Not checked")
        case .other(let word): word
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        case .needsSignIn: "lock.circle.fill"
        case .awaitingReconnect, .connecting: "ellipsis.circle.fill"
        case .notStarted: "moon.circle.fill"
        case .disabled: "minus.circle.fill"
        case .notChecked, .other: "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .connected: .green
        case .failing: .red
        case .needsSignIn: .orange
        case .awaitingReconnect, .connecting, .notStarted, .disabled, .notChecked, .other: Color(.appTextSecondary)
        }
    }
}

private extension HermesMCPServer.TestResult {
    var title: String {
        switch self {
        case .passed(let tools): String(localized: "Test passed") + " · " + String(localized: "\(tools) tools")
        case .failed: String(localized: "Test failed")
        }
    }
}
