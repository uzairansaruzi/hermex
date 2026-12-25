import SwiftUI

struct HermesProvidersView: View {
    @State private var model: HermesProvidersModel
    @State private var sheet: ProviderSheet?
    @State private var approval: ProviderSignInModel.Approval?
    @State private var newDefault: ProviderSignInModel.Approval?

    init(connection: BotConnection, server: URL, profile: String? = nil) {
        _model = State(initialValue: HermesProvidersModel(client: HermesProvidersClient(http: HermesConnections.shared.connection(for: connection, server: server)), profile: profile))
    }

    var body: some View {
        AppList {
            if let profile = model.profile {
                ServerProfileRow(profiles: model.profiles, selection: profile) { name in
                    Task { await model.select(name) }
                }
            }
            content
        }
        .settingsPage(String(localized: "Providers"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { show { .add(profile: $0) } } label: {
                    Label("Add Provider", systemImage: "plus")
                }
                .disabled(model.listing == nil)
            }
        }
        .task { await model.load() }
        .refreshable { await model.load() }
        .sheet(item: $sheet, onDismiss: sheetClosed) { sheet in
            switch sheet {
            case .add(let profile):
                AddProviderSheet(model: model, profile: profile, signIn: signIn) { self.sheet = nil }
            case .key(let key, let profile):
                NavigationStack {
                    APIKeyForm(key: key, profile: profile, model: model, onCancel: { self.sheet = nil }) { self.sheet = nil }
                }
            case .endpoint(let endpoint, let profile):
                NavigationStack {
                    CustomEndpointForm(endpoint: endpoint, providers: model, profile: profile, onCancel: { self.sheet = nil }) { self.sheet = nil }
                }
            case .signIn(let account, let profile):
                ProviderSignInSheet(model: ProviderSignInModel(account: account, profile: profile, client: model.client)) { approval in
                    self.approval = approval
                    self.sheet = nil
                }
            }
        }
        .alert(Text("Signed in to \(newDefault?.provider ?? "")"),
               isPresented: Binding(get: { newDefault != nil }, set: { if !$0 { newDefault = nil } }), presenting: newDefault) { _ in
            Button("OK") {}
        } message: { approval in
            Text("Hermes now uses \(approval.newDefaultModel ?? "") by default.")
        }
    }

    private func show(_ sheet: (String) -> ProviderSheet) {
        if let profile = model.profile { self.sheet = sheet(profile) }
    }

    private func signIn(_ account: HermesProviderAccount) {
        show { .signIn(account, profile: $0) }
    }

    private func sheetClosed() {
        guard sheet == nil else { return }
        if approval?.newDefaultModel != nil { newDefault = approval }
        approval = nil
        Task { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ContentUnavailableView {
                ProgressView()
            } description: {
                Text("Loading providers…")
            }
            .listRowBackground(Color.clear)
        case .failed(let message):
            ContentUnavailableView {
                Label("Could not load providers", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
            .listRowBackground(Color.clear)
        case .loaded(let listing):
            connected(listing.connected)
        }
    }

    @ViewBuilder
    private func connected(_ listing: HermesProvidersModel.Listing) -> some View {
        if listing.isEmpty {
            ContentUnavailableView {
                Label("No Providers Connected", systemImage: "cloud")
            } actions: {
                Button("Add Provider") { show { .add(profile: $0) } }
            }
            .listRowBackground(Color.clear)
        } else {
            Section("Connected") {
                ForEach(listing.accounts) { account in
                    NavigationLink {
                        ProviderAccountView(accountID: account.id, name: account.name, model: model, signIn: signIn)
                    } label: {
                        ProviderRow(providerID: account.id, title: account.name, detail: Text("Signed in"))
                    }
                }
                ForEach(listing.keys) { key in
                    Button { show { .key(key, profile: $0) } } label: {
                        ProviderKeyRow(key: key, primaryDetail: Text("API Key")) {
                            if let preview = key.preview {
                                Text(verbatim: preview)
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.appSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .tint(.primary)
                }
                ForEach(listing.endpoints) { endpoint in
                    Button { show { .endpoint(endpoint, profile: $0) } } label: {
                        ProviderRow(providerID: nil, title: endpoint.name, detail: Text("Custom endpoint"))
                    }
                    .tint(.primary)
                }
            }
        }
    }
}

private enum ProviderSheet: Identifiable {
    case add(profile: String)
    case key(HermesEnvKey, profile: String)
    case endpoint(HermesCustomEndpoint, profile: String)
    case signIn(HermesProviderAccount, profile: String)

    var id: String {
        switch self {
        case .add: "add"
        case .key(let key, _): "key-" + key.name
        case .endpoint(let endpoint, _): "endpoint-" + endpoint.id
        case .signIn(let account, _): "sign-in-" + account.id
        }
    }
}

private struct ProviderRow<Trailing: View>: View {
    let providerID: String?
    let title: String
    var detail: Text?
    @ViewBuilder var trailing: Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var glyphSide = 24

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 14) {
            glyph.frame(width: glyphSide, height: glyphSide)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .foregroundStyle(.appPrimary)
                    detail?
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var glyph: some View {
        if ProviderGlyphKind.resolve(providerID: providerID) != nil {
            ProviderGlyph(providerID: providerID)
                .foregroundStyle(.appPrimary)
        } else {
            Image(systemName: "cloud")
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
        }
    }
}

extension ProviderRow where Trailing == EmptyView {
    init(providerID: String?, title: String, detail: Text? = nil) {
        self.init(providerID: providerID, title: title, detail: detail) { EmptyView() }
    }
}

private struct ProviderKeyRow<Trailing: View>: View {
    let key: HermesEnvKey
    var primaryDetail: Text?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ProviderRow(providerID: key.provider, title: key.title, detail: detail) { trailing }
    }

    private var detail: Text? {
        if key.isPrimary { return primaryDetail }
        return key.hasLabel ? Text(verbatim: key.name).monospaced() : nil
    }
}

private struct AddProviderSheet: View {
    let model: HermesProvidersModel
    let profile: String
    let signIn: (HermesProviderAccount) -> Void
    let onDone: () -> Void

    @State private var query = ""

    var body: some View {
        let listing = model.listing?.available(matching: query) ?? .init()
        NavigationStack {
            AppList {
                if !listing.accounts.isEmpty {
                    Section("Sign In") {
                        ForEach(listing.accounts) { accountRow($0) }
                    }
                }
                if !listing.keys.isEmpty {
                    Section("API Key") {
                        ForEach(listing.keys) { key in
                            NavigationLink {
                                APIKeyForm(key: key, profile: profile, model: model, onDone: onDone)
                            } label: {
                                ProviderKeyRow(key: key) { ConnectedMark(isConnected: key.isSet) }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Custom Endpoint…") {
                        CustomEndpointForm(providers: model, profile: profile, onDone: onDone)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .themedPageBackground()
            .navigationTitle("Add Provider")
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                }
            }
        }
    }

    @ViewBuilder
    private func accountRow(_ account: HermesProviderAccount) -> some View {
        let row = ProviderRow(providerID: account.id, title: account.name,
                              detail: account.signsInWithCode ? nil : Text("On the host")) {
            ConnectedMark(isConnected: account.isSignedIn)
        }
        if account.signsInWithCode, !account.isSignedIn {
            Button { signIn(account) } label: { row }
                .tint(.primary)
        } else {
            NavigationLink {
                ProviderAccountView(accountID: account.id, name: account.name, model: model, signIn: signIn)
            } label: {
                row
            }
        }
    }
}

private struct ConnectedMark: View {
    let isConnected: Bool

    var body: some View {
        if isConnected {
            Image(systemName: "checkmark")
                .foregroundStyle(.tint)
                .accessibilityLabel(Text("Connected"))
        }
    }
}

private struct ProviderAccountView: View {
    let accountID: String
    let name: String
    let model: HermesProvidersModel
    let signIn: (HermesProviderAccount) -> Void

    @State private var disconnecting: String?
    @State private var isWriting = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let account = model.account(accountID)
        AppList {
            if let account {
                status(account)
                actions(account)
                if !account.signsInWithCode, let profile = model.profile, let command = account.command(on: profile) {
                    Section("Sign In on the Host") { HostCommandRow(command: command) }
                }
                if account.isSignedIn, let command = account.disconnectCommand {
                    Section("Disconnect on the Host") { HostCommandRow(command: command) }
                }
                if !account.signsInWithCode, let page = account.page {
                    Section { SettingsExternalLink(title: String(localized: "Learn More"), systemImage: "book", destination: page) }
                }
            }
        }
        .settingsPage(name)
        .disabled(isWriting)
        .alert(Text("Disconnect \(name)?"), isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
               presenting: disconnecting) { profile in
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) {
                if let account { disconnect(account, profile: profile) }
            }
        } message: { profile in
            Text("Chats that use it stop working until you sign in again, on Profile “\(profile)” and any Profile sharing its sign-in.")
        }
        .alert("Couldn't Disconnect", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(verbatim: failure ?? "")
        }
    }

    private func status(_ account: HermesProviderAccount) -> some View {
        Section {
            LabeledContent("Status") { Text(account.isSignedIn ? "Signed in" : "Signed out") }
            if account.isSignedIn {
                if account.readsHostKey, let source = account.sourceLabel {
                    LabeledContent("Source") { Text(verbatim: source).monospaced() }
                }
                if let token = account.tokenPreview {
                    LabeledContent("Token") { Text(verbatim: token).monospaced() }
                }
                if let refreshed = account.refreshedAt {
                    LabeledContent("Refreshed") { Text(refreshed, format: .dateTime.month().day().hour().minute()) }
                }
            }
        } appFooter: {
            if account.isSignedIn, !account.readsHostKey, account.disconnectCommand == nil, let hint = account.disconnectHint {
                Text(verbatim: hint)
            }
        }
    }

    @ViewBuilder
    private func actions(_ account: HermesProviderAccount) -> some View {
        if account.signsInWithCode || (account.isSignedIn && account.canDisconnect) {
            Section {
                if account.signsInWithCode {
                    Button(account.isSignedIn ? "Sign In Again" : "Sign In") { signIn(account) }
                }
                if account.isSignedIn, account.canDisconnect {
                    Button("Disconnect", role: .destructive) { disconnecting = model.profile }
                }
            }
        }
    }

    private func disconnect(_ account: HermesProviderAccount, profile: String) {
        isWriting = true
        Task {
            do {
                try await model.disconnect(account, profile: profile)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            isWriting = false
        }
    }
}

private struct HostCommandRow: View {
    let command: String

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: command)
                .font(.callout.monospaced())
                .forcedLeftToRight()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { UIPasteboard.general.string = command } label: {
                Label("Copy Command", systemImage: "doc.on.doc").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
    }
}
