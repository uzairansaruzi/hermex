import CryptoKit
import XCTest
@testable import HermesMobile

@MainActor final class BotRoomTests: XCTestCase {
    func testARoomApprovalSummaryUsesItsMembersProfileAndEndsWithThePendingTuple() async throws {
        let wire = RoomWire()
        wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire)
        await reader.open()
        defer { reader.close() }
        let action = try XCTUnwrap(reader.status.actions.first)
        let presentation = try XCTUnwrap(reader.summaryPresentation(for: action))
        defer { presentation.summaries.retain([], in: presentation.key.scope) }
        await presentation.summaries.show(presentation.key, load: presentation.load)
        XCTAssertEqual(presentation.summaries.states[presentation.key], .ready("Room command explanation"))
        XCTAssertEqual(wire.writes.last { $0.0 == "llm.oneshot" }?.1["profile"]?.text, "chief-of-staff")
        XCTAssertNil(wire.writes.last { $0.0 == "llm.oneshot" }?.1["session_id"], "rooms never guess a hidden member runtime")
        reader.suspend()
        XCTAssertEqual(presentation.summaries.states[presentation.key], .ready("Room command explanation"))
        await reader.open()
        wire.driverStatus = RoomFixture.status(actions: [])
        await reader.poll()
        XCTAssertNil(presentation.summaries.states[presentation.key])
    }

    func testSendingKeepsAnotherApprovalSummaryLoadingUntilItsReply() async throws {
        let wire = RoomWire()
        wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire)
        await reader.open()
        defer { reader.close() }
        let action = try XCTUnwrap(reader.status.actions.first)
        let presentation = try XCTUnwrap(reader.summaryPresentation(for: action))
        defer { presentation.summaries.retain([], in: presentation.key.scope) }
        let loading = expectation(description: "summary reply held")
        var reply: CheckedContinuation<Void, Never>?
        wire.beforeSummaryReply = { await withCheckedContinuation { reply = $0; loading.fulfill() } }
        let summary = Task { await presentation.summaries.show(presentation.key, load: presentation.load) }
        await fulfillment(of: [loading], timeout: 3)
        wire.holdWrite = true
        let sending = expectation(description: "message reply held")
        wire.onWriteHeld = { sending.fulfill() }
        reader.draft = "continue discussion"
        let send = Task { await reader.send() }
        await fulfillment(of: [sending], timeout: 3)
        XCTAssertTrue(reader.busy)
        XCTAssertFalse(reader.mayAct(action), "temporary command lock still disables buttons")
        XCTAssertEqual(reader.summaryPresentation(for: action)?.key, presentation.key,
                       "sending must not remove another pending approval's summary")
        XCTAssertEqual(presentation.summaries.states[presentation.key], .loading)
        reply?.resume(); await summary.value
        XCTAssertEqual(presentation.summaries.states[presentation.key], .ready("Room command explanation"))
        XCTAssertEqual(reader.summaryPresentation(for: action)?.key, presentation.key)
        wire.releaseWrite(); await send.value
    }

    func testAnsweringAnotherApprovalDoesNotInvalidateASummaryWaitingToDispatch() async throws {
        let wire = RoomWire()
        var other = try XCTUnwrap(RoomFixture.approval.fields)
        other["request_id"] = .string("approval:2")
        wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval, .object(other)])
        let reader = makeReader(wire)
        await reader.open()
        defer { reader.close() }
        let action = reader.status.actions[0], answered = reader.status.actions[1]
        let presentation = try XCTUnwrap(reader.summaryPresentation(for: action))
        defer { presentation.summaries.retain([], in: presentation.key.scope) }
        let queued = expectation(description: "summary awaiting dispatch")
        var dispatch: CheckedContinuation<Void, Never>?
        wire.beforeSummaryDispatch = { await withCheckedContinuation { dispatch = $0; queued.fulfill() } }
        let summary = Task { await presentation.summaries.show(presentation.key, load: presentation.load) }
        await fulfillment(of: [queued], timeout: 3)
        wire.holdWrite = true
        let answering = expectation(description: "other approval reply held")
        wire.onWriteHeld = { answering.fulfill() }
        let answer = Task { await reader.act(answered, choice: .once) }
        await fulfillment(of: [answering], timeout: 3)
        XCTAssertTrue(reader.busy)
        XCTAssertEqual(reader.summaryPresentation(for: action)?.key, presentation.key)
        XCTAssertNil(reader.summaryPresentation(for: answered), "only the answered tuple is inactive")
        XCTAssertEqual(presentation.summaries.states[presentation.key], .loading)
        dispatch?.resume(); await summary.value
        XCTAssertEqual(presentation.summaries.states[presentation.key], .ready("Room command explanation"),
                       "dispatch eligibility belongs to the approval, not the room command lock")
        XCTAssertEqual(wire.writes.filter { $0.0 == "llm.oneshot" }.count, 1)
        wire.releaseWrite(); await answer.value
    }

    func testAnAcceptedAnswerRemovesItsLoadingSummary() async throws {
        let wire = RoomWire()
        wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire)
        await reader.open()
        defer { reader.close() }
        let action = try XCTUnwrap(reader.status.actions.first)
        let presentation = try XCTUnwrap(reader.summaryPresentation(for: action))
        defer { presentation.summaries.retain([], in: presentation.key.scope) }
        let loading = expectation(description: "summary reply held")
        var reply: CheckedContinuation<Void, Never>?
        wire.beforeSummaryReply = { await withCheckedContinuation { reply = $0; loading.fulfill() } }
        let summary = Task { await presentation.summaries.show(presentation.key, load: presentation.load) }
        await fulfillment(of: [loading], timeout: 3)
        wire.holdWrite = true
        let answering = expectation(description: "approval reply held")
        wire.onWriteHeld = { answering.fulfill() }
        let answer = Task { await reader.act(action, choice: .once) }
        await fulfillment(of: [answering], timeout: 3)
        XCTAssertEqual(presentation.summaries.states[presentation.key], .loading, "an answer can still fail")
        XCTAssertNil(reader.summaryPresentation(for: action))
        wire.releaseWrite(); await answer.value
        XCTAssertNil(presentation.summaries.states[presentation.key])
        reply?.resume(); await summary.value
        XCTAssertNil(presentation.summaries.states[presentation.key], "a late model reply cannot restore an answered approval")
    }

    func testRecentRoomKeepsSystemEventsBeforeNetworkAndFetchesOnlyNewRows() async throws {
        let cache = BotHistoryCache(), wire = RoomWire()
        wire.latest = 3; wire.kind = "room.renamed"
        let first = makeReader(wire, cache: cache)
        await first.open()
        let events = first.events
        XCTAssertEqual(events.count, 3)
        first.close()
        let nextWire = RoomWire(); nextWire.latest = 4
        let next = makeReader(nextWire, cache: cache)
        XCTAssertEqual(next.events, events, "Recent projection preserves system events omitted by the disk search cache")
        XCTAssertEqual(next.link, .idle)
        XCTAssertFalse(next.maySend)
        XCTAssertTrue(next.status.actions.isEmpty)
        nextWire.holdState = true
        let parked = expectation(description: "Room state pending")
        nextWire.onHeld = { parked.fulfill() }
        let open = Task { await next.open() }
        await fulfillment(of: [parked], timeout: 3)
        XCTAssertEqual(next.events, events)
        nextWire.holdState = false; nextWire.releaseState(latest: 4); await open.value
        XCTAssertEqual(nextWire.logStarts, [3])
        XCTAssertEqual(Array(next.events.prefix(3)), events)
        XCTAssertEqual(next.events.last?.seq, 4)
        next.close()
    }

    private let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://mac.example")!, username: "u", password: "p")

    func testCachedRoomSearchSurvivesColdStartAndListFailureButFreshListAndIdentityWin() async throws {
        for offline in [true, false] {
            let cache = BotHistoryCache(), wire = RoomWire()
            let store = BotConnectionStore(keychain: InMemoryKeychainStore())
            try store.save(connection, server: key().server)
            let room = try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 1)))
            try await cache.appendRoom(key: key(), room: room,
                page: RoomFixture.page([RoomFixture.event(1, kind: "message.member")], cursor: 1), since: 0)
            if offline { wire.connectFailure = BotFailure.transport }
            else { wire.listFailure = BotFailure.transport }
            let inbox = BotInbox(server: key().server, store: store, historyCache: cache, makeWire: { _ in wire })
            await inbox.open()
            XCTAssertTrue(inbox.rooms.isEmpty)
            XCTAssertNil(inbox.searchableRoomIDs)
            let hits = try await cache.search("Message", scope: .init(server: key().server, connectionID: connection.id),
                                             roomIDs: inbox.searchableRoomIDs)
            let hit = try XCTUnwrap(hits.first)
            XCTAssertEqual(inbox.roomForSearch(hit)?.name, "Comms")
            XCTAssertEqual(inbox.selectRoomSearchHit(hit)?.id, room.id)
            XCTAssertEqual(inbox.rooms.first?.id, room.id, "The existing room destination can open cached identity")
            let wrongServer = BotInbox(server: URL(string: "https://other.example")!, store: store)
            XCTAssertNil(wrongServer.selectRoomSearchHit(hit))
            wire.connectFailure = nil; wire.listFailure = nil; wire.listedRooms = []
            await inbox.open()
            XCTAssertEqual(inbox.searchableRoomIDs, [])
            XCTAssertNil(inbox.roomForSearch(hit), "An authoritative empty list hides a removed room")
            XCTAssertNil(inbox.selectRoomSearchHit(hit), "A queued tap cannot resurrect a removed room")
            let removed = try await cache.roomHistory(key()); XCTAssertNil(removed)
            let replacement = BotConnection(id: UUID(), name: "Other", address: connection.address, username: "u", password: "p")
            try store.save(replacement, server: key().server)
            wire.connectFailure = BotFailure.transport
            await inbox.open()
            XCTAssertNil(inbox.selectRoomSearchHit(hit), "Offline fallback still revalidates connection identity")
            inbox.close()
        }
    }

    func testExpiredAndDisbandedRoomsPurgeTheirCache() async throws {
        for disband in [false, true] {
            let cache = BotHistoryCache(), wire = RoomWire(); wire.latest = 3
            let reader = makeReader(wire, cache: cache)
            await reader.open()
            let saved = try await cache.roomHistory(key()); XCTAssertNotNil(saved)
            if disband { await reader.disband() }
            else {
                wire.failure = BotRoomFailure(code: 4112, reason: "room_history_expired")
                await reader.poll()
            }
            await reader.historyRemoval?.value
            let removed = try await cache.roomHistory(key())
            XCTAssertNil(removed)
            XCTAssertTrue(reader.events.isEmpty)
        }
    }

    func testSearchSequenceLoadsEvenIfItsSnapshotWasEvicted() async throws {
        let cache = BotHistoryCache(), wire = RoomWire(); wire.latest = 600
        let reader = BotRoomReader(key: key(), connection: connection,
            room: BotGroupRoom(RoomFixture.room(latest: 600))!, cache: cache, initialSequence: 42, makeWire: { _ in wire })
        await reader.open()
        XCTAssertEqual(wire.logStarts.first, 41)
        XCTAssertEqual(reader.initialSequence, 42)
        XCTAssertEqual(reader.events.first?.seq, 42)
        XCTAssertEqual(reader.events.last?.seq, 600)
        reader.close()
        let previousReads = wire.logStarts.count
        wire.latest = 601
        await reader.open()
        XCTAssertEqual(wire.logStarts.count, previousReads + 1, "Reconnect must not replay the initial search target")
        XCTAssertEqual(wire.logStarts.last, 600)
        XCTAssertEqual(reader.events.last?.seq, 601)
        reader.close()
    }

    func testUnwritableCacheDoesNotStopLiveRoomReading() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let wire = RoomWire(); wire.latest = 2
        let reader = makeReader(wire, cache: BotHistoryCache(directory: file))
        await reader.open()
        XCTAssertEqual(reader.link, .live)
        XCTAssertEqual(reader.events.map(\.seq), [1, 2])
        wire.latest = 3; await reader.poll()
        XCTAssertEqual(reader.events.map(\.seq), [1, 2, 3])
        reader.close()
    }

    func testCapturedCommsResponsesDecodeTolerantly() throws {
        let value = try JSONDecoder().decode(BotJSON.self, from: Data(Self.liveFixture.utf8))
        XCTAssertTrue(BotRoomCapabilities(value["capabilities"]).enabled)
        let listed = try XCTUnwrap(value["list"]["rooms"].list?.first.flatMap(BotGroupRoom.init))
        let state = try XCTUnwrap(BotGroupRoom(value["state"]["room"]))
        XCTAssertEqual(listed, state)
        XCTAssertEqual(state.name, "Comms")
        XCTAssertEqual(state.members.map(\.profile), ["chief-of-staff", "inbox-triage"])
        XCTAssertFalse(BotRoomStatus(value["state"]["driver_status"]).working)
    }

    func testCapabilityGateRequiresDriverAndEveryReadMethod() {
        XCTAssertTrue(BotRoomCapabilities(RoomFixture.capabilities).enabled)
        XCTAssertFalse(BotRoomCapabilities(.object(["driver": .bool(false), "methods": .array(RoomFixture.methods.map(BotJSON.string))])).enabled)
        for missing in ["groups.list", "groups.state", "groups.log"] {
            XCTAssertFalse(BotRoomCapabilities(.object(["driver": .bool(true), "methods": .array(RoomFixture.methods.filter { $0 != missing }.map(BotJSON.string))])).enabled)
        }
        XCTAssertFalse(BotRoomCapabilities(.null).enabled)
    }

    func testReplayIgnoresDuplicateSequencesAndUnknownKindsAdvanceCursor() {
        var log = BotRoomLog(); log.begin(latest: 403)
        XCTAssertEqual(log.cursor, 203)
        XCTAssertEqual(log.earlierBoundary, 203)
        log.apply(RoomFixture.page([RoomFixture.event(204), RoomFixture.event(205, kind: "future.event")], cursor: 205))
        log.apply(RoomFixture.page([RoomFixture.event(204), RoomFixture.event(206, kind: "turn.settled")], cursor: 206))
        XCTAssertEqual(log.events.map(\.seq), [204])
        XCTAssertEqual(log.cursor, 206)
        XCTAssertEqual(BotRoomLog.windowStart(before: 203), 3)
        XCTAssertEqual(BotRoomLog.windowStart(before: 3), 0)
        XCTAssertEqual(BotRoomLog.windowStart(before: 0), 0)
        log.apply(RoomFixture.page([RoomFixture.event(3)], cursor: 3))
        XCTAssertEqual(log.cursor, 206, "Earlier pages cannot rewind live replay")
        XCTAssertEqual(log.events.map(\.seq), [3, 204])
    }

    func testFindingInARoomFiltersMessagesByMember() throws {
        let room = try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 3)))
        func message(_ seq: Int, kind: String, actor: String, text: String) -> BotRoomEvent? {
            BotRoomEvent(.object(["seq": .number(Double(seq)), "kind": .string(kind),
                                  "actor": .object(["id": .string(actor)]), "payload": .object(["text": .string(text)])]))
        }
        let events = [
            message(1, kind: "message.user", actor: "user", text: "Can we deploy tonight?"),
            message(2, kind: "message.member", actor: "chief", text: "I can deploy after the check."),
            message(3, kind: "message.member", actor: "chief", text: "The check is clean."),
            BotRoomEvent(RoomFixture.event(4, kind: "turn.failed")),
        ].compactMap { $0 }
        let find = ChatFind()
        find.open()
        find.query = "deploy"
        let request = try XCTUnwrap(find.request)

        find.run(request, matches: ChatMatch.room(events, in: room, term: request.text))
        XCTAssertEqual(find.visible.map(\.renderID), ["1", "2"])

        find.speaker = .member("chief")
        XCTAssertEqual(find.visible.map(\.renderID), ["2"])
        XCTAssertEqual(find.visible.first?.sender, "chief-of-staff")
    }

    func testARoomIsNewUntilItsFirstUserOrMemberMessage() async throws {
        func events(_ kinds: String...) -> [BotRoomEvent] {
            kinds.enumerated().compactMap { BotRoomEvent(RoomFixture.event($0.offset + 1, kind: $0.element)) }
        }
        XCTAssertFalse(BotRoomEvent.hasConversation(in: []))
        XCTAssertFalse(BotRoomEvent.hasConversation(in: events("room.renamed", "turn.failed")),
                       "A rename before anyone speaks leaves the room new")
        XCTAssertTrue(BotRoomEvent.hasConversation(in: events("room.renamed", "message.user")))
        XCTAssertTrue(BotRoomEvent.hasConversation(in: events("message.member")))

        let wire = RoomWire(); wire.latest = 1; wire.kind = "room.renamed"
        let reader = makeReader(wire)
        XCTAssertFalse(reader.showsWelcome, "A room that hasn't loaded can't say it is empty")
        await reader.open()
        XCTAssertTrue(reader.showsWelcome)
        reader.draft = "hello everyone"
        await reader.send()
        XCTAssertEqual(reader.events.map(\.kind), ["room.renamed", "message.user"])
        XCTAssertFalse(reader.showsWelcome, "The first message ends the welcome")
        reader.close()

        let olderWire = RoomWire(); olderWire.latest = 250; olderWire.kind = "room.renamed"
        let older = makeReader(olderWire)
        await older.open()
        XCTAssertTrue(older.hasEarlier)
        XCTAssertFalse(BotRoomEvent.hasConversation(in: older.events))
        XCTAssertFalse(older.showsWelcome, "Only system rows are loaded, but earlier history may hold messages")
        older.close()
    }

    func testDismissingAnOlderHistoryRequestKeepsTheRoomLiveAndRetryable() async {
        let wire = RoomWire()
        wire.latest = 201
        let reader = makeReader(wire)
        await reader.open()
        defer { reader.close() }
        wire.onLogRequest = { withUnsafeCurrentTask { $0?.cancel() } }
        await Task { await reader.loadEarlier() }.value
        XCTAssertEqual(reader.link, .live)
        XCTAssertTrue(reader.hasEarlier)
        wire.onLogRequest = nil
        await reader.loadEarlier()
        XCTAssertEqual(reader.events.first?.seq, 1)
    }

    func testOpenDrainsPagesAndEarlierWindowDoesNotSkipOrRewind() async throws {
        let wire = RoomWire(); wire.latest = 450
        let cache = BotHistoryCache()
        let reader = makeReader(wire, cache: cache)
        await reader.open()
        XCTAssertEqual(reader.link, .live)
        XCTAssertEqual(wire.logStarts, [250, 350])
        XCTAssertEqual(reader.events.first?.seq, 251)
        XCTAssertEqual(reader.events.last?.seq, 450)
        await reader.loadEarlier()
        XCTAssertEqual(Array(wire.logStarts.suffix(2)), [50, 150])
        XCTAssertEqual(reader.events.first?.seq, 51)
        XCTAssertEqual(reader.events.count, 400)
        let saved = try await cache.roomHistory(key())
        XCTAssertEqual(saved?.cursor, 450, "Earlier paging must preserve the newer cached window")
        XCTAssertEqual(saved?.messages.compactMap(\.seq), Array(51...450))
        await reader.loadEarlier()
        XCTAssertEqual(wire.logStarts.last, 0)
        XCTAssertFalse(reader.hasEarlier)
        XCTAssertEqual(reader.events.count, 450)
        wire.latest = 451
        await reader.poll()
        XCTAssertEqual(wire.logStarts.last, 450)
        XCTAssertEqual(reader.events.count, 451)
        reader.close()
        XCTAssertTrue(reader.events.isEmpty)
    }

    func testUnchangedPollDoesNotReadLogAndUnknownEventIsInvisible() async {
        let wire = RoomWire(); wire.latest = 1
        let reader = makeReader(wire)
        await reader.open()
        let before = reader.events
        await reader.poll()
        XCTAssertEqual(wire.logStarts.count, 1)
        XCTAssertEqual(reader.events, before)
        wire.kind = "room.activity"; wire.latest = 2
        await reader.poll()
        XCTAssertEqual(reader.events, before)
        await reader.poll()
        XCTAssertEqual(wire.logStarts, [0, 1], "Invisible activity still advances the read cursor")
        reader.close()
    }

    func testPollCompletingAfterCloseMutatesNothing() async {
        let wire = RoomWire(); let reader = makeReader(wire)
        await reader.open()
        let parked = expectation(description: "state parked")
        wire.holdState = true; wire.onHeld = { parked.fulfill() }
        let poll = Task { await reader.poll() }
        await fulfillment(of: [parked], timeout: 2)
        reader.close()
        wire.releaseState(latest: 50)
        await poll.value
        XCTAssertEqual(reader.link, .idle)
        XCTAssertTrue(reader.events.isEmpty)
        XCTAssertEqual(reader.room.latestSeq, 0)
        XCTAssertEqual(wire.logStarts, [0])
    }

    func testSocketLossStopsReadsAndReconnectUsesFreshSocket() async {
        let wire = RoomWire(); let next = RoomWire(); next.latest = 1
        var wires = [wire, next]
        let reader = BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!, cache: BotHistoryCache(), makeWire: { _ in wires.removeFirst() })
        await reader.open()
        wire.onDisconnect?(BotFailure.transport)
        XCTAssertEqual(reader.link, .stopped)
        let reads = wire.stateCalls
        await reader.poll()
        XCTAssertEqual(wire.stateCalls, reads)
        await reader.open()
        XCTAssertEqual(reader.link, .live)
        XCTAssertEqual(reader.events.count, 1)
        XCTAssertGreaterThan(wire.closed, 0)
        reader.close()
    }

    func testALostRoomOnScreenReconnectsOnItsOwnAndLeavingCancelsIt() async {
        let wire = RoomWire(), next = RoomWire(), spare = RoomWire(); next.latest = 1
        var wires = [wire, next, spare]
        let reader = BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!,
                                   cache: BotHistoryCache(), makeWire: { _ in wires.removeFirst() },
                                   reconnectDelays: [.zero], isNetworkAvailable: { true })
        let owner = UUID()
        await reader.open(owner: owner)

        wire.onDisconnect?(BotFailure.transport)
        XCTAssertEqual(reader.link, .stopped)
        await waitUntil("reconnected") { reader.link == .live }
        XCTAssertEqual(reader.events.count, 1)

        next.onDisconnect?(BotFailure.transport)
        reader.leave(owner: owner)
        await Task.yield(); await Task.yield()
        XCTAssertEqual(reader.link, .idle)
        XCTAssertEqual(spare.stateCalls, 0, "a room off screen stays down")
    }

    func testARoomOutOfRetriesReconnectsWhenTheNetworkReturns() async {
        let wire = RoomWire(), offline = RoomWire(), next = RoomWire(); next.latest = 1
        offline.connectFailure = URLError(.notConnectedToInternet)
        var wires = [wire, offline, next]
        let reader = BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!,
                                   cache: BotHistoryCache(), makeWire: { _ in wires.removeFirst() },
                                   reconnectDelays: [.zero], isNetworkAvailable: { true })
        await reader.open(owner: UUID())

        wire.onDisconnect?(BotFailure.transport)
        let offlineMessage = URLError(.notConnectedToInternet).localizedDescription
        await waitUntil("out of retries") { reader.link == .stopped && reader.errorMessage == offlineMessage }
        reader.networkPathDidChange()
        await waitUntil("reconnected") { reader.link == .live }
        XCTAssertEqual(reader.events.count, 1)
        XCTAssertTrue(next.writes.isEmpty, "a reconnect never resends")
    }

    func testARoomKeepsReconnectingPastATransientRefusal() async {
        let wire = RoomWire(), refused = RoomWire(), next = RoomWire(); next.latest = 1
        refused.connectFailure = BotFailure.rejected(503)
        var wires = [wire, refused, next]
        let reader = BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!,
                                   cache: BotHistoryCache(), makeWire: { _ in wires.removeFirst() },
                                   reconnectDelays: [.zero, .zero], isNetworkAvailable: { true })
        await reader.open(owner: UUID())

        wire.onDisconnect?(BotFailure.transport)
        await waitUntil("reconnected") { reader.link == .live }
        XCTAssertEqual(reader.events.count, 1)
        XCTAssertTrue(next.writes.isEmpty, "a reconnect never resends")
    }

    func testExpiredAndWorkerErrorsHaveRequiredRecovery() async {
        for error in [BotRoomFailure(code: 4114, reason: nil), BotRoomFailure(code: 4112, reason: "room_history_expired")] {
            let wire = RoomWire(); var expired = false
            let reader = makeReader(wire, expired: { expired = true })
            await reader.open()
            wire.failure = error
            await reader.poll()
            XCTAssertTrue(expired)
            XCTAssertTrue(reader.events.isEmpty)
        }
        let wire = RoomWire(); let reader = makeReader(wire)
        wire.failure = BotRoomFailure(code: 4123, reason: nil)
        await reader.open()
        XCTAssertTrue(reader.errorMessage?.contains("Restart the Hermes gateway") == true)
        reader.close()
    }

    func testInboxGateSearchDisbandAndExpiredIdentityStayScoped() async throws {
        let wire = RoomWire()
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        try store.save(connection, server: key().server)
        let inbox = BotInbox(server: key().server, store: store, makeWire: { _ in wire })
        await inbox.open()
        XCTAssertEqual(inbox.rooms(matching: "com").map(\.name), ["Comms"])
        XCTAssertTrue(inbox.rooms(matching: "unrelated").isEmpty)
        XCTAssertEqual(wire.stateCalls, 0, "Inbox never follows rooms")
        let roomKey = try XCTUnwrap(inbox.roomKey(inbox.rooms[0]))
        inbox.expireRoom(BotRoomKey(server: roomKey.server, connectionID: UUID(), roomID: roomKey.roomID))
        XCTAssertEqual(inbox.rooms.count, 1)
        inbox.expireRoom(roomKey)
        XCTAssertTrue(inbox.rooms.isEmpty)
        wire.capabilities = .object(["driver": .bool(false)])
        await inbox.open()
        XCTAssertTrue(inbox.rooms(matching: "Comms").isEmpty)
        XCTAssertFalse(inbox.roomCapabilities.enabled)
        XCTAssertEqual(wire.listCalls, 1, "A disabled driver must not list rooms")
        wire.capabilities = RoomFixture.capabilities; wire.disbanded = true
        await inbox.open()
        XCTAssertTrue(inbox.rooms.isEmpty)
        inbox.close()
    }

    func testForeignAuthorityShowsNoteAndAuthorityMoveRereadsState() async {
        let wire = RoomWire(); wire.authority = "another-install"
        let reader = makeReader(wire)
        await reader.open()
        XCTAssertTrue(reader.foreignAuthority)
        wire.latest = 1; wire.epoch = 2
        let reads = wire.stateCalls
        await reader.poll()
        XCTAssertEqual(wire.stateCalls, reads + 2)
        XCTAssertTrue(reader.foreignAuthority)
        reader.close()
    }

    func testSendWaitsForAcknowledgmentAndLogReplayAddsNoDuplicate() async throws {
        let wire = RoomWire(); let reader = makeReader(wire)
        await reader.open()
        reader.draft = "  @all hello\n"
        let parked = expectation(description: "send waiting for reply")
        wire.holdWrite = true; wire.onWriteHeld = { parked.fulfill() }
        let send = Task { await reader.send() }
        await fulfillment(of: [parked], timeout: 2)
        XCTAssertTrue(reader.events.isEmpty)
        XCTAssertEqual(reader.draft, "  @all hello\n")
        await reader.poll()
        XCTAssertTrue(reader.events.isEmpty, "Log polling must not show our pending send before acknowledgment")
        wire.releaseWrite()
        await send.value
        XCTAssertEqual(reader.events.count, 1)
        XCTAssertEqual(reader.events[0].payload["text"].text, "@all hello")
        XCTAssertEqual(reader.draft, "")
        await reader.poll()
        XCTAssertEqual(reader.events.count, 1)
        let first = wire.writes[0].1
        XCTAssertEqual(first["payload"]?["text"].text, "  @all hello\n")
        reader.draft = "next"
        wire.holdWrite = false
        await reader.send()
        XCTAssertNotEqual(first["event_id"], wire.writes[1].1["event_id"])
        XCTAssertNotEqual(first["payload"]?["thread_id"], wire.writes[1].1["payload"]?["thread_id"])
        XCTAssertEqual(reader.events.count, 2)
        reader.close()
    }

    func testReplyContinuesItsThreadAndKeepsEarlierMessagesVisibleUntilAcknowledged() async throws {
        let wire = RoomWire(), cache = BotHistoryCache()
        wire.latest = 1
        var root = RoomFixture.event(1).fields!
        root["payload"] = .object(["text": .string("Desktop root"), "thread_id": .string("desktop-thread")])
        try await cache.appendRoom(key: key(), room: BotGroupRoom(RoomFixture.room(latest: 1))!,
                                   page: RoomFixture.page([.object(root)], cursor: 1), since: 0)
        let subject = makeReader(wire, cache: cache)
        await subject.open()
        subject.reply(to: try XCTUnwrap(subject.events.first))
        subject.draft = "Phone reply"
        let parked = expectation(description: "reply awaiting acknowledgment")
        wire.holdWrite = true; wire.onWriteHeld = { parked.fulfill() }
        let reply = Task { await subject.send() }
        await fulfillment(of: [parked], timeout: 2)
        await subject.poll()
        XCTAssertEqual(subject.events.map { $0.payload["text"].text }, ["Desktop root"],
                       "Suppress only this event, never earlier user messages in the same thread")
        XCTAssertEqual(wire.writes[0].1["payload"]?["thread_id"].text, "desktop-thread")
        wire.releaseWrite(); await reply.value
        XCTAssertEqual(subject.events.map { $0.payload["text"].text }, ["Desktop root", "Phone reply"])
        XCTAssertNil(subject.reply)
        subject.close()
    }

    func testReplyToABotAddressesItAndCancelStartsAFreshThread() async throws {
        let wire = RoomWire(), cache = BotHistoryCache()
        wire.latest = 1
        wire.members = [.object(["member_id": .string("chief"), "handle": .string("chief"), "display_name": .string("Chief")])]
        var room = RoomFixture.room(latest: 1).fields!
        room["members"] = .array(wire.members!)
        var answer = RoomFixture.event(1, kind: "message.member").fields!
        answer["payload"] = .object(["text": .string("\n  Deploy is **green**.\nDetails follow"), "thread_id": .string("ops")])
        try await cache.appendRoom(key: key(), room: BotGroupRoom(.object(room))!,
                                   page: RoomFixture.page([.object(answer)], cursor: 1), since: 0)
        let subject = makeReader(wire, cache: cache)
        await subject.open()
        let event = try XCTUnwrap(subject.events.first)
        subject.reply(to: event)
        XCTAssertFalse(subject.maySend, "An automatic address alone is not a reply")
        subject.cancelReply()
        subject.draft = "@chief-east ship it"
        subject.reply(to: event); subject.reply(to: event)
        XCTAssertEqual(subject.draft, "@chief @chief-east ship it", "Only the whole first mention counts as addressed")
        XCTAssertEqual(subject.reply, .init(threadID: "ops", name: "Chief", quote: "Deploy is green."))
        subject.cancelReply()
        XCTAssertEqual(subject.draft, "@chief-east ship it")
        subject.draft = "@chief please review"
        subject.reply(to: event)
        subject.cancelReply()
        XCTAssertEqual(subject.draft, "@chief please review")
        await subject.send()
        XCTAssertNotEqual(wire.writes[0].1["payload"]?["thread_id"].text, "ops")
        subject.close()
    }

    func testReplyAddressFollowsTextTypedBeforeItUntilAnEditTouchesIt() async throws {
        let wire = RoomWire(), subject = makeReader(wire)
        wire.members = [.object(["member_id": .string("chief"), "handle": .string("chief")])]
        await subject.open()
        defer { subject.close() }
        var answer = RoomFixture.event(1, kind: "message.member").fields!
        answer["payload"] = .object(["text": .string("Deploy is green."), "thread_id": .string("ops")])
        let event = try XCTUnwrap(BotRoomEvent(.object(answer)))
        subject.reply(to: event)
        subject.draft = "Hi @chief "
        subject.draft = "Hi @chief ship it"
        XCTAssertEqual(subject.cancelReply(), NSRange(location: 3, length: 7))
        XCTAssertEqual(subject.draft, "Hi ship it")

        subject.draft = ""
        subject.reply(to: event)
        subject.draft = "@chiefs "
        subject.cancelReply()
        XCTAssertEqual(subject.draft, "@chiefs ")

        subject.draft = ""
        subject.reply(to: event)
        subject.draft = "Hi @chief "
        subject.draft = "Hi @chief x@chief user"
        subject.draft = "Hi @chief user"
        subject.cancelReply()
        XCTAssertEqual(subject.draft, "Hi @chief user", "An edit that could have removed the address leaves the rest to the user")
    }

    func testReplyIsOfferedOnlyWhenItCanContinueAThreadOrAddressABot() async throws {
        let wire = RoomWire(), subject = makeReader(wire)
        wire.members = [.object(["member_id": .string("chief"), "handle": .string("chief")])]
        await subject.open()
        func event(_ kind: String, thread: BotJSON, member: String) -> BotRoomEvent {
            var value = RoomFixture.event(1, kind: kind).fields!
            value["actor"] = .object(["id": .string(member)])
            value["payload"] = .object(["text": .string("hello"), "thread_id": thread])
            return BotRoomEvent(.object(value))!
        }
        XCTAssertFalse(subject.offersReply(to: event("message.member", thread: .null, member: "gone")))
        XCTAssertFalse(subject.offersReply(to: event("message.user", thread: .null, member: "chief")))
        XCTAssertTrue(subject.offersReply(to: event("message.member", thread: .string("t"), member: "gone")))
        XCTAssertTrue(subject.offersReply(to: event("message.member", thread: .null, member: "chief")))
        subject.close()
    }

    func testLostReplyKeepsItsChipAndRetryReusesItsThread() async throws {
        let wire = RoomWire(), cache = BotHistoryCache()
        wire.latest = 1
        var root = RoomFixture.event(1).fields!
        root["payload"] = .object(["text": .string("Desktop root"), "thread_id": .string("desktop-thread")])
        try await cache.appendRoom(key: key(), room: BotGroupRoom(RoomFixture.room(latest: 1))!,
                                   page: RoomFixture.page([.object(root)], cursor: 1), since: 0)
        let subject = makeReader(wire, cache: cache)
        await subject.open()
        subject.reply(to: try XCTUnwrap(subject.events.first)); subject.draft = "Phone reply"
        wire.loseWrite = true; await subject.send()
        subject.cancelReply()
        XCTAssertNotNil(subject.reply, "An unknown outcome keeps the reply it was sent with")
        wire.loseWrite = false; await subject.open()
        let desktopRoot = try XCTUnwrap(subject.events.first)
        XCTAssertFalse(subject.offersReply(to: desktopRoot), "Reply waits until the unknown send is retried")
        await subject.send(retry: true)
        XCTAssertEqual(wire.writes[1].1["payload"]?["thread_id"].text, "desktop-thread")
        XCTAssertNil(subject.reply)
        XCTAssertTrue(subject.offersReply(to: desktopRoot))
        subject.close()
    }

    func testRoomRestoresTheEditedCaretAfterATemporarySplitViewDisappears() {
        let reader = makeReader(RoomWire())
        let split = UUID(), temporary = UUID()
        _ = reader.showEditor(split)
        _ = reader.showEditor(temporary)
        reader.hideEditor(temporary)

        reader.draft = "Can we still get a train?"
        let position = ComposerEditorPosition(draft: reader.draft, selection: NSRange(location: 13, length: 0),
                                              focused: true, expanded: false, search: nil)
        reader.remember(position, editor: split)
        reader.homeLayoutWillChange()
        reader.remember(ComposerEditorPosition(draft: reader.draft, selection: position.selection,
                                               focused: false, expanded: false, search: nil), editor: split)
        reader.hideEditor(split)
        XCTAssertEqual(reader.showEditor(UUID()), position)
    }

    func testRoomHandoffAndReopeningKeepAnUnconfirmedReplyUntilExplicitRetry() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        try store.save(connection, server: key().server)
        let roster = RoomWire(), room = RoomWire()
        var clients = [roster, room, room, room]
        let inbox = BotInbox(server: key().server, store: store, historyCache: BotHistoryCache(),
                             makeWire: { _ in clients.removeFirst() })
        await inbox.open()
        defer { inbox.close() }
        let roomKey = key()
        inbox.selection.open(room: roomKey, draft: "Shared text")
        let first = try XCTUnwrap(inbox.roomReader(for: roomKey))
        inbox.adoptRoomDraft(in: first)
        let compact = UUID(), split = UUID()
        await first.open(owner: compact)
        var message = try XCTUnwrap(RoomFixture.event(1).fields)
        message["payload"] = .object(["text": .string("Question"), "thread_id": .string("discussion")])
        first.reply(to: try XCTUnwrap(BotRoomEvent(.object(message))))
        let sent = expectation(description: "awaiting the host receipt")
        room.holdWrite = true
        room.onWriteHeld = { sent.fulfill() }
        let sending = Task { await first.send() }
        await fulfillment(of: [sent], timeout: 3)

        let detail = try XCTUnwrap(inbox.roomReader(for: roomKey))
        await detail.open(owner: split, preservingLoadedHistory: true)
        first.leave(owner: compact)
        room.releaseWrite()
        await sending.value
        XCTAssertEqual(detail.draft, "Shared text")
        XCTAssertEqual(detail.reply?.threadID, "discussion")
        XCTAssertTrue(detail.mayResend)
        XCTAssertFalse(detail.maySend)
        XCTAssertEqual(room.writes.count, 1)

        inbox.selection.open(room: roomKey, draft: "Read next")
        inbox.adoptRoomDraft(in: detail)
        inbox.selection.room = nil
        inbox.selection.room = roomKey
        let reopened = try XCTUnwrap(inbox.roomReader(for: roomKey))
        room.holdWrite = false
        await reopened.open()
        defer { reopened.close() }
        XCTAssertEqual(reopened.draft, "Shared text")
        XCTAssertEqual(reopened.reply?.threadID, "discussion")
        XCTAssertTrue(reopened.mayResend)
        XCTAssertFalse(reopened.maySend)
        XCTAssertEqual(room.writes.count, 1)
        await reopened.send(retry: true)
        XCTAssertEqual(room.writes.last?.1["event_id"], room.writes.first?.1["event_id"])
        XCTAssertEqual(reopened.draft, "Read next")
        XCTAssertNil(reopened.uncertainSend)
    }

    func testRestoredReplyAndUnconfirmedSendAreDroppedWhenTheRoomAuthorityMoved() async throws {
        let wire = RoomWire(); wire.epoch = 2
        let original = try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 0)))
        let saved = BotRoomReader.SavedDraft(
            text: "@guide Still mine", reply: .init(threadID: "discussion", name: "Guide", quote: "Question"),
            replyMention: .init(text: "@guide ", offset: 0), pendingShare: "Shared later",
            uncertainSend: .init(text: "@guide Still mine", threadID: "discussion", room: original),
            authority: "fixture-install", epoch: 1)
        let reader = BotRoomReader(key: key(), connection: connection, room: original,
                                   cache: BotHistoryCache(), restoring: saved, makeWire: { _ in wire })
        await reader.open()
        defer { reader.close() }
        XCTAssertEqual(reader.draft, "Still mine\n\nShared later")
        XCTAssertNil(reader.reply)
        XCTAssertFalse(reader.mayResend)
        XCTAssertTrue(reader.maySend)

        var moved = try XCTUnwrap(RoomFixture.room(latest: 0).fields)
        moved["authority_epoch"] = .number(2)
        let reopened = BotRoomReader(key: key(), connection: connection, room: try XCTUnwrap(BotGroupRoom(.object(moved))),
                                     cache: BotHistoryCache(), restoring: saved)
        XCTAssertEqual(reopened.draft, "Still mine\n\nShared later")
        XCTAssertNil(reopened.reply)
        XCTAssertNil(reopened.uncertainSend)
    }

    func testRoomDraftFollowsItsRoomAndIsDroppedWhenTheAccountChanges() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        let room = key()
        try store.save(connection, server: room.server)
        let inbox = BotInbox(server: room.server, store: store, historyCache: BotHistoryCache(), makeWire: { _ in RoomWire() })
        await inbox.open()
        defer { inbox.close() }
        var other = try XCTUnwrap(RoomFixture.room(latest: 0).fields)
        other["room_id"] = .string("another-room")
        let second = try XCTUnwrap(BotGroupRoom(.object(other)))
        inbox.updateRoom(second, connectionID: connection.id)
        inbox.selection.room = room
        let first = try XCTUnwrap(inbox.roomReader(for: room))
        first.draft = "For the next guide."
        let editor = UUID()
        _ = first.showEditor(editor)
        let caret = ComposerEditorPosition(draft: first.draft, selection: NSRange(location: 4, length: 0),
                                           focused: true, expanded: false, search: nil)
        first.remember(caret, editor: editor)
        let another = try XCTUnwrap(inbox.roomKey(second))
        inbox.selection.room = another
        XCTAssertTrue(try XCTUnwrap(inbox.roomReader(for: another)).draft.isEmpty)
        inbox.selection.room = room
        XCTAssertEqual(try XCTUnwrap(inbox.roomReader(for: room)).showEditor(UUID()), caret)
        inbox.selection.room = another
        inbox.selection.open(room: room, draft: "Use a larger map.")
        let resumed = try XCTUnwrap(inbox.roomReader(for: room))
        inbox.adoptRoomDraft(in: resumed)
        XCTAssertEqual(resumed.draft, "For the next guide.\n\nUse a larger map.")

        inbox.selection.room = nil
        var changed = connection
        changed.password = "replacement"
        try store.save(changed, server: room.server)
        await inbox.open()
        inbox.selection.room = room
        XCTAssertTrue(try XCTUnwrap(inbox.roomReader(for: room)).draft.isEmpty)
    }

    func testShareToTextWaitsWithTheRoomWhenItClosesBeforeItsReaderTakesIt() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        let room = key()
        try store.save(connection, server: room.server)
        let inbox = BotInbox(server: room.server, store: store, historyCache: BotHistoryCache(), makeWire: { _ in RoomWire() })
        await inbox.open()
        defer { inbox.close() }
        inbox.selection.open(room: room, draft: "Shared text")
        inbox.reconcileRooms([], connectionID: connection.id, isComplete: false)
        XCTAssertNil(inbox.selection.room)
        inbox.reconcileRooms([try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 0)))], connectionID: connection.id)
        inbox.selection.room = room
        XCTAssertEqual(try XCTUnwrap(inbox.roomReader(for: room)).draft, "Shared text")
    }

    func testAStaleRoomListKeepsAParkedReplyAndRetryFromANewerEpoch() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        let roomKey = key()
        try store.save(connection, server: roomKey.server)
        let room = RoomWire(); room.epoch = 2
        var clients = [RoomWire(), room]
        let inbox = BotInbox(server: roomKey.server, store: store, historyCache: BotHistoryCache(),
                             makeWire: { _ in clients.removeFirst() })
        await inbox.open()
        defer { inbox.close() }
        inbox.selection.room = roomKey
        let reader = try XCTUnwrap(inbox.roomReader(for: roomKey))
        await reader.open()
        var message = try XCTUnwrap(RoomFixture.event(1).fields)
        message["payload"] = .object(["text": .string("Question"), "thread_id": .string("discussion")])
        reader.reply(to: try XCTUnwrap(BotRoomEvent(.object(message))))
        reader.draft = "Phone reply"
        room.loseWrite = true
        await reader.send()
        inbox.selection.room = nil

        inbox.reconcileRooms([try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 0)))], connectionID: connection.id)
        inbox.selection.room = roomKey
        let reopened = try XCTUnwrap(inbox.roomReader(for: roomKey))
        XCTAssertEqual(reopened.reply?.threadID, "discussion")
        XCTAssertEqual(reopened.uncertainSend?.text, "Phone reply")
    }

    func testARoomListReadOvertakenByACreateIsReadAgain() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        try store.save(connection, server: key().server)
        let wire = RoomWire()
        let inbox = BotInbox(server: key().server, store: store, historyCache: BotHistoryCache(), makeWire: { _ in wire })
        defer { inbox.close() }
        var created = try XCTUnwrap(RoomFixture.room(latest: 0).fields)
        created["room_id"] = .string("created-room")
        let createdRoom = try XCTUnwrap(BotGroupRoom(.object(created)))
        wire.onList = { [connection] in
            wire.onList = nil
            wire.listedRooms = [RoomFixture.room(latest: 0), .object(created)]
            inbox.updateRoom(createdRoom, connectionID: connection.id)
        }
        await inbox.open()
        XCTAssertEqual(Set(inbox.rooms(matching: "").map(\.id)), ["fixture-room", "created-room"])
    }

    func testReopeningKeepsLocallyLoadedSearchTargetsBeyondRecentCacheLimit() async throws {
        let wire = RoomWire(), subject = makeReader(wire)
        wire.latest = 600
        let first = UUID(), second = UUID()
        await subject.open(owner: first)
        await subject.loadEarlier(); await subject.loadEarlier()
        XCTAssertEqual(subject.events.first?.seq, 1)
        subject.leave(owner: first, preservingLoadedHistory: true)
        await subject.open(owner: second, preservingLoadedHistory: true)
        subject.leave(owner: first)
        XCTAssertEqual(subject.events.first?.seq, 1, "Navigation must not trim an already materialized search target")
        XCTAssertEqual(subject.events.count, 600)
        XCTAssertEqual(subject.link, .live, "An earlier owner cannot close the current reader")
        subject.close()
    }

    func testAcknowledgmentDoesNotSkipEarlierUnreadEvents() {
        var log = BotRoomLog(); log.begin(latest: 0)
        log.acknowledge(RoomFixture.event(3))
        XCTAssertEqual(log.cursor, 0)
        log.apply(RoomFixture.page((1...3).map { RoomFixture.event($0) }, cursor: 3))
        XCTAssertEqual(log.events.map(\.seq), [1, 2, 3])
    }

    func testLostSendKeepsDraftAndOnlyExplicitRetryReusesIdentity() async throws {
        let wire = RoomWire(); let reader = makeReader(wire)
        await reader.open(); reader.draft = "keep me"
        wire.loseWrite = true
        await reader.send()
        XCTAssertEqual(reader.draft, "keep me")
        XCTAssertNotNil(reader.uncertainSend)
        XCTAssertTrue(reader.commandMessage?.contains("Outcome unknown") == true)
        XCTAssertEqual(wire.writes.count, 1)
        wire.loseWrite = false
        await reader.open()
        XCTAssertEqual(wire.writes.count, 1, "Reconnect must never resend")
        await reader.send()
        XCTAssertEqual(wire.writes.count, 1, "Ordinary Send cannot mint another id while outcome is unknown")
        await reader.send(retry: true)
        XCTAssertEqual(wire.writes.count, 2)
        XCTAssertEqual(wire.writes[0].1, wire.writes[1].1)
        XCTAssertNil(reader.uncertainSend)
        XCTAssertEqual(reader.draft, "")
        XCTAssertEqual(reader.events.count, 1)
        reader.close()
    }

    func testAMalformedRoomChoicesOffersOnlyDenyAndAnAbsentListKeepsTheRoomDefault() {
        func action(_ choices: BotJSON?) -> BotRoomAction {
            var body: [String: BotJSON] = ["command": .string("echo hello")]
            if let choices { body["choices"] = choices }
            return BotRoomAction(.object(["kind": .string("approval"), "member_id": .string("chief"),
                "task_id": .string("task:1"), "execution_generation": .number(1), "request_id": .string("approval:1"),
                "approval": .object(body)]))
        }
        for malformed: BotJSON in [.null, .string("once"), .object(["once": .bool(true)]), .number(1)] {
            let room = action(malformed)
            XCTAssertEqual(room.approval?.choices, [.deny], "\(malformed)")
            XCTAssertNil(room.call(roomID: "fixture-room", choice: .once), "once cannot be sent for \(malformed)")
        }
        XCTAssertEqual(action(nil).approval?.choices, [.once, .deny])
    }

    func testStaleApprovalFailsAtActualWriteAndRejectsPermanentChoices() async throws {
        let wire = RoomWire(); wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire); await reader.open()
        let action = try XCTUnwrap(reader.status.actions.first)
        XCTAssertEqual(action.approval?.choices, [.once, .deny])
        await reader.act(action, choice: .always)
        XCTAssertTrue(wire.writes.isEmpty)
        wire.beforeWrite = {
            wire.driverStatus = RoomFixture.status(actions: [])
            await reader.poll()
        }
        await reader.act(action, choice: .once)
        XCTAssertTrue(wire.writes.isEmpty)
        XCTAssertFalse(reader.mayAct(action))
        reader.close()
    }

    func testApprovalRejectionRereadsAndLeavesExactTupleInert() async throws {
        let wire = RoomWire(); wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire); await reader.open()
        let action = try XCTUnwrap(reader.status.actions.first)
        wire.writeFailure = BotRoomFailure(code: 5119, reason: nil)
        let reads = wire.stateCalls
        await reader.act(action, choice: .once)
        XCTAssertGreaterThan(wire.stateCalls, reads)
        XCTAssertFalse(reader.mayAct(action))
        await reader.act(action, choice: .deny)
        XCTAssertEqual(wire.writes.count, 1)
        XCTAssertEqual(wire.writes[0].1["execution_generation"], .number(1))
        XCTAssertEqual(wire.writes[0].1["request_id"], .string("approval:1"))
        reader.close()
    }

    func testLostApprovalIsNotResentAfterReconnect() async throws {
        let wire = RoomWire(); wire.driverStatus = RoomFixture.status(actions: [RoomFixture.approval])
        let reader = makeReader(wire); await reader.open()
        let action = try XCTUnwrap(reader.status.actions.first)
        wire.loseWrite = true
        await reader.act(action, choice: .deny)
        wire.loseWrite = false
        await reader.open()
        XCTAssertFalse(reader.mayAct(action))
        await reader.act(action, choice: .deny)
        XCTAssertEqual(wire.writes.count, 1)
        reader.close()
    }

    func testStopUsesStateNotCancelledCountAndDisablesAtIdle() async {
        let wire = RoomWire(); wire.driverStatus = RoomFixture.status(running: 1)
        let reader = makeReader(wire); await reader.open()
        XCTAssertTrue(reader.mayStop)
        await reader.stop()
        XCTAssertTrue(reader.finishingStop)
        XCTAssertFalse(reader.mayStop)
        wire.driverStatus = RoomFixture.status()
        await reader.poll()
        XCTAssertFalse(reader.finishingStop)
        XCTAssertFalse(reader.showsStop)
        XCTAssertFalse(reader.mayStop)
        reader.close()
    }

    func testAcceptedSendStopAndApprovalPublishFeedbackAndRejectionsDoNot() async throws {
        let wire = RoomWire()
        wire.driverStatus = RoomFixture.status(running: 1, actions: [RoomFixture.approval])
        let reader = makeReader(wire); await reader.open()
        let action = try XCTUnwrap(reader.status.actions.first)
        reader.draft = "hello"
        await reader.send()
        XCTAssertEqual(reader.feedback, BotFeedback(.sent, after: nil))
        await reader.act(action, choice: .once)
        XCTAssertEqual(reader.feedback?.event, .approved(.once))
        await reader.stop()
        XCTAssertEqual(reader.feedback?.event, .stopped)
        XCTAssertEqual(reader.feedback?.id, 3)
        reader.close()

        let rejected = RoomWire(); rejected.writeFailure = BotRoomFailure(code: 5119, reason: nil)
        rejected.driverStatus = RoomFixture.status(running: 1, actions: [RoomFixture.approval])
        let refused = makeReader(rejected); await refused.open()
        refused.draft = "hello"
        await refused.send()
        await refused.act(try XCTUnwrap(refused.status.actions.first), choice: .deny)
        await refused.stop()
        XCTAssertEqual(rejected.writes.count, 3)
        XCTAssertNil(refused.feedback)
        refused.close()
    }

    func testRetryRejectionRefreshesAndUnknownActionsStayReadOnly() async throws {
        let wire = RoomWire()
        wire.driverStatus = RoomFixture.status(actions: [.object(["kind": .string("retry"), "task_id": .string("task:1")]),
            .object(["kind": .string("future")])])
        let reader = makeReader(wire); await reader.open()
        let retry = reader.status.actions[0], unknown = reader.status.actions[1]
        XCTAssertTrue(reader.mayAct(retry)); XCTAssertFalse(unknown.isAnswerable)
        await reader.act(unknown)
        XCTAssertTrue(wire.writes.isEmpty)
        wire.writeFailure = BotRoomFailure(code: 5118, reason: nil)
        let reads = wire.stateCalls
        await reader.act(retry)
        XCTAssertEqual(wire.writes.first?.0, "groups.retry")
        XCTAssertGreaterThan(wire.stateCalls, reads)
        reader.close()
    }

    func testACanonicalRoomTaskIsRetriedOrDiscardedUnderItsFence() async throws {
        let wire = RoomWire()
        var caps = RoomFixture.capabilities.fields!
        caps["methods"] = .array((RoomFixture.methods + ["groups.discard"]).map(BotJSON.string))
        wire.capabilities = .object(caps)
        func action(_ kind: String, _ task: String, member: String = "chief") -> BotJSON {
            .object(["kind": .string(kind), "member_id": .string(member), "task_id": .string(task), "execution_generation": .number(3)])
        }
        wire.driverStatus = RoomFixture.status(actions: [action("retry", "prepare:fixture-room", member: "chief, coder"),
                                                         action("discard", "task:2")])
        let reader = makeReader(wire); await reader.open()
        let retry = reader.status.actions[0], discard = reader.status.actions[1]
        XCTAssertFalse(discard.isRetry)
        XCTAssertTrue(reader.mayAct(discard))
        await reader.act(retry)
        let attempt = HermesCall.RoomAttempt(memberID: "chief, coder", executionGeneration: 3)
        XCTAssertEqual(wire.writeCalls.first, .groupsRetry(roomID: "fixture-room", taskID: "prepare:fixture-room", attempt: attempt))
        await reader.act(discard)
        XCTAssertNil(reader.commandMessage)
        XCTAssertEqual(wire.writes.last?.0, "groups.discard")
        XCTAssertEqual(wire.writes.last?.1, ["room_id": .string("fixture-room"), "member_id": .string("chief"),
                                             "task_id": .string("task:2"), "execution_generation": .number(3)])
        reader.close()

        wire.capabilities = RoomFixture.capabilities
        let older = makeReader(wire); await older.open()
        XCTAssertFalse(older.mayAct(older.status.actions[1]))
        older.close()
    }

    func testForeignOrMissingAuthorityAndMissingMethodPreventWrites() async {
        let wire = RoomWire(); wire.authority = "elsewhere"
        let reader = makeReader(wire); await reader.open(); reader.draft = "hello"
        XCTAssertFalse(reader.showsComposer)
        await reader.send(); XCTAssertTrue(wire.writes.isEmpty)
        wire.authority = "fixture-install"
        var caps = RoomFixture.capabilities.fields!
        caps["methods"] = .array(["groups.list", "groups.state", "groups.log"].map(BotJSON.string))
        wire.capabilities = .object(caps)
        await reader.open()
        XCTAssertFalse(reader.maySend)
        reader.close()
    }

    func testCloseBeforeWriteRejectsDispatchAndLateReplyCannotPublish() async {
        let wire = RoomWire(); let reader = makeReader(wire); await reader.open()
        reader.draft = "hello"
        wire.beforeWrite = { reader.close() }
        await reader.send()
        XCTAssertTrue(wire.writes.isEmpty)
        XCTAssertTrue(reader.events.isEmpty)
        XCTAssertEqual(reader.draft, "hello")
        XCTAssertNil(reader.uncertainSend)
    }

    func testARejectedPasswordStopsTheRoomNeedingSignIn() async {
        let wire = RoomWire(); wire.latest = 3; wire.connectFailure = BotFailure.transport
        var clients = 0
        let reader = BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!,
                                   cache: BotHistoryCache(), makeWire: { _ in clients += 1; return wire })
        await reader.open()
        XCTAssertEqual(reader.link, .stopped)
        XCTAssertFalse(reader.needsSignIn, "a lost route keeps Reconnect")

        wire.connectFailure = nil; await reader.open()
        XCTAssertEqual(reader.link, .live)
        reader.close()

        wire.connectFailure = BotFailure.rejected(401); await reader.open()
        XCTAssertEqual(reader.link, .stopped)
        XCTAssertTrue(reader.needsSignIn)
        XCTAssertEqual(clients, 3)

        reader.close()
        XCTAssertTrue(reader.events.isEmpty)
        await reader.open()
        XCTAssertEqual(clients, 3, "the refused password is not sent again")
        XCTAssertEqual(reader.link, .stopped)
        XCTAssertTrue(reader.needsSignIn)
        XCTAssertEqual(reader.events.map(\.seq), [1, 2, 3], "the saved history is back on screen")
        XCTAssertEqual(reader.errorMessage, "Hermes didn't accept the username or password.")
    }

    func testRoomMentionsUseHandlesAndIncludeBroadcastTargets() throws {
        var value = RoomFixture.room(latest: 0).fields!
        value["members"] = .array([.object(["member_id": .string("member"), "handle": .string("chief"), "display_name": .string("Chief of Staff")])])
        let room = try XCTUnwrap(BotGroupRoom(.object(value)))
        XCTAssertEqual(BotRoomMentions.completions(room: room, query: "").map(\.tag), ["chief", "all", "everyone"])
        XCTAssertEqual(BotRoomMentions.completions(room: room, query: "Staff").map(\.tag), ["chief"])
    }

    func testRoomChipsOnlyRecognizeTheHandleThatRoutesToTheMember() throws {
        let profile = try XCTUnwrap(BotProfile(.object(["name": .string("mapmaker"), "display_name": .string("Guide")])))
        var value = try XCTUnwrap(RoomFixture.room(latest: 0).fields)
        value["members"] = .array([.object(["member_id": .string("member"), "profile": .string(profile.id),
                                            "handle": .string("team.east:guide")])])
        let room = try XCTUnwrap(BotGroupRoom(.object(value)))
        let references = BotRoomMentions.chipReferences(room: room, roster: [profile], avatars: [:])
        let tokens = ComposerChipTokenizer.tokens(
            in: "@mapmaker @guide @team.east:guide @team.east:guide. ",
            catalog: ComposerChipCatalog(skills: [], bots: references)
        )
        XCTAssertEqual(tokens.map(\.source), ["@team.east:guide"])
    }

    func testRoomMemberPickerInsertsAtTheCaretWithoutSplittingTheNextWord() {
        let text = "Ask 🗺️ about the ferry"
        let start = (text as NSString).range(of: " about").location
        let result = BotRoomMentions.inserting("atlas", into: text, selection: NSRange(location: start, length: 0))
        XCTAssertEqual(result.draft, "Ask 🗺️ @atlas about the ferry")
        XCTAssertEqual(result.selection.location, (result.draft as NSString).range(of: "about").location)
    }

    private func key() -> BotRoomKey { BotRoomKey(server: URL(string: "https://webui.example")!, connectionID: connection.id, roomID: "fixture-room") }
    private func makeReader(_ wire: RoomWire, cache: BotHistoryCache = BotHistoryCache(), expired: @escaping () -> Void = {}) -> BotRoomReader {
        BotRoomReader(key: key(), connection: connection, room: BotGroupRoom(RoomFixture.room(latest: 0))!, cache: cache, makeWire: { _ in wire }, onExpired: expired)
    }
}

final class BotRoomTranscriptWindowTests: XCTestCase {
    func testOpensOnTheNewestPageBeforeAndAfterSeeding() {
        let events = Self.events(1...300)
        var window = BotRoomTranscriptWindow()
        XCTAssertEqual(window.start(in: events), 250, "The first frame must already be bounded")

        window.seed(events, live: true)
        XCTAssertEqual(window.start(in: events), 250)
        XCTAssertEqual(window.start(in: []), 0)
    }

    func testOpenTimeCatchUpAfterACacheRestoreStaysOnTheNewestPage() {
        var window = BotRoomTranscriptWindow()
        let restored = Self.events(1...300)
        window.seed(restored, live: false)
        XCTAssertEqual(window.start(in: restored), 250)

        let caughtUp = Self.events(1...500)
        window.seed(caughtUp, live: true)
        XCTAssertEqual(caughtUp.count - window.start(in: caughtUp), BotRoomTranscriptWindow.pageSize)
    }

    func testReconnectWithATrimmedTranscriptFallsBackToTheNewestPage() {
        var window = BotRoomTranscriptWindow()
        let loaded = Self.events(1...600)
        window.seed(loaded, live: true)
        window.reveal(10, in: loaded)

        let restored = Self.events(101...600)
        XCTAssertEqual(window.start(in: restored), 450, "Reconnecting must not build the whole snapshot")
        window.seed(restored, live: true)
        XCTAssertEqual(restored[window.start(in: restored)].seq, 551)
    }

    func testPrependedHistoryStaysHiddenAndNewEventsStillShow() {
        var window = BotRoomTranscriptWindow()
        window.seed(Self.events(201...300), live: true)
        let firstShown = 251

        let prepended = Self.events(1...300)
        window.seed(prepended, live: true)
        XCTAssertEqual(prepended[window.start(in: prepended)].seq, firstShown)

        let appended = Self.events(1...310)
        window.seed(appended, live: true)
        XCTAssertEqual(appended[window.start(in: appended)].seq, firstShown)
        XCTAssertEqual(appended.count - window.start(in: appended), 60)
    }

    func testFollowingTheBottomKeepsOnlyTheNewestPageAsEventsArrive() {
        var window = BotRoomTranscriptWindow()
        window.seed(Self.events(1...300), live: true)

        let appended = Self.events(1...310)
        window.seed(appended, live: true, following: true)
        XCTAssertEqual(appended.count - window.start(in: appended), BotRoomTranscriptWindow.pageSize)
    }

    func testLoadEarlierRevealsHiddenPagesBeforeAskingTheRoom() {
        let events = Self.events(1...120)
        var window = BotRoomTranscriptWindow()
        window.seed(events, live: true)

        XCTAssertTrue(window.showEarlier(in: events))
        XCTAssertEqual(window.start(in: events), 20)
        XCTAssertTrue(window.showEarlier(in: events))
        XCTAssertEqual(window.start(in: events), 0)
        XCTAssertFalse(window.showEarlier(in: events), "Only a room fetch can go further back")
    }

    func testSearchHitOlderThanTheWindowIsBuiltAndStaysShown() {
        let events = Self.events(1...300)
        var window = BotRoomTranscriptWindow()
        window.seed(events, live: true)

        XCTAssertEqual(window.start(in: events, keeping: 40), 39, "The hit's row must exist before the jump")
        XCTAssertEqual(window.start(in: events, keeping: 999), 250, "An absent hit does not widen the window")
        window.reveal(40, in: events)
        XCTAssertEqual(window.start(in: events), 39)
    }

    func testClosingOrRestartingTheRoomReanchorsOnTheNewestPage() {
        var window = BotRoomTranscriptWindow()
        window.seed(Self.events(1...300), live: true)
        _ = window.showEarlier(in: Self.events(1...300))

        window.seed([], live: true)
        window.seed(Self.events(1...300), live: true)
        XCTAssertEqual(window.start(in: Self.events(1...300)), 250)

        let restarted = Self.events(1...80)
        window.seed(restarted, live: true)
        XCTAssertEqual(window.start(in: restarted), 30)
    }

    private static func events(_ range: ClosedRange<Int>) -> [BotRoomEvent] {
        range.compactMap { BotRoomEvent(RoomFixture.event($0)) }
    }
}

enum RoomFixture {
    static let approval = BotJSON.object(["kind": .string("approval"), "member_id": .string("chief"),
        "task_id": .string("task:1"), "execution_generation": .number(1), "request_id": .string("approval:1"),
        "approval": .object(["command": .string("echo hello"), "choices": .array([.string("once"), .string("always"), .string("deny")])])])
    static func status(running: Int = 0, stopping: Int = 0, actions: [BotJSON] = []) -> BotJSON {
        .object(["working": .bool(running > 0), "blocked": .bool(!actions.isEmpty || stopping > 0),
                 "counts": .object(["running": .number(Double(running)), "stopping": .number(Double(stopping))]),
                 "pending_actions": .array(actions)])
    }
    static let methods = ["groups.capabilities", "groups.list", "groups.state", "groups.log",
                          "groups.send", "groups.stop", "groups.approve", "groups.retry",
                          "groups.create", "groups.rename", "groups.disband"]
    static let capabilities = BotJSON.object(["driver": .bool(true), "methods": .array(RoomFixture.methods.map(BotJSON.string)),
        "authority_gateway_id": .string("fixture-install"), "max_log_limit": .number(100)])
    static func room(latest: Int) -> BotJSON {
        .object(["room_id": .string("fixture-room"), "name": .string("Comms"), "latest_seq": .number(Double(latest)),
            "authority_gateway_id": .string("fixture-install"), "authority_epoch": .number(1),
            "members": .array([.object(["member_id": .string("chief"), "profile": .string("chief-of-staff")])])])
    }
    static func event(_ seq: Int, kind: String = "message.user") -> BotJSON {
        .object(["room_id": .string("fixture-room"), "seq": .number(Double(seq)), "kind": .string(kind),
            "actor": .object(["id": .string("chief")]), "payload": .object(["text": .string("Message \(seq)")])])
    }
    static func page(_ events: [BotJSON], cursor: Int, more: Bool = false) -> BotJSON {
        .object(["events": .array(events), "cursor": .number(Double(cursor)), "has_more": .bool(more),
                 "authority": .object(["gateway_id": .string("fixture-install"), "epoch": .number(1)])])
    }
}

@MainActor final class RoomWire: BotTransport {
    var replayEpoch: String? = "epoch"
    var onEvent: ((BotJSON) -> Void)?
    var onDisconnect: ((Error) -> Void)?
    var latest = 0
    var capabilities = RoomFixture.capabilities
    var disbanded = false
    var roomName = "Comms"
    var members: [BotJSON]?
    var listedRooms: [BotJSON]?
    var listCalls = 0
    var onList: (() -> Void)?
    var listFailure: Error?
    var connectFailure: Error?
    var authority = "fixture-install"
    var epoch = 1
    var logStarts: [Int] = []
    var onLogRequest: (() -> Void)?
    var stateCalls = 0
    var closed = 0
    var kind = "message.user"
    var failure: Error?
    var driverStatus = RoomFixture.status()
    var writes: [(String, [String: BotJSON])] = []
    var writeCalls: [HermesCall] = []
    var beforeWrite: (() async -> Void)?
    var beforeSummaryDispatch: (() async -> Void)?
    var beforeSummaryReply: (() async -> Void)?
    var writeFailure: Error?
    var loseWrite = false
    var holdWrite = false
    var onWriteHeld: (() -> Void)?
    private var writeReply: BotJSON?
    private var heldWrite: CheckedContinuation<BotJSON, Never>?
    private var sentEvents: [String: BotJSON] = [:]
    var holdState = false
    var onHeld: (() -> Void)?
    private var held: CheckedContinuation<BotJSON, Never>?
    func connect() async throws { if let connectFailure { throw connectFailure } }
    func close() { closed += 1 }
    func call(_ call: HermesCall, validateDispatch: (() throws -> Void)?) async throws -> BotJSON {
        let method = call.method, params = try call.params()
        if ["groups.send", "groups.stop", "groups.approve", "groups.retry", "groups.discard", "groups.create", "groups.rename",
            "groups.disband"].contains(method) {
            await beforeWrite?()
            try validateDispatch?()
            writes.append((method, params)); writeCalls.append(call)
            if let writeFailure { throw writeFailure }
            var result: BotJSON
            switch method {
            case "groups.send":
                let id = params["event_id"]!.text!
                if sentEvents[id] == nil {
                    latest += 1
                    var event = RoomFixture.event(latest).fields!
                    var payload = params["payload"]!.fields!
                    payload["text"] = .string(payload["text"]!.text!.trimmingCharacters(in: .whitespacesAndNewlines))
                    event["payload"] = .object(payload)
                    event["event_id"] = .string("user:" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined())
                    sentEvents[id] = .object(event)
                }
                result = .object(["accepted": .bool(true), "client_event_id": params["event_id"]!, "event": sentEvents[id]!])
            case "groups.create":
                var room = RoomFixture.room(latest: 0).fields!
                room["room_id"] = params["room_id"]; room["name"] = params["name"]; room["members"] = params["members"]
                result = .object(["room": .object(room)])
            case "groups.rename":
                roomName = params["name"]!.text!; latest += 1
                var room = RoomFixture.room(latest: latest).fields!
                room["name"] = .string(roomName)
                var event = RoomFixture.event(latest, kind: "room.renamed").fields!
                event["payload"] = .object(["name": .string(roomName)])
                room["event"] = .object(event); sentEvents[params["event_id"]!.text!] = .object(event)
                result = .object(["room": .object(room)])
            case "groups.disband":
                disbanded = true
                result = .object(["tombstone": .object(["room_id": params["room_id"]!, "disbanded_at": .number(100)])])
            case "groups.stop":
                driverStatus = RoomFixture.status(stopping: 1)
                result = .object(["cancelled": .number(1)])
            case "groups.approve": result = .object(["approved": .bool(true)])
            case "groups.discard": result = .object(["discarded": .bool(true), "task": params["task_id"]!])
            default: result = .object(["retried": .bool(true)])
            }
            if loseWrite { onDisconnect?(BotFailure.transport); throw BotFailure.transport }
            if holdWrite {
                writeReply = result
                return await withCheckedContinuation { heldWrite = $0; onWriteHeld?() }
            }
            return result
        }
        if method == "llm.oneshot" { await beforeSummaryDispatch?() }
        try validateDispatch?()
        switch method {
        case "llm.oneshot":
            writes.append((method, params))
            await beforeSummaryReply?()
            return .object(["text": .string("Room command explanation")])
        case "profiles.list": return .object(["profiles": .array([])])
        case "session.active_list": return .object(["sessions": .array([])])
        case "groups.capabilities": return capabilities
        case "groups.list":
            listCalls += 1
            if let listFailure { throw listFailure }
            var room = RoomFixture.room(latest: latest).fields!
            room["name"] = .string(roomName)
            if disbanded { room["disbanded_at"] = .number(100) }
            let listed = BotJSON.object(["rooms": .array(listedRooms ?? [.object(room)]), "next_offset": .null])
            onList?()
            return listed
        case "groups.state":
            stateCalls += 1
            if let failure { throw failure }
            if holdState { return await withCheckedContinuation { held = $0; onHeld?() } }
            var room = RoomFixture.room(latest: latest).fields!
            room["name"] = .string(roomName)
            if let members { room["members"] = .array(members) }
            room["authority_gateway_id"] = .string(authority); room["authority_epoch"] = .number(Double(epoch))
            return .object(["room": .object(room), "driver_status": driverStatus])
        case "groups.log":
            onLogRequest?()
            let start = params["since_seq"]!.integer!; logStarts.append(start)
            let end = min(latest, start + params["limit"]!.integer!)
            let events = end > start ? ((start + 1)...end).map { seq in
                sentEvents.values.first { $0["seq"].integer == seq } ?? RoomFixture.event(seq, kind: kind)
            } : []
            var page = RoomFixture.page(events, cursor: end, more: end < latest).fields!
            page["authority"] = .object(["gateway_id": .string(authority), "epoch": .number(Double(epoch))])
            return .object(page)
        default: XCTFail("Unexpected room method: \(method)"); throw BotFailure.unsupported
        }
    }
    func releaseWrite() {
        if let writeReply { heldWrite?.resume(returning: writeReply) }
        heldWrite = nil; writeReply = nil
    }
    func releaseState(latest: Int) {
        held?.resume(returning: .object(["room": RoomFixture.room(latest: latest)])); held = nil
    }
}

private extension BotRoomTests {
    static let liveFixture = #"""
{
  "capabilities": {
    "protocol_version": 2,
    "driver": true,
    "persistent_process": true,
    "authority_gateway_id": "fixture-install",
    "room_link": {
      "enabled": true,
      "profile": "default",
      "catalog": {
        "installation_id": "fixture-install",
        "protocol_versions": [
          2
        ],
        "link_modes": [
          "direct"
        ],
        "persistent_process": true,
        "text": true,
        "attachments": false,
        "execution_policy": {
          "version": 1,
          "target_profile": "default",
          "enabled_toolsets": [
            "agentmail",
            "bot_room",
            "browser",
            "code_execution",
            "connections",
            "cronjob",
            "delegation",
            "file",
            "firecrawl",
            "image_gen",
            "memory",
            "session_search",
            "skills",
            "terminal",
            "todo",
            "vision",
            "web"
          ],
          "approval_mode": "manual",
          "max_iterations": 75,
          "policy_digest": "46af513ec7dbfd1a0f166c8a3c8d5a2a79543a8b55a105b447fdd21fb7c09605"
        },
        "endpoint": {
          "available": false,
          "reason": "not_configured"
        },
        "catalog_digest": "9bb855f5a5164a77d444b2ca9a4660e3a0e289978a7514139422dedc791d0b98"
      },
      "endpoint": {
        "available": false,
        "reason": "not_configured"
      }
    },
    "features": [
      "authority_epoch",
      "coordinator_fencing",
      "room_identity",
      "monotonic_log",
      "idempotent_send",
      "replayable_disband",
      "typed_events",
      "actor_identity",
      "log_replication",
      "authority_takeover"
    ],
    "methods": [
      "groups.capabilities",
      "groups.list",
      "groups.create",
      "groups.state",
      "groups.send",
      "groups.rename",
      "groups.log",
      "groups.disband",
      "groups.replicate",
      "groups.replica_state",
      "groups.promote",
      "groups.demote",
      "groups.stop",
      "groups.retry",
      "groups.approve",
      "groups.peer.invite",
      "groups.peer.revoke",
      "groups.peer.register"
    ],
    "max_log_limit": 500
  },
  "list": {
    "rooms": [
      {
        "room_id": "5ba46d7d-0364-409d-b5a8-a3f29e6d1ceb",
        "name": "Comms",
        "members": [
          {
            "display_name": "chief-of-staff",
            "handle": "chief-of-staff",
            "member_id": "chief-of-staff",
            "profile": "chief-of-staff",
            "target": {
              "kind": "local",
              "profile": "chief-of-staff"
            }
          },
          {
            "display_name": "inbox-triage",
            "handle": "inbox-triage",
            "member_id": "inbox-triage",
            "profile": "inbox-triage",
            "target": {
              "kind": "local",
              "profile": "inbox-triage"
            }
          }
        ],
        "authority_gateway_id": "fixture-install",
        "authority_epoch": 1,
        "revision": 1,
        "created_at": 1789433946.8950279,
        "updated_at": 1789433946.8950279,
        "idempotent": false,
        "latest_seq": 0
      }
    ],
    "next_offset": null
  },
  "state": {
    "room": {
      "room_id": "5ba46d7d-0364-409d-b5a8-a3f29e6d1ceb",
      "name": "Comms",
      "members": [
        {
          "display_name": "chief-of-staff",
          "handle": "chief-of-staff",
          "member_id": "chief-of-staff",
          "profile": "chief-of-staff",
          "target": {
            "kind": "local",
            "profile": "chief-of-staff"
          }
        },
        {
          "display_name": "inbox-triage",
          "handle": "inbox-triage",
          "member_id": "inbox-triage",
          "profile": "inbox-triage",
          "target": {
            "kind": "local",
            "profile": "inbox-triage"
          }
        }
      ],
      "authority_gateway_id": "fixture-install",
      "authority_epoch": 1,
      "revision": 1,
      "created_at": 1789433946.8950279,
      "updated_at": 1789433946.8950279,
      "idempotent": false,
      "latest_seq": 0
    },
    "driver_status": {
      "running": true,
      "working": false,
      "blocked": false,
      "counts": {},
      "pending_actions": [],
      "peer_routes": []
    }
  }
}
"""#
}
