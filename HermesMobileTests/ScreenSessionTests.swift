import CoreGraphics
import Observation
import XCTest
@testable import HermesMobile

@MainActor final class ScreenSessionTests: XCTestCase {
    private let host = BotSocketHost()
    private let server = URL(string: "https://hermes.example")!
    private var holds = ScreenHoldStore(keychain: InMemoryKeychainStore(), idleNotification: .off)
    private let opened = OpenedStreams()
    private var sockets: [ScriptedRFBSocket] { opened.sockets }
    private var upgrades: [URLRequest] { opened.upgrades }
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    private func makeSession(backoff: [Duration] = [.zero], configure: (inout ScreenSession.Options) -> Void = { _ in }) -> ScreenSession {
        let record = BotConnection(id: UUID(), name: "Host", address: server, username: "u", password: "p")
        var options = ScreenSession.Options()
        options.backoff = backoff
        options.holds = holds
        options.now = { [unowned self] in clock }
        options.socketFactory = { [unowned self] upgrade in
            let socket = ScriptedRFBSocket()
            opened.add(socket, upgrade)
            return socket
        }
        configure(&options)
        return ScreenSession(profile: "work", title: "Work", server: server,
                             client: BotClient(http: host.connection(record)), options: options)
    }

    private func lease(holder: String = "agent", viewer: String? = nil) -> BotJSON {
        .object(["holder": .string(holder), "viewer_hash": viewer.map { .string(ScreenLease.hash($0)) } ?? .null])
    }

    private func screen(running: Bool = true, supported: Bool = true, viewer: String = "viewer-1", lease: BotJSON? = nil) -> BotJSON {
        .object([
            "supported": .bool(supported), "running": .bool(running), "ticket": .string("ticket-1"),
            "viewer_id": .string(viewer), "lease": lease ?? self.lease(), "profile_key": .string("/home/work"),
            "some_future_field": .bool(true)
        ])
    }

    private func standUp(viewer: String = "viewer-1", lease: BotJSON? = nil) {
        host.always("display.status", .init(result: screen(viewer: viewer, lease: lease)))
        host.always("display.observe", .init(result: screen(viewer: viewer, lease: lease)))
    }

    private func requests(_ method: String) -> [BotJSON] {
        host.requests.filter { $0["method"].text == method }
    }

    private func reach(_ phase: ScreenSession.Phase, on session: ScreenSession) async {
        while session.phase != phase {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = session.phase } onChange: { continuation.resume() }
            }
        }
    }

    private func reach(_ control: ScreenSession.Control, on session: ScreenSession) async {
        while session.control != control {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = session.control } onChange: { continuation.resume() }
            }
        }
    }

    private func socket(_ index: Int) async -> ScriptedRFBSocket {
        while opened.sockets.count <= index {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = opened.sockets.count } onChange: { continuation.resume() }
            }
        }
        return sockets[index]
    }

    private func holding(viewer: String = "viewer-1", configure: (inout ScreenSession.Options) -> Void = { _ in }) async -> ScreenSession {
        standUp(viewer: viewer)
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: viewer)])))
        let session = makeSession(configure: configure)
        session.open()
        await socket(sockets.count).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await reach(.mine, on: session)
        return session
    }

    func testARunningScreenStreamsOnATicketAndPutsFramesOnTheStore() async throws {
        standUp()
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        let image = try XCTUnwrap(session.frames.image)
        XCTAssertEqual(image.width, 2)
        let url = try XCTUnwrap(upgrades.first?.url)
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(url.path, "/api/display/ws")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "display_ticket" }?.value, "ticket-1")
        XCTAssertEqual(requests("display.observe").first?["params"]["profile"].text, "work")
        session.leave()
    }

    func testAStoppedScreenShowsItsStateWithoutSpendingATicket() async {
        host.always("display.status", .init(result: screen(running: false)))
        let session = makeSession()
        session.open()
        await reach(.stopped, on: session)
        XCTAssertTrue(requests("display.observe").isEmpty)
        session.leave()
    }

    func testAHostWithoutTheMethodsSaysSo() async {
        host.always("display.status", .init(error: -32601))
        let lacking = makeSession()
        lacking.open()
        await reach(.unavailable, on: lacking)
        lacking.leave()
    }

    func testObserveRefusedWithNoCodeReadsAsAStoppedScreen() async {
        host.always("display.status", .init(result: screen()))
        host.always("display.observe", .init(error: 5300))
        let session = makeSession()
        session.open()
        await reach(.stopped, on: session)
        session.leave()
    }

    func testASpentTicketOpensAgainOnANewOne() async {
        standUp()
        let session = makeSession(backoff: [.seconds(3600)])
        session.open()
        await socket(0).end(code: 4401)
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.leave()
    }

    func testAScreenThatGoesAwayStopsAndABrokenStreamFails() async {
        standUp()
        let gone = makeSession()
        gone.open()
        await socket(0).end(code: 4001)
        await reach(.stopped, on: gone)
        gone.leave()

        let broken = makeSession()
        broken.open()
        await socket(1).serve(Data("not rfb at all".utf8))
        await reach(.failed, on: broken)
        broken.leave()
    }

    func testADroppedStreamRetriesAndKeepsThePicture() async throws {
        standUp()
        let session = makeSession(backoff: [.milliseconds(1)])
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        await socket(0).end(error: URLError(.networkConnectionLost))
        await reach(.reconnecting, on: session)
        XCTAssertNotNil(session.frames.image)
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.leave()
    }

    func testARefusedUpgradeStopsRetrying() async {
        standUp()
        let session = makeSession()
        session.open()
        await socket(0).end(error: BotFailure.upgradeRefused(403))
        await reach(.failed, on: session)
        session.leave()
    }

    func testAPingThatFailsEndsAStreamWhoseReadIsParked() async {
        let socket = ScriptedRFBSocket()
        socket.pingFailure = URLError(.networkConnectionLost)
        var options = RFBClient.Options()
        options.keepalive = .milliseconds(1)
        let client = RFBClient(socket: socket, options: options) { _ in }
        do {
            try await client.run()
            XCTFail("run only returns by throwing")
        } catch {
            XCTAssertEqual(error as? RFBStreamEnd, .silent)
        }
    }

    func testStartingAStoppedScreenStreamsIt() async throws {
        host.next("display.status", .init(result: screen(running: false)))
        host.always("display.status", .init(result: screen()))
        host.always("display.observe", .init(result: screen()))
        host.always("display.start", .init(result: screen()))
        let session = makeSession()
        session.open()
        await reach(.stopped, on: session)
        session.start()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertEqual(requests("display.start").first?["params"]["profile"].text, "work")
        session.leave()
    }

    func testReturningToTheForegroundDoesNotInterruptAStart() async throws {
        host.next("display.status", .init(result: screen(running: false)))
        host.always("display.status", .init(result: screen()))
        host.always("display.observe", .init(result: screen()))
        host.withhold("display.start")
        let session = makeSession()
        session.open()
        await reach(.stopped, on: session)
        let sent = expectation(description: "start sent")
        host.expect(sent, onNext: "display.start")
        session.start()
        await fulfillment(of: [sent], timeout: 5)
        session.returnToForeground()
        XCTAssertEqual(session.phase, .starting)
        XCTAssertEqual(requests("display.status").count, 1)
        session.leave()
    }

    func testARefusedStartShowsTheHostsReason() async {
        host.always("display.status", .init(result: screen(running: false)))
        host.always("display.start", .init(error: 5300, message: "Not enough free memory for a desktop"))
        let session = makeSession()
        session.open()
        await reach(.stopped, on: session)
        session.start()
        await reach(.blocked("Not enough free memory for a desktop"), on: session)
        session.leave()
    }

    func testAScreenThatCantStartShowsItsBlockerThenItsMissingPackages() {
        let both = ScreenStatus(.object(["supported": .bool(true), "installed": .bool(false), "running": .bool(false),
                                         "blocker": .string("The sandbox lacks Xvnc"), "install_command": .string("sudo apt-get install")]))
        XCTAssertEqual(both.settledPhase, .blocked("The sandbox lacks Xvnc"))
        let missing = ScreenStatus(.object(["supported": .bool(true), "installed": .bool(false), "running": .bool(false),
                                            "install_command": .string("sudo apt-get install")]))
        XCTAssertEqual(missing.settledPhase, .needsPackages(command: "sudo apt-get install"))
    }

    func testStoppingAScreenAsksForForceOnlyOverAnotherPerson() async throws {
        standUp()
        host.always("display.stop", .init(result: screen(running: false)))
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        host.always("display.status", .init(result: screen(running: false)))
        session.stopScreen(force: false)
        await reach(.stopped, on: session)
        XCTAssertEqual(requests("display.stop").last?["params"]["force"], .null)
        let forced = expectation(description: "forced stop")
        host.expect(forced, onNext: "display.stop")
        session.stopScreen(force: true)
        await fulfillment(of: [forced], timeout: 5)
        XCTAssertEqual(requests("display.stop").last?["params"]["force"].flag, true)
        session.leave()
    }

    func testARefusedStopReportsItAndARetryClearsIt() async {
        standUp()
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        host.next("display.stop", .init(error: 5300))
        session.stopScreen(force: false)
        await waitUntil("a notice") { session.notice != nil }
        XCTAssertEqual(session.notice, .stopFailed)

        host.always("display.stop", .init(result: screen(running: false)))
        host.always("display.status", .init(result: screen(running: false)))
        session.stopScreen(force: false)
        await reach(.stopped, on: session)
        XCTAssertNil(session.notice)
        session.leave()
    }

    func testAScreenStoppedElsewhereEndsTheHold() async {
        let session = await holding()
        host.always("display.status", .init(result: screen(running: false)))
        await socket(0).end(code: 4001)
        await reach(.stopped, on: session)
        session.open()
        await reach(.bot, on: session)
        XCTAssertEqual(session.notice, .returnedToBot)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testTakeOverAcquiresWithTheMintedIDAndSavesIt() async throws {
        let session = await holding()
        let acquire = try XCTUnwrap(requests("display.lease.acquire").first)
        XCTAssertEqual(acquire["params"]["viewer_id"].text, "viewer-1")
        XCTAssertEqual(acquire["params"]["profile"].text, "work")
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["viewer-1"])
        session.suspend()
    }

    func testTakingOverWhenLiveAcquiresAtTheFirstFrame() async {
        standUp()
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        let session = makeSession { $0.takesOverWhenLive = true }
        session.open()
        let stream = await socket(0)
        XCTAssertTrue(requests("display.lease.acquire").isEmpty, "nothing taken before the picture shows")
        await stream.serve(ScriptedRFBSocket.oneFrame)
        await reach(.mine, on: session)
        XCTAssertEqual(requests("display.lease.acquire").count, 1)
        session.suspend()
    }

    func testReturningFromTheBackgroundTakesTheHoldBackUnderTheNewID() async throws {
        let session = await holding()
        session.suspend()
        XCTAssertTrue(requests("display.lease.release").isEmpty)
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["viewer-1"])

        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "viewer-1"))
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-2")])))
        session.open()
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        XCTAssertEqual(session.control, .mine)
        XCTAssertEqual(requests("display.lease.acquire").last?["params"]["viewer_id"].text, "viewer-2")
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["viewer-2"])
        session.suspend()
    }

    func testReturningToSomeoneElsesTakeoverWatchesWithoutTakingItBack() async {
        let session = await holding()
        session.suspend()
        let acquires = requests("display.lease.acquire").count

        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "someone-else"))
        session.open()
        await reach(.other, on: session)

        XCTAssertEqual(session.notice, .someoneTookOver)
        XCTAssertEqual(requests("display.lease.acquire").count, acquires)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testHandBackReleasesTheSavedIDAndCountsOnlyWhenTheAgentHolds() async throws {
        let session = await holding()
        host.next("display.lease.release", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        session.handBack()
        await waitUntil("a notice") { session.notice != nil }
        XCTAssertEqual(session.notice, .handBackFailed)
        XCTAssertEqual(session.control, .mine)
        XCTAssertNotNil(holds.hold(server: server, profile: "work"))

        host.next("display.lease.release", .init(result: .object(["lease": lease()])))
        session.handBack()
        await reach(.bot, on: session)
        let release = try XCTUnwrap(requests("display.lease.release").last)
        XCTAssertEqual(release["params"]["viewer_id"].text, "viewer-1")
        XCTAssertEqual(release["params"]["force"].flag, true)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testOwnHandBacksLeaseEventRaisesNoNotice() async throws {
        let session = await holding()
        let event: BotJSON = .object(["method": .string("event"), "params": .object([
            "type": .string("display.lease"), "payload": .object(["profile_key": .string("/home/work"), "lease": lease()])
        ])])
        host.next("display.lease.release", .init(result: .object(["lease": lease()]), before: [event]))
        session.handBack()
        await reach(.bot, on: session)
        await waitUntil("the hold is forgotten") { [holds, server] in
            _ = holds.revision
            return holds.hold(server: server, profile: "work") == nil
        }
        XCTAssertNil(session.notice)
        session.leave()
    }

    func testClosingTheViewWhileHoldingHandsBack() async throws {
        let session = await holding()
        let released = expectation(description: "release")
        host.expect(released, onNext: "display.lease.release")
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        session.leave()
        await fulfillment(of: [released], timeout: 5)
    }

    func testClosingBeforeTheAcquireReplyStillHandsBack() async throws {
        standUp()
        host.withhold("display.lease.acquire")
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        let sent = expectation(description: "acquire sent")
        host.expect(sent, onNext: "display.lease.acquire")
        session.takeOver()
        await fulfillment(of: [sent], timeout: 5)

        let released = expectation(description: "release")
        host.expect(released, onNext: "display.lease.release")
        session.leave()
        await fulfillment(of: [released], timeout: 5)
        XCTAssertEqual(requests("display.lease.release").last?["params"]["viewer_id"].text, "viewer-1")
    }

    func testAnotherPersonTakingOverDropsThisViewerToWatching() async {
        let session = await holding()
        standUp(viewer: "viewer-1", lease: lease(holder: "human", viewer: "someone-else"))
        await socket(0).end(code: 4000)
        await reach(.other, on: session)
        XCTAssertEqual(session.notice, .someoneTookOver)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.leave()
    }

    func testForceHandBackSendsNoIDAndNeedsNoHold() async throws {
        standUp(lease: lease(holder: "human", viewer: "a-stale-app"))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        let session = makeSession()
        session.open()
        await reach(.other, on: session)
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        session.forceHandBack()
        await reach(.bot, on: session)
        let release = try XCTUnwrap(requests("display.lease.release").last)
        XCTAssertEqual(release["params"]["viewer_id"], .null)
        XCTAssertEqual(release["params"]["force"].flag, true)
        session.leave()
    }

    func testALeaseEventForAnotherProfileChangesNothing() async {
        let session = await holding()
        session.handle(.object(["type": .string("display.lease"), "payload": .object([
            "profile_key": .string("/home/another"), "lease": lease()
        ])]))
        XCTAssertEqual(session.control, .mine)

        session.handle(.object(["type": .string("display.lease"), "payload": .object([
            "profile_key": .string("/home/work"), "lease": lease()
        ])]))
        XCTAssertEqual(session.control, .bot)
        XCTAssertEqual(session.notice, .returnedToBot)
        session.leave()
    }

    private let plugin = "/api/plugins/hermex-screen"

    private func release(_ version: String, commit: String = String(repeating: "a1", count: 20)) -> HermexScreenRelease {
        HermexScreenRelease(pointer: Data(#"{"version": "\#(version)", "commit": "\#(commit)"}"#.utf8))!
    }

    private func makeHostSession(removesFromItsProfile: Bool = false, released: HermexScreenRelease? = nil,
                                 configure: (inout ScreenSession.Options) -> Void = { _ in },
                                 rest: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> ScreenSession {
        host.always("display.status", .init(result: screen(supported: false)))
        let record = BotConnection(id: UUID(), name: "Host", address: server, username: "u", password: "p")
        var options = ScreenSession.Options()
        options.removesFromItsProfile = removesFromItsProfile
        options.latestRelease = { released }
        options.backoff = [.zero]
        options.pluginRecheck = .zero
        options.holds = holds
        options.now = { [unowned self] in clock }
        options.socketFactory = { [unowned self] upgrade in
            let socket = ScriptedRFBSocket()
            opened.add(socket, upgrade)
            return socket
        }
        configure(&options)
        return ScreenSession(profile: "work", title: "Work", server: server,
                             client: BotClient(http: host.connection(record, rest: rest)), options: options)
    }

    private func pluginStatus(_ fields: [String: BotJSON] = [:]) -> BotJSON {
        .object(["supported": .bool(true), "driver": .object(["available": .bool(true)]),
                 "permissions": .object(["accessibility": .bool(true), "screen_recording": .bool(true)]),
                 "locked": .bool(false), "lease": lease()].merging(fields) { $1 })
    }

    private func requestBody(_ request: URLRequest) -> BotJSON {
        guard let stream = request.httpBodyStream else { return .null }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return (try? JSONDecoder().decode(BotJSON.self, from: data)) ?? .null
    }

    private func livePlugin(_ overrides: @escaping (String) -> HermesHostFixture.Reply? = { _ in nil },
                            sent: @escaping (String, BotJSON) -> Void = { _, _ in }) -> (URLRequest) -> HermesHostFixture.Reply? {
        { [plugin, unowned self] request in
            guard let path = request.url?.path, path.hasPrefix(plugin) else { return nil }
            let route = String(path.dropFirst(plugin.count))
            sent(route, requestBody(request))
            if let reply = overrides(route) { return reply }
            switch route {
            case "/capabilities": return .json(200, .object(["routes": .array([])]))
            case "/status": return .json(200, pluginStatus())
            case "/observe": return .json(200, .object(["viewer_id": .string("viewer-1"), "stream_ticket": .string("plugin-ticket"), "lease": lease()]))
            case "/lease/acquire": return .json(200, .object(["lease": lease(holder: "human", viewer: "viewer-1")]))
            case "/lease/release": return .json(200, .object(["lease": lease()]))
            default: return nil
            }
        }
    }

    func testAPluginsRouteSaysWhereItStands() {
        func state(_ status: Int, _ fields: [String: BotJSON]) -> HermexScreenPlugin.State? {
            HermexScreenPlugin.State(status: status, body: .object(fields))
        }
        XCTAssertEqual(state(200, [:]), .live)
        XCTAssertEqual(state(404, ["detail": .string("Plugin not found")]), .notInstalled)
        XCTAssertEqual(state(404, ["detail": .string("No such API endpoint: /api/plugins/x")]), .notMounted)
        XCTAssertEqual(state(404, ["error": .string("Headless backend (hermes serve): web UI disabled")]), .notMounted)
        XCTAssertEqual(state(404, ["detail": .string("Not Found")]), .failedToLoad)
        XCTAssertNil(state(500, [:]))
    }

    func testAHostWithThePluginStreamsAndTakesOverThroughIt() async throws {
        var sent: [(String, BotJSON)] = []
        let session = makeHostSession(rest: livePlugin(sent: { sent.append(($0, $1)) }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertEqual(session.source, .hostDesktop)
        let url = try XCTUnwrap(upgrades.first?.url)
        XCTAssertEqual(url.path, "\(plugin)/stream")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "stream_ticket" }?.value, "plugin-ticket")
        XCTAssertNotNil(query.first { $0.name == "ticket" }?.value, "the dashboard's gate needs its own pass")

        session.takeOver()
        await reach(.mine, on: session)
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.source, .hostDesktop)
        XCTAssertEqual(sent.last { $0.0 == "/lease/acquire" }?.1["viewer_id"].text, "viewer-1")

        session.handBack()
        await reach(.bot, on: session)
        let release = try XCTUnwrap(sent.last { $0.0 == "/lease/release" })
        XCTAssertEqual(release.1["viewer_id"].text, "viewer-1")
        session.leave()
    }

    func testTheReleasePointerNeedsAVersionAndAFullCommit() {
        XCTAssertEqual(release("0.1.1").version.description, "0.1.1")
        XCTAssertNil(HermexScreenRelease(pointer: Data(#"{"version": "0.1.1", "commit": "1a2b3c4"}"#.utf8)))
        XCTAssertNil(HermexScreenRelease(pointer: Data(#"{"commit": "\#(String(repeating: "a1", count: 20))"}"#.utf8)))
    }

    func testInstallingThePluginIsPinnedAndWaitsForTheTap() async throws {
        for published in [nil, release("0.1.1", commit: String(repeating: "b2", count: 20))] {
            try await installsPinned(to: published?.commit ?? HermexScreenPlugin.pinnedCommit, published: published)
        }
    }

    private func installsPinned(to commit: String, published: HermexScreenRelease?) async throws {
        var installed: BotJSON?
        var mounted = false
        let session = makeHostSession(released: published) { [plugin, unowned self] request in
            if request.url?.path == "/api/dashboard/agent-plugins/install" {
                installed = requestBody(request)
                mounted = true
                return .json(200, .object(["ok": .bool(true)]))
            }
            if request.url?.path == "\(plugin)/capabilities", !mounted {
                return .json(404, .object(["detail": .string("Plugin not found")]))
            }
            return livePlugin()(request)
        }
        session.open()
        await reach(.pluginNotInstalled, on: session)
        XCTAssertNil(installed)

        session.open()
        await reach(.pluginNotInstalled, on: session)
        XCTAssertNil(installed, "Check Again never installs")

        let stream = sockets.count
        session.installPlugin()
        await socket(stream).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertEqual(installed?["identifier"].text, HermexScreenPlugin.installIdentifier)
        XCTAssertEqual(installed?["ref"].text, commit)
        XCTAssertEqual(installed?["enable"].flag, true)
        session.leave()
    }

    func testANewerReleaseIsOfferedAndInstallsItsCommitBeforeAskingForTheRestart() async throws {
        let newer = release("0.1.1", commit: String(repeating: "c3", count: 20))
        var installed: BotJSON?
        let session = makeHostSession(released: newer) { [unowned self] request in
            switch request.url?.path {
            case "/api/dashboard/agent-plugins/install"?:
                installed = requestBody(request)
                return .json(200, .object(["ok": .bool(true)]))
            case "/api/plugins/hermex-push/capabilities"?:
                return .json(200, .object(["routes": .array([.string("POST /restart")])]))
            default:
                return livePlugin({ route in
                    route == "/capabilities" ? .json(200, .object(["plugin_version": .string("0.1.0"), "routes": .array([])])) : nil
                })(request)
            }
        }
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        await waitUntil("the update offer") { session.pluginUpdate == newer }

        session.updatePlugin()
        await reach(.pluginNeedsRestart(canRestart: true), on: session)
        XCTAssertEqual(installed?["ref"].text, newer.commit)
        XCTAssertNil(session.pluginUpdate)
        session.leave()
    }

    func testARestartIsOfferedOnlyIfASecondReadStillSaysSoAndOnlyWithARoute() async {
        for webapp in [false, true] {
            var reads = 0, statuses = 0
            let session = makeHostSession { [plugin] request in
                switch request.url?.path {
                case "\(plugin)/capabilities"?:
                    reads += 1
                    return .json(404, .object(["detail": .string("No such API endpoint: /x")]))
                case "/api/plugins/hermex-push/capabilities"?:
                    return .json(200, .object(["routes": .array([.string("POST /restart")])]))
                case "/api/status"? where webapp:
                    statuses += 1
                    return .json(200, .object(statuses == 1 ? ["auth_required": .bool(true), "auth_providers": .array([.string("basic")])]
                                              : ["auth_required": .bool(true), "install_id": .string("fixture-install")]))
                default: return nil
                }
            }
            session.open()
            await reach(.pluginNeedsRestart(canRestart: !webapp), on: session)
            XCTAssertEqual(reads, 2)
            session.leave()
        }
    }

    func testAHostThatCantServeSaysWhyInsteadOfStreaming() async {
        func phase(for fields: [String: BotJSON]) async -> ScreenSession.Phase {
            let session = makeHostSession(rest: livePlugin({ [unowned self] route in
                route == "/status" ? .json(200, pluginStatus(fields)) : nil
            }))
            session.open()
            while session.phase == .connecting {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    withObservationTracking { _ = session.phase } onChange: { continuation.resume() }
                }
            }
            let phase = session.phase
            session.leave()
            return phase
        }
        let driver = await phase(for: ["driver": .object(["problem": .string("this driver has no click tool")])])
        XCTAssertEqual(driver, .driverProblem("this driver has no click tool"))
        let permissions = await phase(for: ["permissions": .object(["accessibility": .bool(true), "screen_recording": .bool(false)])])
        XCTAssertEqual(permissions, .permissionsMissing(accessibility: false, screenRecording: true))
        let refused = await phase(for: ["refusal": .string("Windows isn't supported yet.")])
        XCTAssertEqual(refused, .hostRefused("Windows isn't supported yet."))
    }

    func testForceWithThePluginGoneClearsEveryProfilesStockLease() async throws {
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("work")]), .object(["name": .string("home")])
        ])])))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        let session = makeHostSession { [plugin] request in
            guard request.url?.path.hasPrefix(plugin) == true else { return nil }
            return .json(404, .object(["detail": .string("Plugin not found")]))
        }
        host.always("display.status", .init(result: screen(supported: false, lease: lease(holder: "human", viewer: "a-gone-plugin"))))
        session.open()
        await reach(.pluginNotInstalled, on: session)
        XCTAssertEqual(session.control, .other)

        session.forceHandBack()
        await reach(.bot, on: session)
        let profiles = requests("display.lease.release").compactMap { $0["params"]["profile"].text }
        XCTAssertEqual(Set(profiles), ["work", "home"])
        XCTAssertTrue(requests("display.lease.release").allSatisfy { $0["params"]["viewer_id"] == .null })
        session.leave()
    }

    func testRemovingThePluginReleasesAnyHoldFirst() async throws {
        var order: [String] = []
        let deleted = expectation(description: "the plugin is deleted")
        let session = makeHostSession { [unowned self] request in
            if request.url?.path == "/api/dashboard/agent-plugins/hermex-screen", request.httpMethod == "DELETE" {
                order.append("delete")
                deleted.fulfill()
                return .json(200, .object(["ok": .bool(true)]))
            }
            return livePlugin({ route in
                if route == "/lease/release" { order.append("release") }
                return nil
            })(request)
        }
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await reach(.mine, on: session)
        session.removePlugin()
        await fulfillment(of: [deleted], timeout: 5)
        XCTAssertEqual(order, ["release", "delete"])
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testRemovingFromThePluginsScreenNamesItsProfile() async throws {
        host.always("plugins.manage", .init(result: .object(["ok": .bool(true), "name": .string(HermexScreenPlugin.name)])))
        let removed = expectation(description: "the removal reached the host")
        host.expect(removed, onNext: "plugins.manage")
        let session = makeHostSession(removesFromItsProfile: true, rest: livePlugin({ _ in nil }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.removePlugin()
        await fulfillment(of: [removed], timeout: 5)

        let params = try XCTUnwrap(host.requests.last { $0["method"].text == "plugins.manage" })["params"]
        XCTAssertEqual(params["action"].text, "remove")
        XCTAssertEqual(params["profile"].text, "work")
        XCTAssertEqual(HermesHostFixture.requests.filter { $0.httpMethod == "DELETE" }.count, 0)
        session.leave()
    }

    func testThePluginCanBeRemovedOnlyWithNoTakeoverOnIt() async {
        var lease = self.lease()
        let session = makeHostSession(rest: livePlugin({ [unowned self] route in
            route == "/observe" ? .json(200, .object(["viewer_id": .string("viewer-1"), "stream_ticket": .string("t"), "lease": lease])) : nil
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertTrue(session.canManagePlugin)

        lease = self.lease(holder: "human", viewer: "someone-else")
        await socket(0).end(code: 4401)
        await reach(.other, on: session)
        XCTAssertFalse(session.canManagePlugin)
        session.leave()
    }

    func testAnUpdateWaitingOnARestartAsksForTheRestartInsteadOfOfferingItAgain() async {
        host.always("plugins.manage", .init(result: .object(["plugins": .array([
            .object(["key": .string(HermexScreenPlugin.name), "version": .string("0.1.1")])
        ])])))
        let session = makeHostSession(released: release("0.1.1")) { request in
            if request.url?.path == "/api/plugins/hermex-push/capabilities" {
                return .json(200, .object(["routes": .array([.string("POST /restart")])]))
            }
            return self.livePlugin({ route in
                route == "/capabilities" ? .json(200, .object(["plugin_version": .string("0.1.0"), "routes": .array([])])) : nil
            })(request)
        }
        session.open()
        await reach(.pluginNeedsRestart(canRestart: true), on: session)
        XCTAssertNil(session.pluginUpdate)
        session.leave()
    }

    func testATakeoverDefersTheRestartPromptUntilHandBack() async {
        await deferRestart { $0.handBack() }
    }

    func testAnIdleHandBackStillAsksForTheDeferredRestart() async {
        await deferRestart(idle: true) { [unowned self] _ in clock.addTimeInterval(2) }
    }

    private func deferRestart(idle: Bool = false, handBack: (ScreenSession) -> Void) async {
        var lease = self.lease()
        let session = makeHostSession(released: release("0.1.1"), configure: { options in
            guard idle else { return }
            options.idlePrompt = .milliseconds(50)
            options.idleLimit = .seconds(1)
        }) { [unowned self] request in
            if request.url?.path == "/api/plugins/hermex-push/capabilities" {
                return .json(200, .object(["routes": .array([.string("POST /restart")])]))
            }
            return livePlugin({ route in
                switch route {
                case "/capabilities": return .json(200, .object(["plugin_version": .string("0.1.0"), "routes": .array([])]))
                case "/observe": return .json(200, .object(["viewer_id": .string("viewer-1"), "stream_ticket": .string("t"), "lease": lease]))
                case "/status": return .json(200, self.pluginStatus(["lease": lease]))
                case "/lease/release":
                    lease = self.lease()
                    return nil
                default: return nil
                }
            })(request)
        }
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await reach(.mine, on: session)

        lease = self.lease(holder: "human", viewer: "viewer-1")
        host.always("plugins.manage", .init(result: .object(["plugins": .array([
            .object(["key": .string(HermexScreenPlugin.name), "version": .string("0.1.1")])
        ])])))
        let calls = host.requests.count
        await socket(0).end(code: 4401)
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        await waitUntil("the installed read") { [host] in
            host.requests.dropFirst(calls).contains { $0["method"].text == "plugins.manage" }
        }
        XCTAssertEqual(session.control, .mine)

        handBack(session)
        await reach(.pluginNeedsRestart(canRestart: true), on: session)
        session.leave()
    }

    func testAnUpdateNeverInstallsOverANewerReleaseWaitingOnARestart() async {
        func listInstalled(_ version: String) {
            host.always("plugins.manage", .init(result: .object(["plugins": .array([
                .object(["key": .string(HermexScreenPlugin.name), "version": .string(version)])
            ])])))
        }
        var installed = false
        listInstalled("0.1.0")
        let session = makeHostSession(released: release("0.1.1")) { [unowned self] request in
            if request.url?.path == "/api/dashboard/agent-plugins/install" {
                installed = true
                return .json(200, .object([:]))
            }
            return livePlugin({ route in
                route == "/capabilities" ? .json(200, .object(["plugin_version": .string("0.1.0"), "routes": .array([])])) : nil
            })(request)
        }
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        await waitUntil("the update offer") { session.pluginUpdate != nil }

        listInstalled("0.1.2")
        session.updatePlugin()
        await reach(.pluginNeedsRestart(canRestart: false), on: session)
        XCTAssertFalse(installed)
        session.leave()
    }

    func testAnUpdateSkipsTheInstallWhenTheHostAlreadyLoadsThatRelease() async {
        var loaded = "0.1.0"
        var installed = false
        let session = makeHostSession(released: release("0.1.1")) { [unowned self] request in
            if request.url?.path == "/api/dashboard/agent-plugins/install" {
                installed = true
                return .json(200, .object([:]))
            }
            return livePlugin({ route in
                route == "/capabilities" ? .json(200, .object(["plugin_version": .string(loaded), "routes": .array([])])) : nil
            })(request)
        }
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        await waitUntil("the update offer") { session.pluginUpdate != nil }

        loaded = "0.1.1"
        session.updatePlugin()
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertFalse(installed)
        XCTAssertNil(session.pluginUpdate)
        session.leave()
    }

    func testRemovingOrUpdatingRechecksForATakeoverFirst() async {
        for change in [ScreenSession.removePlugin, ScreenSession.updatePlugin] {
            var changed = false
            var held = false
            let session = makeHostSession(released: release("0.2.0")) { [unowned self] request in
                if request.httpMethod == "DELETE" || request.url?.path == "/api/dashboard/agent-plugins/install" {
                    changed = true
                    return .json(200, .object([:]))
                }
                return livePlugin({ [unowned self] route in
                    switch route {
                    case "/capabilities": return .json(200, .object(["plugin_version": .string("0.1.0"), "routes": .array([])]))
                    case "/status" where held: return .json(200, pluginStatus(["lease": lease(holder: "human", viewer: "someone-else")]))
                    default: return nil
                    }
                })(request)
            }
            let stream = sockets.count
            session.open()
            await socket(stream).serve(ScriptedRFBSocket.oneFrame)
            await reach(.live, on: session)
            await waitUntil("the update offer") { session.pluginUpdate != nil }
            held = true
            change(session)()
            await waitUntil("the failure's notice") { session.notice == .pluginActionFailed }
            XCTAssertFalse(changed)
            session.leave()
        }
    }

    func testClosingOnAHostWaitsForATakeOverStillOnItsWay() async {
        var order: [String] = []
        let acquiring = expectation(description: "the acquire reached the host")
        let released = expectation(description: "the release reached the host")
        let session = makeHostSession(rest: livePlugin({ route in
            if route == "/lease/acquire" {
                order.append("acquire")
                acquiring.fulfill()
                return .park
            }
            if route == "/lease/release" {
                order.append("release")
                released.fulfill()
            }
            return nil
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await fulfillment(of: [acquiring], timeout: 5)
        session.leave()
        XCTAssertEqual(order, ["acquire"], "nothing overtakes it while it's unanswered")

        HermesHostFixture.releaseParked(.json(200, .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        await fulfillment(of: [released], timeout: 5)
        XCTAssertEqual(order, ["acquire", "release"])
    }

    func testClosingReleasesOnlyWhatThisViewTook() async {
        var released: [String?] = []
        let acquiring = expectation(description: "the acquire reached the host")
        let done = expectation(description: "the release reached the host")
        let session = makeHostSession(rest: livePlugin({ route in
            guard route == "/lease/acquire" else { return nil }
            acquiring.fulfill()
            return .park
        }, sent: { route, body in
            guard route == "/lease/release" else { return }
            released.append(body["viewer_id"].text)
            done.fulfill()
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await fulfillment(of: [acquiring], timeout: 5)
        session.leave()
        let newer = ScreenHold(viewerIDs: ["newer-screen"], isConfirmed: true, lastInput: clock, source: .hostDesktop)
        holds.save(newer, server: server, profile: "work")

        HermesHostFixture.releaseParked(.json(200, .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(released, ["viewer-1"])
        await waitUntil("the reply is settled") { [holds, server] in
            _ = holds.revision
            return holds.hold(server: server, profile: "work") == newer
        }
    }

    func testALateAcquireReplyDoesntRestoreAForgottenHold() async {
        let acquiring = expectation(description: "the acquire reached the host")
        let session = makeHostSession(rest: livePlugin({ route in
            guard route == "/lease/acquire" else { return nil }
            acquiring.fulfill()
            return .park
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await fulfillment(of: [acquiring], timeout: 5)
        holds.save(nil, server: server, profile: "work")

        HermesHostFixture.releaseParked(.json(200, .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        await reach(.mine, on: session)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.suspend()
    }

    func testABlockedHostStateStillReportsWhoHoldsIt() async {
        let blocked: [String: BotJSON] = ["driver": .object(["problem": .string("no click tool")]),
                                          "lease": lease(holder: "human", viewer: "mine")]
        holds.save(ScreenHold(viewerIDs: ["mine"], isConfirmed: true, lastInput: clock, source: .hostDesktop), server: server, profile: "work")
        let mine = makeHostSession(rest: livePlugin({ [unowned self] route in
            route == "/status" ? .json(200, pluginStatus(blocked)) : nil
        }))
        mine.open()
        await reach(.driverProblem("no click tool"), on: mine)
        XCTAssertEqual(mine.control, .mine)
        mine.suspend()

        holds.save(nil, server: server, profile: "work")
        let other = makeHostSession(rest: livePlugin({ [unowned self] route in
            route == "/status" ? .json(200, pluginStatus(blocked)) : nil
        }))
        other.open()
        await reach(.driverProblem("no click tool"), on: other)
        XCTAssertEqual(other.control, .other)
        other.leave()
    }

    func testKeepControlRenewsThePluginsTimerAsWellAsThePhones() async throws {
        let session = makeHostSession(rest: livePlugin())
        session.open()
        let stream = await socket(0)
        await stream.serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await reach(.mine, on: session)
        let moved = expectation(description: "a pointer event reaches the plugin")
        stream.fulfill(moved) { $0.first == 5 }
        session.keepControl()
        await fulfillment(of: [moved], timeout: 5)
        session.leave()
    }

    func testAHoldOutlivingThePluginHandsBackThroughStockLeases() async throws {
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("work")]), .object(["name": .string("home")])
        ])])))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        let record = BotConnection(id: UUID(), name: "Host", address: server, username: "u", password: "p")
        let client = BotClient(http: host.connection(record) { [plugin] request in
            request.url?.path.hasPrefix(plugin) == true ? .json(404, .object(["detail": .string("Plugin not found")])) : nil
        })
        try await client.connect()
        let hold = ScreenHold(viewerIDs: ["old"], isConfirmed: true, lastInput: clock, source: .hostDesktop)
        _ = try await ScreenSource.hostDesktop.release(hold, profile: "work", client: client)
        let released = requests("display.lease.release")
        XCTAssertEqual(Set(released.compactMap { $0["params"]["profile"].text }), ["work", "home"])
        XCTAssertTrue(released.allSatisfy { $0["params"]["viewer_id"].text == "old" })
        client.close()
    }

    func testALockOrUnlockDuringAStreamIsNoticed() async {
        var locked = true
        let record = BotConnection(id: UUID(), name: "Host", address: server, username: "u", password: "p")
        host.always("display.status", .init(result: screen(supported: false)))
        var options = ScreenSession.Options()
        options.pluginRecheck = .zero
        options.lockPoll = .milliseconds(5)
        options.holds = holds
        options.socketFactory = { [unowned self] upgrade in
            let socket = ScriptedRFBSocket()
            opened.add(socket, upgrade)
            return socket
        }
        let session = ScreenSession(profile: "work", title: "Work", server: server, client: BotClient(http: host.connection(record, rest: livePlugin({ [unowned self] route in
            route == "/status" ? .json(200, pluginStatus(["locked": .bool(locked)])) : nil
        }))), options: options)
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertTrue(session.isHostLocked)
        locked = false
        await waitUntil("the unlock is noticed") { !session.isHostLocked }
        session.leave()
    }

    func testRestartingForThePluginEndsLiveOnceTheRoutesAreMounted() async {
        var restarted = false
        let session = makeHostSession { [plugin, unowned self] request in
            switch request.url?.path {
            case "/api/plugins/hermex-push/restart"?:
                restarted = true
                return .json(202, .object(["ok": .bool(true)]))
            case "/api/plugins/hermex-push/capabilities"?:
                return .json(200, .object(["routes": .array([.string("POST /restart")])]))
            case "\(plugin)/capabilities"? where !restarted:
                return .json(404, .object(["detail": .string("No such API endpoint: /x")]))
            default:
                return livePlugin()(request)
            }
        }
        session.open()
        await reach(.pluginNeedsRestart(canRestart: true), on: session)
        session.restartForPlugin()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.leave()
    }

    func testAPluginActionThatFailsSaysSoAndKeepsTheOffer() async {
        let session = makeHostSession { [plugin] request in
            if request.url?.path == "/api/dashboard/agent-plugins/install" { return .json(500, .object([:])) }
            if request.url?.path == "\(plugin)/capabilities" { return .json(404, .object(["detail": .string("Plugin not found")])) }
            return nil
        }
        session.open()
        await reach(.pluginNotInstalled, on: session)
        session.installPlugin()
        await waitUntil("the failure's notice") { session.notice == .pluginActionFailed }
        await reach(.pluginNotInstalled, on: session)
        session.leave()
    }

    func testARefusedTakeOverLeavesNoHold() async {
        let session = makeHostSession(rest: livePlugin({ route in
            route == "/lease/acquire" ? .json(409, .object(["detail": .string("viewer_id was not minted"), "code": .string("viewer_mismatch")])) : nil
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await waitUntil("the failure's notice") { session.notice == .takeOverFailed }
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testThePluginsTimerEndingATakeoverSaysSo() async {
        let session = makeHostSession(rest: livePlugin())
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.takeOver()
        await reach(.mine, on: session)
        await socket(0).end(code: 4002)
        await reach(.bot, on: session)
        XCTAssertEqual(session.notice, .handedBackAutomatically)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testAStreamEndingOnAHostReadsItsStateAgain() async {
        var failing = false
        let session = makeHostSession(rest: livePlugin({ [unowned self] route in
            route == "/status" && failing ? .json(200, pluginStatus(["permissions": .object(["screen_recording": .bool(false)])])) : nil
        }))
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        failing = true
        await socket(0).end(code: 4001)
        await reach(.permissionsMissing(accessibility: false, screenRecording: true), on: session)
        session.leave()
    }

    func testAHostThatKeepsFailingToCaptureSaysSoInsteadOfRetryingForever() async {
        let session = makeHostSession(rest: livePlugin())
        session.open()
        await socket(0).end(code: 4001)
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        await socket(1).end(code: 4001)
        await socket(2).end(code: 4001)
        await socket(3).end(code: 4001)
        await reach(.driverProblem("This computer's driver couldn't capture the screen."), on: session)

        session.open()
        await socket(4).end(code: 4001)
        await socket(5).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        session.leave()
    }

    func testIdleAsksThenHandsBackAndInputPutsItOff() async {
        let idleClock = ScreenIdleClock(startingAt: clock)
        let session = await holding { options in
            options.idlePrompt = .seconds(10)
            options.idleLimit = .seconds(30)
            options.now = { idleClock.now }
            options.idleSleep = idleClock.sleep
        }
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        await waitUntil("idle timer waiting for prompt") { idleClock.waitingDuration == .seconds(10) }

        idleClock.advance(by: .seconds(10))
        await waitUntil("Still there?") { session.isAskingStillThere && idleClock.waitingDuration == .seconds(20) }

        session.noteActivity()
        XCTAssertFalse(session.isAskingStillThere)

        idleClock.advance(by: .seconds(20))
        await waitUntil("activity delayed hand-back") { session.isAskingStillThere && idleClock.waitingDuration == .seconds(10) }
        XCTAssertEqual(session.control, .mine)

        idleClock.advance(by: .seconds(10))
        await reach(.bot, on: session)
        XCTAssertEqual(session.notice, .handedBackAutomatically)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testAHandBackAtTheLimitThatFailsTriesAgain() async {
        let idleClock = ScreenIdleClock(startingAt: clock)
        let session = await holding { options in
            options.idlePrompt = .seconds(10)
            options.idleLimit = .seconds(30)
            options.idleRetry = .seconds(5)
            options.now = { idleClock.now }
            options.idleSleep = idleClock.sleep
        }
        host.next("display.lease.release", .init(error: 5300))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        await waitUntil("idle timer waiting") { idleClock.waitingDuration == .seconds(10) }

        idleClock.advance(by: .seconds(30))
        await waitUntil("idle retry waiting") { idleClock.waitingDuration == .seconds(5) }
        XCTAssertEqual(session.control, .mine)

        idleClock.advance(by: .seconds(5))
        await reach(.bot, on: session)
        XCTAssertEqual(session.notice, .handedBackAutomatically)
        XCTAssertGreaterThanOrEqual(requests("display.lease.release").count, 2)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testReturningPastTheLimitHandsBackInsteadOfTakingItBack() async {
        let session = await holding()
        session.suspend()
        let acquires = requests("display.lease.acquire").count
        clock.addTimeInterval(16 * 60)
        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "viewer-1"))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        session.open()
        await reach(.bot, on: session)
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        XCTAssertEqual(session.notice, .handedBackAutomatically)
        XCTAssertEqual(requests("display.lease.acquire").count, acquires)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testAReconnectAfterRecentInputKeepsControlPastTheOriginalDeadline() async {
        let session = await holding()
        clock.addTimeInterval(14 * 60)
        session.noteActivity()
        clock.addTimeInterval(14 * 60)
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "viewer-1"))
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-2")])))
        await socket(0).end(error: URLError(.networkConnectionLost))
        await socket(1).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertEqual(session.control, .mine)
        XCTAssertTrue(requests("display.lease.release").isEmpty)
        session.suspend()
    }

    func testSuspendingBeforeTheAcquireReplyStillResumesTheTakeover() async {
        standUp()
        host.withhold("display.lease.acquire")
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        let sent = expectation(description: "acquire sent")
        host.expect(sent, onNext: "display.lease.acquire")
        session.takeOver()
        await fulfillment(of: [sent], timeout: 5)
        session.suspend()
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["viewer-1"])

        host.allow("display.lease.acquire")
        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "viewer-1"))
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-2")])))
        session.open()
        await reach(.mine, on: session)
        XCTAssertNil(session.notice)
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["viewer-2"])
        session.suspend()
    }

    func testAnUnconfirmedHoldTheHostDoesntShowGoesQuietly() async {
        holds.save(ScreenHold(viewerIDs: ["never-landed"], isConfirmed: false, lastInput: clock, source: .botDesktop), server: server, profile: "work")
        standUp()
        let session = makeSession()
        session.open()
        await socket(0).serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.control, .bot)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        session.leave()
    }

    func testInputDuringAReconnectIsDroppedUntilTheNewStreamsHandshakeIsDone() async {
        let session = await holding()
        standUp(viewer: "viewer-2", lease: lease(holder: "human", viewer: "viewer-1"))
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-2")])))
        await socket(0).end(error: URLError(.networkConnectionLost))
        let stream = await socket(1)
        session.press(.escape)
        await stream.serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)
        XCTAssertFalse(stream.sentBytes.contains { $0.first == 4 })
        session.suspend()
    }

    private func reconcilingClient() async throws -> BotClient {
        let record = BotConnection(id: UUID(), name: "Host", address: server, username: "u", password: "p")
        let client = BotClient(http: host.connection(record))
        try await client.connect()
        return client
    }

    func testReconcileForgetsAHoldTheHostNoLongerShows() async throws {
        let client = try await reconcilingClient()
        holds.save(ScreenHold(viewerIDs: ["gone"], isConfirmed: true, lastInput: clock, source: .botDesktop), server: server, profile: "work")
        host.always("display.status", .init(result: screen()))
        await ScreenHolds.reconcile(server: server, client: client, store: holds, now: clock)
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        XCTAssertTrue(requests("display.lease.release").isEmpty)
        client.close()
    }

    func testReconcileHandsBackAHoldPastItsDeadline() async throws {
        let client = try await reconcilingClient()
        holds.save(ScreenHold(viewerIDs: ["old"], isConfirmed: true, lastInput: clock.addingTimeInterval(-16 * 60), source: .botDesktop),
                   server: server, profile: "work")
        host.always("display.status", .init(result: screen(lease: lease(holder: "human", viewer: "old"))))
        host.always("display.lease.release", .init(result: .object(["lease": lease()])))
        await ScreenHolds.reconcile(server: server, client: client, store: holds, now: clock)
        XCTAssertEqual(requests("display.lease.release").last?["params"]["viewer_id"].text, "old")
        XCTAssertNil(holds.hold(server: server, profile: "work"))
        client.close()
    }

    func testForgettingAnOldHoldLeavesANewerOne() {
        holds.save(ScreenHold(viewerIDs: ["new"], isConfirmed: true, lastInput: clock, source: .botDesktop), server: server, profile: "work")
        holds.forget(viewerIDs: ["old"], server: server, profile: "work")
        XCTAssertEqual(holds.hold(server: server, profile: "work")?.viewerIDs, ["new"])
    }

    func testAHoldNeverShowsUnderAnotherServer() {
        let other = URL(string: "https://other.example")!
        holds.save(ScreenHold(viewerIDs: ["mine"], isConfirmed: true, lastInput: Date(), source: .botDesktop), server: server, profile: "work")
        XCTAssertNil(holds.hold(server: other, profile: "work"))
        holds.removeAll(server: other)
        XCTAssertNotNil(holds.hold(server: server, profile: "work"))
    }

    func testInputOnlyGoesOutWhileHoldingAndModifiersWrapTheNextKey() async throws {
        standUp()
        host.always("display.lease.acquire", .init(result: .object(["lease": lease(holder: "human", viewer: "viewer-1")])))
        let session = makeSession()
        session.open()
        let stream = await socket(0)
        await stream.serve(ScriptedRFBSocket.oneFrame)
        await reach(.live, on: session)

        session.press(.escape)
        session.click(x: 1, y: 0, button: RFBMessage.Button.left)
        XCTAssertFalse(stream.sentBytes.contains { $0.first == 4 || $0.first == 5 }, "a watcher sends no input")

        session.takeOver()
        await reach(.mine, on: session)
        let typed = RFBMessage.key(.control, down: true) + RFBMessage.key(ScreenKey(keysym: 0x63), down: true)
            + RFBMessage.key(ScreenKey(keysym: 0x63), down: false) + RFBMessage.key(.control, down: false)
        let chorded = expectation(description: "the key goes out inside its modifier")
        stream.fulfill(chorded) { $0 == typed }
        session.toggleModifier(.control)
        session.press(ScreenKey(keysym: 0x63))
        await fulfillment(of: [chorded], timeout: 5)
        XCTAssertTrue(session.latchedModifiers.isEmpty)

        let accent = RFBMessage.key(ScreenKey(keysym: 0xE9), down: true) + RFBMessage.key(ScreenKey(keysym: 0xE9), down: false)
        let accented = expectation(description: "the typed letter goes out")
        stream.fulfill(accented) { $0 == accent }
        session.type("é")
        await fulfillment(of: [accented], timeout: 5)
        session.leave()
    }

    func testPointerMovesCoalesceButClicksKeepTheirPlace() {
        var queue = ScreenInputQueue()
        queue.movePointer(x: 1, y: 1, buttons: 0)
        queue.movePointer(x: 2, y: 2, buttons: 0)
        queue.append(RFBMessage.pointer(x: 2, y: 2, buttons: 1))
        queue.movePointer(x: 3, y: 3, buttons: 0)
        XCTAssertEqual(queue.drain(), RFBMessage.pointer(x: 2, y: 2, buttons: 0) + RFBMessage.pointer(x: 2, y: 2, buttons: 1)
            + RFBMessage.pointer(x: 3, y: 3, buttons: 0))
        XCTAssertTrue(queue.isEmpty)
    }

    func testTypedScalarsBecomeKeysyms() {
        XCTAssertEqual(ScreenKey(typing: "a"), ScreenKey(keysym: 0x61))
        XCTAssertEqual(ScreenKey(typing: "\u{E9}"), ScreenKey(keysym: 0xE9))
        XCTAssertEqual(ScreenKey(typing: "\u{20AC}"), ScreenKey(keysym: 0x0100_20AC))
        XCTAssertEqual(ScreenKey(typing: "\n"), .enter)
        XCTAssertNil(ScreenKey(typing: "\u{7}"))
    }

    func testAPicturePointMapsToAFramebufferPixelKeptOnThePicture() throws {
        let pixel = try XCTUnwrap(screenPixel(at: CGPoint(x: 195, y: 61), in: CGSize(width: 390, height: 244), width: 1440, height: 900))
        XCTAssertEqual(pixel.x, 720)
        XCTAssertEqual(pixel.y, 225)
        let edge = try XCTUnwrap(screenPixel(at: CGPoint(x: 500, y: -5), in: CGSize(width: 390, height: 244), width: 1440, height: 900))
        XCTAssertEqual(edge.x, 1439)
        XCTAssertEqual(edge.y, 0)
    }

    func testTheScreenShortcutStaysWithTheChatOnScreen() {
        let shortcut = ScreenShortcut()
        let (list, pushed) = (UUID(), UUID())
        let (listOpener, pushedOpener) = (BotScreenOpener(), BotScreenOpener())
        shortcut.offer(listOpener, from: list)
        shortcut.offer(pushedOpener, from: pushed)
        shortcut.withdraw(list)
        XCTAssertTrue(shortcut.opener === pushedOpener, "the chat that pushed gave up nothing it held")

        shortcut.offer(listOpener, from: list)
        shortcut.withdraw(pushed)
        XCTAssertTrue(shortcut.opener === listOpener, "back on the first chat before the pushed one left")

        shortcut.offer(nil, from: list)
        XCTAssertTrue(shortcut.hasChat, "a chat with no Screen to open still keeps the Bots home's out")
        XCTAssertNil(shortcut.opener)

        shortcut.withdraw(list)
        XCTAssertFalse(shortcut.hasChat)
    }
}

@MainActor @Observable private final class ScreenIdleClock {
    private(set) var now: Date
    private var parked: (id: Int, duration: Duration, continuation: CheckedContinuation<Void, Error>)?
    private var nextID = 0

    var waitingDuration: Duration? { parked?.duration }

    init(startingAt start: Date) {
        self.now = start
    }

    var sleep: @MainActor (Duration) async throws -> Void {
        { [self] duration in try await self.wait(duration) }
    }

    func advance(by duration: Duration) {
        let components = duration.components
        now.addTimeInterval(TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18)
        guard let waiter = parked else { return }
        parked = nil
        waiter.continuation.resume()
    }

    private func wait(_ duration: Duration) async throws {
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                parked = (id, duration, continuation)
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        guard let waiter = parked, waiter.id == id else { return }
        parked = nil
        waiter.continuation.resume(throwing: CancellationError())
    }
}

@MainActor @Observable private final class OpenedStreams {
    private(set) var sockets: [ScriptedRFBSocket] = []
    private(set) var upgrades: [URLRequest] = []

    func add(_ socket: ScriptedRFBSocket, _ upgrade: URLRequest) {
        upgrades.append(upgrade)
        sockets.append(socket)
    }
}

private actor ScriptedRFBSocketState {
    var frames: [Result<Data, Error>] = []
    var waiter: CheckedContinuation<Data, Error>?
    var closed = false

    func next() async throws -> Data {
        if !frames.isEmpty { return try frames.removeFirst().get() }
        if closed { throw URLError(.cancelled) }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func deliver(_ frame: Result<Data, Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: frame)
        } else {
            frames.append(frame)
        }
    }

    func close() {
        closed = true
        waiter?.resume(throwing: URLError(.cancelled))
        waiter = nil
    }
}

final class ScriptedRFBSocket: RFBSocket, @unchecked Sendable {
    private let state = ScriptedRFBSocketState()
    private let lock = NSLock()
    private var sent: [Data] = []
    private var sendWaiters: [(expectation: XCTestExpectation, matches: (Data) -> Bool)] = []
    var pingFailure: Error?

    var sentBytes: [Data] { lock.withLock { sent } }

    static let oneFrame: Data = {
        var bytes = Array("RFB 003.008\n".utf8) + [1, 1, 0, 0, 0, 0]
        bytes += [0, 2, 0, 1, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0, 0, 0, 0, 0]
        bytes += [0, 0, 0, 1, 0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 7, 0x80, 1, 2, 3]
        return Data(bytes)
    }()

    func serve(_ data: Data) async { await state.deliver(.success(data)) }
    func end(code: Int) async { await state.deliver(.failure(RFBStreamEnd.closed(code: code))) }
    func end(error: Error) async { await state.deliver(.failure(error)) }

    func receive() async throws -> Data { try await state.next() }
    func send(_ data: Data) async throws {
        lock.withLock {
            sent.append(data)
            sendWaiters.removeAll { waiter in
                guard waiter.matches(data) else { return false }
                waiter.expectation.fulfill()
                return true
            }
        }
    }

    func fulfill(_ expectation: XCTestExpectation, when matches: @escaping (Data) -> Bool) {
        lock.withLock { sendWaiters.append((expectation, matches)) }
    }
    func ping() async throws { if let pingFailure { throw pingFailure } }
    func close() { Task { await state.close() } }
}
