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

    private struct PendingAdd: Hashable {
        let connection: UUID
        let agent: String
    }

    private(set) var state = State.loading
    private(set) var catalog: HermesAgentCatalog?
    private(set) var activity: Activity?
    private(set) var hasUnreadSetup = false
    private var toolsRead: (agent: HermesAgent, tools: [String])?
    private(set) var warnings: [String: [String]] = [:]
    private(set) var missingKeys: [String: MissingKeys] = [:]
    private(set) var lacksPlugins: Set<String> = []
    private var needsApps: Set<String> = []
    var query = ""
    var category: String?
    var failure: String?
    var namePrompt: HermesAgent?

    let client: HermesAgentsClient
    private let makeWire: @MainActor (HermesConnection) -> any BotTransport
    private static var unanswered: [PendingAdd: HermesAddedAgent] = [:]
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var setupSerial = 0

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
    func tools(of agent: HermesAgent) -> [String]? { toolsRead?.agent == agent ? toolsRead?.tools : nil }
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
            for copy in fresh.added where Self.unanswered[pending(copy.agentID)]?.profile == copy.profile {
                Self.unanswered[pending(copy.agentID)] = nil
            }
        } catch {
            guard serial == readSerial, !Task.isCancelled else { return }
            if error as? HermesAgentsFailure == .hostTooOld { state = .hostTooOld }
            else if catalog == nil { state = .failed(error.localizedDescription) }
        }
    }

    func loadSetup(of agent: HermesAgent) async {
        setupSerial += 1
        let serial = setupSerial
        hasUnreadSetup = false
        let profile = copy(of: agent)?.profile
        do {
            let setup = try await client.setup(of: agent, profile: profile)
            guard serial == setupSerial, !Task.isCancelled else { return }
            toolsRead = (agent, setup.tools)
            guard let profile else { return }
            let missing = try await sorted(setup.missingKeys, on: profile)
            guard serial == setupSerial, !Task.isCancelled else { return }
            missingKeys[profile] = missing
            if setup.needsPlugins { lacksPlugins.insert(profile) } else { lacksPlugins.remove(profile) }
            if setup.needsApps { needsApps.insert(profile) } else { needsApps.remove(profile) }
        } catch {
            guard serial == setupSerial, !Task.isCancelled else { return }
            hasUnreadSetup = true
        }
    }

    func add(_ agent: HermesAgent, title: String? = nil, usesModelKey: Bool) async -> HermesAddedAgent? {
        guard activity == nil else { return nil }
        activity = .adding
        defer { activity = nil }
        failure = nil
        let earlier = Self.unanswered[pending(agent.id)]
        if let earlier, let copy = try? await client.added().first(where: earlier.isSameCopy) { return await finish(agent, copy, warnings: []) }
        let title = title ?? agent.title
        let slug = BotProfileName.slug(from: title)
        let copy = earlier ?? HermesAddedAgent(agent, profile: BotProfileName.isValid(slug) ? slug : agent.id, title: title)
        do {
            let warnings = try await client.add(agent, profile: copy.profile, title: copy.title, usesModelKey: usesModelKey)
            return await finish(agent, copy, warnings: warnings)
        } catch let refusal as HermesAgentsFailure where refusal == .noAnswer || refusal == .nameTaken {
            Self.unanswered[pending(agent.id)] = copy
            let added = try? await client.added()
            if let found = added?.first(where: copy.isSameCopy) { return await finish(agent, found, warnings: []) }
            if refusal == .nameTaken, added != nil {
                Self.unanswered[pending(agent.id)] = nil
                namePrompt = agent
                return nil
            }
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
        !(warnings[copy.profile] ?? []).isEmpty || lacksPlugins.contains(copy.profile) || needsApps.contains(copy.profile)
            || missingKeys[copy.profile]?.isEmpty != true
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

    private func sorted(_ names: [String], on profile: String) async throws -> MissingKeys {
        guard !names.isEmpty else { return MissingKeys() }
        let providers = Set(try await HermesEnvironmentClient(http: client.http).keys(profile: profile).filter(\.isForProvider).map(\.name))
        return MissingKeys(forProviders: names.filter(providers.contains), others: names.filter { !providers.contains($0) })
    }

    private func pending(_ agentID: String) -> PendingAdd { PendingAdd(connection: client.http.connection.id, agent: agentID) }

    private func finish(_ agent: HermesAgent, _ copy: HermesAddedAgent, warnings: [String]) async -> HermesAddedAgent {
        Self.unanswered[pending(agent.id)] = nil
        readSerial += 1
        catalog?.added.append(copy)
        self.warnings[copy.profile] = warnings
        await loadSetup(of: agent)
        return copy
    }
}
