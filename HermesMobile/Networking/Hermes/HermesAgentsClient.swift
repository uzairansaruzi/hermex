import Foundation

struct HermesAgent: Identifiable, Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let name: String
        let detail: String
    }

    let id: String
    let title: String
    let summary: String
    let job: String
    let limits: String
    let maintainer: String
    let tier: HermesCatalogEntry.Tier
    let category: String
    let version: String
    let commit: String
    let requiresHermes: String
    let image: URL?
    let skills: [String]
    let apps: [String]
    let plugins: [String]
    let keys: [String]
    let servers: [Item]
    let tasks: [Item]
    let featured: Int?
    private let searchText: String

    init?(_ row: BotJSON) {
        guard let id = row["name"].text, !id.isEmpty else { return nil }
        self.id = id
        title = row["title"].text?.nonEmpty ?? id
        summary = row["description"].text ?? ""
        job = row["job"].text?.nonEmpty ?? summary
        limits = row["notMyJob"].text ?? ""
        maintainer = row["maintainer"].text ?? ""
        tier = HermesCatalogEntry.Tier(row["tier"].text)
        category = row["category"].text ?? ""
        version = row["version"].text ?? ""
        commit = row["sha"].text ?? ""
        requiresHermes = row["requiresHermes"].text ?? ""
        image = row["bundled"].flag == true && row["image"].text?.nonEmpty == nil
            ? Self.bundledImage(id) : PluginCatalogImageRule.url(row["image"].text)
        func names(_ key: String, _ label: String = "title", fallback: String = "name") -> [String] {
            (row[key].list ?? []).compactMap { $0[label].text?.nonEmpty ?? $0[fallback].text?.nonEmpty }
        }
        skills = names("playbooks")
        apps = names("connectors", "name", fallback: "slug")
        plugins = names("plugins")
        keys = names("envRequires", "name")
        servers = (row["mcpServers"].list ?? []).compactMap { server in
            guard let name = server["name"].text else { return nil }
            let command = ([server["command"].text ?? ""] + (server["args"].list ?? []).compactMap(\.text)).joined(separator: " ")
            return Item(name: name, detail: server["url"].text?.nonEmpty ?? command)
        }
        tasks = (row["routines"].list ?? []).compactMap { task in
            guard let name = task["name"].text?.nonEmpty ?? task["id"].text else { return nil }
            return Item(name: name, detail: task["description"].text ?? "")
        }
        featured = row["featured"].integer
        let tags = (row["tags"].list ?? []).compactMap(\.text)
        searchText = ([id, title, summary, maintainer, category] + tags).joined(separator: " ")
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || searchText.localizedCaseInsensitiveContains(query)
    }

    private static func bundledImage(_ id: String) -> URL? {
        guard HermesREST.isSegment(id) else { return nil }
        return URL(string: "https://raw.githubusercontent.com/NousResearch/hermes-agent/main/agent-catalog/bundled/\(id)/avatar.webp")
    }
}

struct HermesAgentPrompt: Equatable, Sendable {
    let title: String
    let text: String

    init?(_ row: BotJSON) {
        guard let title = row["label"].text.map(HiddenPromptCharacters.removing(from:))?.nonEmpty,
              let text = row["prompt"].text.map(HiddenPromptCharacters.removing(from:))?.nonEmpty else { return nil }
        self.title = title
        self.text = text
    }
}

struct HermesAddedAgent: Identifiable, Equatable, Sendable {
    let agentID: String
    let profile: String
    let title: String
    let removalReason: String?
    let hasPausedTasks: Bool
    let firstPrompts: [HermesAgentPrompt]

    var id: String { profile }

    init(_ agent: HermesAgent, profile: String, title: String) {
        agentID = agent.id
        self.profile = profile
        self.title = title
        removalReason = nil
        hasPausedTasks = false
        firstPrompts = []
    }

    init?(_ row: BotJSON) {
        guard let agentID = row["id"].text, let profile = row["name"].text, !profile.isEmpty else { return nil }
        self.agentID = agentID
        self.profile = profile
        title = row["display_name"].text?.nonEmpty ?? profile
        removalReason = row["recalled"].text
        hasPausedTasks = row["recalled_paused"].flag == true
        firstPrompts = (row["starters"].list ?? []).compactMap(HermesAgentPrompt.init)
    }

    func isSameCopy(_ other: HermesAddedAgent) -> Bool { agentID == other.agentID && profile == other.profile }
}

struct HermesAgentCatalog: Equatable, Sendable {
    let agents: [HermesAgent]
    var added: [HermesAddedAgent]
    let offersModelKey: Bool

    init(_ reply: BotJSON) {
        agents = (reply["entries"].list ?? []).compactMap(HermesAgent.init).sorted {
            ($0.featured ?? .max, $0.title) < ($1.featured ?? .max, $1.title)
        }
        added = Self.added(in: reply)
        offersModelKey = reply["model_key"].fields != nil
    }

    static func added(in reply: BotJSON) -> [HermesAddedAgent] {
        (reply["installed"].list ?? []).compactMap(HermesAddedAgent.init)
    }
}

struct HermesAgentSetup: Equatable, Sendable {
    let tools: [String]
    let missingKeys: [String]
    let needsPlugins: Bool
    let needsApps: Bool

    init(_ reply: BotJSON) {
        tools = (reply["toolsets"].list ?? []).compactMap(\.text)
        let requirements = reply["requirements"].list ?? []
        needsApps = requirements.contains { $0["kind"].text == "connector" && $0["required"].flag == true }
        missingKeys = requirements.flatMap { ($0["missing_env"].list ?? []).compactMap(\.text) }
        needsPlugins = (reply["plugins"].list ?? []).contains { $0["required"].flag == true && $0["ready"].flag != true }
    }
}

enum HermesAgentsFailure: Error, Equatable {
    case hostTooOld
    case nameTaken
    case changed
    case noAnswer
}

@MainActor struct HermesAgentsClient {
    let http: HermesConnection

    func catalog() async throws -> HermesAgentCatalog {
        HermesAgentCatalog(try Self.answer(try await http.reply(.agentCatalog())))
    }

    func added() async throws -> [HermesAddedAgent] {
        HermesAgentCatalog.added(in: try Self.answer(try await http.reply(.agentCatalog(includeEntries: false))))
    }

    func setup(of agent: HermesAgent, profile: String? = nil) async throws -> HermesAgentSetup {
        HermesAgentSetup(try Self.answer(try await http.reply(.agentSetup(id: agent.id, profile: profile))))
    }

    func add(_ agent: HermesAgent, profile: String, title: String, usesModelKey: Bool) async throws -> [String] {
        do {
            let reply = try await http.reply(.addAgent(agent, profile: profile, title: title, usesModelKey: usesModelKey), deadline: .provisioning)
            return (try Self.answer(reply)["warnings"].list ?? []).compactMap(\.text)
        } catch let refusal as HermesRefusal {
            switch refusal.detail {
            case "A profile with that name already exists.": throw HermesAgentsFailure.nameTaken
            case "Agent setup or release changed. Review this agent again.": throw HermesAgentsFailure.changed
            default: throw refusal
            }
        } catch BotFailure.transport, BotFailure.rejected(502...504), BotFailure.rejected(520...530) {
            throw HermesAgentsFailure.noAnswer
        } catch let error as URLError where ![.cancelled, .notConnectedToInternet].contains(error.code) {
            throw HermesAgentsFailure.noAnswer
        }
    }

    private static func answer(_ reply: (body: Data, status: Int)) throws -> BotJSON {
        if reply.status == 405 || reply.status == 404 && (try? JSONDecoder().decode(BotJSON.self, from: reply.body))?.isMissingRoute == true {
            throw HermesAgentsFailure.hostTooOld
        }
        return try HermesConnection.decode(BotJSON.self, HermesConnection.accepted(reply))
    }
}
