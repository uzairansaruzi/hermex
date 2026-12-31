import XCTest
@testable import HermesMobile

@MainActor final class HermesTeammateWaitsTests: HermesChatTestCase {
    func testARequestMovesFromQueuedToYourApprovalAndClearsOnlyOnASuccessfulRead() async throws {
        let chat = await openChat()
        chat.answer([delivery("d1", "fern", "queued"), delivery("d2", "scout", "working")])
        await chat.waits.refresh()
        XCTAssertEqual(chat.host.requests.last { $0["method"].text == "bot_delivery.list" }?["params"]["profile"], .string("atlas"))
        XCTAssertEqual(chat.waits.ongoing.map(\.state), [.queued, .working])
        XCTAssertTrue(chat.waits.needingYou.isEmpty)

        chat.answer([delivery("d1", "fern", "waiting_on_you", ["waiting_on": .string("approval")]),
                     delivery("d2", "scout", "working")])
        await chat.waits.refresh()
        XCTAssertEqual(chat.waits.needingYou.map(\.target), ["fern"])
        XCTAssertEqual(chat.waits.ongoing.map(\.target), ["scout"])

        chat.host.always("bot_delivery.list", .init(error: 5096, message: "storage unavailable"))
        await chat.waits.refresh()
        XCTAssertEqual(chat.waits.needingYou.map(\.target), ["fern"], "A failed read doesn't mean the work finished")
        XCTAssertTrue(chat.waits.isStale)

        chat.answer([])
        await chat.waits.refresh()
        XCTAssertTrue(chat.waits.isEmpty)
        XCTAssertFalse(chat.waits.isStale)
    }

    func testOnlyOneRosterProfileCanBeOpenedAndItKeepsTheSendersPlace() async throws {
        let chat = await openChat(roster: ["atlas", "fern", "scout", "twin", "twin"])
        let rows = ["fern", "twin", "gone", "atlas"].map { delivery($0, $0, "waiting_on_you", ["waiting_on": .string("clarify")]) }
        chat.answer(rows)
        await chat.waits.refresh()
        XCTAssertEqual(chat.waits.needingYou.map { chat.waits.teammate(for: $0)?.id }, ["fern", nil, nil, nil])

        let fern = try XCTUnwrap(chat.waits.needingYou.first.flatMap(chat.waits.teammate))
        let atlas = try XCTUnwrap(chat.turn.botProfile)
        var selection = BotInboxSelection()
        selection.profile = atlas
        selection.open(teammate: fern)
        let visit = try XCTUnwrap(selection.teammates.last)
        let opened = visit.chat(server: server, connection: connection)
        XCTAssertEqual(opened.target, .canonicalChat(profile: "fern"))
        XCTAssertEqual(opened.server, server)
        XCTAssertEqual(opened.connection, connection)
        XCTAssertEqual(selection.profile?.id, "atlas")

        let scout = try XCTUnwrap(chat.turn.settings.bots.first { $0.id == "scout" })
        selection.open(teammate: scout)
        XCTAssertEqual(selection.visibleProfile?.id, "scout")
        selection.returnFromTeammates(to: 1)
        XCTAssertEqual(selection.teammates, [visit], "Back from a teammate's teammate returns to the chat that opened it")

        selection.open(teammate: scout)
        selection.open(teammate: atlas)
        XCTAssertTrue(selection.teammates.isEmpty, "A request back to the sender returns to the chat already open")
        XCTAssertEqual(selection.profile?.id, "atlas")
    }

    func testATeammateStaysUnresolvedUntilARosterReadCompletes() async throws {
        let chat = await openChat()
        let rosterReads = { chat.host.requests.filter { $0["method"].text == "profiles.list" }.count }
        chat.host.always("profiles.list", .init(error: 5000, message: "roster unavailable"))
        chat.answer([delivery("d1", "newcomer", "waiting_on_you", ["waiting_on": .string("approval")])])
        await chat.waits.refresh()
        let row = try XCTUnwrap(chat.waits.needingYou.first)
        XCTAssertNil(chat.waits.teammate(for: row))
        XCTAssertFalse(chat.waits.isMissing(row), "A failed roster read doesn't mean the Bot is gone")

        chat.list(["atlas", "newcomer"])
        await chat.waits.refresh()
        XCTAssertEqual(chat.waits.teammate(for: row)?.id, "newcomer")

        chat.answer([delivery("d2", "gone", "working")])
        await chat.waits.refresh()
        let gone = try XCTUnwrap(chat.waits.ongoing.first)
        XCTAssertTrue(chat.waits.isMissing(gone))
        let settled = rosterReads()
        await chat.waits.refresh()
        XCTAssertEqual(rosterReads(), settled, "A completed lookup isn't repeated")
    }

    func testATapOpensOnlyADeliveryTheHostStillLists() async throws {
        let chat = await openChat()
        chat.answer([delivery("d1", "fern", "failed", ["reason": .string("unknown_outcome")])])
        await chat.waits.refresh()
        let failure = try XCTUnwrap(chat.waits.failed.first)
        let opened = await chat.waits.teammateToOpen(for: failure)
        XCTAssertEqual(opened?.id, "fern")

        chat.host.always("bot_delivery.list", .init(error: 5096, message: "storage unavailable"))
        let unread = await chat.waits.teammateToOpen(for: failure)
        XCTAssertNil(unread)
        XCTAssertEqual(chat.waits.failed, [failure], "A failed read keeps the row and stays put")

        chat.answer([delivery("d2", "fern", "working")])
        let recreated = await chat.waits.teammateToOpen(for: failure)
        XCTAssertNil(recreated, "A Bot recreated under the same name isn't the one that failed")
        XCTAssertEqual(chat.waits.ongoing.map(\.id), ["d2"])
    }

    func testADismissedFailureStaysHiddenForThisSenderOnly() async throws {
        let chat = await openChat()
        let failure = delivery("d1", "fern", "failed", ["reason": .string("unknown_outcome")])
        chat.answer([failure])
        await chat.waits.refresh()
        chat.waits.dismiss(try XCTUnwrap(chat.waits.failed.first))
        XCTAssertTrue(chat.waits.isEmpty)

        let reopened = HermesTeammateWaits(engine: chat.turn.engine, settings: chat.turn.settings, defaults: chat.defaults)
        await reopened.refresh()
        XCTAssertTrue(reopened.isEmpty)

        let other = await openChat(profile: "piper", defaults: chat.defaults)
        other.answer([failure])
        await other.waits.refresh()
        XCTAssertEqual(other.waits.failed.map(\.id), ["d1"])
    }

    func testALateReplyAfterLeavingTheChatIsIgnored() async {
        let chat = await openChat()
        chat.answer([delivery("d1", "fern", "working")])
        chat.host.withhold("bot_delivery.list")
        let asked = expectation(description: "deliveries asked for")
        chat.host.expect(asked, onNext: "bot_delivery.list")
        let read = Task { await chat.waits.refresh() }
        await fulfillment(of: [asked], timeout: 2)

        chat.turn.engine.suspend()
        chat.host.releaseWithheld("bot_delivery.list")
        await read.value
        XCTAssertTrue(chat.waits.isEmpty)
    }

    func testAHostWithoutTheMethodIsAskedOnce() async {
        let chat = await openChat()
        chat.host.always("bot_delivery.list", .init(error: -32601, message: "method not found"))
        await chat.waits.refresh()
        await chat.waits.refresh()
        XCTAssertTrue(chat.waits.isEmpty)
        XCTAssertEqual(chat.host.requests.filter { $0["method"].text == "bot_delivery.list" }.count, 1)
    }

    @MainActor private struct Chat {
        let turn: HermesChatTurnCoordinator
        let model: ChatViewModel
        let host: BotSocketHost
        let waits: HermesTeammateWaits
        let defaults: UserDefaults

        func answer(_ rows: [BotJSON]) {
            host.always("bot_delivery.list", .init(result: .object([
                "sender": .string(turn.engine.target.profile), "deliveries": .array(rows)
            ])))
        }

        func list(_ roster: [String]) {
            host.always("profiles.list", .init(result: .object(["profiles": .array(roster.map { .object(["name": .string($0)]) })])))
        }
    }

    private func delivery(_ id: String, _ target: String, _ state: String, _ extra: [String: BotJSON] = [:]) -> BotJSON {
        .object(["delivery_id": .string(id), "target": .string(target), "target_handle": .string(target), "state": .string(state),
                 "since": .number(1), "preview": .string("Check trail conditions")].merging(extra) { $1 })
    }

    private func openChat(profile: String = "atlas", roster: [String] = ["atlas", "fern", "scout", "piper"],
                          defaults: UserDefaults? = nil) async -> Chat {
        let host = BotSocketHost()
        host.answerIdleChat(profile: profile)
        host.always("profiles.list", .init(result: .object(["profiles": .array(roster.map { .object(["name": .string($0)]) })])))
        let client = BotClient(http: host.connection(connection))
        let (turn, model) = await open(conversation(client, target: .canonicalChat(profile: profile)))
        await waitUntil("the roster") { !turn.settings.profiles.isEmpty }
        let defaults = defaults ?? isolatedDefaults()
        return Chat(turn: turn, model: model, host: host,
                    waits: HermesTeammateWaits(engine: turn.engine, settings: turn.settings, defaults: defaults), defaults: defaults)
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "HermesTeammateWaitsTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return UserDefaults(suiteName: suite)!
    }
}
