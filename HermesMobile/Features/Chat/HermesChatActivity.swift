import Foundation
import Observation

struct HermesPlan: Equatable {
    struct Item: Identifiable, Equatable {
        let id: String
        let content: String
        let status: String
        var isDone: Bool { status == "completed" || status == "cancelled" }
    }

    static let itemLimit = 50

    let items: [Item]
    let revision: Int

    init?(_ json: BotJSON) {
        guard let rows = json["todos"].list else { return nil }
        let items: [Item] = rows.prefix(Self.itemLimit).enumerated().compactMap { index, row in
            guard let content = row["content"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty else { return nil }
            let id = row["id"].text.flatMap { $0.isEmpty ? nil : $0 } ?? "plan-\(index)"
            return Item(id: id, content: content, status: row["status"].text ?? "pending")
        }
        guard !items.isEmpty else { return nil }
        self.items = items
        revision = max(0, json["revision"].integer ?? 0)
    }

    var completedCount: Int { items.filter(\.isDone).count }
    var current: Item? { items.first { $0.status == "in_progress" } ?? items.first { !$0.isDone } }
    var isFinished: Bool { items.allSatisfy(\.isDone) }

    var progress: String {
        let count = String(localized: "\(completedCount) of \(items.count)")
        guard let current else { return count }
        return "\(count) · \(current.content)"
    }

    var copyText: String {
        items.map { item in
            let marker = switch item.status {
            case "completed": "[x]"
            case "cancelled": "[-]"
            case "in_progress": "[~]"
            default: "[ ]"
            }
            return "\(marker) \(item.content)"
        }.joined(separator: "\n")
    }
}

struct HermesPlanState: Equatable {
    private(set) var plan: HermesPlan?
    private(set) var revision: Int?

    mutating func apply(_ json: BotJSON) -> Bool {
        guard let todos = json["todos"].list else { return false }
        let next = max(0, json["revision"].integer ?? 0)
        guard next >= (revision ?? 0) else { return false }
        let plan: HermesPlan?
        if todos.isEmpty {
            guard next >= 1 else { return false }
            plan = nil
        } else {
            guard let parsed = HermesPlan(json) else { return false }
            plan = parsed
        }
        guard plan != self.plan || next != revision else { return false }
        self.plan = plan
        revision = next
        return true
    }
}

@MainActor @Observable final class HermesChatActivity {
    struct SettledPlan: Equatable {
        let plan: HermesPlan
        let rowID: Int?
        let followsLastPrompt: Bool

        func afterRenderID(in rows: [TranscriptMessage]) -> String? {
            if let rowID, let row = rows.last(where: { $0.message.rowID == rowID }) { return row.renderID }
            guard followsLastPrompt, let prompt = rows.last(where: { $0.message.role == "user" && !$0.message.isSteerMessage }),
                  rowID == nil || prompt.message.rowID == nil else { return nil }
            return prompt.renderID
        }
    }

    struct RetryTarget: Equatable {
        let rowID: Int
        let text: String
        let showsPrompt: Bool
    }

    private struct PlanTurn: Equatable {
        let turn: Int
        var rowID: Int?
        let showsPrompt: Bool
    }

    let delegatedWork: HermesDelegatedWork
    let checkouts: HermesWorkerCheckouts
    let processes: HermesBackgroundProcesses

    init(wire: any BotTransport) {
        delegatedWork = HermesDelegatedWork(wire: wire)
        checkouts = HermesWorkerCheckouts(wire: wire)
        processes = HermesBackgroundProcesses(wire: wire)
    }

    private var planState = HermesPlanState()
    private var planTurn: PlanTurn?
    private var planRuntimeIsNew = false
    private(set) var turn = 0
    private var isTurnRunning = false
    private var turnShowsPrompt = false
    private var turnPromptRowID: Int?

    private(set) var failure: HermesTurnOutcome?
    private(set) var notice: HermesTurnOutcome?
    private var failedPrompt: String?
    private var failedPromptRowID: Int?
    private var failedTurnStartedAt: Double?
    private var uncuttableRowID: Int?

    var plan: HermesPlan? { planState.plan }

    var pinnedPlan: HermesPlan? {
        guard isTurnRunning, let plan = planState.plan, planTurn?.turn == turn, !plan.isFinished else { return nil }
        return plan
    }

    var settledPlan: SettledPlan? {
        guard pinnedPlan == nil, let plan = planState.plan, let planTurn else { return nil }
        let followsLastPrompt = planTurn.turn == turn && planTurn.showsPrompt
        guard followsLastPrompt || planTurn.rowID != nil else { return nil }
        return SettledPlan(plan: plan, rowID: planTurn.rowID, followsLastPrompt: followsLastPrompt)
    }

    var retryTarget: RetryTarget? {
        guard failure?.offersRetry == true, let text = failedPrompt, let rowID = failedPromptRowID,
              rowID != uncuttableRowID else { return nil }
        return RetryTarget(rowID: rowID, text: text, showsPrompt: turnShowsPrompt && (turnPromptRowID ?? rowID) == rowID)
    }

    func turnDidStart(showsPrompt: Bool) {
        turn += 1
        isTurnRunning = true
        turnShowsPrompt = showsPrompt
        turnPromptRowID = nil
        failure = nil; notice = nil
        failedPrompt = nil; failedPromptRowID = nil; failedTurnStartedAt = nil
    }

    func turnDidEnd() {
        isTurnRunning = false
        processes.requestRefresh()
    }

    func receivePlan(_ json: BotJSON) {
        guard applyRevision(json) || json["revision"].integer.map({ max(0, $0) }) == planState.revision else { return }
        placePlan(inTurn: true)
    }

    private func applyRevision(_ json: BotJSON) -> Bool {
        var next = planState
        guard next.apply(json) else { return false }
        planState = next
        return true
    }

    private func placePlan(inTurn: Bool, promptRowID: Int? = nil) {
        if planState.plan == nil || !inTurn {
            if planTurn != nil { planTurn = nil }
        } else if planTurn?.turn != turn {
            planTurn = PlanTurn(turn: turn, rowID: promptRowID, showsPrompt: turnShowsPrompt)
        } else if let promptRowID, planTurn?.rowID != promptRowID {
            planTurn?.rowID = promptRowID
        }
    }

    func turnDidComplete(_ payload: BotJSON) {
        turnPromptRowID = payload["persisted_turn"]["user_row_id"].integer
        if let promptRowID = turnPromptRowID, planTurn?.turn == turn {
            planTurn?.rowID = promptRowID
        }
        let next = payload["status"].text == "error" ? HermesTurnOutcome(inflight: payload) : nil
        if next != failure { failure = next }
        failedPrompt = nil; failedPromptRowID = nil; failedTurnStartedAt = nil
        notice = HermesTurnOutcome(complete: payload)
    }

    func unseenTurnDidComplete() {
        turn += 1
        turnShowsPrompt = false
        turnPromptRowID = nil
        if failure != nil { failure = nil }
        if notice != nil { notice = nil }
        failedPrompt = nil; failedPromptRowID = nil; failedTurnStartedAt = nil
    }

    func readSnapshot(_ snapshot: BotJSON, promptRowID: Int?, followsTurn: Bool, followedPromptRowID: Int? = nil) {
        let inflight = snapshot["inflight"]
        let next = HermesTurnOutcome(inflight: inflight)
        if next != failure { failure = next }
        let startedAt = next == nil ? nil : inflight["started_at"].number
        failedPrompt = next == nil ? nil : inflight["user"].text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        failedPromptRowID = next == nil ? nil
            : promptRowID ?? (startedAt != nil && startedAt == failedTurnStartedAt ? failedPromptRowID : nil)
        failedTurnStartedAt = startedAt
        if applyRevision(snapshot["todo_state"]) {
            placePlan(inTurn: followsTurn && !planRuntimeIsNew, promptRowID: followedPromptRowID)
        } else if followsTurn, !planRuntimeIsNew, planTurn?.turn == turn {
            placePlan(inTurn: true, promptRowID: followedPromptRowID)
        }
        planRuntimeIsNew = false
    }

    func newestTurnWasUndone() {
        if planTurn?.turn == turn { planTurn = nil }
    }

    func dropPlan() {
        planState = HermesPlanState()
        planTurn = nil
        planRuntimeIsNew = true
    }

    func dropNotice() {
        if notice != nil { notice = nil }
    }

    func refuseRetry(at rowID: Int) {
        uncuttableRowID = rowID
    }
}

struct HermesBackgroundProcess: Identifiable, Equatable, Sendable {
    struct Identity: Hashable, Sendable {
        let id: String
        let command: String
        let startedAt: String?
        let startedEpoch: Double?
    }

    enum Status: Equatable, Sendable {
        case running, exited, stopped, other(String)

        init(_ entry: BotJSON) {
            switch entry["status"].text {
            case "running" where entry["exit_code"].integer == nil: self = .running
            case "running", "exited": self = entry["completion_reason"].text == "killed" ? .stopped : .exited
            case let other: self = .other(other?.strippingANSIEscapes() ?? "")
            }
        }
    }

    private static let maximumTailBytes = 16 * 1024
    let identity: Identity
    let uptime: Int?
    private(set) var status: Status
    fileprivate(set) var exitCode: Int?
    private var filter = ANSIEscapeFilter.text
    private(set) var output = ""

    var id: String { identity.id }
    var command: String { identity.command }

    init(id: String, entry: BotJSON) {
        let command = entry["command"].text?.strippingANSIEscapes().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let start = entry["started_epoch"].number
        identity = Identity(id: id, command: command.isEmpty ? id : command, startedAt: entry["started_at"].text,
                            startedEpoch: start)
        exitCode = entry["exit_code"].integer
        status = Status(entry)
        if let seconds = entry["uptime_seconds"].integer, seconds >= 0 {
            uptime = seconds
        } else if let start, start > 0 {
            uptime = Int(exactly: max(0, Date.now.timeIntervalSince1970 - start).rounded(.down))
        } else {
            uptime = nil
        }
        let output = entry["output_tail"].text ?? ""
        append(output.isEmpty ? entry["output_preview"].text ?? "" : output)
    }

    mutating func append(_ chunk: String) {
        output = Self.bounded(output + Self.bounded(filter.consume(chunk)))
    }

    mutating func preserveLiveOutput(from live: Self) {
        if output != live.output, live.output.isEmpty || output.contains(live.output) { return }
        output = live.output
        filter = live.filter
    }

    mutating func finish(_ reply: BotJSON) {
        status = reply["status"].text == "killed" ? .stopped : .exited
        exitCode = reply["exit_code"].integer
        if let result = reply["output"].text, !result.isEmpty {
            filter = .text
            output = Self.bounded(filter.consume(result))
        }
    }

    private static func bounded(_ text: String) -> String {
        guard text.utf8.count > maximumTailBytes else { return text }
        let bytes = text.utf8.suffix(maximumTailBytes).drop(while: { $0 & 0xc0 == 0x80 })
        return String(decoding: bytes, as: UTF8.self)
    }
}

@MainActor @Observable final class HermesBackgroundProcesses {
    typealias Context = HermesDelegatedWork.Context

    struct StopAction {
        let context: Context
        let process: HermesBackgroundProcess.Identity
    }

    static let maximumRows = 64

    private(set) var processes: [HermesBackgroundProcess] = []
    private(set) var runningCount: Int?
    private(set) var totalCount = 0
    private(set) var context: Context?
    private(set) var isRefreshing = false
    private(set) var stoppingID: String?
    private(set) var errorMessage: String?

    var showsButton: Bool { context != nil && (runningCount != nil || errorMessage != nil) }

    @ObservationIgnored private let wire: any BotTransport
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshAfterStop = false
    @ObservationIgnored private var updatedOutputs = Set<HermesBackgroundProcess.Identity>()

    init(wire: any BotTransport) {
        self.wire = wire
    }

    func connect(_ next: Context) async {
        disconnect()
        context = next
        await refresh()
    }

    func disconnect() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshAfterStop = false
        requestID = UUID()
        updatedOutputs.removeAll()
        context = nil
        processes = []
        runningCount = nil
        totalCount = 0
        isRefreshing = false
        stoppingID = nil
        errorMessage = nil
    }

    func requestRefresh() {
        guard let context else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self, self.owns(context) else { return }
            await self.refresh()
        }
    }

    func refresh() async {
        guard let context, !Task.isCancelled else { return }
        guard stoppingID == nil else {
            refreshAfterStop = true
            return
        }
        await read(context)
    }

    func receiveOutput(_ payload: BotJSON) {
        guard let id = payload["process_id"].text, let chunk = payload["chunk"].text, !chunk.isEmpty,
              let index = processes.firstIndex(where: { $0.id == id && $0.status == .running }) else { return }
        processes[index].append(chunk)
        if isRefreshing { updatedOutputs.insert(processes[index].identity) }
    }

    func prepareStop(_ process: HermesBackgroundProcess) -> StopAction? {
        guard let context, stoppingID == nil, runningIndex(process.identity) != nil else { return nil }
        return StopAction(context: context, process: process.identity)
    }

    func stop(_ action: StopAction) async {
        let owner = action.context, process = action.process
        guard owns(owner), stoppingID == nil, runningIndex(process) != nil else { return }
        stoppingID = process.id
        defer {
            if context == owner {
                stoppingID = nil
                if refreshAfterStop {
                    refreshAfterStop = false
                    requestRefresh()
                }
            }
        }
        guard await read(owner), owns(owner), runningIndex(process) != nil else { return }
        do {
            let reply = try await wire.call(.processKill(sessionID: owner.runtime, processID: process.id)) { [weak self] in
                guard let self, self.owns(owner), self.runningIndex(process) != nil else { throw BotFailure.stale }
            }
            guard owns(owner), let index = runningIndex(process) else { return }
            guard reply["session_id"] == .null || reply["session_id"].text == process.id else { throw BotFailure.wrongIdentity }
            switch reply["status"].text {
            case "killed", "already_exited":
                processes[index].finish(reply)
                runningCount = max(0, (runningCount ?? 0) - 1)
                if processes[index].exitCode == nil { await read(owner, preserving: process) }
            case "not_found":
                await read(owner)
            default:
                errorMessage = String(localized: "Couldn’t stop the process.")
            }
        } catch {
            guard owns(owner) else { return }
            switch error as? BotFailure {
            case .rejected(-32601): disconnect()
            case .rejected(4044): await read(owner)
            case .rejected(4001):
                if await read(owner), owns(owner), runningIndex(process) != nil {
                    errorMessage = String(localized: "Couldn’t stop the process.")
                }
            case .transport: errorMessage = String(localized: "The result is unknown. Reconnect and refresh before acting again.")
            case .stale: break
            default: errorMessage = String(localized: "Couldn’t stop the process.")
            }
        }
    }

    private func runningIndex(_ identity: HermesBackgroundProcess.Identity) -> Int? {
        processes.firstIndex { $0.identity == identity && $0.status == .running }
    }

    private func owns(_ owner: Context) -> Bool {
        context == owner && !Task.isCancelled
    }

    @discardableResult
    private func read(_ owner: Context, preserving receipt: HermesBackgroundProcess.Identity? = nil) async -> Bool {
        guard owns(owner) else { return false }
        guard wire.unavailableMethods.isDisjoint(with: ["process.list", "process.kill"]) else {
            disconnect()
            return false
        }
        let request = UUID()
        requestID = request
        isRefreshing = true
        updatedOutputs.removeAll()
        defer { if requestID == request { isRefreshing = false } }
        do {
            let result = try await wire.call(.processList(sessionID: owner.runtime)) { [weak self] in
                guard let self, self.owns(owner), self.requestID == request else { throw BotFailure.stale }
            }
            guard owns(owner), requestID == request else { return false }
            guard let entries = result["processes"].list else { throw BotFailure.unsupported }
            if let receipt {
                if let entry = entries.first(where: { $0["session_id"].text == receipt.id }),
                   let code = entry["exit_code"].integer,
                   HermesBackgroundProcess(id: receipt.id, entry: entry).identity == receipt,
                   let index = processes.firstIndex(where: { $0.identity == receipt }) {
                    processes[index].exitCode = code
                }
            } else {
                install(entries)
            }
            errorMessage = nil
            return true
        } catch {
            guard owns(owner), requestID == request else { return false }
            if error as? BotFailure == .rejected(-32601) { disconnect() }
            else if error as? BotFailure != .stale { errorMessage = String(localized: "Couldn’t refresh processes.") }
            return false
        }
    }

    private func install(_ entries: [BotJSON]) {
        var rows: [HermesBackgroundProcess] = []
        var seen = Set<String>()
        var running = 0
        for active in [true, false] {
            for entry in entries where (HermesBackgroundProcess.Status(entry) == .running) == active {
                guard let id = entry["session_id"].text, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(id).inserted else { continue }
                if active { running += 1 }
                guard rows.count < Self.maximumRows else { continue }
                var row = HermesBackgroundProcess(id: id, entry: entry)
                if updatedOutputs.contains(row.identity), let live = processes.first(where: { $0.identity == row.identity }) {
                    row.preserveLiveOutput(from: live)
                }
                rows.append(row)
            }
        }
        processes = rows
        totalCount = seen.count
        let count = rows.isEmpty ? nil : running
        if count != runningCount { runningCount = count }
    }
}
