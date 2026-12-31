import XCTest
@testable import HermesMobile

@MainActor final class DeliveredPushAlertsTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let pairing = PushPairing(relayURL: URL(string: "https://relay.example")!,
                                      installKey: String(repeating: "0123456789abcdef", count: 4),
                                      previewKey: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=")
    private let pluginEventIDForCall1 = "19b2c4315bfd7c9b9925c0243f210745"
    private let opened = Date(timeIntervalSince1970: 1_790_000_000)
    private let tray = AlertTray()

    func testReadingAChatClearsOnlyItsOwnEarlierReplyAlert() throws {
        let earlier = opened.addingTimeInterval(-60)
        let rekeyed = PushPairing(relayURL: pairing.relayURL, installKey: pairing.installKey,
                                  previewKey: Data(repeating: 9, count: 32).base64EncodedString())
        let otherInstall = PushPairing(relayURL: pairing.relayURL, installKey: String(repeating: "f", count: 64),
                                       previewKey: pairing.previewKey)
        tray.alerts = [
            try alert("read", at: earlier),
            try alert("arrived while loading", at: opened.addingTimeInterval(1)),
            try alert("other session", session: "other", at: earlier),
            try alert("same key in another Profile", profile: "work", at: earlier),
            try alert("no Profile in the preview", profile: nil, at: earlier),
            try alert("previews off", sealed: false, at: earlier),
            try alert("earlier pairing", pairing: rekeyed, at: earlier),
            try alert("other install", pairing: otherInstall, at: earlier),
            try alert("approval", kind: "approval", at: earlier),
            try alert("failed turn", kind: "turn_error", at: earlier),
            try alert("webui", source: "webui", at: earlier),
            DeliveredPushAlert(identifier: "local reminder", deliveredAt: earlier, userInfo: ["session_id": "tip"])
        ]
        let before = tray.identifiers

        let mark = PushReadMark(server: server, profile: "default", sessionID: "tip",
                                through: HistoryReadStart(date: opened, instant: .now))
        DeliveredPushAlerts(store: tray) { _ in nil }.clearReplies(mark)
        XCTAssertEqual(tray.identifiers, before, "an unpaired server owns no alert")

        alerts().clearReplies(mark)
        XCTAssertEqual(tray.identifiers, before.filter { $0 != "read" })
    }

    func testAnAlertThatArrivesAfterTheClockWentBackStays() throws {
        tray.alerts = [try alert("arrived after the clock went back", at: Date(timeIntervalSinceNow: 1))]
        let beforeTheChange = HistoryReadStart(date: Date(timeIntervalSinceNow: 600), instant: .now)
        alerts().clearReplies(PushReadMark(server: server, profile: "default", sessionID: "tip", through: beforeTheChange))
        XCTAssertEqual(tray.identifiers, ["arrived after the clock went back"])
    }

    func testAFinishedCallClearsItsRequestAlertUnlessThatKindIsStillOpen() throws {
        let earlier = opened.addingTimeInterval(-60)
        tray.alerts = [
            try alert("finished", kind: "approval", eventID: pluginEventIDForCall1, at: earlier),
            try alert("waiting", kind: "approval", eventID: eventID("approval", "call-2"), at: earlier),
            try alert("asked after the evidence", kind: "approval", eventID: pluginEventIDForCall1, at: opened.addingTimeInterval(1)),
            try alert("answered question", kind: "clarify", eventID: eventID("clarify", "call-1"), at: earlier)
        ]
        clearRequests(stillOpen: ["approval"])
        XCTAssertEqual(tray.identifiers, ["finished", "waiting", "asked after the evidence"])
        clearRequests(stillOpen: [])
        XCTAssertEqual(tray.identifiers, ["waiting", "asked after the evidence"])
    }

    func testOpeningAChatClearsARequestAnsweredElsewhereAndKeepsTheOneStillWaiting() async throws {
        let wire = AlertChatWire()
        wire.rows = [row(1, "user", ["content": .string("Go")]), call(2, "call-1"), result(3, "call-1"),
                     call(4, "reused"), result(5, "reused"), call(6, "reused")]
        tray.alerts = [
            try alert("answered on Desktop", kind: "approval", eventID: eventID("approval", "call-1"), at: Date(timeIntervalSinceNow: -60)),
            try alert("waiting in another process", kind: "approval", eventID: eventID("approval", "reused"), at: Date(timeIntervalSinceNow: -60))
        ]
        let (_, model) = await open(wire)
        defer { model.suspendStreamForBackground() }
        XCTAssertEqual(tray.identifiers, ["waiting in another process"])
    }

    func testAnApprovalAlertStaysUntilTheSavedTurnShowsItsResult() async throws {
        let wire = AlertChatWire()
        wire.rows = [row(1, "user", ["content": .string("Earlier")])]
        let (_, model) = await open(wire)
        defer { model.suspendStreamForBackground() }
        tray.alerts = [try alert("approval", kind: "approval", eventID: eventID("approval", "call-1"), at: Date(timeIntervalSinceNow: -1))]
        let tool: [String: BotJSON] = ["tool_id": .string("call-1"), "name": .string("terminal")]
        wire.event(1, "message.start")
        wire.event(2, "tool.start", tool)
        wire.event(3, "tool.complete", tool)
        XCTAssertEqual(tray.identifiers, ["approval"], "a replayed completion can predate a reused ID, so events prove nothing")

        wire.rows += [row(2, "user", ["content": .string("Go")]), call(3, "call-1"), result(4, "call-1"),
                      row(5, "assistant", ["content": .string("Done")])]
        let cleared = expectation(description: "the saved turn was read")
        tray.onRemove = { cleared.fulfill() }
        wire.event(4, "message.complete", ["text": .string("Done"), "persisted_turn": .object([
            "row_ids": .array([2, 3, 4, 5].map(BotJSON.number)), "complete": .bool(true),
            "user_row_id": .number(2), "final_assistant_row_id": .number(5)
        ])])
        await fulfillment(of: [cleared], timeout: 5)
        XCTAssertEqual(tray.identifiers, [])
    }

    func testAReadMarkIsOnlyAsRecentAsTheHistoryReadFromTheHost() async throws {
        let wire = AlertChatWire()
        wire.rows = [row(1, "assistant", ["content": .string("Saved")])]
        var arrivedWhileLoading: Date?
        wire.beforeMessages = { arrivedWhileLoading = Date() }
        let (turn, model) = await open(wire)
        let through = try XCTUnwrap(turn.readMark?.through)
        XCTAssertLessThan(through.date, try XCTUnwrap(arrivedWhileLoading))

        model.suspendStreamForBackground()
        await model.reconnectStreamIfNeeded()
        defer { model.suspendStreamForBackground() }
        XCTAssertEqual(turn.engine.connectionState, .connected)
        XCTAssertNil(turn.readMark, "a replay can't show what another process wrote")
    }

    func testAReplyAlertThatLandedAfterItsReplyWasReadClearsOnReturnAndItsReplacementStays() async throws {
        let wire = AlertChatWire()
        wire.rows = [row(1, "user", ["content": .string("Go")]),
                     row(2, "assistant", ["content": .string("## Done\n- **Built** `a_b` with [the guide](https://hermes.example), -5% in C++")])]
        let (_, model) = await open(wire)
        model.suspendStreamForBackground()
        await model.reconnectStreamIfNeeded()
        defer { model.suspendStreamForBackground() }
        let late = try alert("tip", reply: "Done Built a_b with the guide, -5% in C++", eventID: "late", at: Date())
        let replacement = try alert("tip", reply: "Done Built a_b with the guide, -5% in C++", eventID: "newer", at: late.deliveredAt)

        tray.alerts = [late]
        let replaced = await model.alertForShownReply()
        tray.alerts = [replacement]
        alerts().clear(try XCTUnwrap(replaced))
        XCTAssertEqual(tray.alerts.map(\.id), [replacement.id])

        tray.alerts = [late]
        let found = await model.alertForShownReply()
        let shown = try XCTUnwrap(found)
        DeliveredPushAlerts(store: tray) { _ in nil }.clear(shown)
        XCTAssertEqual(tray.alerts.map(\.id), [late.id], "the server was unpaired during the check")
        alerts().clear(shown)
        XCTAssertEqual(tray.identifiers, [])
    }

    func testReturningReadsHistoryOnlyForAnAlertAboutTheShownReplyAndTrustsOnlyWhatTheChatShows() async throws {
        let wire = AlertChatWire()
        wire.rows = [row(1, "user", ["content": .string("Go")]), row(2, "assistant", ["content": .string("Done")])]
        let (_, model) = await open(wire)
        model.suspendStreamForBackground()
        await model.reconnectStreamIfNeeded()
        defer { model.suspendStreamForBackground() }
        var reads = 0
        wire.beforeMessages = { reads += 1 }
        tray.alerts = [
            try alert("other Profile", profile: "work", reply: "Done", at: Date()),
            try alert("previews off", sealed: false, at: Date()),
            try alert("undone on Desktop", reply: "Done, and deployed", at: Date()),
            try alert("same words to an undone prompt", prompt: "Deploy", reply: "Done", at: Date())
        ]
        let withoutAMatch = await model.alertForShownReply()
        XCTAssertNil(withoutAMatch)
        XCTAssertEqual(reads, 0)

        tray.alerts = [try alert("shown", reply: "Done", at: Date())]
        wire.generation = 9
        model.suspendStreamForBackground()
        await model.reconnectStreamIfNeeded()
        let afterAnUndoneTurn = await model.alertForShownReply()
        XCTAssertNil(afterAnUndoneTurn, "the host counts a turn that was undone since the read")
        XCTAssertEqual(reads, 0)

        wire.generation = 7
        let (_, reopened) = await open(wire)
        defer { reopened.suspendStreamForBackground() }
        reads = 0
        reopened.suspendStreamForBackground()
        await reopened.reconnectStreamIfNeeded()
        wire.rows.append(row(3, "assistant", ["content": .string("Not shown here")]))
        let withAnUnshownRow = await reopened.alertForShownReply()
        XCTAssertNil(withAnUnshownRow)
        XCTAssertEqual(reads, 1)
    }

    func testAClippedPreviewMatchesOnlyTheReplyItBegins() {
        let long = String(repeating: "word ", count: 100)
        let clipped = PushPreview(subtitle: "Go", body: String(long.prefix(399)) + "…")
        XCTAssertTrue(ShownReply(prompt: "Go", text: long).isPreviewed(by: clipped))
        XCTAssertFalse(ShownReply(prompt: "Go", text: "Other " + long).isPreviewed(by: clipped))
        XCTAssertFalse(ShownReply(prompt: "Go", text: "-5%").isPreviewed(by: PushPreview(subtitle: "Go", body: "5%")))
    }

    func testAfterAReconnectAnOlderResultClearsItsAlertUnlessTheNewestHistoryReusedItsID() async throws {
        let wire = AlertChatWire()
        let filler = (5..<(5 + 2 * HermesREST.transcriptPageSize)).map { row($0, "user", ["content": .string("Later")]) }
        wire.rows = [call(1, "call-1"), result(2, "call-1"), call(3, "reused"), result(4, "reused")] + filler
        let (turn, model) = await open(wire)
        model.suspendStreamForBackground()
        wire.rows += [call(filler.count + 5, "reused"), call(filler.count + 6, "unseen"), result(filler.count + 7, "unseen")]
        tray.alerts = [
            try alert("answered on Desktop", kind: "approval", eventID: eventID("approval", "call-1"), at: Date(timeIntervalSinceNow: -1)),
            try alert("waiting in another process", kind: "approval", eventID: eventID("approval", "reused"), at: Date(timeIntervalSinceNow: -1)),
            try alert("finished while away", kind: "approval", eventID: eventID("approval", "unseen"), at: Date(timeIntervalSinceNow: -1))
        ]
        await model.reconnectStreamIfNeeded()
        defer { model.suspendStreamForBackground() }
        XCTAssertEqual(tray.identifiers.count, 3)

        let cleared = expectation(description: "the older result was checked against the newest rows")
        tray.onRemove = { cleared.fulfill() }
        while await turn.loadOlderHistory() {}
        await fulfillment(of: [cleared], timeout: 5)
        XCTAssertEqual(tray.identifiers, ["waiting in another process", "finished while away"])
    }

    func testAChatWhoseHistoryFailedOrIsGoneIsNotRead() async {
        for rows in [Result<[BotJSON]?, BotFailure>.failure(.transport), .success(nil)] {
            let wire = AlertChatWire()
            wire.unreadable = rows
            let (turn, model) = await open(wire)
            XCTAssertEqual(turn.engine.connectionState, .connected)
            XCTAssertNil(turn.readMark)
            model.suspendStreamForBackground()
        }
    }

    private func alerts() -> DeliveredPushAlerts {
        DeliveredPushAlerts(store: tray) { [server, pairing] in $0 == server ? pairing : nil }
    }

    private func clearRequests(stillOpen: Set<String>) {
        alerts().clearRequests(server: server, profile: "default", sessionID: "tip", finished: ["call-1"], by: HistoryReadStart(date: opened, instant: .now),
                               stillOpen: stillOpen)
    }

    private func eventID(_ kind: String, _ call: String) -> String {
        PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
            .eventID(kind: kind, sessionID: "tip", reference: call)
    }

    private func alert(_ identifier: String, kind: String = "reply", session: String = "tip", profile: String? = "",
                       source: String = "bot", sealed: Bool = true, prompt: String = "Go", reply: String? = nil, pairing: PushPairing? = nil,
                       eventID: String = "event", at date: Date) throws -> DeliveredPushAlert {
        let pairing = pairing ?? self.pairing
        let keys = PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
        var info: [AnyHashable: Any] = ["kind": kind, "session_id": session, "source": source, "event_id": eventID,
                                        "install_hash": keys.installHash]
        let preview = PushPreview(title: "Hermes", subtitle: prompt, body: reply, profile: profile)
        if sealed { info["sealed"] = try XCTUnwrap(PushPreview.seal(preview, keys: keys)) }
        return DeliveredPushAlert(identifier: identifier, deliveredAt: date, userInfo: info)
    }

    private func open(_ wire: AlertChatWire) async -> (HermesChatTurnCoordinator, ChatViewModel) {
        let connection = BotConnection(id: UUID(), name: "Mac", address: server, username: "user", password: "fixture")
        let engine = HermesConversation(server: server, connection: connection, target: .session(profile: "default", key: "tip"),
                                        wire: wire)
        let turn = HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true }, pushAlerts: alerts())
        let model = ChatViewModel(session: SessionSummary(profile: "default"), server: server,
                                  draftStore: ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60)),
                                  backend: .hermes(turn))
        await model.loadMessages()
        return (turn, model)
    }

    private func row(_ id: Int, _ role: String, _ fields: [String: BotJSON]) -> BotJSON {
        .object(fields.merging(["id": .number(Double(id)), "role": .string(role)]) { $1 })
    }

    private func call(_ id: Int, _ call: String) -> BotJSON {
        row(id, "assistant", ["tool_calls": .array([.object(["id": .string(call)])])])
    }

    private func result(_ id: Int, _ call: String) -> BotJSON {
        row(id, "tool", ["tool_call_id": .string(call), "content": .string("done")])
    }
}

private final class AlertTray: DeliveredPushAlertStore {
    var alerts: [DeliveredPushAlert] = []
    var identifiers: [String] { alerts.map(\.identifier) }

    var onRemove: (() -> Void)?

    func delivered(where matches: @escaping (DeliveredPushAlert) -> Bool) async -> [DeliveredPushAlert.ID] {
        alerts.filter(matches).map(\.id)
    }

    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool) {
        let before = alerts.count
        alerts.removeAll(where: isCovered)
        if alerts.count < before { onRemove?() }
    }
}

@MainActor private final class AlertChatWire: BotTestWire {
    var rows: [BotJSON] = []
    var generation = 7
    var beforeMessages: () -> Void = {}
    var unreadable: Result<[BotJSON]?, BotFailure>?

    func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:]) {
        onEvent?(.object(["session_id": .string("runtime"), "seq": .number(Double(seq)), "type": .string(type),
                          "payload": .object(payload)]))
    }

    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        switch method {
        case "session.resume":
            return .object(["session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
                            "execution_generation": .number(Double(generation)),
                            "open_requests": .array([])])
        case "session.events.since": return BotFixtureWire.replay()
        default: throw BotFailure.unsupported
        }
    }

    override func sessionMessages(_ key: String, profile: String, offset: Int?, limit: Int) async throws -> [BotJSON]? {
        beforeMessages()
        if let unreadable { return try unreadable.get() }
        return Array(rows.dropLast(offset ?? 0).suffix(limit))
    }
}
