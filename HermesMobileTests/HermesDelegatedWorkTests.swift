import XCTest
import Observation
@testable import HermesMobile

@MainActor final class HermesDelegatedWorkTests: XCTestCase {
    private let firstConnection = UUID()

    func testCompletionMetadataIsTolerantBoundedAndRequiresTypedDelivery() throws {
        let typed = ChatMessage(
            role: "delegation_completion",
            content: "Opaque future report",
            timestamp: nil,
            messageId: "delivery",
            displayKind: HermesDelegationCompletion.displayKind,
            displayMetadata: [
                "task_count": .number(1e100),
                "completed_count": .number(1e100),
                "failed_count": .number(3),
                "duration_seconds": .number(-1),
                "delegation_id": .string("  deleg_future  "),
                "future": .array([.bool(true)])
            ]
        )

        let completion = try XCTUnwrap(HermesDelegationCompletion(typed))
        XCTAssertEqual(completion.taskCount, HermesDelegationCompletion.maximumDisplayCount)
        XCTAssertEqual(completion.failedCount, 3)
        XCTAssertEqual(completion.completedCount, HermesDelegationCompletion.maximumDisplayCount - 3)
        XCTAssertNil(completion.durationSeconds)
        XCTAssertEqual(completion.delegationID, "deleg_future")
        XCTAssertEqual(completion.report, "Opaque future report")

        let prefixOnly = ChatMessage(
            role: "user",
            content: "[ASYNC DELEGATION BATCH COMPLETE — typed-looking-user-text]",
            timestamp: nil,
            messageId: "ordinary"
        )
        XCTAssertNil(HermesDelegationCompletion(prefixOnly))
    }

    func testListDecodesTolerantlyOrdersHierarchyAndBoundsRows() async {
        let wire = HermesDelegatedWorkWire()
        var rows = [
            worker(id: "child", parent: "parent", depth: 1, startedAt: 2, extra: ["future": .object(["field": .bool(true)])]),
            worker(id: "parent", goal: "Compare APIs", startedAt: 1, lastTool: "read_file")
        ]
        rows.append(contentsOf: (0..<HermesDelegatedWork.maximumWorkers).map {
            .object(["subagent_id": .string("extra-\($0)"), "future": .array([])])
        })
        wire.handler = { method, _ in
            XCTAssertEqual(method, "subagent.list")
            return .object(["subagents": .array(rows), "delegations": .array([]), "future": .bool(true)])
        }
        let work = HermesDelegatedWork(wire: wire)

        await work.connect(context())

        XCTAssertEqual(work.availability, .supported)
        XCTAssertEqual(work.workers.count, HermesDelegatedWork.maximumWorkers)
        XCTAssertEqual(work.omittedWorkerCount, 2)
        XCTAssertEqual(work.workers.prefix(2).map(\.subagentID), ["parent", "child"])
        XCTAssertEqual(work.workers[0].lastTool, "read_file")
        XCTAssertEqual(work.workers[1].goal, "Delegated worker")
        XCTAssertNil(work.workers[1].model)
    }

    func testCheckoutsKeepSharedDetachedAndUnattributedFoldersApart() async {
        let wire = HermesDelegatedWorkWire()
        wire.handler = { method, _ in
            XCTAssertEqual(method, "session.worktrees")
            return .object(["worktrees": .array([
                self.checkout("/repo", branch: "main"),
                self.checkout("/repo/.worktrees/map", branch: "map-refresh"),
                self.checkout("/repo/.worktrees/cache", branch: "offline-routes", worker: "a", goal: "Cache routes"),
                self.checkout("/repo/.worktrees/cache", branch: "offline-routes", worker: "b", goal: "Add tests"),
                self.checkout("/repo/.worktrees/trip", branch: nil, worker: "a", goal: "Cache routes"),
                self.checkout("/repo/.worktrees/space", branch: "\u{a0}feature", worker: "a", goal: "Keep spelling"),
                self.checkout("/repo/.worktrees/caf\u{e9}", branch: "menu", worker: "a", goal: "Add menu"),
                self.checkout("/repo/.worktrees/cafe\u{301}", branch: "menu", worker: "b", goal: "Test menu"),
                .object(["future": .bool(true)])
            ])])
        }
        let model = HermesWorkerCheckouts(wire: wire)
        model.setFolder("/repo/Sources")

        await model.connect(context())

        XCTAssertEqual(model.checkouts, [
            HermesWorkerCheckout(path: "/repo/.worktrees/cache", branch: "offline-routes", workers: ["Cache routes", "Add tests"]),
            HermesWorkerCheckout(path: "/repo/.worktrees/trip", branch: nil, workers: ["Cache routes"]),
            HermesWorkerCheckout(path: "/repo/.worktrees/space", branch: "\u{a0}feature", workers: ["Keep spelling"]),
            HermesWorkerCheckout(path: "/repo/.worktrees/caf\u{e9}", branch: "menu", workers: ["Add menu"]),
            HermesWorkerCheckout(path: "/repo/.worktrees/cafe\u{301}", branch: "menu", workers: ["Test menu"]),
            HermesWorkerCheckout(path: "/repo/.worktrees/map", branch: "map-refresh", workers: [])
        ])
    }

    func testCheckoutsAreReadAgainWhenAWorkerLeavesAndOutliveAReconnect() async throws {
        let wire = HermesDelegatedWorkWire()
        var rows = [checkout("/repo", branch: "main", worker: "a", goal: "Cache routes")]
        wire.handler = { _, _ in .object(["worktrees": .array(rows)]) }
        let model = HermesWorkerCheckouts(wire: wire)
        model.setFolder("/repo")
        await model.connect(context())
        XCTAssertTrue(model.checkouts.isEmpty)

        model.workersDidChange([try XCTUnwrap(HermesDelegatedWorker(worker(id: "a", startedAt: 1)))])
        rows.append(checkout("/repo/.worktrees/cache", branch: "offline-routes", worker: "a", goal: "Cache routes"))
        model.workersDidChange([])
        await waitUntil("finished worker's checkout listed") { model.checkouts.count == 2 }

        wire.handler = { _, _ in throw BotFailure.transport }
        await model.connect(context())
        XCTAssertEqual(model.checkouts.count, 2)

        model.forgetChat()
        XCTAssertTrue(model.checkouts.isEmpty)
    }

    private func checkout(_ path: String, branch: String?, worker: String? = nil, goal: String? = nil) -> BotJSON {
        .object(["path": .string(path), "repo": .string("/repo"), "branch": branch.map(BotJSON.string) ?? .null,
                 "subagent_id": worker.map(BotJSON.string) ?? .null, "goal": goal.map(BotJSON.string) ?? .null])
    }

    func testTailIsLoadedOnlyOnDemandAndClientBoundsUnexpectedLargeText() async throws {
        let wire = HermesDelegatedWorkWire()
        let row = worker(id: "child", startedAt: 1)
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([row])])
            case "subagent.tail":
                return .object([
                    "subagent_id": .string("child"), "available": .bool(true),
                    "text": .string(String(repeating: "é", count: 12_000)), "truncated": .bool(false),
                    "future": .string("ignored")
                ])
            default: throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        XCTAssertEqual(wire.calls.map(\.method), ["subagent.list"])

        await work.loadTail(for: try XCTUnwrap(work.workers.first))

        let tail = try XCTUnwrap(work.tail)
        XCTAssertTrue(tail.available)
        XCTAssertTrue(tail.truncated)
        XCTAssertLessThanOrEqual(Data(tail.text.utf8).count, HermesDelegatedWork.maximumTailBytes + 2)
        XCTAssertEqual(wire.calls.map(\.method), ["subagent.list", "subagent.tail"])
    }

    func testLateListReplyCannotPopulateADisconnectedGeneration() async {
        let wire = HermesDelegatedWorkWire()
        let started = expectation(description: "list started")
        var release: CheckedContinuation<Void, Never>?
        wire.handler = { method, _ in
            XCTAssertEqual(method, "subagent.list")
            await withCheckedContinuation { continuation in
                release = continuation
                started.fulfill()
            }
            return .object(["subagents": .array([self.worker(id: "late", startedAt: 1)])])
        }
        let work = HermesDelegatedWork(wire: wire)
        let load = Task { await work.connect(context()) }
        await fulfillment(of: [started], timeout: 2)

        work.disconnect()
        release?.resume()
        await load.value

        XCTAssertEqual(work.availability, .unknown)
        XCTAssertTrue(work.workers.isEmpty)
    }

    func testCompletionAndIDReuseDuringConfirmationNeverInterruptAnotherWorker() async throws {
        for replacement in [nil, worker(id: "same", goal: "Replacement", startedAt: 2)] {
            let wire = HermesDelegatedWorkWire()
            var listCount = 0
            wire.handler = { method, _ in
                switch method {
                case "subagent.list":
                    defer { listCount += 1 }
                    let rows = listCount == 0 ? [self.worker(id: "same", goal: "Original", startedAt: 1)] : replacement.map { [$0] } ?? []
                    return .object(["subagents": .array(rows)])
                case "subagent.interrupt":
                    XCTFail("A completed or replaced id must not be interrupted")
                    return .object(["found": .bool(true), "subagent_id": .string("same")])
                default: throw BotFailure.unsupported
                }
            }
            let work = HermesDelegatedWork(wire: wire)
            await work.connect(context())
            let action = try XCTUnwrap(work.prepareInterrupt(try XCTUnwrap(work.workers.first)))

            await work.interrupt(action)

            XCTAssertEqual(wire.calls.filter { $0.method == "subagent.interrupt" }.count, 0)
            XCTAssertEqual(work.errorMessage, "This worker is no longer active.")
        }
    }

    func testDuplicateInterruptTapDispatchesOneIrreversibleCall() async throws {
        let wire = HermesDelegatedWorkWire()
        let row = worker(id: "child", startedAt: 1)
        let dispatched = expectation(description: "interrupt dispatched")
        var release: CheckedContinuation<Void, Never>?
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([row])])
            case "subagent.interrupt":
                await withCheckedContinuation { continuation in
                    release = continuation
                    dispatched.fulfill()
                }
                return .object(["found": .bool(true), "subagent_id": .string("child")])
            default: throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareInterrupt(try XCTUnwrap(work.workers.first)))
        let first = Task { await work.interrupt(action) }
        await fulfillment(of: [dispatched], timeout: 2)

        await work.interrupt(action)
        release?.resume()
        await first.value

        XCTAssertEqual(wire.calls.filter { $0.method == "subagent.interrupt" }.count, 1)
        XCTAssertEqual(work.interruptedWorker?.subagentID, "child")
    }

    func testInterruptNotFoundKeepsTheInactiveMessageAfterRefreshingTheRoster() async throws {
        let wire = HermesDelegatedWorkWire()
        let row = worker(id: "child", startedAt: 1)
        var listCount = 0
        wire.handler = { method, _ in
            switch method {
            case "subagent.list":
                defer { listCount += 1 }
                return .object(["subagents": .array(listCount < 2 ? [row] : [])])
            case "subagent.interrupt":
                return .object(["found": .bool(false), "subagent_id": .string("child")])
            default: throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareInterrupt(try XCTUnwrap(work.workers.first)))

        await work.interrupt(action)

        XCTAssertTrue(work.workers.isEmpty)
        XCTAssertEqual(work.errorMessage, "This worker is no longer active.")
        XCTAssertEqual(wire.calls.map(\.method), ["subagent.list", "subagent.list", "subagent.interrupt", "subagent.list"])
    }

    func testSteerSendsTheTrimmedTextToTheWorkerOnce() async throws {
        let wire = HermesDelegatedWorkWire()
        let dispatched = expectation(description: "steer dispatched")
        var release: CheckedContinuation<Void, Never>?
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([self.worker(id: "child", startedAt: 1)])])
            case "subagent.steer":
                await withCheckedContinuation { continuation in
                    release = continuation
                    dispatched.fulfill()
                }
                return .object(["status": .string("queued"), "subagent_id": .string("child"), "text": .string("Use tabs")])
            default: throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareSteer(try XCTUnwrap(work.workers.first)))
        let first = Task { await work.steer(action, text: "  Use tabs\n") }
        await fulfillment(of: [dispatched], timeout: 2)

        let second = await work.steer(action, text: "Use tabs")
        release?.resume()
        let sent = await first.value

        XCTAssertTrue(sent)
        XCTAssertFalse(second)

        let steers = wire.calls.filter { $0.method == "subagent.steer" }
        XCTAssertEqual(steers.count, 1)
        XCTAssertEqual(steers.first?.params["session_id"], .string("runtime"))
        XCTAssertEqual(steers.first?.params["subagent_id"], .string("child"))
        XCTAssertEqual(steers.first?.params["text"], .string("Use tabs"))
        XCTAssertEqual(work.steeredWorker?.subagentID, "child")
    }

    func testRejectedSteerNeverShowsSent() async throws {
        let wire = HermesDelegatedWorkWire()
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([self.worker(id: "child", startedAt: 1)])])
            case "subagent.steer":
                return .object(["status": .string("rejected"), "subagent_id": .string("child"), "text": .string("Stop")])
            default: throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareSteer(try XCTUnwrap(work.workers.first)))

        let sent = await work.steer(action, text: "Stop")

        XCTAssertFalse(sent)
        XCTAssertNil(work.steeredWorker)
        XCTAssertNil(work.steeringWorker)
        XCTAssertEqual(work.errorMessage, "This worker is no longer taking steering.")
    }

    func testSteerToAWorkerThatLeftTheRosterSendsNothing() async throws {
        let wire = HermesDelegatedWorkWire()
        var listCount = 0
        wire.handler = { method, _ in
            switch method {
            case "subagent.list":
                defer { listCount += 1 }
                return .object(["subagents": .array(listCount == 0 ? [self.worker(id: "child", startedAt: 1)] : [])])
            default:
                XCTFail("No steer may be sent: \(method)")
                throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareSteer(try XCTUnwrap(work.workers.first)))
        await work.refresh()

        let sent = await work.steer(action, text: "Left")

        XCTAssertFalse(sent)
        XCTAssertEqual(wire.calls.filter { $0.method == "subagent.steer" }.count, 0)
        XCTAssertEqual(work.errorMessage, "This worker is no longer active.")
    }

    func testSteerDispatchIsDroppedWhenTheAttachChangesBeforeSending() async throws {
        let wire = HermesDelegatedWorkWire()
        let work = HermesDelegatedWork(wire: wire)
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([self.worker(id: "child", startedAt: 1)])])
            default:
                XCTFail("No steer may be sent: \(method)")
                throw BotFailure.unsupported
            }
        }
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareSteer(try XCTUnwrap(work.workers.first)))
        wire.beforeDispatch = { _ in work.disconnect() }

        let sent = await work.steer(action, text: "Too late")

        XCTAssertFalse(sent)
        XCTAssertEqual(wire.calls.filter { $0.method == "subagent.steer" }.count, 0)
        XCTAssertNil(work.steeringWorker)
        XCTAssertNil(work.errorMessage)
    }

    func testSteerPreparedBeforeDisconnectDoesNotDispatchAfterReattach() async throws {
        let wire = HermesDelegatedWorkWire()
        let work = HermesDelegatedWork(wire: wire)
        wire.handler = { method, _ in
            switch method {
            case "subagent.list": return .object(["subagents": .array([self.worker(id: "child", startedAt: 1)])])
            default:
                XCTFail("No steer may be sent: \(method)")
                throw BotFailure.unsupported
            }
        }
        await work.connect(context(connectionID: firstConnection))
        let action = try XCTUnwrap(work.prepareSteer(try XCTUnwrap(work.workers.first)))
        await work.connect(context(connectionID: UUID()))

        let sent = await work.steer(action, text: "Wrong attach")

        XCTAssertFalse(sent)
        XCTAssertEqual(wire.calls.filter { $0.method == "subagent.steer" }.count, 0)
    }

    func testARosterReadWithTheSameCountLeavesTheCountUntouched() async {
        let wire = HermesDelegatedWorkWire()
        var tools = 0
        wire.handler = { _, _ in
            tools += 1
            return .object(["subagents": .array([self.worker(id: "child", startedAt: 1, extra: ["tool_count": .number(Double(tools))])])])
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        var countChanged = false
        withObservationTracking { _ = work.activeCount } onChange: { countChanged = true }

        await work.refresh()

        XCTAssertEqual(work.workers.map(\.toolCount), [2])
        XCTAssertEqual(work.activeCount, 1)
        XCTAssertFalse(countChanged)
    }

    func testOwnershipRejectionAsksForAReconnectAndSendsNoInterrupt() async throws {
        let wire = HermesDelegatedWorkWire()
        var listCount = 0
        wire.handler = { method, _ in
            switch method {
            case "subagent.list":
                defer { listCount += 1 }
                if listCount == 0 { return .object(["subagents": .array([self.worker(id: "child", startedAt: 1)])]) }
                throw BotFailure.rejected(4001)
            default:
                XCTFail("Only the roster is read: \(method)")
                throw BotFailure.unsupported
            }
        }
        let work = HermesDelegatedWork(wire: wire)
        await work.connect(context())
        let action = try XCTUnwrap(work.prepareInterrupt(try XCTUnwrap(work.workers.first)))

        await work.interrupt(action)

        XCTAssertEqual(wire.calls.map(\.method), ["subagent.list", "subagent.list"])
        XCTAssertEqual(work.errorMessage, "This Hermes connection no longer owns these workers. Reconnect to inspect them.")
        XCTAssertEqual(work.availability, .supported)
        XCTAssertNil(work.interruptingWorker)
    }

    func testUnsupportedMethodDegradesWithoutInventingWorkers() async {
        let wire = HermesDelegatedWorkWire()
        wire.handler = { _, _ in throw BotFailure.rejected(-32601) }
        let work = HermesDelegatedWork(wire: wire)

        await work.connect(context())

        XCTAssertEqual(work.availability, .unsupported)
        XCTAssertTrue(work.workers.isEmpty)
        XCTAssertNil(work.errorMessage)
    }

    private func context(connectionID: UUID? = nil, runtime: String = "runtime") -> HermesDelegatedWork.Context {
        .init(connectionID: connectionID ?? firstConnection, runtime: runtime, generation: 1)
    }

    private func worker(id: String, parent: String? = nil, depth: Int = 0,
                        goal: String? = nil, startedAt: Double? = nil,
                        lastTool: String? = nil, extra: [String: BotJSON] = [:]) -> BotJSON {
        var fields = extra
        fields["subagent_id"] = .string(id)
        if let parent { fields["parent_id"] = .string(parent) }
        fields["depth"] = .number(Double(depth))
        if let goal { fields["goal"] = .string(goal) }
        if let startedAt { fields["started_at"] = .number(startedAt) }
        if let lastTool { fields["last_tool"] = .string(lastTool) }
        return .object(fields)
    }
}

@MainActor final class HermesBackgroundProcessesTests: XCTestCase {
    private let context = HermesBackgroundProcesses.Context(connectionID: UUID(), runtime: "runtime", generation: 1)
    private let running: BotJSON = .object(["session_id": .string("server"), "status": .string("running"),
                                           "command": .string("serve"), "started_epoch": .number(1)])

    func testFirstListFailureOffersRefreshWithoutReportingAZeroCount() async {
        let wire = HermesDelegatedWorkWire()
        let model = HermesBackgroundProcesses(wire: wire)
        wire.handler = { _, _ in throw BotFailure.transport }
        await model.connect(context)
        XCTAssertTrue(model.showsButton)
        XCTAssertNil(model.runningCount)

        wire.handler = { _, _ in .object(["processes": .array([])]) }
        await model.refresh()
        XCTAssertFalse(model.showsButton)

        wire.handler = { _, _ in throw BotFailure.rejected(-32601) }
        await model.refresh()
        XCTAssertFalse(model.showsButton)
    }

    func testMixedListKeepsInspectableTailsAndOffersStopOnlyForRunningProcesses() async throws {
        let wire = HermesDelegatedWorkWire()
        let longTail = String(repeating: "文", count: 6_000) + "\u{1B}[31mcomplete\u{1B}[0m"
        let rows: [BotJSON] = [
            .object(["session_id": .string("build"), "status": .string("exited"), "exit_code": .number(0),
                     "output_tail": .string(longTail)]),
            .object(["session_id": .string("minimal")]),
            .object(["session_id": .string("future"), "status": .string("pending"), "output_preview": .string("queued")]),
            .object(["session_id": .string(" "), "status": .string("running")]), .null, running, running
        ]
        wire.handler = { _, _ in .object(["processes": .array(rows)]) }
        let model = HermesBackgroundProcesses(wire: wire)
        await model.connect(context)

        XCTAssertEqual(model.runningCount, 1)
        XCTAssertEqual(model.processes.map(\.id), ["server", "build", "minimal", "future"])
        let build = try XCTUnwrap(model.processes.first { $0.id == "build" })
        XCTAssertEqual(build.exitCode, 0)
        XCTAssertTrue(build.output.hasSuffix("文complete"))
        XCTAssertFalse(build.output.contains("�"))
        XCTAssertLessThanOrEqual(build.output.utf8.count, 16 * 1024)
        XCTAssertEqual(model.processes.last?.output, "queued")
        XCTAssertEqual(model.processes.compactMap(model.prepareStop).map(\.process.id), ["server"])
    }

    func testRefreshKeepsOnlyNewOutputBeyondTheSnapshotForTheSameProcess() async {
        let wire = HermesDelegatedWorkWire()
        let model = HermesBackgroundProcesses(wire: wire)
        var row = running.fields ?? [:]
        row["output_tail"] = .string("A")
        wire.handler = { _, _ in .object(["processes": .array([.object(row)])]) }
        await model.connect(context)
        wire.handler = { [weak model] _, _ in
            model?.receiveOutput(.object(["process_id": .string("server"), "chunk": .string("B")]))
            row["output_tail"] = .string("AB")
            model?.receiveOutput(.object(["process_id": .string("server"), "chunk": .string("C")]))
            return .object(["processes": .array([.object(row)])])
        }
        await model.refresh()
        XCTAssertEqual(model.processes.first?.output, "ABC")

        wire.handler = { [weak model] _, _ in
            model?.receiveOutput(.object(["process_id": .string("server"), "chunk": .string("D")]))
            row["started_epoch"] = .number(2)
            row["output_tail"] = .string("restart")
            return .object(["processes": .array([.object(row)])])
        }
        await model.refresh()
        XCTAssertEqual(model.processes.first?.output, "restart")
    }

    func testOutputLimitDoesNotExposeSplitTerminalControlSequences() {
        var process = HermesBackgroundProcess(id: "server", entry: running)
        process.append("\u{1B}P$q")
        process.append("m\u{07}private\u{1B}")
        process.append("\\\u{1B}[3")
        process.append("1m" + String(repeating: "x", count: 16_383))
        XCTAssertEqual(process.output.first, "x")
        XCTAssertEqual(process.output.utf8.count, 16_383)
    }

    func testReattachDiscardsAnOldReadAndConfirmationEvenWhenTheProcessIDMatches() async throws {
        let wire = HermesDelegatedWorkWire()
        let model = HermesBackgroundProcesses(wire: wire)
        let list: BotJSON = .object(["processes": .array([running])])
        wire.handler = { _, _ in list }
        await model.connect(context)
        let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
        let reading = expectation(description: "original runtime reading")
        var release: CheckedContinuation<BotJSON, Never>?
        wire.handler = { _, _ in
            await withCheckedContinuation {
                release = $0
                reading.fulfill()
            }
        }
        let refresh = Task { await model.refresh() }
        await fulfillment(of: [reading], timeout: 2)
        wire.handler = { _, _ in list }
        await model.connect(.init(connectionID: context.connectionID, runtime: context.runtime, generation: 2))
        release?.resume(returning: .object(["processes": .array([])]))
        await refresh.value
        await model.stop(action)

        XCTAssertEqual(model.runningCount, 1)
        XCTAssertFalse(wire.calls.contains { $0.method == "process.kill" })
    }

    func testStopRechecksTheProcessStartBeforeActingOnAReusedID() async throws {
        let wire = HermesDelegatedWorkWire()
        let model = HermesBackgroundProcesses(wire: wire)
        var row = running
        wire.handler = { _, _ in .object(["processes": .array([row])]) }
        await model.connect(context)
        let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
        row = .object(["session_id": .string("server"), "status": .string("running"), "command": .string("serve"),
                       "started_epoch": .number(2)])
        await model.stop(action)

        XCTAssertFalse(wire.calls.contains { $0.method == "process.kill" })
        XCTAssertEqual(model.processes.first?.identity.startedEpoch, 2)
    }

    func testProcessThatExitsDuringStopShowsItsOwnExitCodeAndLastOutput() async throws {
        let wire = HermesDelegatedWorkWire()
        let list: BotJSON = .object(["processes": .array([running])])
        wire.handler = { method, _ in
            if method == "process.list" { return list }
            return .object(["status": .string("already_exited"), "exit_code": .number(0), "output": .string("Done")])
        }
        let model = HermesBackgroundProcesses(wire: wire)
        await model.connect(context)
        let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
        await model.stop(action)

        let row = try XCTUnwrap(model.processes.first)
        XCTAssertEqual(row.status, .exited)
        XCTAssertEqual(row.exitCode, 0)
        XCTAssertEqual(row.output, "Done")
        XCTAssertEqual(model.runningCount, 0)
    }

    func testRefreshDuringStopPicksUpANewCommandWithoutInterruptingTheWrite() async throws {
        let wire = HermesDelegatedWorkWire()
        let model = HermesBackgroundProcesses(wire: wire)
        var rows = [running]
        let sent = expectation(description: "stop sent")
        var finish: CheckedContinuation<BotJSON, Never>?
        wire.handler = { method, _ in
            if method == "process.list" { return .object(["processes": .array(rows)]) }
            return await withCheckedContinuation {
                finish = $0
                sent.fulfill()
            }
        }
        await model.connect(context)
        let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
        let stopping = Task { await model.stop(action) }
        await fulfillment(of: [sent], timeout: 2)
        await model.refresh()
        XCTAssertEqual(model.processes.first?.status, .running)
        rows = [.object(["session_id": .string("next"), "status": .string("running")])]
        finish?.resume(returning: .object(["status": .string("killed"), "exit_code": .number(-15)]))
        await stopping.value

        await waitUntil("new command listed") { model.processes.first?.id == "next" }
        XCTAssertEqual(model.runningCount, 1)
        XCTAssertEqual(wire.calls.filter { $0.method == "process.kill" }.count, 1)
    }

    func testUnconfirmedStopsKeepTheProcessRunningAndNeverRetry() async throws {
        let list: BotJSON = .object(["processes": .array([running])])
        let results: [Result<BotJSON, BotFailure>] = [
            .success(.object(["status": .string("error")])),
            .success(.object(["status": .string("queued")])),
            .success(.object(["status": .string("killed"), "session_id": .string("another")])),
            .failure(.rejected(4001)), .failure(.transport)
        ]
        for result in results {
            let wire = HermesDelegatedWorkWire()
            wire.handler = { method, _ in method == "process.list" ? list : try result.get() }
            let model = HermesBackgroundProcesses(wire: wire)
            await model.connect(context)
            let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
            await model.stop(action)

            XCTAssertEqual(wire.calls.filter { $0.method == "process.kill" }.count, 1)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertEqual(model.processes.first?.status, .running)
            XCTAssertEqual(model.runningCount, 1)
        }
    }

    func testMissingProcessReconcilesTheListWithoutClaimingAStop() async throws {
        for code in [4044, 4001] {
            let wire = HermesDelegatedWorkWire()
            var rows = [running]
            wire.handler = { method, _ in
                if method == "process.list" { return .object(["processes": .array(rows)]) }
                rows = []
                throw BotFailure.rejected(code)
            }
            let model = HermesBackgroundProcesses(wire: wire)
            await model.connect(context)
            let action = try XCTUnwrap(model.prepareStop(try XCTUnwrap(model.processes.first)))
            await model.stop(action)

            XCTAssertTrue(model.processes.isEmpty)
            XCTAssertNil(model.runningCount)
            XCTAssertNil(model.errorMessage)
        }
    }
}

@MainActor private final class HermesDelegatedWorkWire: BotTestWire {
    var handler: ((String, [String: BotJSON]) async throws -> BotJSON)?

    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        guard let handler else { throw BotFailure.unsupported }
        return try await handler(method, params)
    }
}
