import XCTest
@testable import HermesMobile

@MainActor final class DeviceAccessTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")
    private let calendar = FakeCalendar()
    private let reminders = FakeReminders()
    private let contacts = FakeContacts()
    private let alarms = FakeAlarms()
    private let keychain = InMemoryKeychainStore()
    private lazy var access = DeviceAccess(keychain: keychain, sources: DeviceSources(
        calendar: calendar, reminders: reminders, contacts: contacts, location: FakeLocation(), alarms: alarms))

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
        try access.startWrite("r1", server: server)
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

    func testAWriteCancelledByTurningSharingOffIsNotMadeAfterItIsOnAgain() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(reads: false, adds: true, ["home"], client)
        host.pending = [create(id: "r1", lease: "a")]
        calendar.duringLookup = {
            try? await self.share(reads: false, adds: false, [], client)
            try? await self.share(reads: false, adds: true, ["home"], client)
        }

        await responder(client).answerPending()

        XCTAssertEqual(calendar.added, [])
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

    func testARecordSavedBeforeOtherAreasExistedIsKept() throws {
        let saved = #"{"deviceID":"d","token":"t","additions":{"r1":{"startedAt":0}},"profiles":{"default":{"needsSync":false,"share":{"readsCalendars":true,"addsEvents":false,"calendarIDs":["home"]}}}}"#
        try keychain.save(saved, forKey: .deviceAccess, scope: server.absoluteString)

        XCTAssertEqual(access.share(server: server, profile: "default"), DeviceAccessShare(readsCalendars: true, calendarIDs: ["home"]))
        XCTAssertEqual(access.write("r1", server: server), .unfinished)
    }

    func testRemindersAreFilteredByDueDateAndPaged() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let today = DateComponents(year: 2026, month: 12, day: 24), yesterday = DateComponents(year: 2026, month: 12, day: 23)
        reminders.saved = [
            DeviceReminder(id: "undated", title: "", listID: "home"),
            DeviceReminder(id: "today", title: "", listID: "home", due: .on(today)),
            DeviceReminder(id: "hour ago", title: "", listID: "home", due: .at(now.addingTimeInterval(-3_600))),
            DeviceReminder(id: "yesterday", title: "", listID: "home", due: .on(yesterday))
        ]
        let answers = DeviceReminderAnswers(reminders: reminders, timeZone: .gmt, now: now)
        func ids(_ arguments: [String: BotJSON]) async -> [String?]? {
            await answers.list(.object(arguments)).data?["reminders"].list?.map { $0["id"].text }
        }

        let everything = await ids([:])
        let overdue = await ids(["due_end": .string("2026-12-24T12:00:00Z")])
        let all = await answers.list(.object(["limit": .number(2)])).data
        let rest = await ids(["limit": .number(2), "offset": .number(2)])

        XCTAssertEqual(everything, ["yesterday", "hour ago", "today", "undated"])
        XCTAssertEqual(overdue, ["yesterday", "hour ago"])
        XCTAssertEqual(all?["total"].integer, 4)
        XCTAssertEqual(all?["next_offset"].integer, 2)
        XCTAssertEqual(rest, ["today", "undated"])
    }

    func testAPageOfLongRemindersStaysWithinWhatTheConnectorAccepts() async throws {
        reminders.saved = (0..<50).map { DeviceReminder(id: "\($0)", title: "", listID: "home", notes: String(repeating: "記", count: 500)) }

        let found = await DeviceReminderAnswers(reminders: reminders).list(.object([:])).data
        let data = try XCTUnwrap(found)

        let sent = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        XCTAssertLessThan(sent.utf16.reduce(0) { $0 + ($1 < 128 ? 1 : 6) }, 128_000)
        XCTAssertEqual(data["next_offset"].integer, data["reminders"].list?.count)
    }

    func testEditingAReminderChangesOnlyWhatWasAskedAndAnswersWithItsID() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(DeviceAccessShare(editsReminders: true), client)
        reminders.saved = [DeviceReminder(id: "1", title: "Private", listID: "home", notes: "Secret")]
        host.pending = [request("reminders.update", .object(["id": .string("1"), "list": .string("WORK"), "priority": .string("high")]),
                                id: "r1", lease: "a")]

        await responder(client).answerPending()

        XCTAssertEqual(reminders.saved, [DeviceReminder(id: "1", title: "Private", listID: "work", notes: "Secret", priority: .high)])
        XCTAssertEqual(host.answers.first?["result"]["data"]["reminder"], .object(["id": .string("1")]))
    }

    func testAnAgentSeesAndCancelsOnlyTheAlarmsItSet() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(DeviceAccessShare(managesAlarms: true), client)
        let other = DeviceAlarm(id: UUID(), owner: .init(deviceID: "other", profile: "default"), label: "Private",
                                schedule: .clock(hour: 6, minute: 0, weekdays: []))
        alarms.saved = [other]
        host.pending = [
            request("alarms.create", .object(["time": .string("07:30"), "weekdays": .array([.string("friday"), .string("monday")])]), id: "r1", lease: "a"),
            request("alarms.list", .object([:]), id: "r2", lease: "b"),
            request("alarms.cancel", .object(["id": .string(other.id.uuidString)]), id: "r3", lease: "c")
        ]

        await responder(client).answerPending()

        let listed = host.answers[1]["result"]["data"]["alarms"].list
        XCTAssertEqual(listed?.map { $0["time"].text }, ["07:30"])
        XCTAssertEqual(listed?.first?["weekdays"].list, [.string("monday"), .string("friday")])
        XCTAssertEqual(host.answers.last?["result"]["status"].text, "failed")
        XCTAssertEqual(alarms.saved.count, 2)
    }

    func testOnlySharedContactDetailsAreSearchedAndAnswered() async throws {
        let host = ConnectorHost()
        let client = client(on: host)
        try await share(DeviceAccessShare(contactFields: [.email]), client)
        host.pending = [request("contacts.search", .object(["query": .string("Ada"), "fields": .array([.string("email"), .string("phone")])]),
                                id: "r1", lease: "a"),
                        request("contacts.search", .object(["query": .string("+44 20 7946 0000")]), id: "r2", lease: "b")]

        await responder(client).answerPending()

        XCTAssertEqual(host.answers.map { $0["result"]["status"].text }, ["succeeded", "unavailable"])
        XCTAssertEqual(host.answers.first?["result"]["data"]["contacts"].list?.first?.fields?.keys.sorted(), ["email", "name"])
    }

    private func share(reads: Bool, adds: Bool, _ ids: Set<String>, _ client: HermesDeviceAccessClient) async throws {
        try await share(DeviceAccessShare(readsCalendars: reads, addsEvents: adds, calendarIDs: ids), client)
    }

    private func share(_ share: DeviceAccessShare, _ client: HermesDeviceAccessClient) async throws {
        try await access.change(to: share, server: server, profile: "default", client: client)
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

    var permission: DevicePermission { .granted }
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

private final class FakeReminders: DeviceReminders, @unchecked Sendable {
    var saved: [DeviceReminder] = []

    var permission: DevicePermission { .granted }
    func requestPermission() async -> Bool { true }
    func lists() async -> [DeviceReminderList] { ["home", "work"].map { DeviceReminderList(id: $0, title: $0, isDefault: $0 == "home") } }
    func reminders(_ filter: DeviceReminderFilter, in listIDs: Set<String>) async -> [DeviceReminder] { saved }
    func add(_ new: DeviceReminderChange) async throws -> String { throw CancellationError() }

    func change(_ id: String, _ change: DeviceReminderChange) async throws -> Bool {
        guard let index = saved.firstIndex(where: { $0.id == id }) else { return false }
        saved[index].listID = change.listID ?? saved[index].listID
        saved[index].priority = change.priority ?? saved[index].priority
        saved[index].title = change.title ?? saved[index].title
        saved[index].notes = change.notes ?? saved[index].notes
        return true
    }
}

private struct FakeContacts: DeviceContacts {
    var permission: DevicePermission { .granted }
    var isLimited: Bool { false }
    func requestPermission() async -> Bool { true }

    func contacts(matching query: DeviceContactQuery, with fields: Set<DeviceContactField>) async throws -> [DeviceContact] {
        [DeviceContact(name: "Ada Lovelace", details: Dictionary(uniqueKeysWithValues: fields.map { ($0, [.init(value: "x")]) }))]
    }
}

private final class FakeAlarms: DeviceAlarms, @unchecked Sendable {
    var saved: [DeviceAlarm] = []
    var changes: AsyncStream<Void> { AsyncStream { $0.finish() } }

    var permission: DevicePermission { .granted }
    func requestPermission() async -> Bool { true }
    func alarms() async -> [DeviceAlarm] { saved }
    func set(_ alarm: DeviceAlarm) async throws { saved.append(alarm) }
    func cancel(_ id: UUID) async throws { saved.removeAll { $0.id == id } }
}

private struct FakeLocation: DeviceLocation {
    var permission: DevicePermission { .granted }
    func requestPermission() async -> Bool { true }
    func current() async -> DeviceFix? { nil }
}
