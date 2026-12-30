import XCTest
@testable import HermesMobile

@MainActor final class MessagingAccessModelTests: XCTestCase {
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")
    private var lists: [BotJSON] = []
    private var parksLists = false
    private var writeReply: HermesHostFixture.Reply = .json(200, .object(["ok": .bool(true)]))

    override func tearDown() async throws {
        HermesHostFixture.reset()
    }

    func testOnlyRequestsThatCanBeApprovedWait() async {
        lists = [list(pending: [
            request("discord", "7", "pixelotter", id: "older", age: 40), request("discord", "7", "pixelotter", id: "newer", age: 12),
            request("telegram", "1", "", id: "unnamed", age: 41), request("telegram", "2", "Legacy", id: "", age: 5),
            request("telegram", "3", "Mara", id: "leftover", age: 9), .object(["platform": .string("telegram")])
        ], approved: [
            .object(["platform": .string("telegram"), "user_id": .string("3")])
        ])]
        let model = model()

        await model.load()

        XCTAssertEqual(people(model)?.waiting.map(\.displayName), ["1", "pixelotter"])
        XCTAssertEqual(people(model)?.waiting.map(\.requestID), ["unnamed", "newer"])
        XCTAssertEqual(people(model)?.waiting.map(\.platformName), ["Telegram", "discord"])
        XCTAssertEqual(people(model)?.approved.map(\.displayName), ["3"])
    }

    func testApproveNamesTheRequestAndRevokeNamesThePerson() async throws {
        lists = [list(), list(pending: [request("telegram", "1", "Theo", id: "r1")]),
                 list(approved: [request("telegram", "1", "Theo", id: "")]), list()]
        let model = model()
        await model.load()
        await model.select("dev")

        await model.perform(.approve, on: try XCTUnwrap(people(model)?.waiting.first))
        await model.perform(.revoke, on: try XCTUnwrap(people(model)?.approved.first))

        XCTAssertEqual(writes("/api/pairing/approve"),
                       [.object(["platform": .string("telegram"), "request_id": .string("r1"), "profile": .string("dev")])])
        XCTAssertEqual(writes("/api/pairing/revoke"),
                       [.object(["platform": .string("telegram"), "user_id": .string("1"), "profile": .string("dev")])])
        XCTAssertEqual(people(model)?.isEmpty, true)
        XCTAssertEqual(model.writes, [:])
        XCTAssertNil(model.notice)
    }

    func testAWriteTheHostDoesNotConfirmSaysWhyAndReadsTheListAgain() async throws {
        let refused = { (detail: String) in HermesHostFixture.Reply.json(404, .object(["detail": .string(detail)])) }
        let rows: [(MessagingAccessModel.Action, HermesHostFixture.Reply, MessagingAccessModel.Notice)] = [
            (.approve, refused("Pairing request or code not found or expired for platform 'telegram'."),
             .refused("The request from Theo expired. They need to message again.")),
            (.revoke, refused("User 1 not found in approved list for telegram."), .refused("Approval for Theo was already removed.")),
            (.approve, refused("Profile 'default' does not exist."),
             .refused("The server rejected the request: Profile 'default' does not exist.")),
            (.revoke, refused("Not Found"), .refused("The server rejected the request: Not Found")),
            (.approve, .json(200, .object(["ok": .bool(false)])),
             .unconfirmed("No answer from the host. Couldn't confirm whether Theo was approved.")),
            (.approve, .fail(URLError(.timedOut)),
             .unconfirmed("No answer from the host. Couldn't confirm whether Theo was approved.")),
            (.revoke, .fail(URLError(.networkConnectionLost)),
             .unconfirmed("No answer from the host. Couldn't confirm whether access for Theo was revoked."))
        ]
        for (action, reply, notice) in rows {
            let theo = request("telegram", "1", "Theo", id: "r1")
            lists = [action == .approve ? list(pending: [theo]) : list(approved: [theo]), list()]
            writeReply = reply
            let model = model()
            await model.load()
            let before = try XCTUnwrap(people(model))

            await model.perform(action, on: try XCTUnwrap((before.waiting + before.approved).first))

            XCTAssertEqual(model.notice, notice)
            XCTAssertEqual(people(model)?.isEmpty, true, "\(notice)")
        }
    }

    func testAHostWithoutTheRoutesIsUnsupported() async {
        for body: BotJSON in [.object(["detail": .string("No such API endpoint: /api/pairing")]),
                              .object(["error": .string("Headless backend (hermes serve): web UI disabled")])] {
            let model = model { $0.url?.path == "/api/pairing" ? .json(404, body) : nil }

            await model.load()

            XCTAssertEqual(model.state, .unsupported)
        }
    }

    func testAnApprovalAnsweredAfterAProfileSwitchLeavesTheNewProfileAlone() async throws {
        lists = [list(pending: [request("telegram", "1", "Theo", id: "r1")]), list(approved: [request("discord", "9", "Ines", id: "")])]
        writeReply = .park
        let model = model()
        await model.load()
        let theo = try XCTUnwrap(people(model)?.waiting.first)
        let sent = expectation(description: "the approval reached the host")
        HermesHostFixture.onPark = { sent.fulfill() }
        let approval = Task { await model.perform(.approve, on: theo) }
        await fulfillment(of: [sent], timeout: 5)
        await model.perform(.approve, on: theo)
        XCTAssertEqual(HermesHostFixture.count("/api/pairing/approve"), 1)

        await model.select("dev")
        HermesHostFixture.releaseParked(.json(404, .object(["detail": .string("Pairing request expired")])))
        await approval.value

        XCTAssertNil(model.notice)
        XCTAssertEqual(people(model)?.approved.map(\.displayName), ["Ines"])
        XCTAssertEqual(model.writes, [:])
    }

    func testACancelledRefreshLeavesTheReadAfterAWriteInCharge() async throws {
        let theo = request("telegram", "1", "Theo", id: "r1")
        lists = [list(pending: [theo]), list(approved: [theo, request("telegram", "9", "Ines", id: "")])]
        let model = model()
        await model.load()
        let person = try XCTUnwrap(people(model)?.waiting.first)
        parksLists = true
        let reading = expectation(description: "the read after the approval reached the host")
        HermesHostFixture.onPark = { reading.fulfill() }
        let approval = Task { await model.perform(.approve, on: person) }
        await fulfillment(of: [reading], timeout: 5)
        HermesHostFixture.onPark = nil

        let refresh = Task { await model.refresh() }
        refresh.cancel()
        await refresh.value
        parksLists = false
        HermesHostFixture.releaseParked(.json(200, list(approved: [theo])))
        await approval.value

        XCTAssertEqual(model.writes, [:])
        XCTAssertEqual(people(model)?.approved.map(\.displayName), ["Ines", "Theo"])
    }

    private func model(_ override: @escaping (URLRequest) -> HermesHostFixture.Reply? = { _ in nil }) -> MessagingAccessModel {
        let host = BotSocketHost()
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("default"), "is_default": .bool(true)]), .object(["name": .string("dev")])
        ])])))
        let http = host.connection(record) { [unowned self] request in
            if let reply = override(request) { return reply }
            switch request.url?.path {
            case "/api/pairing":
                if parksLists { return .park }
                return .json(200, lists.count > 1 ? lists.removeFirst() : lists.first ?? .object([:]))
            case "/api/pairing/approve", "/api/pairing/revoke": return writeReply
            case "/api/messaging/platforms":
                return .json(200, .object(["platforms": .array([.object(["id": .string("telegram"), "name": .string("Telegram")])])]))
            default: return nil
            }
        }
        return MessagingAccessModel(client: HermesMessagingAccessClient(http: http))
    }

    private func people(_ model: MessagingAccessModel) -> MessagingAccessList? {
        if case .loaded(let list) = model.state { return list }
        return nil
    }

    private func writes(_ path: String) -> [BotJSON?] {
        HermesHostFixture.requests.filter { $0.url?.path == path }.map { request in
            guard let stream = request.httpBodyStream else {
                return request.httpBody.flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) }
            }
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = stream.read(&buffer, maxLength: buffer.count)
            return try? JSONDecoder().decode(BotJSON.self, from: Data(buffer.prefix(max(count, 0))))
        }
    }

    private func list(pending: [BotJSON] = [], approved: [BotJSON] = []) -> BotJSON {
        .object(["pending": .array(pending), "approved": .array(approved)])
    }

    private func request(_ platform: String, _ user: String, _ name: String, id: String, age: Double = 1) -> BotJSON {
        .object(["platform": .string(platform), "user_id": .string(user), "user_name": .string(name),
                 "request_id": .string(id), "age_minutes": .number(age)])
    }
}
