import Foundation

enum KanbanBulkAction: Equatable, Sendable {
    case changeStatus(String)
    case complete(result: String)
    case assignProfile(String?)
    case setPriority(Int)
    case archiveCards
}

struct KanbanBulkActionRequest: Equatable, Sendable {
    let board: String
    let cardIDs: [String]
    let action: KanbanBulkAction

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanWriteReply: Decodable, Equatable, Sendable {}

enum KanbanOverrideChange<Value: Equatable & Sendable>: Equatable, Sendable {
    case set(Value)
    case inherit

    var value: Value? {
        guard case .set(let value) = self else { return nil }
        return value
    }
}

struct KanbanCreateCardRequest: Equatable, Sendable {
    let board: String
    let title: String
    let body: String?
    let status: String
    let priority: Int?
    let assignee: String?
    let tenant: String?
    let workspaceKind: String?
    let workspacePath: String?
    let skills: [String]?
    let maxRuntimeSeconds: Int?
    let prerequisiteID: String?
    let idempotencyKey: String
    var modelOverride: ModelCatalogOption?
    var reasoningEffort: String?

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanEditCardRequest: Equatable, Sendable {
    let cardID: String
    let board: String
    let title: String
    let body: String
    let tenant: String?
    let priority: Int
    let assignee: String?
    let status: String?
    var changesAssignee = true
    var modelOverride: KanbanOverrideChange<ModelCatalogOption>?
    var reasoningEffort: KanbanOverrideChange<String>?

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanCardStatusRequest: Equatable, Sendable {
    let cardID: String
    let board: String
    let status: String
    var result: String? = nil

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanCardActionRequest: Equatable, Sendable {
    let cardID: String
    let board: String
    let reason: String?

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanDependencyMutationRequest: Equatable, Sendable {
    let board: String
    let prerequisiteID: String
    let dependentID: String

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanCardDetailRequest: Equatable, Sendable {
    let cardID: String
    let board: String

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanWorkerLogRequest: Equatable, Sendable {
    let cardID: String
    let board: String
    var tailBytes: Int = 65_536

    var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "board", value: board),
            URLQueryItem(name: "tail", value: String(min(max(1, tailBytes), 2_000_000)))
        ]
    }
}

struct KanbanAddCommentRequest: Equatable, Sendable {
    let cardID: String
    let board: String
    let body: String

    var queryItems: [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }
}

struct KanbanEventsRequest: Equatable, Sendable {
    let board: String
    let since: Int
    var limit: Int = 200

    var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "board", value: board),
            URLQueryItem(name: "since", value: String(max(0, since))),
            URLQueryItem(name: "limit", value: String(min(max(1, limit), 200)))
        ]
    }
}

struct KanbanEventsStreamRequest: Equatable, Sendable {
    let board: String
    let since: Int

    var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "board", value: board),
            URLQueryItem(name: "since", value: String(max(0, since)))
        ]
    }
}

struct KanbanEventsEnvelope: Decodable, Equatable, Sendable {
    let events: [KanbanEvent]?
    let cursor: Int?
    let latestEventID: Int?
    let readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case events, cursor, readOnly
        case latestEventID = "latestEventId"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        events = try? container.decodeIfPresent([KanbanEvent].self, forKey: .events)
        cursor = container.decodeLossyIntIfPresent(forKey: .cursor)
        latestEventID = container.decodeLossyIntIfPresent(forKey: .latestEventID)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
    }
}

struct KanbanEvent: Decodable, Equatable, Sendable {
    let eventID: Int?

    enum CodingKeys: String, CodingKey {
        case eventID = "id"
    }

    init(from decoder: Decoder) throws {
        eventID = try decoder.container(keyedBy: CodingKeys.self).decodeLossyIntIfPresent(forKey: .eventID)
    }
}

struct KanbanBoardRequest: Equatable, Sendable {
    let board: String
    var tenant: String?
    var assignee: String?
    var includeArchived: Bool
    var onlyMine: Bool
    var since: Int?

    init(
        board: String,
        tenant: String? = nil,
        assignee: String? = nil,
        includeArchived: Bool = false,
        onlyMine: Bool = false,
        since: Int? = nil
    ) {
        self.board = board
        self.tenant = tenant
        self.assignee = assignee
        self.includeArchived = includeArchived
        self.onlyMine = onlyMine
        self.since = since
    }

    var queryItems: [URLQueryItem] {
        var items = [URLQueryItem(name: "board", value: board)]
        if let tenant, !tenant.isEmpty {
            items.append(URLQueryItem(name: "tenant", value: tenant))
        }
        if let assignee, !assignee.isEmpty {
            items.append(URLQueryItem(name: "assignee", value: assignee))
        }
        if includeArchived {
            items.append(URLQueryItem(name: "include_archived", value: "true"))
        }
        if onlyMine {
            items.append(URLQueryItem(name: "only_mine", value: "true"))
        }
        if let since {
            items.append(URLQueryItem(name: "since", value: String(since)))
        }
        return items
    }
}

struct KanbanCreateBoardRequest: Encodable, Equatable, Sendable {
    let slug: String
    let name: String
    let description: String
    let icon: String
    let color: String
}

struct KanbanEditBoardRequest: Encodable, Equatable, Sendable {
    let slug: String
    let name: String
    let description: String
    let icon: String
    let color: String

    private enum CodingKeys: CodingKey { case name, description, icon, color }
}

struct KanbanBoardMutationRequest: Equatable, Sendable {
    let slug: String
}

struct KanbanDispatchRequest: Equatable, Sendable {
    static let maximum = 8

    let board: String
    let dryRun: Bool

    var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "board", value: board),
            URLQueryItem(name: "dry_run", value: dryRun ? "true" : "false"),
            URLQueryItem(name: "max", value: String(Self.maximum))
        ]
    }
}

struct KanbanDispatchResult: Decodable, Equatable, Sendable {
    let spawned: Int?
    let promoted: Int?
    let reclaimed: Int?
    let skippedUnassigned: Int?
    let skippedNonspawnable: Int?
    let autoBlocked: Int?
    let timedOut: Int?
    let crashed: Int?

    var hasKnownCategory: Bool {
        [
            spawned, promoted, reclaimed, skippedUnassigned,
            skippedNonspawnable, autoBlocked, timedOut, crashed
        ].contains { $0 != nil }
    }

    enum CodingKeys: String, CodingKey {
        case spawned, promoted, reclaimed, skippedUnassigned, skippedNonspawnable
        case autoBlocked, timedOut, crashed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        spawned = Self.count(container, key: .spawned)
        promoted = Self.count(container, key: .promoted)
        reclaimed = Self.count(container, key: .reclaimed)
        skippedUnassigned = Self.count(container, key: .skippedUnassigned)
        skippedNonspawnable = Self.count(container, key: .skippedNonspawnable)
        autoBlocked = Self.count(container, key: .autoBlocked)
        timedOut = Self.count(container, key: .timedOut)
        crashed = Self.count(container, key: .crashed)
    }

    private static func count(
        _ container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) -> Int? {
        guard let value = try? container.decodeIfPresent(JSONValue.self, forKey: key) else {
            return nil
        }
        switch value {
        case let .array(members):
            return members.count
        case let .number(number):
            guard number.isFinite else { return nil }
            return Int(exactly: number.rounded(.towardZero))
        case let .string(string):
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        case .bool, .object, .null:
            return nil
        }
    }
}

enum KanbanDispatchResponseError: Error, Equatable, Sendable {
    case missingResultCategories
}

struct KanbanConfiguration: Decodable, Equatable, Sendable {
    let columns: [String]?
    let assignees: [String]?
    let readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case columns, assignees, readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        columns = try? container.decodeIfPresent([String].self, forKey: .columns)
        assignees = (try? container.decodeIfPresent(
            [KanbanAssigneeValue].self,
            forKey: .assignees
        ))?.compactMap(\.name)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
    }

    private init(copying configuration: KanbanConfiguration, columns: [String]) {
        self.columns = columns
        assignees = configuration.assignees
        readOnly = configuration.readOnly
    }

    func adoptingColumns(of snapshot: KanbanBoardSnapshot) -> KanbanConfiguration {
        KanbanConfiguration(copying: self, columns: (snapshot.columns ?? []).compactMap(\.name))
    }
}

private struct KanbanAssigneeValue: Decodable {
    let name: String?

    enum CodingKeys: CodingKey { case name }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let value = try? container.decode(String.self) {
            name = value
            return
        }

        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = container?.decodeLossyStringIfPresent(forKey: .name)
    }
}

struct KanbanBoardsResponse: Decodable, Equatable, Sendable {
    let boards: [KanbanBoard]?
    let current: String?
    let readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case boards, current, readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        boards = try? container.decodeIfPresent([KanbanBoard].self, forKey: .boards)
        current = container.decodeLossyStringIfPresent(forKey: .current)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
    }
}

struct KanbanBoard: Decodable, Equatable, Sendable {
    let slug: String?
    let name: String?
    let description: String?
    let icon: String?
    let color: String?
    let total: Int?
    let readOnly: Bool?
    let defaultWorkspaceKind: String?

    enum CodingKeys: String, CodingKey {
        case slug, name, description, icon, color, total, readOnly, defaultWorkspaceKind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = container.decodeLossyStringIfPresent(forKey: .slug)
        name = container.decodeLossyStringIfPresent(forKey: .name)
        description = container.decodeLossyStringIfPresent(forKey: .description)
        icon = container.decodeLossyStringIfPresent(forKey: .icon)
        color = container.decodeLossyStringIfPresent(forKey: .color)
        total = container.decodeLossyIntIfPresent(forKey: .total)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
        defaultWorkspaceKind = container.decodeLossyStringIfPresent(forKey: .defaultWorkspaceKind)
    }
}

struct KanbanBoardSnapshot: Decodable, Equatable, Sendable {
    let columns: [KanbanColumn]?
    let tenants: [String]?
    let assignees: [String]?
    let changed: Bool?
    let latestEventID: Int?
    let readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case columns, tenants, assignees, changed, readOnly
        case latestEventID = "latestEventId"
    }

    init(
        columns: [KanbanColumn]?,
        tenants: [String]?,
        assignees: [String]?,
        changed: Bool?,
        latestEventID: Int?,
        readOnly: Bool?
    ) {
        self.columns = columns
        self.tenants = tenants
        self.assignees = assignees
        self.changed = changed
        self.latestEventID = latestEventID
        self.readOnly = readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        columns = try? container.decodeIfPresent([KanbanColumn].self, forKey: .columns)
        tenants = try? container.decodeIfPresent([String].self, forKey: .tenants)
        assignees = try? container.decodeIfPresent([String].self, forKey: .assignees)
        changed = container.decodeLossyBoolIfPresent(forKey: .changed)
        latestEventID = container.decodeLossyIntIfPresent(forKey: .latestEventID)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
    }
}

struct KanbanColumn: Decodable, Equatable, Sendable {
    let name: String?
    let cards: [KanbanCard]?

    enum CodingKeys: String, CodingKey {
        case name
        case cards = "tasks"
    }

    init(name: String?, cards: [KanbanCard]?) {
        self.name = name
        self.cards = cards
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.decodeLossyStringIfPresent(forKey: .name)
        cards = try? container.decodeIfPresent([KanbanCard].self, forKey: .cards)
    }
}

struct KanbanCard: Decodable, Equatable, Sendable {
    let cardID: String?
    let title: String?
    let status: KanbanStatus?
    let assignee: String?
    let body: String?
    let tenant: String?
    let priority: Int?
    let commentCount: Int?
    let linkCounts: KanbanLinkCounts?
    let age: KanbanCardAge?
    let createdAt: String?
    let workspaceKind: String?
    let workspacePath: String?
    let skills: [String]?
    let maxRuntimeSeconds: Int?
    let currentRunID: String?
    let claimLock: String?
    let claimExpires: String?
    let workerID: String?
    let modelOverride: String?
    let providerOverride: String?
    let reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case cardID = "id"
        case title, body, tenant, priority, commentCount, linkCounts, age
        case modelOverride, providerOverride, reasoningEffort
        case status
        case assignee
        case createdAt, workspaceKind, workspacePath, skills, maxRuntimeSeconds
        case currentRunID = "currentRunId"
        case claimLock, claimExpires
        case workerID = "workerPid"
        case startedAt, currentRunStartedAt
    }

    init(
        cardID: String?,
        title: String?,
        status: KanbanStatus?,
        assignee: String?,
        body: String?,
        tenant: String?,
        priority: Int?,
        commentCount: Int?,
        linkCounts: KanbanLinkCounts?,
        age: KanbanCardAge?,
        createdAt: String?,
        workspaceKind: String?,
        workspacePath: String?,
        skills: [String]?,
        maxRuntimeSeconds: Int?,
        currentRunID: String?,
        claimLock: String?,
        claimExpires: String?,
        workerID: String?,
        modelOverride: String? = nil,
        providerOverride: String? = nil,
        reasoningEffort: String? = nil
    ) {
        self.cardID = cardID
        self.title = title
        self.status = status
        self.assignee = assignee
        self.body = body
        self.tenant = tenant
        self.priority = priority
        self.commentCount = commentCount
        self.linkCounts = linkCounts
        self.age = age
        self.createdAt = createdAt
        self.workspaceKind = workspaceKind
        self.workspacePath = workspacePath
        self.skills = skills
        self.maxRuntimeSeconds = maxRuntimeSeconds
        self.currentRunID = currentRunID
        self.claimLock = claimLock
        self.claimExpires = claimExpires
        self.workerID = workerID
        self.modelOverride = modelOverride
        self.providerOverride = providerOverride
        self.reasoningEffort = reasoningEffort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cardID = container.decodeLossyStringIfPresent(forKey: .cardID)
        title = container.decodeLossyStringIfPresent(forKey: .title)
        status = container.decodeLossyStringIfPresent(forKey: .status).map(KanbanStatus.init(rawValue:))
        assignee = container.decodeLossyStringIfPresent(forKey: .assignee)
        body = container.decodeLossyStringIfPresent(forKey: .body)
        tenant = container.decodeLossyStringIfPresent(forKey: .tenant)
        priority = container.decodeLossyIntIfPresent(forKey: .priority)
        commentCount = container.decodeLossyIntIfPresent(forKey: .commentCount)
        linkCounts = try? container.decodeIfPresent(KanbanLinkCounts.self, forKey: .linkCounts)
        age = (try? container.decodeIfPresent(KanbanCardAge.self, forKey: .age))?
            .sinceCurrentRun(firstStart: container.decodeLossyDoubleIfPresent(forKey: .startedAt),
                             currentRunStart: container.decodeLossyDoubleIfPresent(forKey: .currentRunStartedAt))
        createdAt = container.decodeLossyStringIfPresent(forKey: .createdAt)
        workspaceKind = container.decodeLossyStringIfPresent(forKey: .workspaceKind)
        workspacePath = container.decodeLossyStringIfPresent(forKey: .workspacePath)
        skills = try? container.decodeIfPresent([String].self, forKey: .skills)
        maxRuntimeSeconds = container.decodeLossyIntIfPresent(forKey: .maxRuntimeSeconds)
        currentRunID = container.decodeLossyStringIfPresent(forKey: .currentRunID)
        claimLock = container.decodeLossyStringIfPresent(forKey: .claimLock)
        claimExpires = container.decodeLossyStringIfPresent(forKey: .claimExpires)
        workerID = container.decodeLossyStringIfPresent(forKey: .workerID)
        modelOverride = container.decodeLossyStringIfPresent(forKey: .modelOverride)
        providerOverride = container.decodeLossyStringIfPresent(forKey: .providerOverride)
        reasoningEffort = container.decodeLossyStringIfPresent(forKey: .reasoningEffort)
    }

    var ageSeconds: Double? {
        status?.rawValue == "running" ? age?.startedSeconds : age?.createdSeconds
    }

    var staleness: KanbanStaleness {
        guard let ageSeconds, let status else { return .none }
        switch status.rawValue {
        case "running":
            return ageSeconds >= 3_600 ? .critical : ageSeconds >= 600 ? .warning : .none
        case "ready":
            return ageSeconds >= 3_600 ? .warning : .none
        case "blocked":
            return ageSeconds >= 86_400 ? .critical : ageSeconds >= 3_600 ? .warning : .none
        default:
            return .none
        }
    }

    func replacingStatus(_ status: String) -> KanbanCard {
        KanbanCard(
            cardID: cardID,
            title: title,
            status: KanbanStatus(rawValue: status),
            assignee: assignee,
            body: body,
            tenant: tenant,
            priority: priority,
            commentCount: commentCount,
            linkCounts: linkCounts,
            age: age,
            createdAt: createdAt,
            workspaceKind: workspaceKind,
            workspacePath: workspacePath,
            skills: skills,
            maxRuntimeSeconds: maxRuntimeSeconds,
            currentRunID: status == "running" ? currentRunID : nil,
            claimLock: status == "running" ? claimLock : nil,
            claimExpires: status == "running" ? claimExpires : nil,
            workerID: status == "running" ? workerID : nil,
            modelOverride: modelOverride,
            providerOverride: providerOverride,
            reasoningEffort: reasoningEffort
        )
    }
}

struct KanbanCardAge: Decodable, Equatable, Sendable {
    let createdSeconds: Double?
    let startedSeconds: Double?

    enum CodingKeys: String, CodingKey {
        case createdSeconds = "createdAgeSeconds"
        case startedSeconds = "startedAgeSeconds"
    }

    func sinceCurrentRun(firstStart: Double?, currentRunStart: Double?) -> KanbanCardAge {
        guard let startedSeconds, let firstStart, let currentRunStart else { return self }
        return KanbanCardAge(createdSeconds: createdSeconds,
                             startedSeconds: max(0, startedSeconds - (currentRunStart - firstStart)))
    }
}

extension KanbanCardAge {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        createdSeconds = container.decodeLossyDoubleIfPresent(forKey: .createdSeconds)
        startedSeconds = container.decodeLossyDoubleIfPresent(forKey: .startedSeconds)
    }
}

struct KanbanCardDetailEnvelope: Decodable, Equatable, Sendable {
    let card: KanbanCard?
    let comments: [KanbanComment]?
    let events: [KanbanDetailEvent]?
    let links: KanbanDependencyLinks?
    let runs: [KanbanDispatchRun]?
    let readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case card = "task"
        case comments, events, links, runs, readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        card = try? container.decodeIfPresent(KanbanCard.self, forKey: .card)
        comments = try? container.decodeIfPresent([KanbanComment].self, forKey: .comments)
        events = try? container.decodeIfPresent([KanbanDetailEvent].self, forKey: .events)
        links = try? container.decodeIfPresent(KanbanDependencyLinks.self, forKey: .links)
        runs = try? container.decodeIfPresent([KanbanDispatchRun].self, forKey: .runs)
        readOnly = container.decodeLossyBoolIfPresent(forKey: .readOnly)
    }
}

struct KanbanCardMutationEnvelope: Decodable, Equatable, Sendable {
    let card: KanbanCard?
    let warning: String?

    enum CodingKeys: String, CodingKey {
        case card = "task"
        case warning
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        card = try? container.decodeIfPresent(KanbanCard.self, forKey: .card)
        warning = container.decodeLossyStringIfPresent(forKey: .warning)
    }
}

struct KanbanDependencyMutationEnvelope: Decodable, Equatable, Sendable {
    let ok: Bool?
    let prerequisiteID: String?
    let dependentID: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case prerequisiteID = "parentId"
        case dependentID = "childId"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = container.decodeLossyBoolIfPresent(forKey: .ok)
        prerequisiteID = container.decodeLossyStringIfPresent(forKey: .prerequisiteID)
        dependentID = container.decodeLossyStringIfPresent(forKey: .dependentID)
    }
}

enum KanbanDependencyMutationValidator {
    static func validate(
        _ envelope: KanbanDependencyMutationEnvelope,
        request: KanbanDependencyMutationRequest
    ) throws {
        guard envelope.ok == true,
              normalized(envelope.prerequisiteID) == normalized(request.prerequisiteID),
              normalized(envelope.dependentID) == normalized(request.dependentID) else {
            throw KanbanContractViolation.missingCardIdentity
        }
    }

    private static func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

enum KanbanCardMutationValidator {
    static func validate(_ envelope: KanbanCardMutationEnvelope, expectedCardID: String? = nil) throws -> KanbanCard {
        guard let card = envelope.card,
              let cardID = normalized(card.cardID),
              normalized(card.status?.rawValue) != nil else {
            throw KanbanContractViolation.missingCardIdentity
        }
        if let expectedCardID, cardID != normalized(expectedCardID) {
            throw KanbanContractViolation.missingCardIdentity
        }
        return card
    }

    private static func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

struct KanbanComment: Decodable, Equatable, Sendable {
    let commentID: String?
    let cardID: String?
    let author: String?
    let body: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case commentID = "id"
        case cardID = "taskId"
        case author, body, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        commentID = container.decodeLossyStringIfPresent(forKey: .commentID)
        cardID = container.decodeLossyStringIfPresent(forKey: .cardID)
        author = container.decodeLossyStringIfPresent(forKey: .author)
        body = container.decodeLossyStringIfPresent(forKey: .body)
        createdAt = container.decodeLossyStringIfPresent(forKey: .createdAt)
    }

    var presentationID: String {
        commentID ?? [cardID, author, createdAt, body].compactMap { $0 }.joined(separator: "|")
    }
}

struct KanbanDetailEvent: Decodable, Equatable, Sendable {
    let eventID: String?
    let cardID: String?
    let runID: String?
    let kind: String?
    let createdAt: String?
    let payload: KanbanDetailEventPayload?

    enum CodingKeys: String, CodingKey {
        case eventID = "id"
        case cardID = "taskId"
        case runID = "runId"
        case kind, createdAt, payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        eventID = container.decodeLossyStringIfPresent(forKey: .eventID)
        cardID = container.decodeLossyStringIfPresent(forKey: .cardID)
        runID = container.decodeLossyStringIfPresent(forKey: .runID)
        kind = container.decodeLossyStringIfPresent(forKey: .kind)
        createdAt = container.decodeLossyStringIfPresent(forKey: .createdAt)
        payload = try? container.decodeIfPresent(KanbanDetailEventPayload.self, forKey: .payload)
    }

    var presentationID: String {
        eventID ?? [cardID, runID, kind, createdAt].compactMap { $0 }.joined(separator: "|")
    }
}

struct KanbanDetailEventPayload: Decodable, Equatable, Sendable {
    let status: String?
    let reason: String?
    let summary: String?
    let fields: [String]?

    enum CodingKeys: String, CodingKey { case status, reason, summary, fields }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = container.decodeLossyStringIfPresent(forKey: .status)
        reason = container.decodeLossyStringIfPresent(forKey: .reason)
        summary = container.decodeLossyStringIfPresent(forKey: .summary)
        fields = try? container.decodeIfPresent([String].self, forKey: .fields)
    }
}

struct KanbanDependencyLinks: Decodable, Equatable, Sendable {
    let prerequisites: [String]?
    let dependents: [String]?

    enum CodingKeys: String, CodingKey {
        case prerequisites = "parents"
        case dependents = "children"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        prerequisites = try? container.decodeIfPresent([String].self, forKey: .prerequisites)
        dependents = try? container.decodeIfPresent([String].self, forKey: .dependents)
    }
}

struct KanbanDispatchRun: Decodable, Equatable, Sendable {
    let runID: String?
    let status: String?
    let outcome: String?
    let summary: String?
    let error: String?
    let startedAt: String?
    let finishedAt: String?
    let workerID: String?

    enum CodingKeys: String, CodingKey {
        case runID = "id"
        case status, outcome, summary, error, startedAt
        case finishedAt = "endedAt"
        case workerID = "workerPid"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runID = container.decodeLossyStringIfPresent(forKey: .runID)
        status = container.decodeLossyStringIfPresent(forKey: .status)
        outcome = container.decodeLossyStringIfPresent(forKey: .outcome)
        summary = container.decodeLossyStringIfPresent(forKey: .summary)
        error = container.decodeLossyStringIfPresent(forKey: .error)
        startedAt = container.decodeLossyStringIfPresent(forKey: .startedAt)
        finishedAt = container.decodeLossyStringIfPresent(forKey: .finishedAt)
        workerID = container.decodeLossyStringIfPresent(forKey: .workerID)
    }

    var presentationID: String {
        runID ?? [status, outcome, startedAt, finishedAt].compactMap { $0 }.joined(separator: "|")
    }

    var openRunID: Int? {
        finishedAt == nil ? runID.flatMap { Int($0) } : nil
    }

}

struct KanbanWorkerLog: Decodable, Equatable, Sendable {
    let cardID: String?
    let exists: Bool?
    let content: String?
    let truncated: Bool?

    enum CodingKeys: String, CodingKey {
        case cardID = "taskId"
        case exists, content, truncated
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cardID = container.decodeLossyStringIfPresent(forKey: .cardID)
        exists = container.decodeLossyBoolIfPresent(forKey: .exists)
        content = container.decodeLossyStringIfPresent(forKey: .content)
        truncated = container.decodeLossyBoolIfPresent(forKey: .truncated)
    }
}

struct KanbanWorkerStopResult: Decodable, Equatable, Sendable {
    let ok: Bool?

    enum CodingKeys: String, CodingKey { case ok }

    init(from decoder: Decoder) throws {
        ok = try decoder.container(keyedBy: CodingKeys.self).decodeLossyBoolIfPresent(forKey: .ok)
    }
}

struct KanbanAddCommentResponse: Decodable, Equatable, Sendable {
    let ok: Bool?

    enum CodingKeys: String, CodingKey { case ok }

    init(from decoder: Decoder) throws {
        ok = try decoder.container(keyedBy: CodingKeys.self).decodeLossyBoolIfPresent(forKey: .ok)
    }
}

enum KanbanCardDetailValidator {
    static func validate(_ envelope: KanbanCardDetailEnvelope, requestedCardID: String) throws {
        guard let cardID = normalized(envelope.card?.cardID), cardID == normalized(requestedCardID) else {
            throw KanbanContractViolation.missingCardIdentity
        }
        guard normalized(envelope.card?.status?.rawValue) != nil else {
            throw KanbanContractViolation.missingCardStatus
        }
    }

    private static func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

struct KanbanLinkCounts: Decodable, Equatable, Sendable {
    let parents: Int?
    let children: Int?

    enum CodingKeys: String, CodingKey { case parents, children }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parents = container.decodeLossyIntIfPresent(forKey: .parents)
        children = container.decodeLossyIntIfPresent(forKey: .children)
    }
}

struct KanbanStats: Decodable, Equatable, Sendable {
    let total: Int?
    let byStatus: [String: Int]?
    let byAssignee: [String: Int]?

    enum CodingKeys: String, CodingKey { case total, byStatus, byAssignee }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.decodeLossyIntIfPresent(forKey: .total)
        byStatus = try? container.decodeIfPresent([String: Int].self, forKey: .byStatus)
        byAssignee = try? container.decodeIfPresent([String: Int].self, forKey: .byAssignee)
    }
}

struct KanbanAssigneeHistory: Decodable, Equatable, Sendable {
    let assignees: [String]?

    enum CodingKeys: String, CodingKey { case assignees }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        assignees = (try? container.decodeIfPresent(
            [KanbanAssigneeValue].self,
            forKey: .assignees
        ))?.compactMap(\.name)
    }
}

enum KanbanStaleness: Equatable, Sendable {
    case none
    case warning
    case critical
}

struct KanbanStatus: Equatable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    var isSupported: Bool {
        ["triage", "todo", "scheduled", "blocked", "ready", "running", "review", "done", "archived"]
            .contains(rawValue.lowercased())
    }
}

struct KanbanCompatibilityReport: Equatable, Sendable {
    let board: KanbanBoard
    let warnings: [KanbanCompatibilityWarning]

    var isPartial: Bool { !warnings.isEmpty }
}

enum KanbanCompatibilityWarning: Equatable, Sendable {
    case readOnly
    case writeCapabilityUnavailable
    case unsupportedStatus(String)
}

enum KanbanContractViolation: Error, Equatable, LocalizedError, Sendable {
    case missingConfigurationColumns
    case missingCurrentBoard
    case missingBoardIdentity
    case missingBoardSnapshot
    case missingColumnStatus
    case missingCardIdentity
    case missingCardStatus

    var errorDescription: String? {
        String(localized: "This server's Kanban response is incompatible with Hermex.")
    }
}

enum KanbanCapabilityError: Error, Equatable, Sendable {
    case kanbanUnavailable
}

struct KanbanWriteRefusal: Error, Equatable, LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { message }

    static func message(for error: Error) -> String? {
        (error as? KanbanWriteRefusal)?.message
    }
}

extension KanbanBackend {
    var createStatuses: [String] {
        self == .hermes ? ["triage", "ready"] : ["triage", "todo", "ready"]
    }

    var unofferedStatuses: Set<String> {
        self == .hermes ? ["running", "todo"] : ["running"]
    }

    func offersBlock(from status: String?) -> Bool {
        switch self {
        case .webui: status != "blocked" && status != "archived"
        case .hermes: status == "ready" || status == "running"
        }
    }

    func offersComplete(from status: String?) -> Bool {
        switch self {
        case .webui: status != "done" && status != "archived"
        case .hermes: ["ready", "running", "blocked", "review"].contains(status)
        }
    }

    func completionNeedsResult(from status: String?) -> Bool {
        self == .hermes && status != "review"
    }

    func accepts(_ landed: String?, requested: String, from previous: String?) -> Bool {
        guard let landed else { return false }
        if landed == requested { return true }
        guard self == .hermes, landed != previous else { return false }
        switch requested {
        case "blocked": return landed == "triage"
        case "ready": return landed == "todo" || landed == "review"
        default: return false
        }
    }

    func restoreStatus(after previous: String) -> String? {
        guard self == .hermes else { return previous }
        switch previous {
        case "triage": return "triage"
        case "done": return nil
        default: return "ready"
        }
    }
}

enum KanbanResponseError: Error, Equatable, LocalizedError, Sendable {
    case nonJSONContentType

    var errorDescription: String? {
        String(localized: "This server's Kanban response is incompatible with Hermex.")
    }
}

enum KanbanCompatibilityValidator {
    static func validate(
        configuration: KanbanConfiguration,
        boardsResponse: KanbanBoardsResponse,
        snapshot: KanbanBoardSnapshot,
        backend: KanbanBackend = .webui
    ) throws -> KanbanCompatibilityReport {
        let currentBoardSlug = try nonEmpty(boardsResponse.current, missing: .missingCurrentBoard)
        return try validate(
            configuration: configuration,
            boardsResponse: boardsResponse,
            boardSlug: currentBoardSlug,
            snapshot: snapshot,
            backend: backend
        )
    }

    static func validate(
        configuration: KanbanConfiguration,
        boardsResponse: KanbanBoardsResponse,
        boardSlug: String,
        snapshot: KanbanBoardSnapshot,
        backend: KanbanBackend = .webui
    ) throws -> KanbanCompatibilityReport {
        let configuredStatuses = try nonEmptyValues(
            backend == .hermes ? snapshot.columns?.compactMap(\.name) : configuration.columns,
            missing: backend == .hermes ? .missingBoardSnapshot : .missingConfigurationColumns
        )
        let selectedBoardSlug = try nonEmpty(boardSlug, missing: .missingBoardIdentity)
        let boards = boardsResponse.boards ?? []
        guard let board = boards.first(where: { normalized($0.slug) == selectedBoardSlug }) else {
            throw KanbanContractViolation.missingBoardIdentity
        }
        guard backend == .hermes || snapshot.changed == true,
              let columns = snapshot.columns, !columns.isEmpty else {
            throw KanbanContractViolation.missingBoardSnapshot
        }

        var warnings: [KanbanCompatibilityWarning] = []
        if configuration.readOnly == true || boardsResponse.readOnly == true || snapshot.readOnly == true {
            warnings.append(.readOnly)
        }
        if configuration.readOnly == nil || boardsResponse.readOnly == nil || snapshot.readOnly == nil {
            warnings.append(.writeCapabilityUnavailable)
        }

        for column in columns {
            let status = try nonEmpty(column.name, missing: .missingColumnStatus)
            for card in column.cards ?? [] {
                _ = try nonEmpty(card.cardID, missing: .missingCardIdentity)
                let cardStatus = try nonEmpty(card.status?.rawValue, missing: .missingCardStatus)
                if !configuredStatuses.contains(cardStatus), !warnings.contains(.unsupportedStatus(cardStatus)) {
                    warnings.append(.unsupportedStatus(cardStatus))
                }
            }
            if !configuredStatuses.contains(status), !warnings.contains(.unsupportedStatus(status)) {
                warnings.append(.unsupportedStatus(status))
            }
        }

        return KanbanCompatibilityReport(board: board, warnings: warnings)
    }

    private static func nonEmptyValues(
        _ values: [String]?,
        missing: KanbanContractViolation
    ) throws -> Set<String> {
        let normalizedValues = Set((values ?? []).compactMap(normalized))
        guard !normalizedValues.isEmpty else { throw missing }
        return normalizedValues
    }

    private static func nonEmpty(_ value: String?, missing: KanbanContractViolation) throws -> String {
        guard let normalized = normalized(value) else { throw missing }
        return normalized
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
