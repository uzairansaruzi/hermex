import XCTest
@testable import HermesMobile

@MainActor final class HermesProvidersModelTests: XCTestCase {
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")

    override func tearDown() {
        HermesHostFixture.reset()
        super.tearDown()
    }

    func testAKeyAndTheAccountReadingItShareOneConnectedRow() async throws {
        let model = HermesProvidersModel(client: client { request in
            switch request.url?.path {
            case "/api/providers/oauth": .json(200, .object(["providers": .array([
                Self.account("nous", signedIn: true),
                Self.account("anthropic", flow: "external", signedIn: true, status: [
                    "source": .string("env_var"), "source_label": .string("ANTHROPIC_API_KEY (from .env)")
                ]),
                Self.account("copilot", flow: "external", signedIn: true, status: [
                    "source": .string("env_var"), "source_label": .string("COPILOT_GITHUB_TOKEN")
                ]),
                Self.account("google-ai-ultra", flow: "pkce"),
                .object(["id": .string("bare")])
            ])]))
            case "/api/env": .json(200, .object([
                "ANTHROPIC_API_KEY": Self.key(set: true), "OPENROUTER_API_KEY": Self.key(set: false),
                "TAVILY_API_KEY": Self.key(set: true, category: "tool")
            ]))
            default: nil
            }
        })

        await model.load()

        let listing = try XCTUnwrap(model.listing)
        XCTAssertEqual(listing.connected.accounts.map(\.id), ["nous", "copilot"], "a key from outside .env has no row of its own")
        XCTAssertEqual(listing.connected.keys.map(\.name), ["ANTHROPIC_API_KEY"])
        let available = listing.available(matching: "")
        XCTAssertEqual(available.accounts.map(\.id), ["google-ai-ultra", "bare"])
        XCTAssertEqual(available.accounts.map(\.signsInWithCode), [false, false], "a flow the phone can't finish stays on the host")
        XCTAssertEqual(available.keys.map(\.name), ["OPENROUTER_API_KEY"], "an advanced primary key is offered")
    }

    func testAnApprovedSignInOutlastsALostPollAndReportsTheNewDefaultModel() async {
        var polls: [HermesHostFixture.Reply] = [
            Self.poll("pending"), .fail(URLError(.networkConnectionLost)), .json(503, .object(["detail": .string("Unavailable")])),
            Self.poll("approved", ["model": .string("hermes-5")])
        ]
        let signIn = signIn(client { request in
            switch request.url?.path {
            case "/api/providers/oauth/nous/start": Self.started
            case "/api/providers/oauth/nous/poll/s_1": polls.removeFirst()
            default: nil
            }
        })

        let approval = await signIn.run()

        XCTAssertEqual(approval, .init(provider: "nous", newDefaultModel: "hermes-5"))
        let sent = HermesHostFixture.requests.filter { $0.url?.path.hasPrefix("/api/providers/oauth/") == true }
        XCTAssertEqual(sent.map(\.httpMethod), ["POST", "GET", "GET", "GET", "GET"])
        XCTAssertTrue(sent.allSatisfy { $0.url?.query?.contains("profile=dev") == true }, "the host refuses a poll for another Profile")
    }

    func testAFailedSignInShowsTheHostsReason() async {
        let refusals: [(start: HermesHostFixture.Reply, poll: HermesHostFixture.Reply)] = [
            (.json(500, .object(["detail": .string("Turn it on in OpenAI")])), Self.poll("pending")),
            (Self.started, Self.poll("expired", ["error_message": .string("Turn it on in OpenAI")])),
            (Self.started, .json(404, .object(["detail": .string("Turn it on in OpenAI")])))
        ]
        for refusal in refusals {
            let signIn = signIn(client { request in
                switch request.url?.path {
                case "/api/providers/oauth/nous/start": refusal.start
                case "/api/providers/oauth/nous/poll/s_1": refusal.poll
                default: nil
                }
            })

            let approval = await signIn.run()

            XCTAssertNil(approval)
            XCTAssertEqual(signIn.phase, .failed("Turn it on in OpenAI"))
        }
    }

    func testClosingTheSheetCancelsTheSignInOnTheHost() async {
        let polling = expectation(description: "the sign-in is waiting")
        let cancelled = expectation(description: "the host was told")
        HermesHostFixture.onPark = { polling.fulfill() }
        let signIn = signIn(client { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/providers/oauth/nous/start"): return Self.started
            case ("GET", "/api/providers/oauth/nous/poll/s_1"): return .park
            case ("DELETE", "/api/providers/oauth/sessions/s_1"):
                XCTAssertEqual(request.url?.query, "profile=dev")
                cancelled.fulfill()
                return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        })
        let running = Task { await signIn.run() }
        await fulfillment(of: [polling], timeout: 5)

        running.cancel()

        let approval = await running.value
        XCTAssertNil(approval)
        await fulfillment(of: [cancelled], timeout: 5)
    }

    func testOnlyAKeyTheProviderRejectedIsKeptFromSaving() async throws {
        var answer = HermesHostFixture.Reply.json(200, .object(["ok": .bool(false), "reachable": .bool(true), "message": .string("Rejected")]))
        let model = HermesProvidersModel(client: client { request in
            switch (request.httpMethod, request.url?.path) {
            case (_, "/api/providers/validate"): answer
            case (_, "/api/providers/oauth"): .json(200, .object(["providers": .array([])]))
            case ("GET", "/api/env"): .json(200, .object([
                "OPENROUTER_API_KEY": Self.key(set: false),
                "XAI_API_KEY": Self.key(set: true, provider: "xai"), "XAI_BASE_URL": Self.key(set: true, provider: "xai")
            ]))
            case ("PUT", "/api/env"): .json(200, .object(["ok": .bool(true)]))
            default: nil
            }
        })
        await model.load()
        let writes = { HermesHostFixture.requests.filter { $0.httpMethod == "PUT" }.count }

        do {
            try await model.save("OPENROUTER_API_KEY", value: "bad", profile: "dev")
            XCTFail("the provider rejected the key")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Rejected")
        }
        XCTAssertEqual(writes(), 0)
        try await model.save("XAI_API_KEY", value: "gateway", profile: "dev")
        XCTAssertEqual(writes(), 1, "the host would check a private gateway's key against the public provider")

        for unchecked in [HermesHostFixture.Reply.json(200, .object(["ok": .bool(false), "reachable": .bool(false)])), .json(404, .object([:]))] {
            HermesHostFixture.script { answer = unchecked }
            try await model.save("OPENROUTER_API_KEY", value: "good", profile: "dev")
        }
        XCTAssertEqual(writes(), 3)
    }

    func testAnAddedEndpointTakesAFreeNameAndWhatTheLastTestFound() async throws {
        var saved: BotJSON?
        let client = client { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/env"): return .json(200, .object(["DEEPSEEK_API_KEY": Self.key(set: false, provider: "deepseek")]))
            case ("GET", "/api/providers/oauth"): return .json(200, .object(["providers": .array([])]))
            case ("GET", "/api/providers/custom-endpoints"):
                return .json(200, .object(["endpoints": .array([.object(["id": .string("deepseek-2")])])]))
            case ("POST", "/api/providers/custom-endpoints/validate"):
                let host = apiTestBodyData(from: request).flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) }?["base_url"].text
                return .json(200, .object(["ok": .bool(true), "models": .array([.string(host == "http://old" ? "gone" : "coder")]),
                                           "resolved_base_url": .string((host ?? "") + "/v1")]))
            case ("POST", "/api/providers/custom-endpoints"):
                saved = apiTestBodyData(from: request).flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) }
                return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }
        let providers = HermesProvidersModel(client: client)
        await providers.load()
        let form = CustomEndpointModel(endpoint: nil, makesDefault: false, client: client)
        form.name = "DeepSeek"
        form.address = "http://old"
        await form.test()
        form.address = "http://studio:1234"
        await form.test()

        try await providers.save(try XCTUnwrap(form.draft), profile: "dev")

        XCTAssertEqual(saved?["id"].text, "deepseek-3", "the host would overwrite an entry that has the same ID")
        XCTAssertEqual(saved?["name"].text, "DeepSeek 2", "the host takes an endpoint named like the active provider for the default")
        XCTAssertEqual(saved?["base_url"].text, "http://studio:1234/v1")
        XCTAssertEqual(saved?["model"].text, "coder")
    }

    func testEditingAnEndpointKeepsItsKeyAndMovesTheDefaultOnlyWhileItIsTheDefault() async throws {
        var isDefault = true
        var saved: BotJSON?
        func row() -> BotJSON {
            .object(["id": .string("Studio.Mac"), "base_url": .string("http://studio:1234/v1"), "model": .string("old"),
                     "models": .array([.string("old"), .string("other")]), "has_api_key": .bool(true), "is_current": .bool(isDefault)])
        }
        let client = client { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/providers/custom-endpoints"): return .json(200, .object(["endpoints": .array([row()])]))
            case ("POST", "/api/providers/custom-endpoints"):
                saved = apiTestBodyData(from: request).flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) }
                return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }
        let providers = HermesProvidersModel(client: client)
        let form = CustomEndpointModel(endpoint: try XCTUnwrap(HermesCustomEndpoint(row())), makesDefault: false, client: client)
        form.model = "new"

        try await providers.save(try XCTUnwrap(form.draft), profile: "dev")
        let body = try XCTUnwrap(saved)

        XCTAssertEqual(body["id"], .string("Studio.Mac"))
        XCTAssertEqual(body["models"], .array([.string("old"), .string("other")]), "the host drops a hand-written list that is not sent")
        XCTAssertNil(body["api_key"].text, "the host clears the key when it is sent blank")
        XCTAssertEqual(body["make_default"], .bool(true), "the Profile would stay on the old model")

        isDefault = false
        try await providers.save(try XCTUnwrap(form.draft), profile: "dev")
        XCTAssertEqual(saved?["make_default"], .bool(false), "the default was moved elsewhere while the form was open")

        form.address = "http://other:1234/v1"
        XCTAssertNil(form.draft?.body["models"], "the old server's models are not the new one's")
    }

    private func client(_ rest: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> HermesProvidersClient {
        let host = BotSocketHost()
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("dev"), "is_default": .bool(true)])
        ])])))
        return HermesProvidersClient(http: host.connection(record, rest: { request in
            if let reply = rest(request) { return reply }
            return request.url?.path == "/api/providers/custom-endpoints" ? .json(200, .object(["endpoints": .array([])])) : nil
        }))
    }

    private func signIn(_ client: HermesProvidersClient) -> ProviderSignInModel {
        ProviderSignInModel(account: HermesProviderAccount(Self.account("nous"))!, profile: "dev", client: client, pause: { _ in })
    }

    private static let started = HermesHostFixture.Reply.json(200, .object([
        "session_id": .string("s_1"), "flow": .string("device_code"), "user_code": .string("Y6G3-VTQU"),
        "verification_url": .string("https://portal.example/device"), "expires_in": .number(600), "poll_interval": .number(5)
    ]))

    private static func poll(_ status: String, _ extra: [String: BotJSON] = [:]) -> HermesHostFixture.Reply {
        .json(200, .object(["session_id": .string("s_1"), "status": .string(status)].merging(extra) { $1 }))
    }

    private static func account(_ id: String, flow: String = "device_code", signedIn: Bool = false,
                                status: [String: BotJSON] = [:]) -> BotJSON {
        .object(["id": .string(id), "name": .string(id), "flow": .string(flow), "disconnectable": .bool(true),
                 "status": .object(["logged_in": .bool(signedIn)].merging(status) { $1 })])
    }

    private static func key(set: Bool, category: String = "provider", provider: String = "") -> BotJSON {
        .object(["is_set": .bool(set), "category": .string(category), "is_password": .bool(true), "advanced": .bool(true),
                 "provider_primary": .bool(true), "provider": .string(provider)])
    }
}
