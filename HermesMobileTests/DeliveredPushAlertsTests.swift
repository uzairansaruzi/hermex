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

        let mark = PushReadMark(server: server, profile: "default", sessionID: "tip", through: opened)
        DeliveredPushAlerts(store: tray) { _ in nil }.clearReplies(mark)
        XCTAssertEqual(tray.identifiers, before, "an unpaired server owns no alert")

        alerts().clearReplies(mark)
        XCTAssertEqual(tray.identifiers, before.filter { $0 != "read" })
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
        let (turn, model) = await open(wire)
        defer { model.suspendStreamForBackground() }
        XCTAssertEqual(tray.identifiers, ["waiting in another process"])
        XCTAssertNotNil(turn.readMark)
    }

    func testAnApprovalAlertStaysUntilItsCallFinishes() async throws {
        let wire = AlertChatWire()
        let (_, model) = await open(wire)
        defer { model.suspendStreamForBackground() }
        tray.alerts = [try alert("approval", kind: "approval", eventID: eventID("approval", "call-1"), at: Date(timeIntervalSinceNow: -1))]
        let tool: [String: BotJSON] = ["tool_id": .string("call-1"), "name": .string("terminal")]
        wire.event(1, "message.start")
        wire.event(2, "tool.start", tool)
        wire.onEvent?(.object(["id": .string("srq-1"), "method": .string("approval"), "params": .object([
            "session_id": .string("runtime"), "request_id": .string("req-1"), "command": .string("rm -rf build")
        ])]))
        wire.event(3, "request.cancel", ["id": .string("srq-1"), "method": .string("approval"), "reason": .string("resolved")])
        XCTAssertEqual(tray.identifiers, ["approval"], "a withdrawn card names no push")
        wire.event(4, "tool.complete", tool)
        XCTAssertEqual(tray.identifiers, [])
    }

    func testTheReadMarkPredatesTheLoadAndNeedsLoadedHistory() async throws {
        let wire = AlertChatWire()
        var arrivedWhileLoading: Date?
        wire.beforeMessages = { arrivedWhileLoading = Date() }
        let (turn, model) = await open(wire)
        XCTAssertLessThan(try XCTUnwrap(turn.readMark?.through), try XCTUnwrap(arrivedWhileLoading))
        model.suspendStreamForBackground()
        XCTAssertNil(turn.readMark, "leaving ends the claim that this chat is up to date")

        let failing = AlertChatWire()
        failing.beforeMessages = { throw BotFailure.transport }
        let (unread, failed) = await open(failing)
        defer { failed.suspendStreamForBackground() }
        XCTAssertEqual(unread.engine.connectionState, .connected)
        XCTAssertNil(unread.readMark)
    }

    private func alerts() -> DeliveredPushAlerts {
        DeliveredPushAlerts(store: tray) { [server, pairing] in $0 == server ? pairing : nil }
    }

    private func clearRequests(stillOpen: Set<String>) {
        alerts().clearRequests(server: server, profile: "default", sessionID: "tip", finished: ["call-1": opened], stillOpen: stillOpen)
    }

    private func eventID(_ kind: String, _ call: String) -> String {
        PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
            .eventID(kind: kind, sessionID: "tip", reference: call)
    }

    private func alert(_ identifier: String, kind: String = "reply", session: String = "tip", profile: String? = "",
                       source: String = "bot", sealed: Bool = true, pairing: PushPairing? = nil,
                       eventID: String = "event", at date: Date) throws -> DeliveredPushAlert {
        let pairing = pairing ?? self.pairing
        let keys = PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
        var info: [AnyHashable: Any] = ["kind": kind, "session_id": session, "source": source, "event_id": eventID,
                                        "install_hash": keys.installHash]
        if sealed { info["sealed"] = try XCTUnwrap(PushPreview.seal(PushPreview(title: "Hermes", profile: profile), keys: keys)) }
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

    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool) { alerts.removeAll(where: isCovered) }
}

@MainActor private final class AlertChatWire: BotTestWire {
    var rows: [BotJSON] = []
    var beforeMessages: () throws -> Void = {}

    func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:]) {
        onEvent?(.object(["session_id": .string("runtime"), "seq": .number(Double(seq)), "type": .string(type),
                          "payload": .object(payload)]))
    }

    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        switch method {
        case "session.resume":
            return .object(["session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
                            "open_requests": .array([])])
        case "session.events.since": return BotFixtureWire.replay()
        default: throw BotFailure.unsupported
        }
    }

    override func sessionMessages(_ key: String, profile: String, offset: Int?, limit: Int) async throws -> [BotJSON]? {
        try beforeMessages()
        return rows
    }
}
