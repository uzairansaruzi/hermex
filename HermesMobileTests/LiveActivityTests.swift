import ActivityKit
import XCTest
@testable import HermesMobile

@MainActor
final class LiveActivityTests: XCTestCase {
    private let server = URL(string: "https://webui.example")!

    override func tearDown() {
        LiveActivityURLProtocol.handler = nil
        super.tearDown()
    }

    func testSanitizesLiveActivityText() {
        let title = AgentRunActivitySanitizer.sessionTitle("  A very long Hermes session title with\nmultiple lines and extra words  ")
        let activity = AgentRunActivitySanitizer.activityLine("Reading /Users/example/project/Secrets.swift\nwith details")
        let excerpt = AgentRunActivitySanitizer.responseExcerpt(String(repeating: "A", count: 180))

        XCTAssertFalse(title.contains("\n"))
        XCTAssertLessThanOrEqual(title.count, AgentRunActivitySanitizer.maximumSessionTitleCharacters)
        XCTAssertFalse(activity.contains("\n"))
        XCTAssertLessThanOrEqual(activity.count, AgentRunActivitySanitizer.maximumActivityCharacters)
        XCTAssertLessThanOrEqual(excerpt.count, AgentRunActivitySanitizer.maximumExcerptCharacters)
    }

    func testAlertPolicyAlertsOnlyOnEnteringWaitingWhenTheRelayCannot() {
        func alerts(_ previous: AgentRunActivityStatus, _ next: AgentRunActivityStatus,
                    paired: Bool = false, active: Bool = false) -> Bool {
            AgentLiveActivityAlertPolicy.alerts(previous: previous, next: next, canReceivePush: paired, appIsActive: active)
        }

        XCTAssertTrue(alerts(.runningCommand, .waitingForApproval))
        XCTAssertTrue(alerts(.thinking, .waitingForClarification))
        XCTAssertTrue(alerts(.waitingForApproval, .waitingForClarification), "a new kind of ask is a new alert")
        XCTAssertFalse(alerts(.waitingForApproval, .waitingForApproval), "a repeated waiting event stays silent")
        XCTAssertFalse(alerts(.waitingForClarification, .waitingForClarification))
        XCTAssertFalse(alerts(.runningCommand, .waitingForApproval, paired: true), "the relay banners a paired server")
        XCTAssertFalse(alerts(.runningCommand, .waitingForApproval, active: true), "no alert in the foreground")
        XCTAssertFalse(alerts(.waitingForApproval, .runningCommand), "leaving waiting is silent")
        XCTAssertFalse(alerts(.runningCommand, .waiting), "the relay's generic waiting is never a local write")
        XCTAssertFalse(alerts(.responding, .complete))

        let waiting = AgentRunActivityAttributes.ContentState.initial(sessionID: "s", sessionTitle: "Build", startedAt: Date())
            .changed { $0.show(.waitingForApproval) }
        let stale = waiting.changed { $0.goStale() }
        XCTAssertFalse(alerts(stale.status, stale.changed { $0.show(.waitingForApproval) }.status))
    }

    func testPendingAlertSurvivesASameStatusWriteAndDropsWhenTheAskEnds() {
        func pending(_ owed: AgentRunActivityStatus?, _ previous: AgentRunActivityStatus,
                     _ next: AgentRunActivityStatus, paired: Bool = false,
                     active: Bool = false) -> AgentRunActivityStatus? {
            AgentLiveActivityAlertPolicy.pending(owed, previous: previous, next: next,
                                                 canReceivePush: paired, appIsActive: active)
        }

        let owed = pending(nil, .runningCommand, .waitingForApproval)
        XCTAssertEqual(owed, .waitingForApproval)
        XCTAssertEqual(pending(owed, .waitingForApproval, .waitingForApproval), .waitingForApproval,
                       "a chips write keeps the ask owed")
        XCTAssertNil(pending(nil, .waitingForApproval, .waitingForApproval), "a delivered ask never re-alerts")
        XCTAssertEqual(pending(owed, .waitingForApproval, .waitingForClarification), .waitingForClarification)
        XCTAssertNil(pending(owed, .waitingForApproval, .runningCommand), "answering the ask drops it")
        XCTAssertNil(pending(owed, .waitingForApproval, .waitingForApproval, active: true),
                     "opening the app drops it")
    }

    func testWidgetTapURLCarriesTheSessionAndItsOwningServer() throws {
        let owner = URL(string: "https://other.example:8787")!
        let sessionID = "session & /?=✓"
        let attributes = AgentRunActivityAttributes(
            sessionID: "original-session", sessionTitle: "Run", startedAt: .now, server: owner
        )
        let url = try XCTUnwrap(AgentRunTapTarget.url(attributes: attributes, sessionID: sessionID, activityID: "activity-970"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "activity" })?.value, "activity-970",
            "Widget taps must identify the exact activity to dismiss")
        XCTAssertEqual(url.host, "webui-push")
        XCTAssertNil(HermesDeepLink.sessionID(from: url), "An owned activity must never use the active-server route")
        let destination = try XCTUnwrap(WebuiPushDestination(url: url))
        XCTAssertEqual(destination.server, owner)
        XCTAssertEqual(destination.sessionID, sessionID)
    }

    func testWidgetTapKeepsLegacyActivitySessionLink() throws {
        let data = Data(#"{"sessionID":"legacy","sessionTitle":"Run","startedAt":0}"#.utf8)
        let attributes = try JSONDecoder().decode(AgentRunActivityAttributes.self, from: data)
        XCTAssertNil(attributes.server)
        let url = try XCTUnwrap(AgentRunTapTarget.url(attributes: attributes, sessionID: "legacy", activityID: "legacy-activity"))
        XCTAssertEqual(url.absoluteString, "\(HermesDeepLink.scheme)://session?id=legacy&activity=legacy-activity")
        XCTAssertEqual(HermesDeepLink.sessionID(from: url), "legacy")
        XCTAssertNil(WebuiPushDestination(url: url))
    }

    func testTapDismissalRequiresExactActivityIdentityAndFinishedState() {
        for status: AgentRunActivityStatus in [.complete, .failed, .cancelled] {
            let state = AgentRunActivityAttributes.ContentState.initial(sessionID: "session", sessionTitle: "Run")
                .final(status, "Finished")
            XCTAssertTrue(AgentLiveActivityTapPolicy.shouldDismiss(
                requestedID: "tapped", activityID: "tapped", isFinal: state.isFinal, activityState: .active
            ), "Finished \(status) should dismiss")
        }
        for status: AgentRunActivityStatus in [.responding, .waiting, .waitingForApproval, .waitingForClarification] {
            var state = AgentRunActivityAttributes.ContentState.initial(sessionID: "session", sessionTitle: "Run")
            state.status = status
            for systemState: ActivityState in [.active, .stale] {
                XCTAssertFalse(AgentLiveActivityTapPolicy.shouldDismiss(
                    requestedID: "tapped", activityID: "tapped", isFinal: state.isFinal, activityState: systemState
                ), "Unfinished \(status) must stay, even when stale")
            }
        }
        XCTAssertTrue(AgentLiveActivityTapPolicy.shouldDismiss(
            requestedID: "tapped", activityID: "tapped", isFinal: false, activityState: .ended
        ), "A relay-ended card can still carry non-final content")
        for requestedID: String? in [nil, "", "unknown"] {
            XCTAssertFalse(AgentLiveActivityTapPolicy.shouldDismiss(
                requestedID: requestedID, activityID: "tapped", isFinal: true, activityState: .ended
            ))
        }
    }

    func testCompactIslandQuietsWorkAndKeepsAsksAndOutcomesThroughStaleness() {
        let expected: [(AgentRunActivityStatus, fresh: AgentRunCompactPresentation, stale: AgentRunCompactPresentation)] = [
            (.starting, .working, .staleWork),
            (.thinking, .working, .staleWork),
            (.usingTool, .working, .staleWork),
            (.searchingFiles, .working, .staleWork),
            (.readingFiles, .working, .staleWork),
            (.runningCommand, .working, .staleWork),
            (.responding, .working, .staleWork),
            (.waiting, .waiting, .waiting),
            (.waitingForApproval, .approval, .approval),
            (.waitingForClarification, .clarification, .clarification),
            (.complete, .complete, .complete),
            (.failed, .failed, .failed),
            (.cancelled, .cancelled, .cancelled),
        ]
        let base = AgentRunActivityAttributes.ContentState.initial(sessionID: "session", sessionTitle: "Run")
        for (status, fresh, stale) in expected {
            var state = base
            state.status = status
            XCTAssertEqual(AgentRunCompactPresentation(state: state), fresh, "\(status)")
            state.isStale = true
            XCTAssertEqual(AgentRunCompactPresentation(state: state), stale, "stale \(status)")
        }
    }

    @MainActor
    private final class Run {
        let viewModel: ChatViewModel
        let stream = SpySSEStreamingClient()
        let manager = SpyLiveActivityManager()
        var paths: [String] = []

        init(title: String, server: URL, excerpts: Bool) {
            viewModel = ChatViewModel(
                session: SessionSummary(sessionId: "session-abc", title: title),
                server: server,
                client: APIClient(baseURL: server, session: LiveActivityURLProtocol.makeSession()),
                streamClient: stream,
                approvalStreamClient: SpySSEStreamingClient(),
                clarifyStreamClient: SpySSEStreamingClient(),
                liveActivityManager: manager,
                showsLiveActivityResponseExcerpts: excerpts
            )
        }

        func send(_ text: String) async {
            let started = await viewModel.sendMessage(text)
            XCTAssertTrue(started)
        }
    }

    private func startedRun(title: String = "Live work", excerpts: Bool = false, transcript: String? = nil) async -> Run {
        let run = Run(title: title, server: server, excerpts: excerpts)
        var streams = 0
        LiveActivityURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            run.paths.append(path)
            switch (path, transcript) {
            case ("/api/chat/start", _):
                streams += 1
                return apiTestJSONResponse(#"{"stream_id":"stream-\#(streams)","session_id":"session-abc"}"#, for: request)
            case ("/api/chat/stream/status", _?):
                return apiTestJSONResponse(#"{"active":false,"replay_available":false}"#, for: request)
            case ("/api/session", let messages?):
                return apiTestJSONResponse(
                    #"{"session":{"session_id":"session-abc","title":"\#(title)","messages":[\#(messages)]}}"#, for: request
                )
            default:
                XCTFail("Unexpected request path: \(path)")
                throw URLError(.badURL)
            }
        }
        await run.send("Keep working")
        return run
    }

    private static let question = #"{"role":"user","content":"Keep working","timestamp":1770000100,"message_id":"user-1"}"#
    private static let answer = #"{"role":"assistant","content":"Completed.","timestamp":1770000110,"message_id":"assistant-1"}"#
    private static let complete = SpyLiveActivityManager.End(
        status: .complete, activity: "Response complete", errorSummary: nil
    )

    private func shellCommand(duration: Double? = nil, isError: Bool? = nil) -> ToolStreamEvent {
        ToolStreamEvent(name: "shell_command", preview: nil, args: nil, duration: duration, isError: isError)
    }

    private func start(stream number: Int) -> SpyLiveActivityManager.Start {
        .init(sessionID: "session-abc", sessionTitle: "Live work", streamID: "stream-\(number)")
    }

    func testChatViewModelLiveActivityLifecycleUsesInjectedManager() async {
        let run = await startedRun()
        XCTAssertEqual(run.manager.starts, [start(stream: 1)])

        run.stream.emit(.reasoning("I should inspect failures."))
        run.stream.emit(.toolStarted(shellCommand()))
        run.stream.emit(.token("Done."))
        run.stream.emit(.interimAssistant(InterimAssistantStreamEvent(text: "Private interim.", alreadyStreamed: false)))
        run.stream.emit(.toolCompleted(shellCommand(duration: 1.2, isError: false)))
        run.stream.emit(.done(DoneStreamEvent()))

        XCTAssertEqual(run.manager.updates, [
            .reasoning,
            .toolStarted(name: "shell_command"),
            .toolCompleted
        ], "Response text stays out of the Live Activity")
        XCTAssertEqual(run.manager.ends.last, Self.complete)
        XCTAssertNil(run.viewModel.activeStreamID)
        XCTAssertEqual(run.viewModel.responseCompletionHapticTrigger, 1)
    }

    func testChatViewModelRunEndTriggerCoversFailedAndCompletedRunsButNotStoppedOnes() async {
        let run = await startedRun(transcript: "")
        run.stream.emit(.error("No API key"))
        run.stream.emit(.error("A late duplicate"))
        XCTAssertEqual(run.viewModel.runEndTrigger, 1)
        XCTAssertEqual(run.viewModel.runEndOutcome, .failed)
        XCTAssertEqual(run.viewModel.responseCompletionHapticTrigger, 0, "A failure is not a completion")

        await run.send("Try again")
        run.stream.emit(.cancelled)
        XCTAssertEqual(run.viewModel.runEndTrigger, 1, "Whoever stopped the run already knows")

        await run.send("Once more")
        run.stream.emit(.done(DoneStreamEvent()))
        XCTAssertEqual(run.viewModel.runEndTrigger, 2)
        XCTAssertEqual(run.viewModel.runEndOutcome, .completed)
        run.stream.emit(.streamEnd)
        XCTAssertEqual(run.viewModel.runEndTrigger, 2, "The teardown after done is the same run")

        await run.send("And again")
        run.stream.emit(.error("No API key"))
        XCTAssertEqual(run.viewModel.runEndOutcome, .failed)

        await run.send("Last one")
        run.stream.emit(.streamEnd)
        XCTAssertEqual(run.viewModel.runEndTrigger, 4)
        XCTAssertEqual(run.viewModel.runEndOutcome, .completed)
        XCTAssertEqual(run.manager.ends.last?.status, .complete)
    }

    func testDisablingLiveActivityResponseExcerptsClearsActiveExcerpt() async {
        let run = await startedRun(excerpts: true)

        run.stream.emit(.token("Visible token."))
        run.viewModel.setShowsLiveActivityResponseExcerpts(false)

        XCTAssertEqual(run.manager.updates, [
            .token("Visible token."),
            .clearResponseExcerpt
        ])
    }

    func testGeneratedTitlesUpdateLiveActivityBeforeCompletion() async throws {
        let run = await startedRun(title: "Untitled Session")

        run.stream.emit(.title(TitleStreamEvent(sessionId: "session-abc", title: "Generated Search Plan")))
        XCTAssertEqual(run.viewModel.displayTitle, "Generated Search Plan")
        run.stream.emit(.done(DoneStreamEvent(session: try Self.sessionDetail(id: "session-abc", title: "Generated Finish Plan"))))

        XCTAssertEqual(run.viewModel.displayTitle, "Generated Finish Plan")
        XCTAssertEqual(run.manager.updates, [
            .sessionTitle("Generated Search Plan"),
            .sessionTitle("Generated Finish Plan")
        ])
        XCTAssertEqual(run.manager.ends.last, Self.complete)
    }

    func testStatusRefreshCompletionEndsLiveActivityFromCompletedTranscript() async {
        let run = await startedRun(transcript: "\(Self.question),\(Self.answer)")
        run.stream.emit(.toolStarted(shellCommand()))

        await run.viewModel.refreshTranscriptIfActiveStreamCompleted(streamID: "stream-1")

        XCTAssertEqual(run.manager.ends, [Self.complete])
        XCTAssertNil(run.viewModel.activeStreamID)
        XCTAssertEqual(run.stream.stopCount, 1)
        XCTAssertEqual(run.viewModel.responseCompletionHapticTrigger, 1)
        XCTAssertEqual(run.viewModel.messages.compactMap(\.content), ["Keep working", "Completed."])
        XCTAssertEqual(run.paths, ["/api/chat/start", "/api/chat/stream/status", "/api/session"])
    }

    func testForegroundReconnectCompletionEndsLiveActivityAndAllowsFollowupStream() async {
        let run = await startedRun(transcript: "\(Self.question),\(Self.answer)")
        run.stream.emit(.reasoning("Thinking about the final answer."))
        run.viewModel.suspendStreamForBackground()

        await run.viewModel.reconnectStreamIfNeeded()

        XCTAssertGreaterThan(run.manager.markStaleCount, 0)
        XCTAssertEqual(run.manager.ends, [Self.complete])
        XCTAssertNil(run.viewModel.activeStreamID)
        XCTAssertEqual(run.stream.stopCount, 2)

        await run.send("Follow up")
        XCTAssertEqual(run.manager.starts, [start(stream: 1), start(stream: 2)])
        XCTAssertEqual(run.viewModel.activeStreamID, "stream-2")
    }

    func testDroppedConnectionWithoutReplayRecordsFailedRunEnd() async {
        let run = await startedRun(transcript: Self.question)
        run.stream.emit(.transportError("The network connection was lost."))
        await run.viewModel.reconnectStreamIfNeeded()

        XCTAssertEqual(run.manager.ends, [
            SpyLiveActivityManager.End(status: .failed, activity: "Response failed", errorSummary: nil)
        ])
        XCTAssertNil(run.viewModel.activeStreamID)
        XCTAssertEqual(run.viewModel.runEndTrigger, 1)
        XCTAssertEqual(run.viewModel.runEndOutcome, .failed)
    }

    private static func sessionDetail(id: String, title: String) throws -> SessionDetail {
        let data = Data(#"{"session_id":"\#(id)","title":"\#(title)"}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SessionDetail.self, from: data)
    }

    private nonisolated static let reconcilerServer = URL(string: "https://a.example.test")!
    private static let reconcilerNow = Date(timeIntervalSince1970: 10_000)

    private struct Reconciled {
        var checked: [String] = []
        var ended: [String] = []
        var notified: [String: ResponseCompletionOutcome] = [:]
    }

    private func statusResponse(active: Bool, terminalState: String? = nil) -> ChatStreamStatusResponse {
        ChatStreamStatusResponse(
            active: active,
            replayAvailable: nil,
            journal: terminalState.map { RunJournalStatus(terminalState: $0) }
        )
    }

    private func orphan(_ id: String, age: TimeInterval = 0, server: URL? = reconcilerServer) -> OrphanedLiveActivity {
        OrphanedLiveActivity(
            streamID: id, sessionID: "s-\(id)", sessionTitle: "Title",
            updatedAt: Self.reconcilerNow.addingTimeInterval(-age), server: server
        )
    }

    private func reconcile(
        _ orphans: [OrphanedLiveActivity], notifies: Bool = true, alreadyEnded: String? = nil,
        status: @escaping (String) -> ChatStreamStatusResponse?
    ) async -> Reconciled {
        var result = Reconciled()
        await LiveActivityReconciler.reconcileOrphanedActivities(
            orphans: orphans,
            server: Self.reconcilerServer,
            now: Self.reconcilerNow,
            notifiesOnCompletion: notifies,
            streamStatus: { result.checked.append($0); return status($0) },
            endOrphan: { orphan, _ in result.ended.append(orphan.streamID); return orphan.streamID != alreadyEnded },
            notify: { XCTAssertNil(result.notified.updateValue($1, forKey: $0.sessionID), "Notified twice") }
        )
        return result
    }

    func testReconcilerEndsOnlyStreamsTheServerReportsInactive() async {
        let result = await reconcile([orphan("done"), orphan("running"), orphan("errored")], notifies: false) {
            ["done": self.statusResponse(active: false), "running": self.statusResponse(active: true)][$0]
        }

        XCTAssertEqual(result.ended, ["done"])
        XCTAssertTrue(result.notified.isEmpty, "The foreground pass never notifies")
    }

    func testReconcilerEndsButDoesNotNotifyStaleOrFutureDatedCompletions() async {
        let stale = orphan("stale", age: LiveActivityReconciler.recentCompletionWindow + 1)
        let result = await reconcile([stale, orphan("future", age: -120)]) { _ in self.statusResponse(active: false) }

        XCTAssertEqual(result.ended.sorted(), ["future", "stale"])
        XCTAssertTrue(result.notified.isEmpty)
    }

    func testReconciledOutcomeMapsTerminalStateToStatus() {
        func status(_ terminalState: String?) -> AgentRunActivityStatus {
            LiveActivityReconciler.reconciledOutcome(forTerminalState: terminalState).status
        }
        XCTAssertEqual(status("completed"), .complete)
        XCTAssertEqual(status("errored"), .failed)
        XCTAssertEqual(status("interrupted-by-crash"), .failed)
        XCTAssertEqual(status("lost-worker-bookkeeping"), .failed)
        XCTAssertEqual(status("interrupted-by-user"), .cancelled)
        XCTAssertEqual(status("running"), .complete)
        XCTAssertEqual(status("unknown"), .complete)
        XCTAssertEqual(status(nil), .complete)
        XCTAssertEqual(status("a-state-we-have-never-seen"), .complete)
    }

    func testReconcilerNotifiesCompletedAndFailedButNotCancelledRunsOnColdLaunch() async {
        let states = ["failed": "errored", "done": "completed", "finalized": "completed", "stopped": "interrupted-by-user"]
        let result = await reconcile(["failed", "done", "finalized", "stopped"].map { orphan($0, age: 60) }, alreadyEnded: "finalized") {
            self.statusResponse(active: false, terminalState: states[$0])
        }

        XCTAssertEqual(result.ended.sorted(), ["done", "failed", "finalized", "stopped"])
        XCTAssertEqual(result.notified, ["s-done": .completed, "s-failed": .failed], "A run another path already ended is not announced twice")
    }

    func testReconcilerSkipsAnotherServersOrphanAndOnlyNotifiesForItsOwn() async {
        let result = await reconcile([
            orphan("own"), orphan("other", server: URL(string: "https://b.example.test")!), orphan("legacy", server: nil)
        ]) { _ in self.statusResponse(active: false, terminalState: "completed") }

        XCTAssertFalse(result.checked.contains("other"))
        XCTAssertEqual(result.notified, ["s-own": .completed])
    }

    func testStreamCanProgressAndEndWhileActivityKitIsReading() async {
        let reading = XCTestExpectation(description: "Reading activities")
        let resume = DispatchGroup()
        resume.enter()
        let manager = AgentLiveActivityManager(activitiesEnabled: { true }, activitySource: {
            reading.fulfill()
            XCTAssertEqual(resume.wait(timeout: .now() + 30), .success)
            return []
        })

        manager.start(sessionID: "session", server: server, sessionTitle: "Run", streamID: "stream")
        await awaitSignal(reading)
        manager.update(.waitingForApproval)
        XCTAssertEqual(manager.currentStateForTesting()?.status, .waitingForApproval)
        manager.end(status: .complete, activity: "Done")
        manager.update(.responding)
        XCTAssertNil(manager.drivenSessionID)
        resume.leave()
        await manager.waitForActivityTasks()
        XCTAssertNil(manager.currentStateForTesting())
    }

    @MainActor
    func testActiveConnectedStreamIDTracksLiveConnectionLifecycle() {
        let manager = AgentLiveActivityManager()

        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title", streamID: "stream-abc")
        XCTAssertEqual(manager.activeConnectedStreamID, "stream-abc")

        manager.markStale()
        XCTAssertNil(manager.activeConnectedStreamID)

        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title", streamID: "stream-abc")
        XCTAssertEqual(manager.activeConnectedStreamID, "stream-abc")

        manager.end(status: .complete, activity: "Response complete")
        XCTAssertNil(manager.activeConnectedStreamID)
    }

    @MainActor
    func testReusingAnActivityAdoptsTheEarliestKnownStart() throws {
        let manager = AgentLiveActivityManager()
        let discoveredAt = Date(timeIntervalSince1970: 1_000)
        let serverStart = discoveredAt.addingTimeInterval(-95)

        manager.start(
            sessionID: "session-1",
            server: server,
            sessionTitle: "Title",
            streamID: "stream-abc",
            startedAt: discoveredAt
        )
        XCTAssertEqual(manager.currentStateForTesting()?.startedAt, discoveredAt)

        manager.start(
            sessionID: "session-1",
            server: server,
            sessionTitle: "Title",
            streamID: "stream-abc",
            startedAt: serverStart
        )
        XCTAssertEqual(manager.currentStateForTesting()?.startedAt, serverStart)

        manager.start(
            sessionID: "session-1",
            server: server,
            sessionTitle: "Title",
            streamID: "stream-abc",
            startedAt: discoveredAt.addingTimeInterval(30)
        )
        XCTAssertEqual(manager.currentStateForTesting()?.startedAt, serverStart)
    }

    @MainActor
    func testSameIDsOnAnotherServerStartAFreshActivity() throws {
        let manager = AgentLiveActivityManager()
        let firstStart = Date(timeIntervalSince1970: 1_000)
        let laterStart = firstStart.addingTimeInterval(60)
        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title",
                      streamID: "stream-abc", startedAt: firstStart)
        manager.start(sessionID: "session-1", server: URL(string: "https://other.example")!, sessionTitle: "Title",
                      streamID: "stream-abc", startedAt: laterStart)
        XCTAssertEqual(manager.currentStateForTesting()?.startedAt, laterStart,
                       "Reusing would keep the first server's earlier start")
    }

    @MainActor
    func testRepeatedReasoningJoinsTheThrottleAndStillClearsStale() throws {
        let manager = AgentLiveActivityManager()
        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title", streamID: "stream-abc")

        for _ in 0..<100 { manager.update(.reasoning) }
        XCTAssertEqual(manager.immediateWriteCountForTesting, 1)

        manager.markStale()
        manager.update(.reasoning)
        manager.update(.reasoning)
        let state = try XCTUnwrap(manager.currentStateForTesting())
        XCTAssertEqual(state.status, .thinking)
        XCTAssertFalse(state.isStale)
        XCTAssertEqual(manager.immediateWriteCountForTesting, 3, "stale mark and the one clearing it")
    }

    @MainActor
    func testTokensStopRewritingTheExcerptOnceItsPrefixIsFull() throws {
        let manager = AgentLiveActivityManager()
        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title", streamID: "stream-abc")

        for _ in 0..<1_000 { manager.update(.token("word ")) }
        let full = try XCTUnwrap(manager.currentStateForTesting())
        XCTAssertEqual(full.responseExcerpt,
                       AgentRunActivitySanitizer.responseExcerpt(String(repeating: "word ", count: 1_000)))

        for _ in 0..<1_000 { manager.update(.token("more ")) }
        XCTAssertEqual(manager.currentStateForTesting(), full)

        manager.update(.reasoning)
        manager.update(.token("more "))
        var state = try XCTUnwrap(manager.currentStateForTesting())
        XCTAssertEqual(state.status, .responding)
        XCTAssertEqual(state.currentActivity, String(localized: "Writing response"))
        XCTAssertEqual(state.responseExcerpt, full.responseExcerpt)

        manager.update(.toolCompleted)
        manager.update(.token("more "))
        XCTAssertEqual(manager.currentStateForTesting()?.currentActivity, String(localized: "Writing response"))

        manager.markStale()
        manager.update(.token("more "))
        state = try XCTUnwrap(manager.currentStateForTesting())
        XCTAssertFalse(state.isStale)

        manager.update(.clearResponseExcerpt)
        manager.update(.token("next"))
        XCTAssertEqual(manager.currentStateForTesting()?.responseExcerpt, "next")
    }

    @MainActor
    func testLeadingWhitespaceDoesNotFillTheExcerptBuffer() throws {
        let manager = AgentLiveActivityManager()
        manager.start(sessionID: "session-1", server: server, sessionTitle: "Title", streamID: "stream-abc")

        for _ in 0..<1_000 { manager.update(.token(" \n\t")) }
        manager.update(.token("Hello"))
        let state = try XCTUnwrap(manager.currentStateForTesting())
        XCTAssertEqual(state.status, .responding)
        XCTAssertEqual(state.responseExcerpt, "Hello")
    }

    func testAHermesSessionPushesUnderItsStoredKey() {
        let hermes = AgentRunActivityAttributes(sessionID: "hermes:default:root", sessionTitle: "Run", startedAt: .now,
                                                server: server, pushSessionID: "tip")
        XCTAssertEqual(hermes.pushTarget, AgentRunActivityPushTarget(server: server, sessionID: "tip"))
        let older = AgentRunActivityAttributes(sessionID: "hermes:default:tip", sessionTitle: "Run", startedAt: .now,
                                               server: server)
        XCTAssertNil(older.pushTarget)
        let webui = AgentRunActivityAttributes(sessionID: "webui-session", sessionTitle: "Run", startedAt: .now, server: server)
        XCTAssertEqual(webui.pushTarget, AgentRunActivityPushTarget(server: server, sessionID: "webui-session"))
    }

    func testAHermesActivityFromThePreviousBuildStillDecodes() throws {
        let data = Data(#"{"sessionID":"hermes:default:tip","sessionTitle":"Run","streamID":"1790000000.5","startedAt":0,"server":"https://webui.example"}"#.utf8)
        let older = try JSONDecoder().decode(AgentRunActivityAttributes.self, from: data)
        XCTAssertEqual(older.server, server)
        XCTAssertNil(older.destinationURL)
        XCTAssertNil(older.pushSessionID)

        let link = try XCTUnwrap(HermesDeepLink.sessionURL(for: HermesSessionDestination(server: server, profile: "default", key: "tip")))
        let current = AgentRunActivityAttributes(sessionID: "hermes:default:tip", sessionTitle: "Run", startedAt: .now,
                                                 server: server, destinationURL: link, pushSessionID: "tip-2")
        let copy = try JSONDecoder().decode(AgentRunActivityAttributes.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(copy.destinationURL, link)
        XCTAssertEqual(copy.pushSessionID, "tip-2")
    }

    func testAHermesSessionsPushesFollowItsStoredKey() throws {
        let manager = AgentLiveActivityManager()
        let startedAt = Date(timeIntervalSince1970: 1_000)
        manager.startSession(sessionID: "hermes:default:root", server: server, destinationURL: nil, pushSessionID: "tip",
                             sessionTitle: "Run", turn: "1000.0", startedAt: startedAt)
        XCTAssertEqual(manager.drivenSessionID, "hermes:default:root")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip")

        manager.movePushSession(to: "tip-2")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip-2")
        manager.movePushSession(to: " ")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip-2")

        manager.update(.toolStarted(name: "terminal"))
        manager.startSession(sessionID: "hermes:default:root", server: server, destinationURL: nil, pushSessionID: "tip-3",
                             sessionTitle: "Run", turn: "1000.0", startedAt: startedAt)
        XCTAssertEqual(manager.currentStateForTesting()?.status, .runningCommand, "the same activity, not a new one")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip-3")
    }

    func testTheLiveListRunsEveryListedSessionThatIsNotIdle() {
        let items: [BotJSON] = [("a", "working"), ("b", "waiting"), ("c", "starting"), ("d", "streaming"),
                                ("e", "resuming"), ("f", "idle")].map { key, status in
            .object(["id": .string("runtime-\(key)"), "session_key": .string(key), "status": .string(status)])
        } + [.object(["id": .string("runtime-g"), "session_key": .string("g")]),
             .object(["id": .string("runtime-h"), "status": .string("working")])]
        XCTAssertEqual(LeftoverLiveActivitySettlement.runningKeys(items), ["a", "b", "c", "d", "e", "g"])
    }

    func testColdLaunchChecksUnpairedHermesRunsOnceAgainstTheLiveList() async throws {
        let paired = URL(string: "https://paired.example")!
        let other = URL(string: "https://other.example")!
        func hermes(_ id: String, key: String?, on server: URL, finished: Bool = false) -> LeftoverLiveActivity {
            LeftoverLiveActivity(id: id, attributes: AgentRunActivityAttributes(
                sessionID: "hermes:default:\(key ?? id)", sessionTitle: "Run", startedAt: .now, server: server,
                pushSessionID: key, requestedPush: server == paired ? true : nil), isFinished: finished)
        }
        func bot(_ id: String, on server: URL) throws -> LeftoverLiveActivity {
            var bot = try XCTUnwrap(AgentRunActivityBot(BotDestination(server: server, connectionID: UUID(), profile: "triage")))
            bot.pushSessionID = "bot-tip"
            return LeftoverLiveActivity(id: id, attributes: AgentRunActivityAttributes(
                sessionID: bot.key, sessionTitle: "Triage", startedAt: .now, bot: bot), isFinished: false)
        }
        let leftovers = [
            hermes("paired", key: "k-paired", on: paired),
            hermes("working", key: "k-working", on: server),
            hermes("waiting", key: "k-waiting", on: server),
            hermes("idle", key: "k-idle", on: server),
            hermes("absent", key: "k-absent", on: server),
            hermes("k-older", key: nil, on: server),
            hermes("other", key: "k-working", on: other),
            hermes("finished", key: "k-finished", on: server, finished: true),
            try bot("bot-paired", on: paired),
            try bot("bot-unpaired", on: server),
            LeftoverLiveActivity(id: "webui", attributes: AgentRunActivityAttributes(
                sessionID: "webui-session", sessionTitle: "Run", startedAt: .now, server: server), isFinished: false),
            LeftoverLiveActivity(id: "webui-finished", attributes: AgentRunActivityAttributes(
                sessionID: "webui-session", sessionTitle: "Run", startedAt: .now, server: server), isFinished: true)
        ]
        var reads = 0
        let actions = await LeftoverLiveActivitySettlement.actions(
            for: leftovers, isPaired: { $0 == paired }, hermesServer: server,
            runningKeys: { _ in reads += 1; return ["k-working", "k-waiting", "k-older"] }
        )
        XCTAssertEqual(actions, [.adopt, .keep, .keep, .endComplete, .endComplete, .keep, .keep, .retire,
                                 .adopt, .end, .keep, .retire])
        XCTAssertEqual(reads, 1, "one live-list read for every Hermes run on this server")
    }

    func testColdLaunchLeavesHermesRunsTheLiveListCannotSettle() async {
        let unpaired = LeftoverLiveActivity(id: "unpaired", attributes: AgentRunActivityAttributes(
            sessionID: "hermes:default:tip", sessionTitle: "Run", startedAt: .now, server: server, pushSessionID: "tip",
            requestedPush: true), isFinished: false)
        var reads = 0
        let failed = await LeftoverLiveActivitySettlement.actions(
            for: [unpaired], isPaired: { _ in false }, hermesServer: server, runningKeys: { _ in reads += 1; return nil })
        XCTAssertEqual(failed, [.keep])
        XCTAssertEqual(reads, 1)

        let cases: [(paired: URL?, hermes: URL?)] = [(server, nil), (nil, nil), (nil, URL(string: "https://other.example")!)]
        for (pairedServer, hermesServer) in cases {
            let actions = await LeftoverLiveActivitySettlement.actions(
                for: [unpaired], isPaired: { $0 == pairedServer }, hermesServer: hermesServer,
                runningKeys: { _ in reads += 1; return [] })
            XCTAssertEqual(actions, [pairedServer == nil ? .keep : .adopt])
        }
        XCTAssertEqual(reads, 1, "nothing to check, so nothing read")

        let keyless = LeftoverLiveActivity(id: "keyless", attributes: AgentRunActivityAttributes(
            sessionID: "hermes:default", sessionTitle: "Run", startedAt: .now, server: server), isFinished: false)
        let unknown = await LeftoverLiveActivitySettlement.actions(
            for: [keyless], isPaired: { _ in false }, hermesServer: server, runningKeys: { _ in ["tip"] })
        XCTAssertEqual(unknown, [.keep])
    }

    func testColdLaunchChecksPairedAndUnpairedHermesRunsAgainstTheLiveList() async {
        func hermes(_ key: String, requestedPush: Bool?, profile: String = "default") -> LeftoverLiveActivity {
            LeftoverLiveActivity(id: key, attributes: AgentRunActivityAttributes(
                sessionID: "hermes:\(profile):\(key)", sessionTitle: "Run", startedAt: .now, server: server,
                pushSessionID: key, requestedPush: requestedPush), isFinished: false)
        }
        var reads: [String] = []
        let actions = await LeftoverLiveActivitySettlement.actions(
            for: [hermes("pushed", requestedPush: true), hermes("pushed-done", requestedPush: true),
                  hermes("local-running", requestedPush: nil), hermes("local-done", requestedPush: nil),
                  hermes("work-running", requestedPush: true, profile: "work")],
            isPaired: { _ in true }, hermesServer: server,
            runningKeys: { profile in
                reads.append(profile)
                return profile == "work" ? ["work-running"] : ["pushed", "local-running"]
            }
        )
        XCTAssertEqual(actions, [.adopt, .endComplete, .keep, .endComplete, .adopt])
        XCTAssertEqual(reads.sorted(), ["default", "work"], "one live-list read per Profile")
    }

    func testForegroundEndsOnlyFinishedHermesRunsIncludingTheHeldOne() async throws {
        func hermes(_ key: String) -> LeftoverLiveActivity {
            LeftoverLiveActivity(id: key, attributes: AgentRunActivityAttributes(
                sessionID: "hermes:default:\(key)", sessionTitle: "Run", startedAt: .now, server: server,
                pushSessionID: key, requestedPush: true), isFinished: false)
        }
        var bot = try XCTUnwrap(AgentRunActivityBot(BotDestination(server: server, connectionID: UUID(), profile: "triage")))
        bot.pushSessionID = "bot-tip"
        let botLeftover = LeftoverLiveActivity(id: "bot", attributes: AgentRunActivityAttributes(
            sessionID: bot.key, sessionTitle: "Triage", startedAt: .now, bot: bot), isFinished: false)
        var heldEnded = 0
        var ended: [String] = []
        await AgentLiveActivityManager().endFinished(
            [hermes("held"), hermes("running"), hermes("done"), botLeftover], held: "held",
            checking: AgentLiveActivityManager.HermesRunCheck(server: server) { _ in ["running"] },
            endHeld: { heldEnded += 1 }, end: { ended.append($0.id) }
        )
        XCTAssertEqual(heldEnded, 1, "the activity this process holds ends through the manager")
        XCTAssertEqual(ended, ["done"], "a running run and a bot are never ended on foreground")
    }

    func testAMovedKeySurvivesARelaunch() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveActivityTests-\(UUID())"))
        let before = AgentLiveActivityManager(pushKeys: LiveActivityPushKeys(defaults: defaults))
        before.startSession(sessionID: "hermes:default:root", server: server, destinationURL: nil, pushSessionID: "tip",
                            sessionTitle: "Run", turn: "1000.0", startedAt: .now)
        before.movePushSession(to: "tip-2")

        let relaunched = AgentLiveActivityManager(pushKeys: LiveActivityPushKeys(defaults: defaults))
        func attributes(on server: URL) -> AgentRunActivityAttributes {
            AgentRunActivityAttributes(sessionID: "hermes:default:root", sessionTitle: "Run", streamID: "1000.0",
                                       startedAt: .now, server: server, pushSessionID: "tip")
        }
        let other = relaunched.leftover(id: "other", attributes: attributes(on: URL(string: "https://other.example")!),
                                        isFinished: false)
        XCTAssertEqual(other.pushSessionID, "tip")

        let leftover = relaunched.leftover(id: "moved", attributes: attributes(on: server), isFinished: false)
        var ended: [LeftoverLiveActivityAction] = []
        await relaunched.settle([leftover], checking: AgentLiveActivityManager.HermesRunCheck(server: server) { _ in ["tip-2"] },
                                isFinished: { _ in false }, adopt: { _ in false }, end: { ended.append($1) })
        XCTAssertEqual(ended, [], "the host still runs the moved key")

        let running = AgentRunActivityAttributes.ContentState.initial(sessionID: "hermes:default:root", sessionTitle: "Run")
        XCTAssertTrue(relaunched.restoreOwnership(attributes: attributes(on: server), state: running))
        XCTAssertEqual(relaunched.drivenPushSessionIDForTesting, "tip-2")
    }

    func testRemovingAServerEndsOnlyItsRunAndForgetsOnlyItsKeys() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveActivityTests-\(UUID())"))
        let running = try XCTUnwrap(URL(string: "https://h.test"))
        let neighbour = try XCTUnwrap(URL(string: "https://h.test:8443"))
        func savedKey(on server: URL) -> String? {
            LiveActivityPushKeys(defaults: defaults).pushTarget(for: AgentRunActivityAttributes(
                sessionID: "hermes:default:root", sessionTitle: "Run", streamID: "1000.0", startedAt: .now,
                server: server, pushSessionID: "tip"))?.sessionID
        }
        for (removed, kept) in [(neighbour, running), (running, neighbour)] {
            for server in [running, neighbour] {
                LiveActivityPushKeys(defaults: defaults).record("tip-2", for: .init(
                    server: server, sessionID: "hermes:default:root", streamID: "1000.0"))
            }
            let manager = AgentLiveActivityManager(pushKeys: LiveActivityPushKeys(defaults: defaults),
                                                   activitiesEnabled: { false }, activitySource: { [] })
            manager.startSession(sessionID: "hermes:default:root", server: running, destinationURL: nil,
                                 pushSessionID: "tip-2", sessionTitle: "Run", turn: "1000.0", startedAt: .now)

            await manager.endActivities(of: removed)

            XCTAssertEqual(manager.drivenSessionID, removed == running ? nil : "hermes:default:root")
            XCTAssertEqual(savedKey(on: removed), "tip")
            XCTAssertEqual(savedKey(on: kept), "tip-2")
        }
    }

    func testATurnEndingWithoutAnActivityForgetsItsMovedKey() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveActivityTests-\(UUID())"))
        let manager = AgentLiveActivityManager(pushKeys: LiveActivityPushKeys(defaults: defaults),
                                               activitiesEnabled: { false }, activitySource: { [] })
        func savedKey(turn: String) -> String? {
            LiveActivityPushKeys(defaults: defaults).pushTarget(for: AgentRunActivityAttributes(
                sessionID: "hermes:default:root", sessionTitle: "Run", streamID: turn, startedAt: .now,
                server: server, pushSessionID: "tip"))?.sessionID
        }
        func drive(turn: String, movingTo key: String) {
            manager.startSession(sessionID: "hermes:default:root", server: server, destinationURL: nil,
                                 pushSessionID: "tip", sessionTitle: "Run", turn: turn, startedAt: .now)
            manager.movePushSession(to: key)
        }

        drive(turn: "1000.0", movingTo: "tip-2")
        manager.end(status: .complete, activity: "Response complete")
        await manager.waitForActivityTasks()
        XCTAssertEqual(savedKey(turn: "1000.0"), "tip")

        drive(turn: "2000.0", movingTo: "tip-3")
        drive(turn: "3000.0", movingTo: "tip-4")
        await manager.waitForActivityTasks()
        XCTAssertEqual(savedKey(turn: "2000.0"), "tip", "a superseded turn releases its key")
        XCTAssertEqual(savedKey(turn: "3000.0"), "tip-4", "the newer driven turn keeps its key")
    }
}

private final class LiveActivityURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let ownerHeader = "X-Live-Activity-Test-Owner"
    private static let lock = NSLock()
    private static var storedHandler: Handler?
    private static var storedOwner: String?

    static var handler: Handler? {
        get { lock.withLock { storedHandler } }
        set { lock.withLock { storedHandler = newValue } }
    }

    static func makeSession() -> URLSession {
        let owner = UUID().uuidString
        lock.withLock { storedOwner = owner }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiveActivityURLProtocol.self]
        configuration.httpAdditionalHeaders = [ownerHeader: owner]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let (handler, owner) = Self.lock.withLock { (Self.storedHandler, Self.storedOwner) }
        guard let handler, request.value(forHTTPHeaderField: Self.ownerHeader) == owner else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
