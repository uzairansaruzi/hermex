import XCTest
@testable import HermesMobile

@MainActor final class AgentMarketModelTests: XCTestCase {
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")
    private let path = "/api/profiles/catalog"
    private let nameTaken = HermesHostFixture.Reply.json(409, .object(["detail": .string("A profile with that name already exists.")]))

    override func tearDown() {
        HermesHostFixture.reset()
        super.tearDown()
    }

    func testAddingSendsTheReviewedReleaseThenOpeningMakesItsChat() async throws {
        let wire = MarketWire()
        let (model, agent) = try await market(wire: wire) { _ in .json(200, .object(["name": .string("x-pulse"), "warnings": .array([])])) }

        let added = await model.add(agent, usesModelKey: true)

        let copy = try XCTUnwrap(added)
        let body = try sentBodies()[0]
        XCTAssertEqual(body["id"].text, "x-pulse")
        XCTAssertEqual(body["name"].text, "x-pulse")
        XCTAssertEqual(body["expected_version"].text, "1.0.0")
        XCTAssertEqual(body["expected_sha"], .null, "the host refuses a bundled agent's empty commit")
        XCTAssertEqual(body["use_model_key"].flag, true)
        XCTAssertEqual(model.missingKeys["x-pulse"], .init(forProviders: ["XAI_API_KEY"], others: ["NEWS_KEY"]))

        let opened = await model.prepareChat(with: copy)

        XCTAssertTrue(opened)
        XCTAssertEqual(wire.calls.first { $0.method == "session.create" }?.params["profile"], .string("x-pulse"))
    }

    func testAnUnreadableKeyListKeepsTheAgentOnItsPage() async throws {
        let (model, agent) = try await market(keyListStatus: 500) { _ in .json(200, .object([:])) }

        let added = await model.add(agent, usesModelKey: false)

        XCTAssertTrue(model.needsSetup(try XCTUnwrap(added)))
        XCTAssertTrue(model.hasUnreadSetup)
        XCTAssertNil(model.missingKeys["x-pulse"], "a provider key would be sent to the wrong screen")
    }

    func testOnlyARequiredAppKeepsTheAgentOnItsPage() async throws {
        for isRequired in [true, false] {
            let app: BotJSON = .object(["kind": .string("connector"), "name": .string("gmail"), "required": .bool(isRequired),
                                        "status": .string("unknown"), "missing_env": .array([])])
            let (model, agent) = try await market(requirements: [app]) { _ in .json(200, .object([:])) }

            let added = await model.add(agent, usesModelKey: false)

            XCTAssertEqual(model.needsSetup(try XCTUnwrap(added)), isRequired)
        }
    }

    func testALostAnswerOrAnEarlierCopyIsSettledFromTheHostsReceipts() async throws {
        for reply in [HermesHostFixture.Reply.fail(URLError(.networkConnectionLost)), nameTaken] {
            HermesHostFixture.reset()
            let (model, agent) = try await market(receipts: [receipt("x-pulse")]) { _ in reply }

            let added = await model.add(agent, usesModelKey: false)

            XCTAssertEqual(added?.profile, "x-pulse")
            XCTAssertNil(model.takenName)
            XCTAssertNil(model.failure)
        }
    }

    func testRetryingALostAddAfterReopeningKeepsTheTypedName() async throws {
        var sends = 0
        let (model, agent) = try await market { _ in
            sends += 1
            return sends == 1 ? .fail(URLError(.timedOut)) : .json(200, .object([:]))
        }
        _ = await model.add(agent, title: "News Desk", usesModelKey: false)
        XCTAssertNotNil(model.failure)
        let reopened = AgentMarketModel(client: HermesAgentsClient(http: model.client.http))

        let retried = await reopened.add(agent, usesModelKey: false)

        XCTAssertEqual(retried?.profile, "news-desk")
        XCTAssertEqual(try sentBodies().map { $0["name"].text }, ["news-desk", "news-desk"])
    }

    func testATakenNameAsksForAnotherAndAddsUnderIt() async throws {
        let (model, agent) = try await market { body in
            body["name"].text == "x-pulse" ? self.nameTaken
                : .json(200, .object(["name": .string("news-desk")]))
        }
        let refused = await model.add(agent, usesModelKey: false)
        XCTAssertNil(refused)
        XCTAssertEqual(model.takenName, "X Pulse")

        let added = await model.add(agent, title: "News Desk", usesModelKey: false)

        XCTAssertEqual(added?.profile, "news-desk")
        XCTAssertEqual(try sentBodies().last?["display_name"].text, "News Desk")
    }

    func testAHostWithoutTheMarketplaceAsksForAnUpdate() async {
        let error = BotJSON.object(["error": .string("Headless backend (hermes serve): web UI disabled")])
        let model = AgentMarketModel(client: HermesAgentsClient(http: BotSocketHost().connection(record) { [path] in
            $0.url?.path == path ? .json(404, error) : nil
        }))
        await model.load()
        XCTAssertEqual(model.state, .hostTooOld)
    }

    private func market(wire: MarketWire? = nil, receipts: [BotJSON] = [], keyListStatus: Int = 200,
                        requirements: [BotJSON]? = nil,
                        onAdd: @escaping (BotJSON) -> HermesHostFixture.Reply) async throws -> (AgentMarketModel, HermesAgent) {
        let agent: BotJSON = .object(["name": .string("x-pulse"), "title": .string("X Pulse"), "version": .string("1.0.0"), "sha": .string("")])
        let missingKeys: BotJSON = .object(["missing_env": .array([.string("XAI_API_KEY"), .string("NEWS_KEY")])])
        let http = BotSocketHost().connection(record) { [path] request in
            switch request.url?.path {
            case path where request.httpMethod == "POST":
                return onAdd((try? Self.body(of: request)) ?? .null)
            case path where request.url?.query?.contains("include_entries=false") == true:
                return .json(200, .object(["installed": .array(receipts)]))
            case path:
                return .json(200, .object(["installed": .array([]), "entries": .array([agent]), "model_key": .object(["name": .null])]))
            case path + "/setup":
                return .json(200, .object(["requirements": .array(requirements ?? [missingKeys])]))
            case "/api/env":
                return .json(keyListStatus, .object(["XAI_API_KEY": .object(["category": .string("provider"), "is_password": .bool(true)])]))
            default: return nil
            }
        }
        let model = AgentMarketModel(client: HermesAgentsClient(http: http), makeWire: { _ in wire ?? MarketWire() })
        await model.load()
        return (model, try XCTUnwrap(model.agent("x-pulse")))
    }

    private func receipt(_ profile: String) -> BotJSON { .object(["id": .string("x-pulse"), "name": .string(profile)]) }

    private func sentBodies() throws -> [BotJSON] {
        try HermesHostFixture.requests.filter { $0.url?.path == path && $0.httpMethod == "POST" }.map(Self.body)
    }

    nonisolated private static func body(of request: URLRequest) throws -> BotJSON {
        try JSONDecoder().decode(BotJSON.self, from: XCTUnwrap(request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
            return data
        }))
    }
}

@MainActor private final class MarketWire: BotTestWire {
    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        switch method {
        case "session.list": .object(["sessions": .array([])])
        case "session.create": .object(["session_id": .string("runtime")])
        default: .object([:])
        }
    }
}
