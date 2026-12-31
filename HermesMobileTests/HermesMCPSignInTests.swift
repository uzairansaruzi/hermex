import AuthenticationServices
import Network
import XCTest
@testable import HermesMobile

@MainActor final class HermesMCPSignInTests: XCTestCase {
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")
    private let closed = HermesBrowserSignIn.Presenter { _ in throw ASWebAuthenticationSessionError(.canceledLogin) }
    private let host = BotSocketHost()

    override func setUp() async throws {
        host.always("mcp.servers.oauth.start", .init(result: started()))
        host.always("mcp.servers.oauth.callback", .init(result: .object(["ok": .bool(true)])))
        host.always("mcp.servers.oauth.poll", .init(result: .object(["status": .string("approved")])))
        host.always("mcp.servers.oauth.cancel", .init(result: .object(["ok": .bool(true), "status": .string("error")])))
    }

    func testOnlyTheFirstCallbackWithTheFlowsStateIsRelayedWithItsIssuer() async throws {
        let outcome = await flow().run(browser([
            ["code": "stray", "state": "someone-else"],
            ["code": "code-1", "state": "state-1", "iss": "https://larkspur.example"],
            ["code": "code-2", "state": "state-1"]
        ]))

        XCTAssertEqual(outcome, .signedIn)
        XCTAssertEqual(sent("callback"), [.object([
            "name": .string("design-library"), "profile": .string("dev"), "session_id": .string("flow-1"),
            "code": .string("code-1"), "state": .string("state-1"), "iss": .string("https://larkspur.example")
        ])])
        XCTAssertEqual(sent("cancel"), [])
    }

    func testClosingTheSheetCancelsTheFlowAndTheNextStartWaitsOutTheHostsRefusal() async {
        let flow = flow()
        let cancelled = expectation(description: "the host heard the cancel")
        host.expect(cancelled, onNext: "mcp.servers.oauth.cancel")

        let first = await flow.run(closed)
        await fulfillment(of: [cancelled], timeout: 5)
        host.next("mcp.servers.oauth.start", busy)
        let second = await flow.run(browser([["code": "code-1", "state": "state-1"]]))

        XCTAssertEqual(first, .closed)
        XCTAssertEqual(sent("cancel").first?["session_id"], .string("flow-1"))
        XCTAssertEqual(sent("cancel").first?["profile"], .string("dev"))
        XCTAssertEqual(second, .signedIn)
    }

    func testAFlowSomeoneElseStartedIsReportedAtOnce() async {
        host.always("mcp.servers.oauth.start", busy)

        let outcome = await flow().run(closed)

        XCTAssertEqual(outcome, .failed("Another sign-in is already in progress."))
        XCTAssertEqual(sent("start").count, 1)
    }

    func testADenialIsReportedWithoutWaitingForTheHostAndThenEndsTheFlow() async {
        let ended = expectation(description: "the host heard the cancel")
        host.expect(ended, onNext: "mcp.servers.oauth.cancel")

        let outcome = await flow().run(browser([["error": "access_denied", "state": "state-1"]]))
        await fulfillment(of: [ended], timeout: 5)

        XCTAssertEqual(outcome, .denied)
        XCTAssertEqual(sent("callback").first?["error"], .string("access_denied"))
        XCTAssertEqual(sent("poll"), [])
    }

    func testAFailureOnTheHostShowsItsReason() async {
        host.next("mcp.servers.oauth.poll", .init(result: .object(["status": .string("pending")])))
        host.next("mcp.servers.oauth.poll", .init(result: .object(["status": .string("error"), "error_message": .string("No token")])))

        let outcome = await flow().run(browser([["code": "code-1", "state": "state-1"]]))

        XCTAssertEqual(outcome, .failed("No token"))
    }

    func testACallbackLostWithItsSocketIsSentAgainOnlyWhileTheHostStillWaits() async {
        let http = host.connection(record)
        host.withhold("mcp.servers.oauth.callback")
        let reached = expectation(description: "the callback was sent")
        host.expect(reached, onNext: "mcp.servers.oauth.callback")
        for _ in 0..<3 { host.next("mcp.servers.oauth.poll", .init(result: .object(["status": .string("pending")]))) }
        let run = Task { await flow(http).run(browser([["code": "code-1", "state": "state-1"]])) }
        await fulfillment(of: [reached], timeout: 5)
        let resent = expectation(description: "the callback was sent again")
        host.expect(resent, onNext: "mcp.servers.oauth.callback")
        http.gateway.dropSocket()
        await fulfillment(of: [resent], timeout: 5)
        host.allow("mcp.servers.oauth.callback")
        host.next("mcp.servers.oauth.callback", .init(result: .object([
            "ok": .bool(false), "error_message": .string("OAuth callback already received")
        ])))
        http.gateway.dropSocket()

        let outcome = await run.value

        XCTAssertEqual(outcome, .signedIn)
        XCTAssertEqual(sent("callback").count, 3)
    }

    func testAServerWithItsOwnRedirectPortIsAnsweredThere() async throws {
        let probe = HermesLoopbackListener(bounce: "hermexsignin://done")
        let port = try await probe.start().rawValue
        probe.stop()
        host.always("mcp.servers.oauth.start", .init(result: started(redirect: "http://127.0.0.1:\(port)/callback")))

        let outcome = await flow().run(browser([["code": "code-1", "state": "state-1"]], port: port))

        XCTAssertEqual(outcome, .signedIn)
    }

    func testALinkThatIsNotAWebPageIsNeverOpened() async {
        host.always("mcp.servers.oauth.start", .init(result: .object([
            "session_id": .string("flow-1"), "auth_url": .string("tel:5550100?state=state-1")
        ])))
        let outcome = await flow().run(.init { _ in XCTFail("The link was opened") })

        XCTAssertEqual(outcome, .failed(BotFailure.browserSignInFailed.localizedDescription))
    }

    func testLeavingWhileTheHostPreparesTheLinkCancelsThatFlow() async {
        listDesignLibrary("failed")
        let model = model()
        await model.load()
        host.withhold("mcp.servers.oauth.start")
        let started = expectation(description: "the start was sent"), cancelled = expectation(description: "the flow was cancelled")
        host.expect(started, onNext: "mcp.servers.oauth.start")
        host.expect(cancelled, onNext: "mcp.servers.oauth.cancel")
        let signIn = Task { await model.signIn(servers(of: model)[0], presenter: .init { _ in XCTFail("The sheet opened") }) }
        await fulfillment(of: [started], timeout: 5)

        model.stopSignIn()
        XCTAssertNil(model.signingIn)
        host.releaseWithheld("mcp.servers.oauth.start")
        await fulfillment(of: [cancelled], timeout: 5)
        await signIn.value

        XCTAssertEqual(model.failedSignIns, [:])
    }

    func testASavedSignInOutlivesThePageUntilTheHostConnects() async {
        listDesignLibrary("failed")
        let memory = HermesMCPSignInMemory(), model = model(memory)
        await model.load()
        XCTAssertTrue(model.offersSignIn(servers(of: model)[0]))

        await model.signIn(servers(of: model)[0], presenter: browser([["code": "code-1", "state": "state-1"]]))
        let reopened = self.model(memory)
        await reopened.load()
        XCTAssertEqual(reopened.status(of: servers(of: reopened)[0]), .awaitingReconnect)
        XCTAssertFalse(reopened.offersSignIn(servers(of: reopened)[0]))

        listDesignLibrary("connected")
        await reopened.load()
        listDesignLibrary("failed")
        await reopened.load()
        XCTAssertEqual(reopened.status(of: servers(of: reopened)[0]), .needsSignIn, "A later lapse shows again")
    }

    func testComingBackToThePageReadsTheStatusAgainAndKeepsTheRowsWhenThatFails() async {
        listDesignLibrary("failed")
        let model = model()
        await model.appear()
        host.next("mcp.servers.status", .init(error: 5000))
        await model.signIn(servers(of: model)[0], presenter: browser([["code": "code-1", "state": "state-1"]]))
        XCTAssertEqual(servers(of: model).map(model.status), [.awaitingReconnect])

        host.next("mcp.servers.status", .init(error: 5000))
        await model.appear()
        XCTAssertEqual(servers(of: model).map(model.status), [.awaitingReconnect])

        listDesignLibrary("connected")
        await model.appear()
        XCTAssertEqual(servers(of: model).map(model.status), [.connected])
    }

    func testATestStillRunningWhenASignInStartsCannotUndoIt() async {
        listDesignLibrary("failed")
        let model = model()
        await model.load()
        host.next("mcp.servers.test", .init(result: .object(["ok": .bool(false), "oauth_needed": .bool(true)])))
        host.withhold("mcp.servers.test")
        let reached = expectation(description: "the test reached the host")
        host.expect(reached, onNext: "mcp.servers.test")
        let test = Task { await model.test(servers(of: model)[0]) }
        await fulfillment(of: [reached], timeout: 5)

        await model.signIn(servers(of: model)[0], presenter: browser([["code": "code-1", "state": "state-1"]]))
        host.releaseWithheld("mcp.servers.test")
        await test.value

        XCTAssertEqual(model.tests, [:])
        XCTAssertEqual(servers(of: model).map(model.status), [.awaitingReconnect])
    }

    func testASavedSignInIsTrustedNoLongerThanTheHostTakesToRetry() {
        var now = ContinuousClock.now
        let memory = HermesMCPSignInMemory(now: { now })
        let target = HermesMCPSignInMemory.Target(record, profile: "dev", name: "design-library")
        memory.remember(target)

        now += .seconds(3600)
        XCTAssertTrue(memory.remembers(target))
        now += .seconds(3600)
        XCTAssertFalse(memory.remembers(target))
    }

    func testAFailedTestOffersSignInOnAServerTheHostNeverChecked() async {
        listDesignLibrary("configured", needsAuth: false)
        let model = model()
        await model.load()
        XCTAssertFalse(model.offersSignIn(servers(of: model)[0]))

        host.next("mcp.servers.test", .init(result: .object(["ok": .bool(false), "oauth_needed": .bool(true)])))
        await model.test(servers(of: model)[0])

        XCTAssertTrue(model.offersSignIn(servers(of: model)[0]))
    }

    private var busy: BotSocketHost.Reply {
        .init(error: 5024, message: "MCP OAuth for 'design-library' is already in progress")
    }

    private func flow(_ http: HermesConnection? = nil) -> HermesMCPSignIn {
        HermesMCPSignIn(http: http ?? host.connection(record), server: record.address, name: "design-library", profile: "dev",
                        memory: HermesMCPSignInMemory(), sleep: { _ in try Task.checkCancellation() })
    }

    private func model(_ memory: HermesMCPSignInMemory? = nil) -> HermesMCPHealth {
        HermesMCPHealth(http: host.connection(record), server: record.address, signIns: memory ?? HermesMCPSignInMemory())
    }

    private func servers(of model: HermesMCPHealth) -> [HermesMCPServer] {
        if case .loaded(let servers) = model.state { return servers }
        return []
    }

    private func listDesignLibrary(_ status: String, needsAuth: Bool = true) {
        host.always("profiles.list", .init(result: .object(["profiles": .array([.object(["name": .string("dev")])])])))
        host.always("mcp.servers.status", .init(result: .object(["servers": .array([.object([
            "name": .string("design-library"), "status": .string(status), "needs_auth": .bool(needsAuth)
        ])])])))
    }

    private func started(redirect: String? = nil) -> BotJSON {
        var page = URLComponents(string: "https://larkspur.example/authorize")!
        page.queryItems = [URLQueryItem(name: "state", value: "state-1")]
            + (redirect.map { [URLQueryItem(name: "redirect_uri", value: $0)] } ?? [])
        return .object(["ok": .bool(true), "session_id": .string("flow-1"), "auth_url": .string(page.url!.absoluteString)])
    }

    private func sent(_ step: String) -> [BotJSON] {
        host.requests.filter { $0["method"].text == "mcp.servers.oauth.\(step)" }.map { $0["params"] }
    }

    private func browser(_ callbacks: [[String: String]], port: UInt16? = nil) -> HermesBrowserSignIn.Presenter {
        .init { [self] _ in
            let proposed = try XCTUnwrap(sent("start").last?["client_redirect_uri"].text)
            var parts = try XCTUnwrap(URLComponents(string: proposed))
            XCTAssertEqual(parts.host, "127.0.0.1")
            if let port { parts.port = Int(port) }
            for callback in callbacks {
                parts.queryItems = callback.map { URLQueryItem(name: $0.key, value: $0.value) }
                let request = URLRequest(url: try XCTUnwrap(parts.url))
                _ = try? await URLSession(configuration: .ephemeral).data(for: request)
            }
        }
    }
}
