import Foundation
import Observation

struct HermesDelegatedWorker: Identifiable, Equatable, Sendable {
    struct Identity: Equatable, Hashable, Sendable {
        let subagentID: String
        let startedAt: Double?
        let delegationID: String?
    }

    let subagentID: String
    let parentID: String?
    let depth: Int
    let goal: String
    let delegationID: String?
    let model: String?
    let startedAt: Double?
    let status: String
    let toolCount: Int?
    let lastTool: String?

    var id: Identity { identity }
    var identity: Identity { Identity(subagentID: subagentID, startedAt: startedAt, delegationID: delegationID) }

    var canInterrupt: Bool { startedAt != nil }

    init?(_ value: BotJSON) {
        guard let subagentID = value["subagent_id"].text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !subagentID.isEmpty else { return nil }
        self.subagentID = subagentID
        parentID = value["parent_id"].text.flatMap { $0.isEmpty ? nil : $0 }
        depth = max(0, value["depth"].integer ?? 0)
        let rawGoal = value["goal"].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        goal = rawGoal.isEmpty ? String(localized: "Delegated worker") : rawGoal
        delegationID = value["delegation_id"].text.flatMap { $0.isEmpty ? nil : $0 }
        model = value["model"].text.flatMap { $0.isEmpty ? nil : $0 }
        startedAt = value["started_at"].number
        let rawStatus = value["status"].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        status = rawStatus.isEmpty ? String(localized: "Working") : rawStatus
        toolCount = value["tool_count"].integer.flatMap { $0 >= 0 ? $0 : nil }
        lastTool = value["last_tool"].text.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct HermesDelegatedTail: Equatable, Sendable {
    let worker: HermesDelegatedWorker.Identity
    let available: Bool
    let text: String
    let truncated: Bool
}

struct HermesDelegationCompletion: Identifiable, Equatable, Sendable {
    static let displayKind = "async_delegation_complete"
    static let maximumDisplayCount = 999

    let id: String
    let report: String
    let delegationID: String?
    let taskCount: Int
    let completedCount: Int
    let failedCount: Int
    let durationSeconds: Double?

    init?(_ message: ChatMessage) {
        guard message.displayKind == Self.displayKind else { return nil }
        let metadata = message.displayMetadata ?? [:]
        id = message.id
        report = message.content ?? ""
        delegationID = metadata["delegation_id"]?.text?.nonEmpty

        let tasks = Self.boundedCount(metadata["task_count"], fallback: 1)
        let failed = min(tasks, Self.boundedCount(metadata["failed_count"], fallback: 0))
        taskCount = tasks
        failedCount = failed
        completedCount = min(max(0, tasks - failed), Self.boundedCount(
            metadata["completed_count"], fallback: max(0, tasks - failed)
        ))

        if let duration = Self.number(metadata["duration_seconds"]), duration.isFinite, duration >= 0 {
            durationSeconds = duration
        } else {
            durationSeconds = nil
        }
    }

    var hasFailures: Bool { failedCount > 0 }

    private static func boundedCount(_ value: JSONValue?, fallback: Int) -> Int {
        guard let number = number(value), number.isFinite,
              number.rounded(.towardZero) == number else { return fallback }
        guard number > 0 else { return 0 }
        guard number < Double(maximumDisplayCount) else { return maximumDisplayCount }
        return Int(number)
    }

    private static func number(_ value: JSONValue?) -> Double? {
        guard case .number(let number) = value else { return nil }
        return number
    }
}

@MainActor @Observable final class HermesDelegatedWork {
    enum Availability: Equatable { case unknown, supported, unsupported }

    struct Context: Equatable, Sendable {
        let connectionID: UUID
        let runtime: String
        let generation: Int
    }

    struct InterruptAction: Identifiable, Equatable, Sendable {
        let id = UUID()
        let context: Context
        let worker: HermesDelegatedWorker.Identity
    }

    struct SteerAction: Identifiable, Equatable, Sendable {
        let id = UUID()
        let context: Context
        let worker: HermesDelegatedWorker.Identity
    }

    static let maximumWorkers = 64
    static let maximumTailBytes = 16 * 1024

    private(set) var attachSerial = 0
    private(set) var availability = Availability.unknown
    private(set) var workers: [HermesDelegatedWorker] = []
    private(set) var omittedWorkerCount = 0
    private(set) var activeCount = 0
    private(set) var isRefreshing = false
    private(set) var loadingTail: HermesDelegatedWorker.Identity?
    private(set) var tail: HermesDelegatedTail?
    private(set) var interruptingWorker: HermesDelegatedWorker.Identity?
    private(set) var interruptedWorker: HermesDelegatedWorker.Identity?
    private(set) var steeringWorker: HermesDelegatedWorker.Identity?
    private(set) var steeredWorker: HermesDelegatedWorker.Identity?
    private(set) var errorMessage: String?

    @ObservationIgnored private let wire: any BotTransport
    @ObservationIgnored var onWorkersChanged: (() -> Void)?
    @ObservationIgnored private var context: Context?
    @ObservationIgnored private var listRequestID = UUID()
    @ObservationIgnored private var tailRequestID = UUID()
    @ObservationIgnored private var eventRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var eventRefreshPending = false

    init(wire: any BotTransport) {
        self.wire = wire
    }

    func connect(_ next: Context) async {
        disconnect()
        context = next
        await refresh()
    }

    func disconnect() {
        context = nil
        attachSerial += 1
        listRequestID = UUID()
        tailRequestID = UUID()
        eventRefreshTask?.cancel()
        eventRefreshTask = nil
        eventRefreshPending = false
        availability = .unknown
        workers = []
        omittedWorkerCount = 0
        countWorkers()
        isRefreshing = false
        loadingTail = nil
        tail = nil
        interruptingWorker = nil
        interruptedWorker = nil
        steeringWorker = nil
        steeredWorker = nil
        errorMessage = nil
    }

    func refresh() async {
        guard let owner = context else { return }
        let requestID = UUID()
        listRequestID = requestID
        isRefreshing = true
        do {
            let next = try await fetchWorkers(owner)
            guard finishRefresh(requestID, for: owner) else { return }
            install(next)
            availability = .supported
            errorMessage = nil
        } catch {
            guard finishRefresh(requestID, for: owner) else { return }
            if Self.isUnsupported(error) {
                availability = .unsupported
                workers = []
                omittedWorkerCount = 0
                countWorkers()
                tail = nil
                errorMessage = nil
            } else if error as? BotFailure != .stale {
                errorMessage = Self.message(for: error)
            }
        }
    }

    func noteSubagentEvent() {
        guard context != nil else { return }
        eventRefreshPending = true
        guard eventRefreshTask == nil else { return }
        eventRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self else { return }
            while self.eventRefreshPending, !Task.isCancelled {
                self.eventRefreshPending = false
                await self.refresh()
                if self.eventRefreshPending {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
            }
            if !Task.isCancelled { self.eventRefreshTask = nil }
        }
    }

    func loadTail(for worker: HermesDelegatedWorker) async {
        guard let owner = context, current(worker.identity) != nil else { return }
        let requestID = UUID()
        tailRequestID = requestID
        loadingTail = worker.identity
        tail = nil
        errorMessage = nil
        do {
            let reply = try await wire.call(.subagentTail(sessionID: owner.runtime, subagentID: worker.subagentID)) { [weak self] in
                guard let self, self.owns(owner), self.current(worker.identity) != nil else { throw BotFailure.stale }
            }
            guard owns(owner), tailRequestID == requestID, current(worker.identity) != nil else { return }
            guard reply["subagent_id"].text == worker.subagentID,
                  let available = reply["available"].flag,
                  let text = reply["text"].text,
                  let hostTruncated = reply["truncated"].flag else { throw BotFailure.unsupported }
            let bounded = Self.boundedTail(text)
            tail = HermesDelegatedTail(worker: worker.identity, available: available,
                                    text: available ? bounded.text : "",
                                    truncated: available && (hostTruncated || bounded.wasTruncated))
            loadingTail = nil
        } catch {
            guard owns(owner), tailRequestID == requestID, !Task.isCancelled else { return }
            loadingTail = nil
            if error as? BotFailure != .stale { errorMessage = Self.message(for: error) }
        }
    }

    func hideTail() {
        tailRequestID = UUID()
        loadingTail = nil
        tail = nil
    }

    func prepareInterrupt(_ worker: HermesDelegatedWorker) -> InterruptAction? {
        guard let context, worker.canInterrupt, interruptingWorker == nil,
              current(worker.identity) != nil else { return nil }
        return InterruptAction(context: context, worker: worker.identity)
    }

    func interrupt(_ action: InterruptAction) async {
        guard owns(action.context), current(action.worker) != nil, interruptingWorker == nil else { return }
        interruptingWorker = action.worker
        interruptedWorker = nil
        errorMessage = nil
        do {
            let fresh = try await fetchWorkers(action.context)
            guard owns(action.context) else { throw BotFailure.stale }
            install(fresh)
            guard current(action.worker) != nil else {
                interruptingWorker = nil
                errorMessage = String(localized: "This worker is no longer active.")
                return
            }
            let reply = try await wire.call(.subagentInterrupt(sessionID: action.context.runtime,
                                                               subagentID: action.worker.subagentID)) { [weak self] in
                guard let self, self.owns(action.context),
                      self.interruptingWorker == action.worker,
                      self.current(action.worker) != nil else { throw BotFailure.stale }
            }
            guard owns(action.context), interruptingWorker == action.worker else { return }
            guard reply["subagent_id"].text == action.worker.subagentID,
                  let found = reply["found"].flag else { throw BotFailure.unsupported }
            interruptingWorker = nil
            if found {
                interruptedWorker = action.worker
            } else {
                await refresh()
                guard owns(action.context) else { return }
                errorMessage = String(localized: "This worker is no longer active.")
            }
        } catch {
            guard owns(action.context), interruptingWorker == action.worker, !Task.isCancelled else { return }
            interruptingWorker = nil
            if error as? BotFailure != .stale { errorMessage = Self.message(for: error) }
        }
    }

    func prepareSteer(_ worker: HermesDelegatedWorker) -> SteerAction? {
        guard let context, worker.canInterrupt, steeringWorker == nil, interruptingWorker == nil,
              interruptedWorker != worker.identity, current(worker.identity) != nil else { return nil }
        return SteerAction(context: context, worker: worker.identity)
    }

    @discardableResult
    func steer(_ action: SteerAction, text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = action.worker
        guard owns(action.context), !text.isEmpty, steeringWorker == nil else { return false }
        guard current(identity) != nil else {
            errorMessage = String(localized: "This worker is no longer active.")
            return false
        }
        steeringWorker = identity
        steeredWorker = nil
        errorMessage = nil
        do {
            let reply = try await wire.call(.subagentSteer(sessionID: action.context.runtime, subagentID: identity.subagentID,
                                                           text: text)) { [weak self] in
                guard let self, self.owns(action.context), self.steeringWorker == identity,
                      self.current(identity) != nil else { throw BotFailure.stale }
            }
            guard owns(action.context), steeringWorker == identity else { return false }
            steeringWorker = nil
            switch reply["subagent_id"].text == identity.subagentID ? reply["status"].text : nil {
            case "queued":
                steeredWorker = identity
                return true
            case "rejected":
                errorMessage = String(localized: "This worker is no longer taking steering.")
                return false
            default:
                errorMessage = Self.message(for: BotFailure.transport)
                return false
            }
        } catch {
            guard owns(action.context), steeringWorker == identity, !Task.isCancelled else { return false }
            steeringWorker = nil
            if error as? BotFailure != .stale { errorMessage = Self.message(for: error) }
            return false
        }
    }

    private func fetchWorkers(_ owner: Context) async throws -> [HermesDelegatedWorker] {
        guard owns(owner) else { throw BotFailure.stale }
        let reply = try await wire.call(.subagentList(sessionID: owner.runtime)) { [weak self] in
            guard let self, self.owns(owner) else { throw BotFailure.stale }
        }
        guard owns(owner), let rows = reply["subagents"].list else { throw BotFailure.unsupported }
        return rows.compactMap(HermesDelegatedWorker.init)
    }

    private func install(_ received: [HermesDelegatedWorker]) {
        let bounded = Array(received.prefix(Self.maximumWorkers))
        workers = Self.hierarchyOrder(bounded)
        omittedWorkerCount = max(0, received.count - bounded.count)
        countWorkers()
        onWorkersChanged?()
        if let tail, current(tail.worker) == nil { self.tail = nil }
        if let loadingTail, current(loadingTail) == nil { self.loadingTail = nil }
        if let interruptedWorker, current(interruptedWorker) == nil { self.interruptedWorker = nil }
        if let steeringWorker, current(steeringWorker) == nil { self.steeringWorker = nil }
        if let steeredWorker, current(steeredWorker) == nil { self.steeredWorker = nil }
    }

    private func countWorkers() {
        let count = workers.count + omittedWorkerCount
        if count != activeCount { activeCount = count }
    }

    private func current(_ identity: HermesDelegatedWorker.Identity) -> HermesDelegatedWorker? {
        workers.first { $0.identity == identity }
    }

    private func owns(_ owner: Context) -> Bool {
        context == owner && !Task.isCancelled
    }

    private func finishRefresh(_ requestID: UUID, for owner: Context) -> Bool {
        guard context == owner, listRequestID == requestID else { return false }
        isRefreshing = false
        return !Task.isCancelled
    }

    private static func hierarchyOrder(_ workers: [HermesDelegatedWorker]) -> [HermesDelegatedWorker] {
        let ids = Set(workers.map(\.subagentID))
        let roots = workers.filter { $0.parentID == nil || !ids.contains($0.parentID ?? "") }
        var result: [HermesDelegatedWorker] = []
        var visited = Set<HermesDelegatedWorker.Identity>()
        func append(_ worker: HermesDelegatedWorker) {
            guard visited.insert(worker.identity).inserted else { return }
            result.append(worker)
            for child in workers where child.parentID == worker.subagentID { append(child) }
        }
        for root in roots { append(root) }
        for worker in workers { append(worker) }
        return result
    }

    private static func boundedTail(_ text: String) -> (text: String, wasTruncated: Bool) {
        let bytes = Data(text.utf8)
        guard bytes.count > maximumTailBytes else { return (text, false) }
        return (String(decoding: bytes.suffix(maximumTailBytes), as: UTF8.self), true)
    }

    fileprivate static func isUnsupported(_ error: Error) -> Bool {
        error as? BotFailure == .unsupported || error as? BotFailure == .rejected(-32601)
    }

    private static func message(for error: Error) -> String {
        if error as? BotFailure == .rejected(4001) {
            return String(localized: "This Hermes connection no longer owns these workers. Reconnect to inspect them.")
        }
        if isUnsupported(error) {
            return String(localized: "This Hermes host does not support delegated-work inspection.")
        }
        if error as? BotFailure == .transport {
            return String(localized: "The result is unknown. Reconnect and refresh before acting again.")
        }
        return (error as? LocalizedError)?.errorDescription
            ?? String(localized: "Delegated work could not be refreshed.")
    }
}

struct HermesWorkerCheckout: Identifiable, Hashable, Sendable {
    let path: String
    let branch: String?
    let workers: [String]

    var id: Data { Data(path.utf8) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.branch.map { Data($0.utf8) } == rhs.branch.map { Data($0.utf8) } && lhs.workers == rhs.workers
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static func list(_ rows: [BotJSON], folder: String?) -> [Self] {
        var paths: [String] = []
        var branches: [Data: String] = [:]
        var workers: [Data: [String]] = [:]
        for row in rows {
            guard let path = row["path"].text, !path.isEmpty else { continue }
            let id = Data(path.utf8)
            if workers[id] == nil {
                paths.append(path)
                workers[id] = []
            }
            branches[id] = row["branch"].text.flatMap { $0.isEmpty ? nil : $0 }
            let unnamed = row["subagent_id"].text?.nonEmpty.map { _ in String(localized: "Delegated worker") }
            if let worker = row["goal"].text?.nonEmpty ?? unnamed, workers[id]?.contains(worker) != true {
                workers[id, default: []].append(worker)
            }
        }
        let own = folder.flatMap { folder in
            let ancestors = paths.filter { HermesGitClient.contains(folder, in: $0) }
            let matches = ancestors.isEmpty
                ? paths.filter { HermesGitClient.rowPath(folder + "/file", folder: folder, root: $0) != nil } : ancestors
            return matches.max { $0.count < $1.count }.map { Data($0.utf8) }
        }
        let checkouts = paths.map { path in
            let id = Data(path.utf8)
            return Self(path: path, branch: branches[id], workers: workers[id] ?? [])
        }
        guard checkouts.contains(where: { $0.id != own }) else { return [] }
        return checkouts.filter { !$0.workers.isEmpty } + checkouts.filter { $0.workers.isEmpty && $0.id != own }
    }
}

@MainActor @Observable final class HermesWorkerCheckouts {
    private(set) var checkouts: [HermesWorkerCheckout] = []
    private(set) var replacements = 0

    @ObservationIgnored private let wire: any BotTransport
    @ObservationIgnored private var rows: [BotJSON] = []
    @ObservationIgnored private var folder: String?
    @ObservationIgnored private var context: HermesDelegatedWork.Context?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var workers: Set<HermesDelegatedWorker.Identity>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(wire: any BotTransport) {
        self.wire = wire
    }

    func connect(_ next: HermesDelegatedWork.Context) async {
        disconnect()
        context = next
        await refresh()
    }

    func disconnect() {
        context = nil
        requestID = UUID()
        workers = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    func forgetChat() {
        disconnect()
        replacements += 1
        install([])
    }

    func setFolder(_ next: String?) {
        folder = next
        install(rows)
    }

    func workersDidChange(_ current: [HermesDelegatedWorker]) {
        let next = Set(current.map(\.identity))
        defer { workers = next }
        guard let workers, workers != next else { return }
        refreshSoon()
    }

    func refreshSoon() {
        guard context != nil else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in await self?.refresh() }
    }

    func refresh() async {
        guard let owner = context, !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        do {
            let reply = try await wire.call(.sessionWorktrees(sessionID: owner.runtime)) { [weak self] in
                guard let self, self.context == owner else { throw BotFailure.stale }
            }
            guard context == owner, requestID == request, let rows = reply["worktrees"].list else { return }
            install(rows)
        } catch {
            guard context == owner, requestID == request, HermesDelegatedWork.isUnsupported(error) else { return }
            install([])
        }
    }

    private func install(_ received: [BotJSON]) {
        rows = received
        let next = HermesWorkerCheckout.list(received, folder: folder)
        if next != checkouts { checkouts = next }
    }
}

@MainActor @Observable final class HermesCheckoutReview {
    struct Contents {
        let reader: HermesCheckoutReader
        let status: GitStatus
        let branch: GitBranchReview?
    }

    enum Phase {
        case loading
        case failed(String)
        case ready(Contents)
    }

    private(set) var phase = Phase.loading
    private(set) var revision = 0
    private(set) var pullRequest: GitPullRequest?
    var scope = GitReviewScope.uncommitted

    @ObservationIgnored private let git: HermesGitClient?
    @ObservationIgnored private var pinnedHead: HermesCheckoutHead?
    @ObservationIgnored private var read = 0

    init(git: HermesGitClient?, listedBranch: String?) {
        self.git = git
        pinnedHead = listedBranch.map { .branch($0) }
    }

    var head: HermesCheckoutHead? {
        if case .ready(let contents) = phase { contents.reader.head } else { nil }
    }

    func load() async {
        read += 1
        let current = read
        do {
            guard let git else { throw HermesGitUnavailable() }
            let reader = try await HermesCheckoutReader(git: git)
            guard current == read, !Task.isCancelled else { return }
            if pinnedHead == nil, case .detached = reader.head { pinnedHead = reader.head }
            guard reader.head == pinnedHead else { throw HermesCheckoutFailure.branchChanged }
            let changes = try await reader.changes()
            guard let status = changes.status, status.isGit == true else { throw HermesGitUnavailable() }
            guard current == read, !Task.isCancelled else { return }
            if revision == 0, status.trackedFiles.isEmpty, changes.branch?.files.isEmpty == false { scope = .branch }
            reader.onFailure = { [weak self, weak reader] failure in
                guard let self, case .ready(let shown) = self.phase, shown.reader === reader else { return }
                self.fail(failure)
            }
            phase = .ready(Contents(reader: reader, status: status, branch: changes.branch))
        } catch {
            guard current == read, !Task.isCancelled else { return }
            fail(error)
        }
        revision += 1
    }

    private func fail(_ error: Error) {
        pullRequest = nil
        phase = .failed(error.localizedDescription)
    }

    func loadPullRequest() async {
        guard case .ready(let contents) = phase else { return }
        let started = revision
        let found = try? await contents.reader.pullRequest()
        guard started == revision, case .ready = phase, !Task.isCancelled else { return }
        pullRequest = found
    }
}
