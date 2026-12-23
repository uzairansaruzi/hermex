import XCTest
@testable import HermesMobile

@MainActor final class DeviceAccessTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")
    private let calendar = FakeCalendar()
    private let keychain = InMemoryKeychainStore()
    private lazy var access = DeviceAccess(keychain: keychain, calendar: calendar)

    override func tearDown() {
        HermesHostFixture.reset()
        super.tearDown()
    }

    func testARequestHandedOutTwiceAddsOneEventAndRepeatsTheFirstAnswer() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: false, adds: true, ["home"], client)
        host.pending = [create(id: "r1", lease: "a")]
        host.resultStatus = 409
        let responder = responder(client)
        await responder.answerPending()
        host.pending = [create(id: "r1", lease: "b")]
        host.resultStatus = 200

        await responder.answerPending()

        XCTAssertEqual(calendar.added.map(\.title), ["Dentist"])
        XCTAssertEqual(host.answers.map { $0["lease"].text }, ["a", "b"])
        XCTAssertEqual(host.answers.last?["result"]["status"].text, "succeeded")
        XCTAssertEqual(host.answers.first?["result"], host.answers.last?["result"])
    }

    func testAnAdditionCutOffBeforeItsAnswerWasSavedIsNotRepeated() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: false, adds: true, ["home"], client)
        try access.startAddition("r1", server: server)
        host.pending = [create(id: "r1", lease: "a")]

        await responder(client).answerPending()

        XCTAssertEqual(calendar.added, [])
        XCTAssertEqual(host.answers.map { $0["result"]["status"].text }, ["failed"])
    }

    func testOnlySharedCalendarsAndActionsAreAnswered() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: true, adds: false, ["home"], client)
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z"))
        calendar.saved = ["home", "work"].map {
            DeviceCalendarEvent(id: $0, title: $0, start: start, end: start.addingTimeInterval(3_600), calendarID: $0)
        }
        let range: BotJSON = .object(["start": .string("2026-12-24T00:00:00+01:00"), "end": .string("2026-12-25T00:00:00+01:00")])
        host.pending = [request("calendar.events", range, id: "r1", lease: "a"), create(id: "r2", lease: "b")]

        await responder(client).answerPending()

        XCTAssertEqual(host.answers.map { $0["result"]["status"].text }, ["succeeded", "unavailable"])
        XCTAssertEqual(host.answers.first?["result"]["data"]["events"].list?.map { $0["title"].text }, ["home"])
        XCTAssertEqual(calendar.added, [])
    }

    func testADeliveryThatOverlapsItsRepeatAddsOneEvent() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: false, adds: true, ["home"], client)
        host.pending = [create(id: "r1", lease: "a")]
        calendar.duringLookup = {
            host.pending = [self.create(id: "r1", lease: "b")]
            await self.responder(client).answerPending()
        }

        await responder(client).answerPending()

        XCTAssertEqual(calendar.added.map(\.title), ["Dentist"])
    }

    func testEventsReadWhileSharingIsTurnedOffStayOnThePhone() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: true, adds: false, ["home"], client)
        host.pending = [request("calendar.events", .object(["start": .string("2026-12-24T00:00:00Z"),
                                                            "end": .string("2026-12-25T00:00:00Z")]), id: "r1", lease: "a")]
        calendar.duringLookup = { try? await self.share(reads: false, adds: false, [], client) }

        await responder(client).answerPending()

        XCTAssertEqual(host.answers, [])
    }

    func testAnotherHostAtTheSameAddressStartsWithNothingShared() async throws {
        let connections = BotConnectionStore(keychain: keychain)
        try connections.save(record, server: server)
        try await share(reads: true, adds: true, ["home"], client(on: ConnectorHost()))
        var renamed = record
        renamed.name = "Renamed"
        try connections.save(renamed, server: server)
        XCTAssertEqual(access.sharingProfiles(server: server), ["default"])

        try connections.save(BotConnection(id: UUID(), name: "Other", address: server, username: "user", password: "secret"),
                             server: server)

        XCTAssertEqual(access.sharingProfiles(server: server), [])
    }

    func testAChangeTheHostRefusesKeepsWhatWasTurnedOffAndDropsWhatWasTurnedOn() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: true, adds: false, ["home", "work"], client)
        host.registerStatus = 500

        try? await share(reads: true, adds: true, ["home"], client)

        XCTAssertEqual(access.share(server: server, profile: "default"),
                       DeviceAccessShare(readsCalendars: true, addsEvents: false, calendarIDs: ["home"]))
        XCTAssertTrue(access.needsSync(server: server, profile: "default"))
        host.registerStatus = 200

        await responder(client).answerPending()

        XCTAssertEqual(host.registrations.last?["scope"]["calendar_ids"].list, [.string("home")])
        XCTAssertFalse(access.needsSync(server: server, profile: "default"))
    }

    func testTryAgainStopsSharingWithAProfileThatIsNotSelected() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: true, adds: false, ["home"], client)
        host.registerStatus = 500
        try? await share(reads: false, adds: false, [], client)
        host.registerStatus = 200
        let registered = expectation(description: "registered")
        host.onRegister = registered.fulfill
        let model = DeviceAccessModel(server: server, client: client, access: access)

        model.retry()

        await fulfillment(of: [registered], timeout: 5)
        XCTAssertEqual(host.registrations.last?["grants"].list, [])
    }

    func testAHostThatForgotThisPhoneIsRegisteredAgain() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: false, adds: true, ["home"], client)
        host.isPaired = false
        host.pending = [create(id: "r1", lease: "a")]

        await responder(client).answerPending()

        XCTAssertEqual(host.answers.map { $0["result"]["status"].text }, ["succeeded"])
    }

    private func share(reads: Bool, adds: Bool, _ ids: Set<String>, _ client: HermesDeviceAccessClient) async throws {
        try await access.change(to: DeviceAccessShare(readsCalendars: reads, addsEvents: adds, calendarIDs: ids),
                                server: server, profile: "default", client: client)
    }

    private func client(on host: ConnectorHost) -> HermesDeviceAccessClient {
        HermesDeviceAccessClient(http: BotSocketHost().connection(record, rest: host.reply))
    }

    private func responder(_ client: HermesDeviceAccessClient) -> DeviceAccessResponder {
        DeviceAccessResponder(server: server, profile: "default", client: client, access: access)
    }

    private func create(id: String, lease: String) -> BotJSON {
        request("calendar.create", .object(["title": .string("Dentist"), "start": .string("2026-12-24T09:00:00Z"),
                                            "end": .string("2026-12-24T10:00:00Z")]), id: id, lease: lease)
    }

    private func request(_ operation: String, _ arguments: BotJSON, id: String, lease: String) -> BotJSON {
        .object(["id": .string(id), "operation": .string(operation), "arguments": arguments, "lease": .string(lease)])
    }
}

private final class ConnectorHost: @unchecked Sendable {
    var pending: [BotJSON] = []
    var resultStatus = 200
    var registerStatus = 200
    var isPaired = true
    var onRegister: (() -> Void)?
    private(set) var answers: [BotJSON] = []
    private(set) var registrations: [BotJSON] = []

    func reply(to request: URLRequest) -> HermesHostFixture.Reply? {
        guard let path = request.url?.path, path.hasPrefix("/api/plugins/hermes-mobile-app-connector/devices/") else { return nil }
        let body = (try? JSONDecoder().decode(BotJSON.self, from: apiTestBodyData(from: request) ?? Data())) ?? .null
        if request.httpMethod == "PUT" {
            guard registerStatus == 200 else { return .json(registerStatus, .null) }
            registrations.append(body)
            isPaired = true
            onRegister?()
            return .json(200, .object(["status": .string("registered")]))
        }
        guard isPaired, request.value(forHTTPHeaderField: "X-Hermes-Mobile-Device-Token") == registrations.last?["token"].text
        else { return .json(403, .null) }
        if path.hasSuffix("/pending") {
            defer { pending = [] }
            return .json(200, .object(["requests": .array(pending)]))
        }
        answers.append(body)
        return .json(resultStatus, .object([:]))
    }
}

private final class FakeCalendar: DeviceCalendar, @unchecked Sendable {
    var saved: [DeviceCalendarEvent] = []
    private(set) var added: [DeviceCalendarEvent] = []
    var duringLookup: (@MainActor () async -> Void)?

    var permission: DeviceCalendarPermission { .granted }
    func requestPermission() async -> Bool { true }

    func calendars() async -> [DeviceCalendarInfo] {
        let work = duringLookup
        duringLookup = nil
        await work?()
        return ["home", "work"].map { DeviceCalendarInfo(id: $0, title: $0, account: "", isWritable: true, isDefault: $0 == "home") }
    }

    func events(from start: Date, to end: Date, in calendarIDs: Set<String>) async -> [DeviceCalendarEvent] {
        saved.filter { calendarIDs.contains($0.calendarID) && $0.start < end && $0.end > start }
    }

    func add(_ event: DeviceCalendarEvent) async throws -> String? {
        added.append(event)
        return "event-\(added.count)"
    }
}
