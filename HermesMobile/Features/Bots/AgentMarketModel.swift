import Foundation
import Observation

@MainActor @Observable final class AgentMarketModel {
    enum State: Equatable {
        case loading
        case loaded
        case hostTooOld
        case failed(String)
    }

    enum Activity: Equatable { case adding, opening }

    struct MissingKeys: Equatable {
        var forProviders: [String] = []
        var others: [String] = []
        var isEmpty: Bool { forProviders.isEmpty && others.isEmpty }
    }

    private(set) var state = State.loading
    private(set) var catalog: HermesAgentCatalog?
    private(set) var activity: Activity?
    private(set) var tools: [String: [String]] = [:]
    private(set) var hasUnreadTools = false
    private(set) var warnings: [String: [String]] = [:]
    private(set) var missingKeys: [String: MissingKeys] = [:]
    var query = ""
    var category: String?
    var failure: String?
    var namePrompt: HermesAgent?

    private let client: HermesAgentsClient
    private let makeWire: @MainActor (HermesConnection) -> any BotTransport
    @ObservationIgnored private var unanswered: [String: String] = [:]
    @ObservationIgnored private var readSerial = 0

    init(client: HermesAgentsClient, makeWire: @escaping @MainActor (HermesConnection) -> any BotTransport = { BotClient(http: $0) }) {
        self.client = client
        self.makeWire = makeWire
    }

    var categories: [String] { Set((catalog?.agents ?? []).map(\.category)).subtracting([""]).sorted() }

    var shown: [HermesAgent] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (catalog?.agents ?? []).filter { (category == nil || $0.category == category) && $0.matches(query) }
    }

    var removed: [HermesAddedAgent] { (catalog?.added ?? []).filter { $0.removalReason != nil } }

    func agent(_ id: String) -> HermesAgent? { catalog?.agents.first { $0.id == id } }
    func copy(of agent: HermesAgent) -> HermesAddedAgent? { catalog?.added.first { $0.agentID == agent.id } }
    func isTooNew(_ agent: HermesAgent) -> Bool { HermesCompatibility.isTooOld(client.http.serverVersion, for: agent.requiresHermes) }

    func load() async {
        if catalog == nil { state = .loading }
        readSerial += 1
        let serial = readSerial
        do {
            let fresh = try await client.catalog()
            guard serial == readSerial else { return }
            catalog = fresh
            state = .loaded
        } catch {
            guard serial == readSerial, !Task.isCancelled else { return }
            if error as? HermesAgentsFailure == .hostTooOld { state = .hostTooOld }
            else if catalog == nil { state = .failed(error.localizedDescription) }
        }
    }

    func loadSetup(of agent: HermesAgent) async {
        let profile = copy(of: agent)?.profile
        let setup = try? await client.setup(of: agent, profile: profile)
        guard !Task.isCancelled else { return }
        hasUnreadTools = setup == nil
        guard let setup else { return }
        tools[agent.id] = setup.tools
        if let profile { missingKeys[profile] = await sorted(setup.missingKeys, on: profile) }
    }

    func add(_ agent: HermesAgent, title: String? = nil, usesModelKey: Bool) async -> HermesAddedAgent? {
        guard activity == nil else { return nil }
        activity = .adding
        defer { activity = nil }
        failure = nil
        let title = title ?? agent.title
        let slug = BotProfileName.slug(from: title)
        let profile = BotProfileName.isValid(slug) ? slug : agent.id
        if let earlier = unanswered[agent.id], let copy = await confirmed(agent, as: earlier) {
            return await finish(agent, copy, warnings: [])
        }
        do {
            let warnings = try await client.add(agent, profile: profile, title: title, usesModelKey: usesModelKey)
            return await finish(agent, HermesAddedAgent(agent, profile: profile, title: title), warnings: warnings)
        } catch HermesAgentsFailure.nameTaken where unanswered[agent.id] != profile {
            namePrompt = agent
        } catch HermesAgentsFailure.noAnswer, HermesAgentsFailure.nameTaken {
            unanswered[agent.id] = profile
            if let copy = await confirmed(agent, as: profile) { return await finish(agent, copy, warnings: []) }
            failure = String(localized: "Hermes didn’t confirm that it added this agent. It may still be working. Try again in a moment.")
        } catch HermesAgentsFailure.changed {
            failure = String(localized: "This agent changed since you opened it. Review it, then add it again.")
            await load()
        } catch {
            failure = error.localizedDescription
        }
        return nil
    }

    func needsSetup(_ copy: HermesAddedAgent) -> Bool {
        !(warnings[copy.profile] ?? []).isEmpty || missingKeys[copy.profile]?.isEmpty == false
    }

    func prepareChat(with copy: HermesAddedAgent) async -> Bool {
        guard activity == nil else { return false }
        activity = .opening
        defer { activity = nil }
        failure = nil
        let wire = makeWire(client.http)
        defer { wire.close() }
        do {
            try await wire.connect()
            try await wire.ensureBotChat(profile: copy.profile, validateDispatch: {}, checkOwner: {})
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    private func sorted(_ names: [String], on profile: String) async -> MissingKeys {
        guard !names.isEmpty else { return MissingKeys() }
        let known = (try? await HermesEnvironmentClient(http: client.http).keys(profile: profile)) ?? []
        let providers = Set(known.filter(\.isForProvider).map(\.name))
        return MissingKeys(forProviders: names.filter(providers.contains), others: names.filter { !providers.contains($0) })
    }

    private func confirmed(_ agent: HermesAgent, as profile: String) async -> HermesAddedAgent? {
        (try? await client.added())?.first { $0.agentID == agent.id && $0.profile == profile }
    }

    private func finish(_ agent: HermesAgent, _ copy: HermesAddedAgent, warnings: [String]) async -> HermesAddedAgent {
        unanswered[agent.id] = nil
        readSerial += 1
        catalog?.added.append(copy)
        var warnings = warnings
        if let setup = try? await client.setup(of: agent, profile: copy.profile) {
            missingKeys[copy.profile] = await sorted(setup.missingKeys, on: copy.profile)
            if setup.needsPlugins { warnings.append(String(localized: "This agent needs its plugins installed before it can work.")) }
        }
        self.warnings[copy.profile] = warnings
        return copy
    }
}
