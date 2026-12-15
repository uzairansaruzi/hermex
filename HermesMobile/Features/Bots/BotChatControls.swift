import Foundation
import Observation

@MainActor @Observable final class BotChatControls {
    struct Context: Equatable {
        let connectionID: UUID
        let profile: String
        let runtime: String
        let generation: Int
    }
    enum Change: Equatable {
        case model(ModelCatalogOption), effort(String), fast(Bool)
    }
    enum PresetField { case effort, fast }
    struct Action: Identifiable, Equatable {
        let id = UUID()
        let context: Context
        let change: Change
        let expectedModel: ModelCatalogOption?
    }
    struct Confirmation: Identifiable {
        let action: Action
        let message: String
        var token: String? = nil
        var id: UUID { action.id }
    }
    private struct AcceptedPick {
        enum Verification { case pending, verified, superseded }
        let model: ModelCatalogOption
        let from: ModelCatalogOption?
        var edits: Set<PresetField> = []
        var verification = Verification.pending
    }

    typealias Mutate = (HermesCall.SessionMutation.Operation, @escaping () throws -> Void) async throws -> BotJSON

    private(set) var catalog = HermesModelCatalog(.null)
    private(set) var effort: String?
    private(set) var fast: Bool?
    private(set) var pendingModel: ModelCatalogOption?
    @ObservationIgnored var onPickedModelActive: ((ModelCatalogOption, ModelCatalogOption?, Set<PresetField>) -> Void)?
    private(set) var modelPickRevision = 0
    private var deferredPick: (model: ModelCatalogOption, from: ModelCatalogOption?)?
    private var acceptedPick: AcceptedPick?
    private var heldConfirmation: BotJSON?
    private(set) var confirmation: Confirmation?
    private var catalogError: String?
    private(set) var changeError: String?
    var errorMessage: String? { changeError ?? catalogError }
    var showsCatalogError: Bool { changeError == nil && catalogError != nil }
    private(set) var isApplying = false
    private(set) var isLoading = false
    private(set) var context: Context?
    private var refused: Set<String> = []
    private var readTask: Task<Void, Never>?
    private var readAgain = false
    private var readRevision = 0
    private var activeAction: UUID?
    private var consumed = Set<UUID>()
    private var wire: (any BotTransport)?
    private var mutate: Mutate?
    private var lastContext: Context?

    var isVerifyingModel: Bool { acceptedPick != nil }

    var showsFast: Bool {
        guard fast != nil, let active = catalog.active else { return false }
        return fast == true || catalog.capabilities[active.favoriteKey]?["fast"].flag != false
    }

    var supportsEffort: Bool {
        guard let active = catalog.active else { return false }
        return catalog.capabilities[active.favoriteKey]?["reasoning"].flag != false
    }
    private var unavailable: Set<String> { refused.union(wire?.unavailableMethods ?? []) }
    var mayChangeEffort: Bool { mayChangeModel && supportsEffort }
    var mayChangeFast: Bool { mayChangeModel && showsFast }

    var mayChangeModel: Bool { context != nil && !isApplying && !isLoading && !unavailable.contains("model.options") && !unavailable.contains("config.set") && catalog.active != nil }

    func connect(_ context: Context, wire: any BotTransport, mutate: Mutate? = nil) async {
        disconnect()
        let changedProfile = lastContext?.connectionID != context.connectionID || lastContext?.profile != context.profile
        if changedProfile { refused = []; clearError() }
        if changedProfile || lastContext?.runtime != context.runtime {
            dropDeferredPick()
            acceptedPick = nil
        }
        lastContext = context
        catalog = HermesModelCatalog(.null); effort = nil; fast = nil
        self.context = context; self.wire = wire; self.mutate = mutate
        await reload()
        if self.context == context, let held = heldConfirmation {
            heldConfirmation = nil
            receiveDeferredPickUpdate(held)
        }
    }

    func clearError() {
        if changeError != nil { changeError = nil }
        if catalogError != nil { catalogError = nil }
    }

    func disconnect() {
        if let activeAction, consumed.contains(activeAction) {
            changeError = BotSettingFailure.unknownOutcome.localizedDescription
        }
        context = nil; wire = nil; mutate = nil
        readTask?.cancel(); readTask = nil; readAgain = false; readRevision += 1
        confirmation = nil; activeAction = nil; isApplying = false; isLoading = false
        consumed.removeAll()
    }

    func snapshot(_ info: BotJSON) {
        effort = info["reasoning_effort"].text
        fast = info["fast"].flag
        if let pendingModel, let reported = info["model"].text, reported != pendingModel.id {
            self.pendingModel = nil
        }
    }

    func reportedModel(_ model: String, provider: String?) {
        guard let pick = acceptedPick,
              pick.verification == .superseded || !pick.model.matchesSelection(modelID: model, providerID: provider) else { return }
        acceptedPick?.verification = .superseded
        readRevision += 1
        refresh()
    }

    func refresh() {
        guard context != nil else { return }
        if readTask != nil { readAgain = true; return }
        readTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.readAgain = false
                await self.reload()
            } while self.readAgain && !Task.isCancelled
            guard !Task.isCancelled else { return }
            self.readTask = nil
            self.settleModelPick()
        }
    }

    func reload() async {
        guard let owner = context, let wire else { return }
        readRevision += 1
        let revision = readRevision
        isLoading = true
        defer {
            if context == owner && revision == readRevision { isLoading = false }
            settleModelPick()
        }
        let call = HermesCall.modelOptions(sessionID: owner.runtime, profile: owner.profile)
        guard !unavailable.contains(call.method) else { return }
        do {
            let result = try await wire.call(call)
            guard context == owner, revision == readRevision, !Task.isCancelled else { return }
            guard result["providers"].list != nil else { throw BotFailure.unsupported }
            catalogError = nil
            catalog = HermesModelCatalog(result)
            if let pendingModel, catalog.active?.matchesSelection(modelID: pendingModel.id, providerID: pendingModel.providerID) == true {
                self.pendingModel = nil
            }
            if let pick = acceptedPick, let active = catalog.active {
                if pick.verification != .superseded, active.matchesSelection(modelID: pick.model.id, providerID: pick.model.providerID) {
                    acceptedPick?.verification = .verified
                } else {
                    acceptedPick = nil
                }
            }
        } catch {
            guard context == owner, revision == readRevision, !Task.isCancelled else { return }
            if isRefused(error) { refused.insert(call.method) }
            else if !isUnsupported(error), error as? BotFailure != .transport { catalogError = error.localizedDescription }
        }
    }

    func awaitsDeferredPick(named model: String?) -> Bool {
        model != nil && model == deferredPick?.model.id
    }

    func dropDeferredPick() {
        pendingModel = nil
        deferredPick = nil
        heldConfirmation = nil
    }

    func holdDeferredPickUpdate(_ payload: BotJSON) {
        if receiveDeferredPickRefusal(payload) { return }
        if deferredPick != nil, payload["status"].text == "confirmation_required" { heldConfirmation = payload }
    }

    private func receiveDeferredPickRefusal(_ payload: BotJSON) -> Bool {
        guard payload["operation"].text == "model", payload["status"].text == "refused",
              let refused = payload["target_model"].text, refused == deferredPick?.model.id else { return false }
        dropDeferredPick()
        return true
    }

    private func settleModelPick() {
        guard context != nil, readTask == nil, !isLoading, !isApplying,
              let active = catalog.active else { return }
        if let pick = acceptedPick, pick.verification == .verified {
            acceptedPick = nil
            notifyActivated(pick.model, replacing: pick.from, preserving: pick.edits)
            return
        }
        guard let pick = deferredPick else { return }
        if active.matchesSelection(modelID: pick.model.id, providerID: pick.model.providerID) {
            dropDeferredPick()
            notifyActivated(pick.model, replacing: pick.from)
        } else if active.favoriteKey != pick.from?.favoriteKey {
            dropDeferredPick()
        }
    }

    func prepare(_ change: Change) -> Action? {
        guard let context, allowed(change) else { return nil }
        return Action(context: context, change: change, expectedModel: catalog.active)
    }

    func prepareSetting(_ change: Change) async -> Action? {
        if acceptedPick?.verification == .superseded {
            guard let owner = context, !isApplying else { return nil }
            if readTask == nil, !isLoading { refresh() }
            await readTask?.value
            guard context == owner, !Task.isCancelled else { return nil }
        }
        return prepare(change)
    }

    func cancelConfirmation() { confirmation = nil }
    func confirm() async {
        guard let pending = confirmation else { return }
        await confirm(pending)
    }

    func confirm(_ pending: Confirmation) async {
        guard allowed(pending.action.change) else { return }
        confirmation = nil
        await apply(pending.action, confirmed: true, token: pending.token)
    }

    func receiveDeferredPickUpdate(_ payload: BotJSON) {
        if receiveDeferredPickRefusal(payload) { return }
        guard let context else {
            if deferredPick != nil { heldConfirmation = payload }
            return
        }
        guard let option = deferredPick?.model, payload["status"].text == "confirmation_required",
              let token = payload["confirm"].text, !token.isEmpty, payload["payload"]["model"].text == option.id
        else { return }
        dropDeferredPick()
        confirmation = Confirmation(action: Action(context: context, change: .model(option), expectedModel: catalog.active),
                                    message: payload["confirm_message"].text ?? String(localized: "Confirm this model change?"),
                                    token: token)
    }

    func apply(_ action: Action, confirmed: Bool = false, token: String? = nil) async {
        guard action.context == context, let wire, allowed(action.change), !consumed.contains(action.id) else { return }
        let (runtime, profile) = (action.context.runtime, action.context.profile)
        let call: HermesCall
        var canonicalModel: HermesCall.SessionMutation.Operation?
        switch action.change {
        case .model(let option):
            guard action.expectedModel == catalog.active else {
                changeError = BotFailure.stale.localizedDescription; return
            }
            guard let value = HermesModelCatalog.sessionModelValue(option) else {
                changeError = String(localized: "This model identifier cannot be safely sent to this host."); return
            }
            call = .configSet(sessionID: runtime, profile: profile, setting: .model(value: value, confirmExpensive: confirmed))
            if mutate != nil, let provider = option.providerID {
                canonicalModel = .model(id: option.id, provider: provider, confirm: token)
            }
        case .effort(let value):
            call = .configSet(sessionID: runtime, profile: profile, setting: .reasoning(value))
        case .fast(let enabled):
            call = .configSet(sessionID: runtime, profile: profile, setting: .fast(enabled))
        }
        clearError(); confirmation = nil; isApplying = true; activeAction = action.id
        readRevision += 1; isLoading = false
        var dispatched = false
        defer {
            if activeAction == action.id { isApplying = false; activeAction = nil; settleModelPick() }
        }
        do {
            let check: () throws -> Void = { [weak self] in
                guard let self, self.context == action.context, self.activeAction == action.id,
                      !Task.isCancelled else { throw BotFailure.stale }
                if case .configSet = call, self.catalog.active != action.expectedModel { throw BotFailure.stale }
                dispatched = true
                self.consumed.insert(action.id)
            }
            let result: BotJSON
            if let canonicalModel, let mutate { result = try await mutate(canonicalModel, check) }
            else { result = try await wire.call(call, validateDispatch: check) }
            guard context == action.context, activeAction == action.id, !Task.isCancelled else { return }
            if case .model = action.change {
                readRevision += 1; isLoading = false
                dropDeferredPick()
                acceptedPick = nil
            }
            switch action.change {
            case .model(let option) where canonicalModel != nil:
                if result["status"].text == "confirmation_required", let token = result["confirm"].text, !token.isEmpty {
                    consumed.remove(action.id)
                    confirmation = Confirmation(action: action, message: result["confirm_message"].text
                        ?? String(localized: "Confirm this model change?"), token: token)
                } else if result["operation"].text == "model" {
                    pendingModel = result["status"].text == "deferred" ? option : nil
                    deferredPick = pendingModel.map { ($0, action.expectedModel) }
                    if result["status"] == .null { acceptedPick = AcceptedPick(model: option, from: action.expectedModel) }
                    await reload()
                } else { throw BotSettingFailure.unknownOutcome }
            case .model(let option):
                guard result["key"].text == "model", result["scope"].text == "session",
                      result["value"].text != nil else { throw BotSettingFailure.unknownOutcome }
                if result["confirm_required"].flag == true {
                    consumed.remove(action.id)
                    confirmation = Confirmation(action: action, message: result["confirm_message"].text ?? result["warning"].text ?? String(localized: "Confirm this model change?"))
                } else if result["confirm_required"].flag == false {
                    pendingModel = result["deferred"].flag == true ? option : nil
                    deferredPick = pendingModel.map { ($0, action.expectedModel) }
                    if pendingModel == nil { acceptedPick = AcceptedPick(model: option, from: action.expectedModel) }
                    await reload()
                } else { throw BotSettingFailure.unknownOutcome }
            case .effort(let value):
                guard result["key"].text == "reasoning", result["value"].text == value else { throw BotSettingFailure.unknownOutcome }
                effort = value
                acceptedPick?.edits.insert(.effort)
            case .fast(let enabled):
                guard result["key"].text == "fast", result["value"].text == (enabled ? "fast" : "normal") else { throw BotSettingFailure.unknownOutcome }
                fast = enabled
                acceptedPick?.edits.insert(.fast)
            }
        } catch {
            guard context == action.context, activeAction == action.id, !Task.isCancelled else { return }
            if isRefused(error) { refused.insert(call.method) }
            if error is HermesFenceRefusal {
                changeError = String(localized: "This chat changed on the server. Reopen it and try again.")
            } else if case BotSettingFailure.rejected = error { changeError = error.localizedDescription }
            else if !dispatched || isUnsupported(error) { changeError = error.localizedDescription }
            else { changeError = BotSettingFailure.unknownOutcome.localizedDescription }
        }
    }

    private func notifyActivated(_ option: ModelCatalogOption, replacing previous: ModelCatalogOption?,
                                 preserving edits: Set<PresetField> = []) {
        onPickedModelActive?(option, previous, edits)
        modelPickRevision &+= 1
    }

    private func allowed(_ change: Change) -> Bool {
        switch change {
        case .model: return mayChangeModel
        case .effort(let value): return mayChangeEffort && HermesModelCatalog.effortLevels.contains(value)
        case .fast: return mayChangeFast
        }
    }
    private func isUnsupported(_ error: Error) -> Bool {
        if isRefused(error) || error as? BotFailure == .rejected(-32601) { return true }
        if case BotSettingFailure.rejected(-32601, _) = error { return true }
        return false
    }
    private func isRefused(_ error: Error) -> Bool {
        if case BotSettingFailure.rejected(403, _) = error { return true }
        return error as? BotFailure == .unsupported
    }
}
