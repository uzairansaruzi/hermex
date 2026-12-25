import SwiftUI
import XCTest
@testable import HermesMobile

@MainActor
final class KanbanLiveUpdateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearSavedKanbanBoards()
    }


    func testVisibleBoardStartsAtSnapshotCursorAndCoalescesEventBurst() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)

        XCTAssertEqual(stream.starts.first?.board, "main")
        XCTAssertEqual(stream.starts.first?.since, 11)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        stream.emit(Self.eventsFrame(cursor: 13, kind: "future.unknown.kind"))

        await until("the burst's refresh") { state.snapshot?.latestEventID == 13 }
        XCTAssertEqual(state.liveCursor, 13)
        XCTAssertEqual(client.board.requests.count, 2)
        XCTAssertNil(client.board.requests.last?.since)
        XCTAssertEqual(client.stats.count, 1)
        XCTAssertEqual(client.assignees.count, 1)
        state.setVisible(false)
    }

    func testLiveRefreshOfBoardOnScreenHidesTheLoadingRow() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.cursor12)], holding: 2...2)
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        await fulfillment(of: [client.board.calls(reaching: 2)], timeout: 5)

        XCTAssertTrue(state.isRefreshing)
        XCTAssertNotNil(state.snapshot)
        XCTAssertFalse(state.showsBoardLoadingRow)

        client.board.release(call: 2)
        await until("the refresh at cursor 12") { state.snapshot?.latestEventID == 12 && !state.isRefreshing }
        state.setVisible(false)
    }

    func testBurstDuringLiveRefreshQueuesOneFollowUpInsteadOfCancelling() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.cursor12), .success(.cursor14)], holding: 2...3)
        let stream = KanbanStreamSpy()
        let probe = RefreshingProbe()
        let state = makeState(client: client, stream: stream, sleep: { duration in
            probe.recordSleep()
            // test-wait: the 5 ms debounce runs for real; the test waits on the gated client.
            try await Task.sleep(for: duration)
        })
        probe.state = state

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        await fulfillment(of: [client.board.calls(reaching: 2)], timeout: 5)

        stream.emit(Self.eventsFrame(cursor: 13, kind: "task.updated"))
        stream.emit(Self.eventsFrame(cursor: 14, kind: "task.updated"))
        client.board.release(call: 2)

        await fulfillment(of: [client.board.calls(reaching: 3)], timeout: 5)
        XCTAssertEqual(state.snapshot?.latestEventID, 12)
        client.board.release(call: 3)
        await until("the refresh at cursor 14") { state.snapshot?.latestEventID == 14 && !state.isRefreshing }

        XCTAssertEqual(client.board.count, 3)
        XCTAssertEqual(client.stats.count, 1)
        XCTAssertEqual(client.assignees.count, 1)
        XCTAssertEqual(probe.refreshingAtEachSleep, [false, false])
        state.setVisible(false)
    }

    func testLiveRefreshThatSupersedesAPullFinishesItsStatsAndAssigneeReads() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.cursor12)], holding: 2...3)
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))

        let pull = Task { await state.refresh() }
        await fulfillment(of: [client.board.calls(reaching: 2)], timeout: 5)
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        await fulfillment(of: [client.board.calls(reaching: 3)], timeout: 5)
        client.board.release(call: 2)
        await pull.value
        client.board.release(call: 3)

        await fulfillment(of: [client.assignees.calls(reaching: 2)], timeout: 5)
        await until("the live refresh finishes") { !state.isRefreshing }
        XCTAssertEqual(client.stats.count, 2)
        state.setVisible(false)
    }

    func testSuspendDuringLiveRefreshDoesNotSwallowTheNextBurst() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.cursor12), .success(.cursor14), .success(.cursor15)], holding: 2...4)
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        await fulfillment(of: [client.board.calls(reaching: 2)], timeout: 5)

        state.setVisible(false)
        state.setVisible(true)
        stream.emit(.hello(cursor: 12, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 13, kind: "task.updated"))

        await fulfillment(of: [client.board.calls(reaching: 3)], timeout: 5)
        client.board.release(call: 2)
        await fulfillment(of: [client.board.releases(reaching: 1)], timeout: 5)

        stream.emit(Self.eventsFrame(cursor: 15, kind: "task.updated"))
        client.board.release(call: 3)
        await fulfillment(of: [client.board.calls(reaching: 4)], timeout: 5)
        XCTAssertEqual(state.snapshot?.latestEventID, 14)
        client.board.release(call: 4)
        await until("the refresh at cursor 15") { state.snapshot?.latestEventID == 15 && !state.isRefreshing }
        state.setVisible(false)
    }

    func testReturningFromCardResumesStreamFromAdvancedCursorWithoutReload() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        stream.emit(Self.eventsFrame(cursor: 13, kind: "task.updated"))
        await until("the burst's refresh") { state.snapshot?.latestEventID == 13 }
        XCTAssertEqual(state.liveCursor, 13)

        state.setVisible(false)
        await state.loadIfNeeded()
        state.setVisible(true)

        XCTAssertEqual(stream.starts.count, 2)
        XCTAssertEqual(stream.starts.last?.since, 13)
        XCTAssertEqual(client.board.count, 2)
        state.setVisible(false)
    }

    func testReturningFromCardRefreshesBoardWhenPopCancelledLiveRefresh() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(
            client: client,
            stream: stream,
            timing: KanbanLiveUpdateTiming(
                coalescingDelay: .seconds(60),
                reconnectDelays: [.milliseconds(5)],
                pollingInterval: .seconds(60),
                failuresBeforePolling: 3
            )
        )

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        stream.emit(Self.eventsFrame(cursor: 13, kind: "task.updated"))
        XCTAssertEqual(state.liveCursor, 13)

        state.setVisible(false)
        await state.loadIfNeeded()
        state.setVisible(true)

        XCTAssertEqual(state.snapshot?.latestEventID, 13)
        XCTAssertEqual(client.board.requests.count, 2)
        XCTAssertNil(client.board.requests.last?.since)
        XCTAssertEqual(stream.starts.last?.since, 13)
        state.setVisible(false)
    }

    func testRepeatedFailuresFallBackToPollingWithoutRequestStorm() async throws {
        let client = makeClient(
            boardResults: [.success(.rich), .success(.newer)],
            eventsResult: .success(.events(cursor: 13))
        )
        let stream = KanbanStreamSpy()
        let polling = PollingProbe()
        let state = makeState(
            client: client,
            stream: stream,
            timing: KanbanLiveUpdateTiming(
                coalescingDelay: .milliseconds(5),
                reconnectDelays: [.zero, .zero],
                pollingInterval: PollingProbe.interval,
                failuresBeforePolling: 3
            ),
            sleep: { duration in try await polling.sleep(duration) }
        )

        await state.load()
        state.setVisible(true)
        stream.failCurrent()
        await until("the first reconnect") { stream.starts.count == 2 }
        stream.failCurrent()
        await until("the second reconnect") { stream.starts.count == 3 }
        stream.failCurrent()

        await until("live updates are delayed") { state.liveUpdatesDelayed }
        await fulfillment(of: [client.board.calls(reaching: 2)], timeout: 5)
        await until("the second polling interval") { polling.intervalsStarted == 2 }
        XCTAssertEqual(client.events.count, 1)
        XCTAssertEqual(state.liveCursor, 13)
        XCTAssertEqual(stream.starts.count, 3)
        state.setVisible(false)
    }

    func testDisconnectPreservesSnapshotAndFullRefreshRecoversBeforeActionSeam() async {
        let client = makeClient(boardResults: [
            .success(.rich),
            .failure(APIError.network(underlying: URLError(.notConnectedToInternet))),
            .success(.newer)
        ])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        stream.emit(.hello(cursor: 11, board: "main"))
        let loadedCards = state.allCards

        await state.refresh()

        XCTAssertTrue(state.isOffline)
        XCTAssertTrue(state.loadedDetailIsStale)
        XCTAssertEqual(state.allCards, loadedCards)
        XCTAssertFalse(state.canUseServerAuthoritativeActions)

        await state.refresh()

        XCTAssertFalse(state.isOffline)
        XCTAssertFalse(state.loadedDetailIsStale)
        XCTAssertEqual(state.snapshot?.latestEventID, 13)
        XCTAssertTrue(state.canUseServerAuthoritativeActions)
        XCTAssertEqual(stream.starts.count, 2)
        state.setVisible(false)
    }

    func testBackgroundSuspendsAndForegroundReconcilesBeforeRestartingStream() async {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        XCTAssertEqual(stream.starts.count, 1)

        await state.setScenePhase(.background)
        XCTAssertGreaterThanOrEqual(stream.stopCount, 1)
        stream.emit(.events(events: [], cursor: 99, frameID: 99), startIndex: 0)
        XCTAssertEqual(state.liveCursor, 11)

        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.requests.count, 2)
        XCTAssertEqual(client.board.requests.last?.since, 11)
        XCTAssertEqual(state.snapshot?.latestEventID, 13)
        XCTAssertEqual(client.boards.count, 2)
        XCTAssertEqual(client.stats.count, 2)
        XCTAssertEqual(client.assignees.count, 2)
        XCTAssertEqual(stream.starts.count, 2)
        state.setVisible(false)
    }

    func testInactiveOverlayKeepsStreamAndBoardWithoutRequests() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        let stopCount = stream.stopCount
        let revision = state.detailRefreshRevision

        await state.setScenePhase(.inactive)
        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.count, 1)
        XCTAssertEqual(client.boards.count, 1)
        XCTAssertEqual(client.stats.count, 1)
        XCTAssertEqual(stream.stopCount, stopCount)
        XCTAssertEqual(stream.starts.count, 1)
        XCTAssertEqual(state.detailRefreshRevision, revision)

        stream.emit(Self.eventsFrame(cursor: 12, kind: "task.updated"))
        await until("the event's refresh") { state.snapshot?.latestEventID == 13 }
        state.setVisible(false)
    }

    func testForegroundWithoutNewEventsKeepsBoardAndResumesFromCursor() async {
        let client = makeClient(boardResults: [.success(.rich), .success(.unchanged(latest: 11))])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        let snapshot = state.snapshot
        let revision = state.detailRefreshRevision

        await state.setScenePhase(.background)
        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.requests.count, 2)
        XCTAssertEqual(client.board.requests.last?.since, 11)
        XCTAssertEqual(client.boards.count, 1)
        XCTAssertEqual(client.stats.count, 1)
        XCTAssertEqual(client.assignees.count, 1)
        XCTAssertEqual(state.snapshot, snapshot)
        XCTAssertEqual(state.detailRefreshRevision, revision)
        XCTAssertFalse(state.isRefreshing)
        XCTAssertEqual(stream.starts.count, 2)
        XCTAssertEqual(stream.starts.last?.since, 11)
        state.setVisible(false)
    }

    func testUnchangedForegroundRetriesStatsThatFailedEarlier() async {
        let client = makeClient(boardResults: [.success(.rich), .success(.unchanged(latest: 11))])
        client.stats.replies([.failure(APIError.network(underlying: URLError(.timedOut))), .success(kanbanDecode("{}"))])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        XCTAssertNil(state.stats)

        await state.setScenePhase(.background)
        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.requests.last?.since, 11)
        XCTAssertEqual(client.stats.count, 2)
        XCTAssertNotNil(state.stats)
        XCTAssertFalse(state.capabilityWarnings.contains(.statsUnavailable))
        state.setVisible(false)
    }

    func testForegroundAfterFailedFilterRefreshReloadsWithoutCursor() async {
        let client = makeClient(boardResults: [
            .success(.rich),
            .failure(APIError.http(statusCode: 500, body: nil)),
            .success(.newer)
        ])
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        await state.setTenantFilter("acme")
        XCTAssertTrue(state.refreshFailed)
        XCTAssertEqual(state.snapshot?.latestEventID, 11)

        await state.setScenePhase(.background)
        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.requests.count, 3)
        XCTAssertEqual(client.board.requests.last?.tenant, "acme")
        XCTAssertNil(client.board.requests.last?.since)
        XCTAssertEqual(state.snapshot?.latestEventID, 13)
        XCTAssertFalse(state.refreshFailed)
        state.setVisible(false)
    }

    func testForegroundBoardCollectionFailureStillRefreshesAndRestartsStream() async {
        let client = makeClient(
            boardResults: [.success(.rich), .success(.newer)],
            boardsResults: [.success(.single), .success(.incomplete)]
        )
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        await state.setScenePhase(.background)

        await state.setScenePhase(.active)

        XCTAssertEqual(client.board.count, 2)
        XCTAssertEqual(state.snapshot?.latestEventID, 13)
        XCTAssertEqual(stream.starts.count, 2)
        XCTAssertTrue(state.refreshFailed)
        XCTAssertFalse(state.canUseServerAuthoritativeActions)
        state.setVisible(false)
    }

    func testForegroundRefreshCannotStopNewBoardStreamAfterBoardSwitch() async throws {
        let client = makeClient(boards: .multiple, boardResults: [.success(.rich), .success(.newer), .success(.release)])
        let foregroundRead = client.board.hold(call: 2)
        let stream = KanbanStreamSpy()
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client,
            streamClient: stream,
            timing: KanbanLiveUpdateTiming(
                coalescingDelay: .milliseconds(5),
                reconnectDelays: [.milliseconds(5)],
                pollingInterval: .seconds(60),
                failuresBeforePolling: 3
            )
        )

        await state.load()
        state.setVisible(true)
        await state.setScenePhase(.background)

        let foreground = Task { await state.setScenePhase(.active) }
        await fulfillment(of: [foregroundRead], timeout: 5)
        await state.selectBoard("release")
        let stopCountAfterSwitch = stream.stopCount

        client.board.release(call: 2)
        await foreground.value

        XCTAssertEqual(state.selectedBoardSlug, "release")
        XCTAssertEqual(stream.starts.last?.board, "release")
        XCTAssertEqual(stream.stopCount, stopCountAfterSwitch)
        state.setVisible(false)
    }

    func testBoardSwitchTearsDownOldGenerationAndReconnectsPinnedToNewBoard() async throws {
        let client = makeClient(
            boards: .multiple,
            boardResults: [.success(.rich), .success(.release), .success(.releaseUpdated)]
        )
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream)

        await state.load()
        state.setVisible(true)
        await state.selectBoard("release")

        XCTAssertEqual(stream.starts.count, 2)
        XCTAssertEqual(stream.starts.last?.board, "release")
        XCTAssertEqual(stream.starts.last?.since, 20)
        stream.emit(.events(events: [], cursor: 99, frameID: 99), startIndex: 0)
        XCTAssertEqual(state.liveCursor, 20)
        stream.emit(Self.eventsFrame(cursor: 21, kind: "task.created"))

        await until("the new Board's refresh") { state.snapshot?.latestEventID == 21 }
        XCTAssertEqual(client.board.count, 3)
        state.setVisible(false)
    }

    func testPullToRefreshRetriesDelayedStreamAndNoticeClearsOnlyAfterHello() async throws {
        let client = makeClient(boardResults: [.success(.rich), .success(.newer)])
        let stream = KanbanStreamSpy()
        let state = makeState(
            client: client,
            stream: stream,
            timing: KanbanLiveUpdateTiming(
                coalescingDelay: .milliseconds(5),
                reconnectDelays: [.zero, .zero],
                pollingInterval: .seconds(60),
                failuresBeforePolling: 3
            )
        )

        await state.load()
        state.setVisible(true)
        for expectedStarts in 2...3 {
            stream.failCurrent()
            await until("reconnect \(expectedStarts - 1)") { stream.starts.count == expectedStarts }
        }
        stream.failCurrent()
        await until("live updates are delayed") { state.liveUpdatesDelayed }

        await state.refresh()

        XCTAssertTrue(state.liveUpdatesDelayed)
        XCTAssertEqual(stream.starts.count, 4)
        stream.emit(.hello(cursor: 13, board: "main"))
        XCTAssertFalse(state.liveUpdatesDelayed)
        state.setVisible(false)
    }

    func testPollingDelayDoesNotRetainFeatureState() async throws {
        let client = makeClient(boardResults: [.success(.rich)])
        let stream = KanbanStreamSpy()
        var state: KanbanFeatureState? = makeState(
            client: client,
            stream: stream,
            timing: KanbanLiveUpdateTiming(
                coalescingDelay: .milliseconds(5),
                reconnectDelays: [.zero, .zero],
                pollingInterval: .seconds(60),
                failuresBeforePolling: 3
            )
        )

        await state?.load()
        state?.setVisible(true)
        for expectedStarts in 2...3 {
            stream.failCurrent()
            await until("reconnect \(expectedStarts - 1)") { stream.starts.count == expectedStarts }
        }
        stream.failCurrent()
        await until("live updates are delayed") { state?.liveUpdatesDelayed == true }

        let released = expectation(description: "the state is released")
        expectDeallocation(of: try XCTUnwrap(state), released)
        state = nil
        await fulfillment(of: [released], timeout: 5)
    }

    func testThreeHermesFailuresPollTheBoardUntilTheSocketOpensAgain() async {
        let client = makeClient(boardResults: [.success(.rich), .success(.unchanged(latest: 11))], backend: .hermes)
        let stream = KanbanStreamSpy()
        let clock = ScriptedClock(parking: [Self.pollingInterval])
        let state = makeState(client: client, stream: stream, timing: Self.hermesTiming, sleep: clock.sleep)

        await state.load()
        state.setVisible(true)
        for failure in 1...3 {
            stream.failCurrent()
            await until("reconnect \(failure)") { stream.starts.count == failure + 1 }
        }
        XCTAssertTrue(state.liveUpdatesDelayed)
        await until("the first poll waits") { clock.parkedCount(Self.pollingInterval) == 1 }

        clock.resume(Self.pollingInterval)
        await until("the poll's reload, then the next wait") { clock.durations.filter { $0 == Self.pollingInterval }.count == 2 }
        XCTAssertEqual(client.board.requests.map(\.since), [nil, 11], "the poll asks whether the Board moved past the one on screen")
        XCTAssertEqual(state.allCards.map(\.cardID), ["CARD-1"], "an unmoved Board stays as it is")
        XCTAssertTrue(state.liveUpdatesDelayed)

        stream.emit(.opened)
        XCTAssertFalse(state.liveUpdatesDelayed)
        await until("polling stops") { clock.parkedCount(Self.pollingInterval) == 0 }
        XCTAssertEqual(clock.cancelledCount, 1)
        state.setVisible(false)
    }

    func testAHermesPollAfterARefusedForegroundCheckReopensTheSocket() async {
        let client = makeClient(boardResults: [
            .success(.rich),
            .failure(BotFailure.rejected(502)),
            .success(.unchanged(latest: 11))
        ], backend: .hermes)
        let stream = KanbanStreamSpy()
        let clock = ScriptedClock(parking: [Self.pollingInterval])
        let state = makeState(client: client, stream: stream, timing: Self.hermesTiming, sleep: clock.sleep)

        await state.load()
        state.setVisible(true)
        stream.emit(.opened)
        await state.setScenePhase(.background)
        await state.setScenePhase(.active)
        XCTAssertTrue(state.refreshFailed)
        XCTAssertFalse(state.isOffline)
        XCTAssertEqual(stream.starts.count, 1, "the refused check opens no socket")
        await until("the poll waits") { clock.parkedCount(Self.pollingInterval) == 1 }

        clock.resume(Self.pollingInterval)
        await until("the poll reopens the socket") { stream.starts.count == 2 }
        XCTAssertEqual(stream.starts.last, .init(board: "main", since: 11))
        XCTAssertFalse(state.refreshFailed)
        state.setVisible(false)
    }

    func testAHermesBoardReloadBelowTheCursorResetsItAndReconnects() async {
        let client = makeClient(boardResults: [.success(.rich), .success(.recreated)], backend: .hermes)
        let stream = KanbanStreamSpy()
        let state = makeState(client: client, stream: stream, sleep: ScriptedClock().sleep)

        await state.load()
        state.setVisible(true)
        stream.emit(.opened)
        stream.emit(Self.socketFrame(cursor: 14))

        await until("the socket reopens at the lower cursor") { stream.starts.count == 2 }
        XCTAssertEqual(state.liveCursor, 3)
        XCTAssertEqual(stream.starts.last, .init(board: "main", since: 3))
        XCTAssertEqual(state.snapshot?.latestEventID, 3)
        state.setVisible(false)
    }

    func testADeadHermesSocketReconnectsOnAFreshTicketAtTheCurrentCursor() async throws {
        let host = KanbanSocketHost()
        let socketClock = ScriptedClock(parking: [.seconds(25)])
        let stateClock = ScriptedClock()
        let client = makeClient(boardResults: [.success(.rich), .success(.cursor12)], backend: .hermes)
        let state = KanbanFeatureState(
            server: URL(string: "https://hermes-home.example")!,
            client: client,
            streamClient: KanbanWebSocketEventClient(http: host.connection(), options: .init(
                sleep: socketClock.sleep, socketFactory: host.script.makeSocket)),
            sleep: stateClock.sleep
        )

        await state.load()
        state.setVisible(true)
        await until("the first ping") { host.script.pingCount(0) == 1 }
        host.script.pong(0)
        host.script.deliver(Self.socketText(cursor: 12), on: 0)
        await until("the frame's reload") { state.snapshot?.latestEventID == 12 }

        socketClock.resume(.seconds(25))
        await until("the second ping") { host.script.pingCount(0) == 2 }
        socketClock.resume(.seconds(25))
        await until("the reconnect") { host.script.upgrades.count == 2 }

        XCTAssertTrue(host.script.isClosed(0))
        XCTAssertEqual(stateClock.durations, [.milliseconds(300), .seconds(1)], "the frame's debounce, then the first reconnect's 1 s")
        let upgrade = try XCTUnwrap(host.script.upgrades.last)
        XCTAssertEqual(upgrade.url?.queryValue("since"), "12")
        XCTAssertEqual(upgrade.url?.queryValue("ticket"), "ticket-2")
        XCTAssertEqual(HermesHostFixture.count("/api/auth/ws-ticket"), 2)
        state.setVisible(false)
        await until("leaving closes the socket") { host.script.isClosed(1) }
    }

    func testEachHermesConnectMintsATicketForTheBoardsSocketWithTheSavedHeadersAndNoSubprotocol() async throws {
        let host = KanbanSocketHost()
        let events = KanbanSocketEvents()
        let client = KanbanWebSocketEventClient(http: host.connection(headers: [CustomHeader(name: "X-Access", value: "token")]),
                                                options: .init(sleep: ScriptedClock(parking: [.seconds(25)]).sleep,
                                                               socketFactory: host.script.makeSocket))

        client.start(board: "release board", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("the first upgrade") { host.script.upgrades.count == 1 }
        client.stop()
        client.start(board: "main", since: 12, onFrame: events.frame, onFailure: events.failure)
        await until("the second upgrade") { host.script.upgrades.count == 2 }

        let upgrades = host.script.upgrades
        XCTAssertEqual(upgrades.map { $0.url?.absoluteString }, [
            "wss://hermes.example/api/plugins/kanban/events?board=release%20board&since=11&ticket=ticket-1",
            "wss://hermes.example/api/plugins/kanban/events?board=main&since=12&ticket=ticket-2"
        ])
        for upgrade in upgrades {
            XCTAssertNil(upgrade.value(forHTTPHeaderField: "Sec-WebSocket-Protocol"), "the host echoes no subprotocol")
            XCTAssertEqual(upgrade.value(forHTTPHeaderField: "X-Access"), "token")
        }
        XCTAssertEqual(HermesHostFixture.count("/api/auth/ws-ticket"), 2)
        XCTAssertTrue(events.frames.isEmpty)
        XCTAssertEqual(events.failures, 0)
        client.stop()
    }

    func testA403OnTheHermesUpgradeTriesOneFreshTicketBeforeFailing() async {
        let host = KanbanSocketHost()
        host.script.refusals = [0: BotFailure.upgradeRefused(403), 1: BotFailure.upgradeRefused(403)]
        let events = KanbanSocketEvents()
        let client = KanbanWebSocketEventClient(http: host.connection(),
                                                options: .init(sleep: ScriptedClock(parking: [.seconds(25)]).sleep,
                                                               socketFactory: host.script.makeSocket))

        client.start(board: "main", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("the failure") { events.failures == 1 }

        XCTAssertEqual(host.script.upgrades.compactMap { $0.url?.queryValue("ticket") }, ["ticket-1", "ticket-2"])
        XCTAssertTrue(events.frames.isEmpty)
        client.start(board: "main", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("a later start's upgrade") { host.script.upgrades.count == 3 }
        await until("the later start opens") { host.script.pingCount(2) == 1 }
        host.script.pong(2)
        await until("open") { events.frames == [.opened] }
        XCTAssertEqual(events.failures, 1, "a 403 retry belongs to one start")
        client.stop()
    }

    func testAHermesSocketPingsEveryTwentyFiveSecondsAndAFrameCountsAsAPong() async {
        let host = KanbanSocketHost()
        let clock = ScriptedClock(parking: [.seconds(25)])
        let events = KanbanSocketEvents()
        let client = KanbanWebSocketEventClient(http: host.connection(),
                                                options: .init(sleep: clock.sleep, socketFactory: host.script.makeSocket))

        client.start(board: "main", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("the first ping") { host.script.pingCount(0) == 1 }
        XCTAssertTrue(events.frames.isEmpty, "the upgrade is not open until its first pong")
        host.script.pong(0)
        await until("open") { events.frames == [.opened] }

        await until("keepalive sleep before second ping") { clock.parkedCount(.seconds(25)) == 1 }
        clock.resume(.seconds(25))
        await until("the second ping") { host.script.pingCount(0) == 2 }
        host.script.deliver(#"{"events":[{"id":12,"task_id":"t_1","kind":"status","future":1}],"cursor":12,"future":true}"#, on: 0)
        await until("the frame") { events.frames.count == 2 }
        await until("keepalive sleep before third ping") { clock.parkedCount(.seconds(25)) == 1 }
        clock.resume(.seconds(25))
        await until("the third ping") { host.script.pingCount(0) == 3 }
        XCTAssertEqual(events.failures, 0, "a frame since the last ping keeps the socket")
        await until("keepalive sleep before timeout") { clock.parkedCount(.seconds(25)) == 1 }
        clock.resume(.seconds(25))
        await until("the failure") { events.failures == 1 }

        XCTAssertTrue(host.script.isClosed(0))
        guard case let .events(frameEvents, cursor, _) = events.frames[1] else {
            return XCTFail("Expected an events frame, got \(events.frames[1])")
        }
        XCTAssertEqual(cursor, 12)
        XCTAssertEqual(frameEvents.map(\.eventID), [12], "unknown keys are ignored")
        XCTAssertEqual(clock.durations, Array(repeating: .seconds(25), count: 3))
        client.stop()
    }

    func testAStoppedHermesSocketReportsNothingMore() async {
        let host = KanbanSocketHost()
        let events = KanbanSocketEvents()
        let client = KanbanWebSocketEventClient(http: host.connection(),
                                                options: .init(sleep: ScriptedClock(parking: [.seconds(25)]).sleep,
                                                               socketFactory: host.script.makeSocket))
        client.start(board: "main", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("the first ping") { host.script.pingCount(0) == 1 }
        host.script.pong(0)
        await until("open") { events.frames == [.opened] }

        client.stop()
        await until("the socket closes") { host.script.isClosed(0) }
        client.start(board: "main", since: 11, onFrame: events.frame, onFailure: events.failure)
        await until("the next socket's ping") { host.script.pingCount(1) == 1 }
        host.script.pong(1)
        await until("the next socket opens") { events.frames.count == 2 }

        XCTAssertEqual(events.frames, [.opened, .opened])
        XCTAssertEqual(events.failures, 0)
        client.stop()
    }

    private func makeClient(
        boards: KanbanBoardsResponse = .single,
        boardResults: [Result<KanbanBoardSnapshot, Error>],
        eventsResult: Result<KanbanEventsEnvelope, Error> = .success(.events(cursor: 11)),
        boardsResults: [Result<KanbanBoardsResponse, Error>]? = nil,
        holding held: ClosedRange<Int>? = nil,
        backend: KanbanBackend = .webui
    ) -> KanbanFake {
        let client = KanbanFake(backend: backend)
        client.boards.replies(boardsResults ?? [.success(boards)])
        client.board.replies(boardResults)
        client.events.replies([eventsResult])
        held?.forEach { client.board.hold(call: $0) }
        return client
    }

    private func makeState(
        client: any KanbanDataClient,
        stream: KanbanStreamSpy,
        timing: KanbanLiveUpdateTiming = KanbanLiveUpdateTiming(
            coalescingDelay: .milliseconds(5),
            reconnectDelays: [.milliseconds(5), .milliseconds(5)],
            pollingInterval: .seconds(60),
            failuresBeforePolling: 3
        ),
        sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void = { duration in
            // test-wait: 5 ms debounces and reconnects run for real and longer delays never elapse in a test; tests wait on signals.
            try await Task.sleep(for: duration)
        }
    ) -> KanbanFeatureState {
        KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client,
            streamClient: stream,
            timing: timing,
            sleep: sleep
        )
    }

    private static let pollingInterval = Duration.seconds(60)
    private static let hermesTiming = KanbanLiveUpdateTiming(
        coalescingDelay: .milliseconds(300),
        reconnectDelays: KanbanLiveUpdateTiming.production.reconnectDelays,
        pollingInterval: pollingInterval,
        failuresBeforePolling: 3
    )

    private static func socketText(cursor: Int) -> String {
        #"{"events":[{"id":\#(cursor),"task_id":"t_9b1c2d3e","run_id":null,"kind":"status","payload":{"status":"ready"},"created_at":1791251517}],"cursor":\#(cursor)}"#
    }

    private static func socketFrame(cursor: Int) -> KanbanStreamFrame {
        KanbanStreamFrameDecoder.decodeSocketFrame(Data(socketText(cursor: cursor).utf8))
    }

    private func until(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                       _ condition: @escaping @MainActor () -> Bool) async {
        await waitUntil(description, timeout: 10, file: file, line: line, condition)
    }

    private static func eventsFrame(cursor: Int, kind: String) -> KanbanStreamFrame {
        KanbanStreamFrameDecoder.decode(
            eventType: "events",
            data: #"{"events":[{"id":\#(cursor),"task_id":"CARD-1","kind":"\#(kind)","payload":{"value":"private"}}],"cursor":\#(cursor)}"#,
            frameID: String(cursor)
        )
    }
}

@MainActor @Observable
private final class KanbanStreamSpy: KanbanEventStreamingClient {
    struct Start: Equatable {
        let board: String
        let since: Int
    }

    private(set) var starts: [Start] = []
    private(set) var stopCount = 0
    @ObservationIgnored private var frameCallbacks: [@MainActor (KanbanStreamFrame) -> Void] = []
    @ObservationIgnored private var failureCallbacks: [@MainActor () -> Void] = []

    func start(
        board: String,
        since: Int,
        onFrame: @escaping @MainActor (KanbanStreamFrame) -> Void,
        onFailure: @escaping @MainActor () -> Void
    ) {
        starts.append(Start(board: board, since: since))
        frameCallbacks.append(onFrame)
        failureCallbacks.append(onFailure)
    }

    func stop() { stopCount += 1 }

    func emit(_ frame: KanbanStreamFrame, startIndex: Int? = nil) {
        guard !frameCallbacks.isEmpty else { return }
        frameCallbacks[startIndex ?? (frameCallbacks.count - 1)](frame)
    }

    func failCurrent() {
        failureCallbacks.last?()
    }
}

@MainActor @Observable
private final class ScriptedClock {
    private(set) var durations: [Duration] = []
    private(set) var cancelledCount = 0
    @ObservationIgnored private let parking: Set<Duration>
    private var parked: [(id: Int, duration: Duration, continuation: CheckedContinuation<Void, Error>)] = []

    init(parking: Set<Duration> = []) {
        self.parking = parking
    }

    var sleep: @MainActor @Sendable (Duration) async throws -> Void {
        { [self] duration in try await self.wait(duration) }
    }

    func parkedCount(_ duration: Duration) -> Int {
        parked.filter { $0.duration == duration }.count
    }

    func resume(_ duration: Duration, file: StaticString = #filePath, line: UInt = #line) {
        guard let index = parked.firstIndex(where: { $0.duration == duration }) else {
            return XCTFail("No \(duration) sleep is waiting", file: file, line: line)
        }
        parked.remove(at: index).continuation.resume()
    }

    private func wait(_ duration: Duration) async throws {
        durations.append(duration)
        guard parking.contains(duration) else {
            await Task.yield()
            try Task.checkCancellation()
            return
        }
        let id = durations.count
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                parked.append((id, duration, continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        guard let index = parked.firstIndex(where: { $0.id == id }) else { return }
        cancelledCount += 1
        parked.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

@MainActor
private final class KanbanSocketHost {
    let script = KanbanSocketScript()
    private let id = UUID()

    func record(headers: [CustomHeader]? = nil) -> BotConnection {
        var record = BotConnection(id: id, name: "Host", address: URL(string: "https://hermes.example")!,
                                   username: "user", password: "secret")
        record.headers = headers
        return record
    }

    func connection(headers: [CustomHeader]? = nil) -> HermesConnection {
        var minted = 0
        return HermesConnection(connection: record(headers: headers), configuration: HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/auth/ws-ticket" else { return nil }
            minted += 1
            return .json(200, .object(["ticket": .string("ticket-\(minted)"), "ttl_seconds": .number(30)]))
        })
    }
}

@MainActor @Observable
private final class KanbanSocketScript {
    private(set) var upgrades: [URLRequest] = []
    var refusals: [Int: Error] = [:]
    private var pings: [Int: Int] = [:]
    private var closed: Set<Int> = []
    @ObservationIgnored private var parkedPings: [Int: [CheckedContinuation<Void, Error>]] = [:]
    @ObservationIgnored private var parkedReads: [Int: CheckedContinuation<URLSessionWebSocketTask.Message, Error>] = [:]
    @ObservationIgnored private var queuedFrames: [Int: [String]] = [:]

    var makeSocket: (URLRequest) -> any KanbanSocket {
        { [unowned self] upgrade in
            self.upgrades.append(upgrade)
            return ScriptedKanbanSocket(index: self.upgrades.count - 1, script: self)
        }
    }

    func pingCount(_ socket: Int) -> Int { pings[socket, default: 0] }
    func isClosed(_ socket: Int) -> Bool { closed.contains(socket) }

    func pong(_ socket: Int, file: StaticString = #filePath, line: UInt = #line) {
        guard var waiting = parkedPings[socket], !waiting.isEmpty else {
            return XCTFail("No ping is waiting on socket \(socket)", file: file, line: line)
        }
        let ping = waiting.removeFirst()
        parkedPings[socket] = waiting
        ping.resume()
    }

    func deliver(_ text: String, on socket: Int) {
        guard !closed.contains(socket) else { return }
        if let read = parkedReads.removeValue(forKey: socket) {
            read.resume(returning: .string(text))
        } else {
            queuedFrames[socket, default: []].append(text)
        }
    }

    fileprivate func ping(_ socket: Int, _ continuation: CheckedContinuation<Void, Error>) {
        pings[socket, default: 0] += 1
        if let refusal = refusals[socket] { return continuation.resume(throwing: refusal) }
        guard !closed.contains(socket) else { return continuation.resume(throwing: URLError(.cancelled)) }
        parkedPings[socket, default: []].append(continuation)
    }

    fileprivate func read(_ socket: Int, _ continuation: CheckedContinuation<URLSessionWebSocketTask.Message, Error>) {
        if let refusal = refusals[socket] { return continuation.resume(throwing: refusal) }
        guard !closed.contains(socket) else { return continuation.resume(throwing: URLError(.cancelled)) }
        if var queued = queuedFrames[socket], !queued.isEmpty {
            let text = queued.removeFirst()
            queuedFrames[socket] = queued
            return continuation.resume(returning: .string(text))
        }
        parkedReads[socket] = continuation
    }

    fileprivate func close(_ socket: Int) {
        closed.insert(socket)
        parkedReads.removeValue(forKey: socket)?.resume(throwing: URLError(.cancelled))
        for ping in parkedPings.removeValue(forKey: socket) ?? [] { ping.resume(throwing: URLError(.cancelled)) }
    }
}

private final class ScriptedKanbanSocket: KanbanSocket, @unchecked Sendable {
    let index: Int
    let script: KanbanSocketScript

    init(index: Int, script: KanbanSocketScript) {
        self.index = index
        self.script = script
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in self.script.read(self.index, continuation) }
        }
    }

    func ping() async throws {
        try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in self.script.ping(self.index, continuation) }
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {}

    func cancel() {
        Task { @MainActor in self.script.close(self.index) }
    }
}

@MainActor @Observable
private final class KanbanSocketEvents {
    private(set) var frames: [KanbanStreamFrame] = []
    private(set) var failures = 0

    var frame: @MainActor (KanbanStreamFrame) -> Void { { [weak self] in self?.frames.append($0) } }
    var failure: @MainActor () -> Void { { [weak self] in self?.failures += 1 } }
}

@MainActor
private final class RefreshingProbe {
    weak var state: KanbanFeatureState?
    private(set) var refreshingAtEachSleep: [Bool] = []

    func recordSleep() {
        refreshingAtEachSleep.append(state?.isRefreshing ?? true)
    }
}

@MainActor @Observable
private final class PollingProbe {
    static let interval = Duration.seconds(30)
    private(set) var intervalsStarted = 0

    func sleep(_ duration: Duration) async throws {
        // test-wait: the 5 ms debounce runs for real; only the polling interval is scripted.
        guard duration == Self.interval else { return try await Task.sleep(for: duration) }
        intervalsStarted += 1
        // test-wait: holds the polling loop until leaving the Board cancels it.
        if intervalsStarted > 1 { try await Task.sleep(for: .seconds(3600)) }
    }
}

private extension URL {
    func queryValue(_ name: String) -> String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == name })?.value
    }
}

private extension KanbanBoardsResponse {
    static let single: Self = kanbanDecode(#"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#)
    static let multiple: Self = kanbanDecode(#"{"boards":[{"slug":"main","name":"Main"},{"slug":"release","name":"Release"}],"current":"main","read_only":false}"#)
    static let incomplete: Self = kanbanDecode(#"{"current":"main","read_only":false}"#)
}

private extension KanbanBoardSnapshot {
    static let rich: Self = kanbanDecode(#"{"changed":true,"latest_event_id":11,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-1","status":"ready"}]}]}"#)
    static let newer: Self = kanbanDecode(#"{"changed":true,"latest_event_id":13,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-2","status":"ready"}]}]}"#)
    static let cursor12: Self = kanbanDecode(#"{"changed":true,"latest_event_id":12,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-1","status":"ready"}]}]}"#)
    static let cursor14: Self = kanbanDecode(#"{"changed":true,"latest_event_id":14,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-3","status":"ready"}]}]}"#)
    static let cursor15: Self = kanbanDecode(#"{"changed":true,"latest_event_id":15,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-4","status":"ready"}]}]}"#)
    static let release: Self = kanbanDecode(#"{"changed":true,"latest_event_id":20,"read_only":false,"columns":[{"name":"triage","tasks":[]}]}"#)
    static func unchanged(latest: Int) -> Self {
        kanbanDecode(#"{"changed":false,"latest_event_id":\#(latest),"read_only":false}"#)
    }
    static let recreated: Self = kanbanDecode(#"{"changed":true,"latest_event_id":3,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"CARD-9","status":"ready"}]}]}"#)
    static let releaseUpdated: Self = kanbanDecode(#"{"changed":true,"latest_event_id":21,"read_only":false,"columns":[{"name":"triage","tasks":[{"id":"REL-1","status":"triage"}]}]}"#)
}

private extension KanbanEventsEnvelope {
    static func events(cursor: Int) -> Self {
        kanbanDecode(#"{"events":[{"id":\#(cursor),"task_id":"CARD-1","kind":"task.updated"}],"cursor":\#(cursor),"latest_event_id":\#(cursor),"read_only":false}"#)
    }
}

private func expectDeallocation(of object: AnyObject, _ expectation: XCTestExpectation) {
    objc_setAssociatedObject(object, &deallocationSentinelKey, DeallocationSentinel(expectation), .OBJC_ASSOCIATION_RETAIN)
}

private var deallocationSentinelKey: UInt8 = 0

private final class DeallocationSentinel {
    let expectation: XCTestExpectation
    init(_ expectation: XCTestExpectation) { self.expectation = expectation }
    deinit { expectation.fulfill() }
}
