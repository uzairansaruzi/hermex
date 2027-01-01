import Observation
import SwiftUI

@MainActor @Observable final class HermesDefaultModel {
    enum State: Equatable { case loading, loaded, failed(String) }

    struct Confirmation: Identifiable, Equatable {
        let id = UUID()
        let option: ModelCatalogOption
        let message: String
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var current: ModelCatalogOption?
    private(set) var modelGroups: [ModelCatalogGroup] = []
    private(set) var saving: ModelCatalogOption?
    private(set) var saveError: String?
    private(set) var confirmation: Confirmation?
    let routes: HermesModelRoutes

    private let server: URL
    private let connection: BotConnection
    private let preferences: UserDefaults
    private let makeWire: @MainActor (BotConnection) -> any BotTransport
    @ObservationIgnored private var wire: (client: any BotTransport, ready: Task<Void, Error>)?
    @ObservationIgnored private(set) var serial = 0

    init(connection: BotConnection, server: URL, preferences: UserDefaults = .standard,
         http: HermesConnection? = nil, makeWire: (@MainActor (BotConnection) -> any BotTransport)? = nil) {
        self.connection = connection; self.server = server; self.preferences = preferences
        self.makeWire = makeWire ?? { BotClient(saved: $0, server: server) }
        routes = HermesModelRoutes(client: HermesModelRoutingClient(
            http: http ?? HermesConnections.shared.connection(for: connection, server: server)))
    }

    func load() async {
        serial += 1
        let owner = serial
        state = .loading
        routes.close()
        do {
            let start = try await HermesProfilePreference.starting(for: server, on: try await connectedWire(), in: preferences)
            guard owner == serial else { return }
            profiles = start.listed.contains(start.profile) ? start.listed : [start.profile] + start.listed
            await read(profile.flatMap { profiles.contains($0) ? $0 : nil } ?? start.profile, owner: owner)
        } catch {
            fail(error, owner: owner)
        }
    }

    func select(_ name: String) async {
        guard name != profile else { return }
        serial += 1
        await read(name, owner: serial)
    }

    func save(_ option: ModelCatalogOption, owner: Int, confirmed: Bool = false) async -> Bool {
        guard owner == serial, state == .loaded, let name = profile, let provider = option.providerID,
              saving == nil, !routes.isBusy else { return false }
        saving = option; saveError = nil; confirmation = nil
        routes.profilesSavingDefault.insert(name)
        defer { routes.profilesSavingDefault.remove(name) }
        var changes = HermesCall.ProfileChanges(name: name)
        changes.model = HermesCall.Model(id: option.id, provider: provider)
        changes.confirmExpensiveModel = confirmed
        do {
            let reply = try await connectedWire().call(.profilesConfigure(changes), validateDispatch: validate(owner))
            guard owner == serial else { return false }
            saving = nil
            if reply["applied"]["model"].flag == true {
                current = option
                return true
            } else if reply["confirm_required"].flag == true {
                confirmation = Confirmation(option: option, message: reply["confirm_message"].text
                                            ?? String(localized: "Confirm this model change?"))
            } else {
                saveError = String(localized: "The server did not confirm the change.")
            }
        } catch {
            guard owner == serial else { return false }
            saving = nil
            dropLostWire(error)
            saveError = error.localizedDescription
        }
        return false
    }

    func decline() { confirmation = nil }

    var holdsConnection: Bool { wire != nil }

    func close() {
        serial += 1
        wire?.client.close(); wire = nil
        saving = nil; confirmation = nil
        routes.close()
    }

    private func read(_ name: String, owner: Int) async {
        let routesOwner = routes.begin(name)
        async let routing: Void = routes.load(owner: routesOwner)
        await readModel(name, owner: owner)
        await routing
    }

    private func readModel(_ name: String, owner: Int) async {
        profile = name; current = nil; modelGroups = []; saving = nil; saveError = nil; confirmation = nil
        state = .loading
        do {
            let wire = try await connectedWire()
            let details = BotProfileDetails(try await wire.call(.profilesDescribe(name: name)), expectedName: name)
            let cached = try? await wire.call(.profileModelOptions(profile: name))
            guard owner == serial else { return }
            current = details.model
            if let cached {
                modelGroups = HermesModelCatalog(cached).groups
                state = .loaded
            }
            let refresh = HermesCall.profileModelOptions(profile: name, refresh: true)
            guard let live = cached == nil ? try await wire.call(refresh) : try? await wire.call(refresh),
                  owner == serial else { return }
            modelGroups = HermesModelCatalog(live).groups
            state = .loaded
        } catch {
            fail(error, owner: owner)
        }
    }

    private func fail(_ error: Error, owner: Int) {
        guard owner == serial, !(error is CancellationError) else { return }
        dropLostWire(error)
        state = .failed(error is URLError ? BotConnectionAdvice.message(for: error, address: connection.address)
                                          : error.localizedDescription)
    }

    private func dropLostWire(_ error: Error) {
        guard let failure = error as? BotFailure, [.stale, .transport].contains(failure) else { return }
        wire?.client.close(); wire = nil
    }

    private func validate(_ owner: Int) -> () throws -> Void {
        { [weak self] in guard self?.serial == owner else { throw BotFailure.stale } }
    }

    private func connectedWire() async throws -> any BotTransport {
        let wire = self.wire ?? openWire()
        do {
            try await wire.ready.value
        } catch {
            if self.wire?.client === wire.client { self.wire = nil }
            wire.client.close()
            throw error
        }
        guard self.wire?.client === wire.client else {
            wire.client.close()
            throw BotFailure.stale
        }
        return wire.client
    }

    private func openWire() -> (client: any BotTransport, ready: Task<Void, Error>) {
        let client = makeWire(connection)
        client.onDisconnect = { [weak self, weak client] _ in
            guard let self, let client, self.wire?.client === client else { return }
            self.wire = nil
        }
        let wire = (client: client, ready: Task { try await client.connect() })
        self.wire = wire
        return wire
    }
}

@MainActor @Observable final class HermesModelRoutes {
    typealias Edit = HermesModelRouting.Edit

    enum State: Equatable { case loading, loaded(HermesModelRouting), failed(String) }

    private struct Change {
        let edit: Edit
        let base: HermesModelRouting
    }

    private struct Draft {
        let base: HermesModelRouting
        var entries: [HermesFallbackEntry]
    }

    private struct Problem {
        let message: String
        let change: Change
        let canRetry: Bool

        var concernsFallbacks: Bool { change.edit.concernsFallbacks }
    }

    private(set) var state = State.loading
    private(set) var saving: Edit?
    private(set) var serial = 0
    private var isOpen = false
    fileprivate var profilesSavingDefault: Set<String> = []
    private var draft: Draft?
    private var problem: Problem?

    private let client: HermesModelRoutingClient
    private var profile: String?
    private var writes: [String: Task<Void, Never>] = [:]

    init(client: HermesModelRoutingClient) { self.client = client }

    var routing: HermesModelRouting? { if case .loaded(let routing) = state { routing } else { nil } }
    var isEditing: Bool { draft != nil }
    var acceptsChanges: Bool { isOpen && !isBusy && routing != nil }
    var isBusy: Bool {
        saving != nil || profile.map { writes[$0] != nil || profilesSavingDefault.contains($0) } == true
    }
    var isSavingFallbacks: Bool { saving?.concernsFallbacks == true }
    var isSavingDelegation: Bool { saving?.concernsFallbacks == false }
    var canRetry: Bool { problem?.canRetry == true && acceptsChanges }
    var fallbackProblem: String? { problem.flatMap { $0.concernsFallbacks ? $0.message : nil } }
    var delegationProblem: String? { problem.flatMap { $0.concernsFallbacks ? nil : $0.message } }

    var fallbacks: [HermesFallbackEntry] {
        if let draft { return draft.entries }
        if case .fallbacks(let list) = saving { return HermesFallbackEntry.list(.array(list), keepsSaved: true) }
        return routing?.fallbacks ?? []
    }

    func begin(_ name: String) -> Int {
        serial += 1
        if name != profile { draft = nil }
        profile = name; problem = nil; saving = nil; state = .loading; isOpen = true
        return serial
    }

    func load(owner: Int) async {
        guard owner == serial, isOpen, let profile else { return }
        await writes[profile]?.value
        guard owner == serial else { return }
        do {
            let fresh = try await client.read(profile: profile)
            if owner == serial { show(fresh) }
        } catch {
            guard owner == serial else { return }
            draft = nil
            state = .failed(Self.message(for: error, otherwise: String(localized: "Could Not Load Models")))
        }
    }

    func reload(owner: Int) async {
        guard owner == serial, isOpen, saving == nil, let profile else { return }
        await load(owner: begin(profile))
    }

    func close() {
        serial += 1
        isOpen = false; saving = nil
    }

    func beginEditing() {
        guard acceptsChanges, let routing, routing.canEditFallbacks else { return }
        problem = nil
        draft = Draft(base: routing, entries: routing.fallbacks)
    }

    func move(from source: IndexSet, to destination: Int) {
        if acceptsChanges { draft?.entries.move(fromOffsets: source, toOffset: destination) }
    }

    func remove(at offsets: IndexSet) {
        if acceptsChanges { draft?.entries.remove(atOffsets: offsets) }
    }

    func add(_ option: ModelCatalogOption, owner: Int) async {
        guard owner == serial, acceptsChanges, let routing, !fallbacks.contains(where: { $0.names(option) }) else { return }
        let entry = HermesFallbackEntry(id: (fallbacks.map(\.id).max() ?? -1) + 1, option: option)
        guard let entry, let saved = entry.saved else {
            return refuse(Change(edit: .fallbacks([]), base: routing))
        }
        if draft != nil {
            problem = nil
            draft?.entries.append(entry)
        } else {
            await save(.fallbacks(fallbacks.compactMap(\.saved) + [saved]), owner: owner)
        }
    }

    func finishEditing(owner: Int) async {
        guard owner == serial, acceptsChanges, let draft else { return }
        self.draft = nil; problem = nil
        guard draft.entries != draft.base.fallbacks else { return }
        await perform(Change(edit: .fallbacks(draft.entries.compactMap(\.saved)), base: draft.base), owner: owner)
    }

    func save(_ edit: Edit, owner: Int) async {
        guard owner == serial, acceptsChanges, let routing else { return }
        let change = Change(edit: edit, base: routing)
        guard routing.canApply(edit) else { return refuse(change) }
        await perform(change, owner: owner)
    }

    func retry(owner: Int) async {
        guard owner == serial, let problem, canRetry else { return }
        await perform(problem.change, owner: owner)
    }

    private func refuse(_ change: Change) {
        problem = Problem(message: Self.notSaved, change: change, canRetry: false)
    }

    private func perform(_ change: Change, owner: Int) async {
        guard let profile else { return }
        saving = change.edit; problem = nil
        let write = Task { await write(change, profile: profile, owner: owner) }
        writes[profile] = write
        await write.value
        if writes[profile] == write { writes[profile] = nil }
    }

    private func write(_ change: Change, profile: String, owner: Int) async {
        var wasSent = false
        do {
            let fresh = try await client.read(profile: profile)
            guard owner == serial else { return }
            if fresh.holds(change.edit) { return finish(fresh) }
            guard fresh.canApply(change.edit), fresh.matches(change.base, for: change.edit) else {
                return finish(fresh, Problem(message: String(localized: "Changed on the host"), change: change, canRetry: false))
            }
            try await client.save(change.edit, profile: profile) { [weak self] in
                guard self?.serial == owner else { throw BotFailure.stale }
                wasSent = true
            }
            guard owner == serial else { return }
            settle(try await client.read(profile: profile), change, owner: owner)
        } catch {
            guard owner == serial else { return }
            guard wasSent else {
                saving = nil
                problem = Problem(message: Self.message(for: error, otherwise: Self.notSaved), change: change, canRetry: true)
                return
            }
            if let after = try? await client.read(profile: profile) {
                settle(after, change, owner: owner)
            } else if owner == serial {
                state = .failed(Self.unconfirmed)
                saving = nil
            }
        }
    }

    private func settle(_ current: HermesModelRouting, _ change: Change, owner: Int) {
        guard owner == serial else { return }
        guard !current.holds(change.edit) else { return finish(current) }
        finish(current, Problem(message: Self.unconfirmed, change: change, canRetry: current.canApply(change.edit)))
    }

    private func finish(_ current: HermesModelRouting, _ problem: Problem? = nil) {
        saving = nil
        self.problem = problem
        show(current)
    }

    private func show(_ current: HermesModelRouting) {
        if !current.canEditFallbacks { draft = nil }
        state = .loaded(current)
    }

    private static var unconfirmed: String { String(localized: "The server did not confirm the change.") }
    private static var notSaved: String { String(localized: "Couldn't Save") }

    private static func message(for error: Error, otherwise fallback: String) -> String {
        if case APIError.network = error { error.localizedDescription } else { fallback }
    }
}

struct HermesDefaultModelView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: HermesDefaultModel
    @State private var showsPicker = false
    @State private var savingCustom = false
    @State private var routePicker: RoutePicker?

    private struct RoutePicker: Identifiable {
        enum Target { case fallback, delegated }
        let target: Target
        let owner: Int
        var id: Target { target }
    }

    init(connection: BotConnection, server: URL) {
        _model = State(initialValue: HermesDefaultModel(connection: connection, server: server))
    }

    var body: some View {
        AppList {
            if let profile = model.profile {
                ServerProfileRow(profiles: model.profiles, selection: profile) { name in
                    Task { await model.select(name) }
                }
                .disabled(model.routes.isEditing)
            }
            content
        }
        .environment(\.editMode, .constant(model.routes.isEditing ? .active : .inactive))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { editButton }
        }
        .settingsPage(String(localized: "Default Model"))
        .task { await model.load() }
        .refreshable { await model.load() }
        .onDisappear { model.close() }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                model.close()
            } else if scenePhase == .active, !model.holdsConnection {
                Task { await model.load() }
            }
        }
        .sheet(isPresented: $showsPicker) { picker }
        .sheet(item: $routePicker) { routePicker($0) }
        .onChange(of: model.routes.serial) { routePicker = nil }
    }

    @ViewBuilder
    private var editButton: some View {
        let routes = model.routes
        let owner = routes.serial
        if model.state == .loaded, routes.isEditing || routes.routing?.canEditFallbacks == true && !routes.fallbacks.isEmpty {
            Button(routes.isEditing ? "Done" : "Edit") {
                if routes.isEditing { Task { await routes.finishEditing(owner: owner) } } else { routes.beginEditing() }
            }
            .disabled(!routes.acceptsChanges)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ContentUnavailableView {
                ProgressView()
            } description: {
                Text("Loading models...")
            }
            .listRowBackground(Color.clear)
        case .failed(let message):
            ContentUnavailableView {
                Label("Could Not Load Models", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
            .listRowBackground(Color.clear)
        case .loaded:
            Section {
                Button {
                    showsPicker = true
                } label: {
                    LabeledContent {
                        Text(verbatim: model.current.map { ModelDisplayNames.displayLabel(for: $0.id, displayName: $0.displayName) } ?? "—")
                    } label: {
                        SettingsLabel(title: String(localized: "Default Model"), systemImage: "cpu",
                                      note: model.current?.providerID)
                    }
                }
                .foregroundStyle(.appPrimary)
                .accessibilityHint("Opens the default model picker.")
            }
            let owner = model.routes.serial
            HermesModelRoutesSections(routes: model.routes, owner: owner,
                                      addFallback: { routePicker = RoutePicker(target: .fallback, owner: owner) },
                                      pickDelegated: { routePicker = RoutePicker(target: .delegated, owner: owner) })
        }
    }

    private func routePicker(_ picker: RoutePicker) -> some View {
        let target = picker.target
        let routes = model.routes
        let delegation = routes.routing?.delegation
        return ModelPickerSheet(
            configuration: .choose,
            modelGroups: model.modelGroups,
            selectedModelID: target == .delegated ? delegation?.model : nil,
            selectedModelProviderID: target == .delegated ? delegation?.provider : nil,
            isSelected: { option in
                switch target {
                case .fallback: routes.fallbacks.contains { $0.names(option) }
                case .delegated: option.matchesSelection(modelID: delegation?.model, providerID: delegation?.provider)
                }
            },
            isSelectionDisabled: !routes.acceptsChanges,
            onSelect: { option in
                Task {
                    switch target {
                    case .fallback: await routes.add(option, owner: picker.owner)
                    case .delegated:
                        guard let provider = option.providerID else { return }
                        await routes.save(.delegatedModel(id: option.id, provider: provider), owner: picker.owner)
                    }
                }
            }
        )
    }

    private var picker: some View {
        ModelPickerSheet(
            configuration: .hermesProfileDefault,
            modelGroups: model.modelGroups,
            selectedModelID: model.current?.id,
            selectedModelProviderID: model.current?.providerID,
            isSelected: { option in
                let shown = model.saving ?? model.current
                return shown?.matchesSelection(modelID: option.id, providerID: option.providerID) == true
            },
            inFlightKey: savingCustom ? nil : model.saving?.favoriteKey,
            isCommittingCustom: savingCustom && model.saving != nil,
            isSelectionDisabled: model.saving != nil || model.routes.isBusy || model.state != .loaded,
            errorMessage: model.saveError,
            onSelect: { option in save(option) },
            onCommitCustom: { option in save(option, custom: true) }
        )
        .alert("Confirm this model change?", isPresented: Binding(
            get: { model.confirmation != nil }, set: { if !$0 { model.decline() } }
        ), presenting: model.confirmation) { confirmation in
            Button("Cancel", role: .cancel) { model.decline() }
            Button("Continue") { save(confirmation.option, confirmed: true) }
        } message: { confirmation in
            Text(verbatim: confirmation.message)
        }
    }

    private func save(_ option: ModelCatalogOption, confirmed: Bool = false, custom: Bool = false) {
        if !confirmed { savingCustom = custom }
        let owner = model.serial
        Task { if await model.save(option, owner: owner, confirmed: confirmed) { showsPicker = false } }
    }
}

private struct HermesModelRoutesSections: View {
    let routes: HermesModelRoutes
    let owner: Int
    let addFallback: () -> Void
    let pickDelegated: () -> Void

    var body: some View {
        switch routes.state {
        case .loading:
            Section("Fallback Models") { Text("Loading models...").foregroundStyle(.appSecondary) }
        case .failed(let message):
            Section("Fallback Models") {
                problemRow(message, canRetry: true) { await routes.reload(owner: owner) }
            }
        case .loaded(let routing):
            fallbacks(routing)
            delegation(routing.delegation, canEdit: routing.canEditDelegation)
        }
    }

    private func fallbacks(_ routing: HermesModelRouting) -> some View {
        Section {
            ForEach(Array(routes.fallbacks.enumerated()), id: \.element.id) { index, entry in
                HermesFallbackRow(entry: entry, position: routes.isEditing ? nil : index + 1)
            }
            .onMove { routes.move(from: $0, to: $1) }
            .onDelete { routes.remove(at: $0) }
            .moveDisabled(!routes.isEditing)
            .deleteDisabled(!routes.isEditing)
            if routes.fallbacks.isEmpty, !routing.canEditFallbacks { Text("None").foregroundStyle(.appSecondary) }
            if routes.isEditing || routing.canEditFallbacks && routes.fallbacks.isEmpty {
                Button(action: addFallback) { Label("Add Fallback", systemImage: "plus.circle") }
            }
            if let message = routes.fallbackProblem {
                problemRow(message, canRetry: routes.canRetry) { await routes.retry(owner: owner) }
            }
        } header: {
            header("Fallback Models", isReadOnly: !routing.canEditFallbacks, isSaving: routes.isSavingFallbacks)
        }
        .disabled(!routes.acceptsChanges)
    }

    @ViewBuilder
    private func delegation(_ delegation: HermesModelRouting.Delegation, canEdit: Bool) -> some View {
        Section {
            if canEdit {
                Button(action: pickDelegated) {
                    HStack {
                        delegatedModel(delegation)
                        Image(systemName: "chevron.forward")
                            .font(AppFont.footnote(weight: .semibold))
                            .foregroundStyle(.appTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(.appPrimary)
            } else {
                delegatedModel(delegation)
            }
            if !delegation.isCustom {
                delegatedFallbacks(delegation, canEdit: canEdit)
                if delegation.isSeparate, delegation.fallbacks == .inherited {
                    Label("Choosing a separate model stops delegated work from using Profile fallbacks.",
                          systemImage: "exclamationmark.triangle")
                        .font(AppFont.subheadline())
                        .foregroundStyle(.orange)
                }
            }
            if canEdit, delegation.isSeparate {
                Button("Use Chat Model") { Task { await routes.save(.inheritDelegatedModel, owner: owner) } }
            }
            if let message = routes.delegationProblem {
                problemRow(message, canRetry: routes.canRetry) { await routes.retry(owner: owner) }
            }
        } header: {
            header("Delegated Work", isReadOnly: !canEdit, isSaving: routes.isSavingDelegation)
        }
        .disabled(!routes.acceptsChanges)

        if !delegation.isCustom, case .own(let entries) = delegation.fallbacks {
            Section {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    HermesFallbackRow(entry: entry, position: index + 1)
                }
            } header: {
                header("Custom List", isReadOnly: true)
            }
        }
    }

    private func delegatedModel(_ delegation: HermesModelRouting.Delegation) -> some View {
        LabeledContent {
            if delegation.isCustom {
                Text("Custom")
            } else if let model = delegation.model {
                Text(verbatim: ModelDisplayNames.displayLabel(for: model, displayName: model))
            } else if delegation.hasEndpoint {
                Text("Custom Endpoint")
            } else {
                Text("Same as Chat")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Model")
                if !delegation.isCustom, let provider = delegation.provider {
                    Text(verbatim: provider).font(AppFont.footnote()).foregroundStyle(.appSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private func delegatedFallbacks(_ delegation: HermesModelRouting.Delegation, canEdit: Bool) -> some View {
        switch delegation.fallbacks {
        case .own:
            LabeledContent("Fallbacks") { Text("Custom List") }
        case .inherited where delegation.isSeparate:
            LabeledContent("Fallbacks") { Text("None") }
        case .inherited, .off:
            let isOff = delegation.fallbacks == .off
            if canEdit, !delegation.isSeparate {
                Picker("Fallbacks", selection: Binding(get: { isOff }, set: { off in
                    if off != isOff { Task { await routes.save(.delegatedFallbacks(off: off), owner: owner) } }
                })) {
                    Text("Same as Profile").tag(false)
                    Text("Off").tag(true)
                }
                .pickerStyle(.menu)
            } else {
                LabeledContent("Fallbacks") { isOff ? Text("Off") : Text("Same as Profile") }
            }
        }
    }

    private func header(_ title: LocalizedStringKey, isReadOnly: Bool, isSaving: Bool = false) -> some View {
        HStack {
            Text(title)
            if isReadOnly || isSaving {
                Spacer()
                Text(isSaving ? "Saving…" : "Read-only").fontWeight(.regular)
            }
        }
    }

    private func problemRow(_ message: String, canRetry: Bool, retry: @escaping () async -> Void) -> some View {
        HStack {
            Text(verbatim: message).font(AppFont.subheadline()).foregroundStyle(.red)
            if canRetry {
                Spacer()
                Button("Try Again") { Task { await retry() } }
            }
        }
    }
}

private struct HermesFallbackRow: View {
    let entry: HermesFallbackEntry
    let position: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let position {
                Text(position, format: .number).monospacedDigit().foregroundStyle(.appSecondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.model.map { ModelDisplayNames.displayLabel(for: $0, displayName: $0) } ?? "—")
                    if entry.isManual {
                        Text("Manual")
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.appFillTertiary), in: .rect(cornerRadius: 6))
                    }
                }
                if let provider = entry.provider {
                    Text(verbatim: provider).font(AppFont.footnote()).foregroundStyle(.appSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
