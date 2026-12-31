import CryptoKit
import Network
import XCTest
@testable import HermesMobile

@MainActor final class BotClientTests: XCTestCase {
    func testPasswordGateIdentityAndFreshTicketsUseTextRPCOnEverySocket() async throws {
        var tickets = 0
        let configuration = HermesHostFixture.configuration { request in
            switch request.url!.path {
            case "/api/status": return .json(200, .object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]), "version": .string("0.22.0")]))
            case "/api/auth/me": return .json(200, .object(["provider": .string("basic"), "future": .array([])]))
            case "/api/auth/ws-ticket":
                tickets += 1
                return .json(200, .object(["ticket": .string("ticket-\(tickets)")]))
            default: return nil
            }
        }
        var protocols: [String] = []
        var sockets: [BotScriptedSocket] = []
        let client = BotClient(connection: connection(), configuration: configuration) { upgrade in
            XCTAssertEqual(upgrade.url?.scheme, "wss")
            XCTAssertEqual(upgrade.url?.path, "/api/ws")
            XCTAssertNil(upgrade.url?.query)
            protocols.append(upgrade.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") ?? "")
            let socket = BotScriptedSocket()
            sockets.append(socket)
            return socket
        }
        for _ in 0..<2 {
            try await client.connect()
            XCTAssertEqual(client.serverVersion, "0.22.0")
            let roster = try await client.call(.profilesList(includeSessions: false))
            XCTAssertEqual(roster["profiles"].list, [])
            await XCTAssertThrowsErrorAsync(try await client.call(.sessionInterrupt(sessionID: "runtime")) { throw BotFailure.stale },
                                            BotFailure.stale, "A stale action must not dispatch")
            client.close()
        }
        XCTAssertEqual(tickets, 2)
        XCTAssertEqual(HermesHostFixture.requests.first { $0.url?.path == "/auth/password-login" }?.httpMethod, "POST")
        XCTAssertEqual(protocols, ["hermes-gateway-v1, hermes-gateway-ticket.ticket-1", "hermes-gateway-v1, hermes-gateway-ticket.ticket-2"])
        XCTAssertEqual(HermesHostFixture.count("/api/auth/me"), 1, "The second socket reuses the sign-in")
        XCTAssertEqual(sockets.map { $0.sentTextFrames }, [1, 1])
    }

    func testReconnectsReuseTheSignInAndRecoverAnExpiredSessionOnce() async throws {
        var tickets = 0
        var expireNextTicket = false
        let configuration = HermesHostFixture.configuration { request in
            switch request.url!.path {
            case "/api/auth/ws-ticket":
                if expireNextTicket { expireNextTicket = false; return .json(401, .object(["error": .string("session_expired")])) }
                tickets += 1
                return .json(200, .object(["ticket": .string("ticket-\(tickets)")]))
            default: return nil
            }
        }
        let client = BotClient(connection: connection(), configuration: configuration) { _ in BotScriptedSocket() }
        for _ in 0..<2 {
            try await client.connect()
            client.close()
        }
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 1, "A reconnect reuses the stored sign-in")
        expireNextTicket = true
        try await client.connect()
        client.close()
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 2, "An expired session signs in once more")
        XCTAssertEqual(tickets, 3)
    }

    func testAHostWithoutClientCapabilitiesStillConnects() async throws {
        let socket = BotScriptedSocket()
        socket.capabilitiesReply = { request in
            .object(["id": request["id"], "error": .object(["code": .number(-32601), "message": .string("unknown method")])])
        }
        let client = try await connected(socket)
        _ = try await client.call(.profilesList(includeSessions: false))
        XCTAssertEqual(socket.outbound.map { $0["method"].text }, ["client.capabilities", "profiles.list"])
    }

    func testGatewayPingKeepsAnIdleSocketAliveOnTheInjectedCadence() async throws {
        let socket = BotScriptedSocket()
        let pinged = expectation(description: "two keepalive pings")
        pinged.expectedFulfillmentCount = 2
        pinged.assertForOverFulfill = false
        socket.onPing = { pinged.fulfill() }
        let client = BotClient(connection: connection(), configuration: HermesHostFixture.configuration { _ in nil },
                               heartbeatInterval: .milliseconds(10)) { _ in socket }
        var disconnects = 0
        client.onDisconnect = { _ in disconnects += 1 }
        try await client.connect()
        defer { client.close() }
        await fulfillment(of: [pinged], timeout: 2)
        let pings = socket.outbound.filter { $0["method"].text == "gateway.ping" }
        XCTAssertEqual(socket.outbound.first?["method"].text, "client.capabilities")
        XCTAssertEqual(Array(pings.prefix(2).map { $0["id"] }), [.string("heartbeat-1"), .string("heartbeat-2")])
        XCTAssertTrue(pings.allSatisfy { $0["params"] == .object([:]) })
        _ = try await client.call(.profilesList(includeSessions: false))
        XCTAssertEqual(disconnects, 0)
    }

    func testConnectionRespondNamesTheSessionTheWayTheHostsReleaseTakesIt() async throws {
        let owner: BotJSON = .object(["type": .string("session"), "session_id": .string("runtime")])
        let releases: [(version: String?, key: String, session: BotJSON)] = [
            ("0.21.4", "session_id", .string("runtime")),
            ("0.21.4+canary.20260928T071354Z", "session_id", .string("runtime")),
            ("0.21.5", "owner", owner),
            ("0.22.0", "owner", owner),
            (nil, "owner", owner),
            ("0.21", "owner", owner),
            ("dev", "owner", owner)
        ]
        for release in releases {
            var status: [String: BotJSON] = ["auth_required": .bool(true), "auth_providers": .array([.string("basic")])]
            status["version"] = release.version.map(BotJSON.string)
            let socket = BotScriptedSocket()
            let client = try await connected(socket) { $0.url?.path == "/api/status" ? .json(200, .object(status)) : nil }
            _ = try await client.call(.connectionRespond(sessionID: "runtime", opID: "op-1", answer: .continueWithout))
            XCTAssertEqual(socket.sentRequests.last?["params"], .object([
                release.key: release.session, "op_id": .string("op-1"),
                "result": .object(["settled_by": .string("continue")])
            ]), "\(release.version ?? "missing")")
        }
    }

    func testCancellingACallKeepsTheConversationSocketAvailable() async throws {
        let socket = BotScriptedSocket()
        let client = try await connected(socket)

        let calls: [HermesCall] = [
            .botDeliveryList(profile: "default"),
            .subagentList(sessionID: "runtime"), .subagentTail(sessionID: "runtime", subagentID: "worker"), .sessionActiveList(),
            .subagentRoster(profile: "default"), .processList(sessionID: "runtime"), .sessionWorktrees(sessionID: "runtime"),
            .fileAttach(sessionID: "runtime", name: "a.txt", dataURL: "data:text/plain;base64,aGVsbG8=")
        ]
        for call in calls {
            let method = call.method
            let started = expectation(description: "\(method) dispatched")
            socket.withholdReply = { request in
                guard request["method"].text == method else { return false }
                started.fulfill()
                return true
            }
            let read = Task { try await client.call(call) }
            await fulfillment(of: [started], timeout: 2)

            read.cancel()
            do { _ = try await read.value; XCTFail("Cancelled \(method) succeeded") }
            catch { XCTAssertTrue(error is CancellationError) }

            socket.withholdReply = nil
            _ = try await client.call(.profilesList(includeSessions: false))
            XCTAssertEqual(socket.sentRequests.last?["method"].text, "profiles.list")
            XCTAssertEqual(socket.sentRequests.filter { $0["method"].text == method }.count, 1, "never resent")
        }
    }

    func testDelegatedReadTimeoutFailsOnlyTheOptionalRequest() async throws {
        let socket = BotScriptedSocket()
        socket.withholdReply = { ["subagent.list", "session.active_list", "subagent.roster", "process.list", "session.worktrees"].contains($0["method"].text) }
        let client = BotClient(connection: connection(), configuration: HermesHostFixture.configuration { _ in nil },
                               rpcDeadline: .milliseconds(50)) { _ in socket }
        var disconnects = 0
        client.onDisconnect = { _ in disconnects += 1 }
        try await client.connect()
        defer { client.close() }

        for call in [HermesCall.subagentList(sessionID: "runtime"), .sessionActiveList(), .subagentRoster(profile: "default"),
                     .processList(sessionID: "runtime"), .sessionWorktrees(sessionID: "runtime")] {
            await XCTAssertThrowsErrorAsync(try await client.call(call), BotFailure.transport, call.method)
        }

        socket.withholdReply = nil
        _ = try await client.call(.profilesList(includeSessions: false))
        XCTAssertEqual(disconnects, 0)
        XCTAssertEqual(socket.sentRequests.last?["method"].text, "profiles.list")
    }

    func testARefusedCallSendsNoFrameAndOnlyAValidNameIsDeleted() async throws {
        var deletes: [(String, String)] = []
        let socket = BotScriptedSocket()
        let client = try await connected(socket) { request in
            guard request.url!.path == "/api/profiles/home-hunter" else { return nil }
            deletes.append((request.httpMethod ?? "", request.url!.path))
            return deletes.count == 1 ? .json(200, .object(["ok": .bool(true), "path": .string("/p")])) : .json(400, .object(["detail": .string("no")]))
        }
        await XCTAssertThrowsErrorAsync(try await client.call(.sessionCreate(profile: "")), BotFailure.unsupported)
        XCTAssertEqual(socket.sentTextFrames, 0)

        try await client.deleteProfile("home-hunter")
        XCTAssertEqual(deletes.map(\.0), ["DELETE"]); XCTAssertEqual(deletes.first?.1, "/api/profiles/home-hunter")
        await XCTAssertThrowsErrorAsync(try await client.deleteProfile("home-hunter"), BotFailure.rejected(400))
        await XCTAssertThrowsErrorAsync(try await client.deleteProfile("../etc"), BotFailure.stale)
        XCTAssertEqual(deletes.count, 2, "an invalid name never reaches the wire")
    }

    func testEachPromptModeUsesItsMethodAndQueueFlag() throws {
        let calls = BotPromptMode.allCases.map { $0.call(runtime: "runtime", text: "one operation") }
        XCTAssertEqual(calls.map(\.method), ["prompt.submit", "session.steer", "prompt.submit", "session.redirect"])
        XCTAssertEqual(try calls.map { try $0.params()["queued"] }, [.bool(true), nil, .bool(true), nil])
    }

    func testAStatusWithoutTheSignInFlagFailsBeforeCredentialsOrSocket() async {
        await assertConnectFails(.unsupported) { _ in .json(200, .object(["version": .string("0.21.5")])) }
    }

    func testAHostReportingAnotherInstallIDIsRefusedBeforeThePasswordIsSent() async {
        let saved = String(repeating: "a", count: 32), other = String(repeating: "b", count: 32)
        var record = connection(); record.installID = saved
        await assertConnectFails(.differentHost, record: record) { _ in
            .json(200, .object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]), "install_id": .string(other)]))
        }
    }

    func testAMatchingOrMissingInstallIDConnectsAndReportsTheLiveOne() async throws {
        let known = String(repeating: "a", count: 32), fresh = String(repeating: "c", count: 32)
        for (stored, live) in [(known, known), (known, nil), (nil, fresh)] as [(String?, String?)] {
            var status: [String: BotJSON] = ["auth_required": .bool(true), "auth_providers": .array([.string("basic")])]
            if let live { status["install_id"] = .string(live) }
            var record = connection(); record.installID = stored
            let client = try await connected(BotScriptedSocket(), record: record) {
                $0.url?.path == "/api/status" ? .json(200, .object(status)) : nil
            }
            XCTAssertEqual(client.serverInstallID, live)
        }
    }

    func testAnAddressWhoseStatusIsRefusedOrMissingIsNotADashboard() async {
        for code in [401, 404] {
            await assertConnectFails(.notDashboard, "\(code)") { _ in .json(code, .object(["detail": .string("Not Found")])) }
        }
    }

    func testAStatusRefusedWithoutAJSONBodyIsBlocked() async {
        await assertConnectFails(.blocked) { _ in .body(401, Data("<html>Unauthorized</html>".utf8)) }
    }

    func testAHostWithOnlyBrowserSignInSaysSoBeforeThePasswordGoesOut() async {
        await assertConnectFails(.browserSignIn) { _ in
            .json(200, .object(["auth_required": .bool(true), "auth_providers": .array([.string("nous")])]))
        }
    }

    func testAGatewayUpgradeStatusNamesItsFailure() {
        XCTAssertNil(BotFailure(upgradeStatus: 101), "An accepted upgrade keeps the socket's own error")
        for status in [401, 403, 404] { XCTAssertEqual(BotFailure(upgradeStatus: status), .upgradeRefused(status)) }
        for status in [408, 429, 502, 503] { XCTAssertEqual(BotFailure(upgradeStatus: status), .rejected(status)) }
    }

    func testANativeSocketNamesARefusedUpgradeButNotALaterDrop() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let refusing = try await BotHandshakeListener { _ in "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        defer { refusing.cancel() }
        let refused = refusing.socketTask(on: session)
        do { _ = try await NativeBotSocket(task: refused, label: "refused").receive(); XCTFail("Expected a refused upgrade") }
        catch { XCTAssertEqual(error as? BotFailure, .upgradeRefused(403)) }

        let dropping = try await BotHandshakeListener { key in
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        }
        defer { dropping.cancel() }
        let dropped = dropping.socketTask(on: session)
        do { _ = try await NativeBotSocket(task: dropped, label: "dropped").receive(); XCTFail("Expected the dropped socket's error") }
        catch {
            XCTAssertEqual((dropped.response as? HTTPURLResponse)?.statusCode, 101)
            XCTAssertNil(error as? BotFailure, "A drop after the upgrade must reach the transport retry unwrapped")
        }
    }

    func testAPingAnsweredTwiceKeepsTheFirstAnswer() async throws {
        try await firstPingAnswer { answer in
            answer(nil)
            answer(URLError(.networkConnectionLost))
        }
        do {
            try await firstPingAnswer { answer in
                answer(URLError(.networkConnectionLost))
                answer(nil)
            }
            XCTFail("Expected the dropped socket's error")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
    }

    func testAHostSocketRefusesARedirect() async throws {
        let other = try await BotHandshakeListener { _ in "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        defer { other.cancel() }
        let otherPort = other.port
        let host = try await BotHandshakeListener { _ in
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(otherPort)/api/ws\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        defer { host.cancel() }
        let http = HermesConnection(connection: connection())
        let task = http.socketTask(with: URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(host.port)/api/ws"))))
        defer { task.cancel() }
        task.resume()
        do { _ = try await task.receive(); XCTFail("Expected a refused redirect") }
        catch { XCTAssertEqual((task.response as? HTTPURLResponse)?.statusCode, 307) }
    }

    func testExpiredIdentityStopsBeforeTicket() async {
        await assertConnectFails(.rejected(401), stoppingAfter: ["/api/status", "/auth/password-login", "/api/auth/me"]) {
            $0.url?.path == "/api/auth/me" ? .json(401, .object([:])) : nil
        }
    }

    func testArtifactDownloadUsesBotHTTPBoundaryAndRejectsWrongOrClosedConnection() async throws {
        let value = BotJSON.object(["artifact": .string("fixture")])
        let record = connection()
        let client = try await connected(BotScriptedSocket(), record: record) {
            $0.url?.path == "/api/fs/download" ? .json(200, value) : nil
        }
        let context = BotArtifactContext(connectionID: record.id, profile: "same-profile", sessionID: "tip", generation: 1)
        let data = try await client.artifactData(path: "report.json", context: context, limit: BotArtifactBuffer.maximumBytes)
        XCTAssertEqual(try JSONDecoder().decode(BotJSON.self, from: data), value)
        let download = HermesHostFixture.requests.last?.url
        XCTAssertEqual(download?.host, record.address.host)
        XCTAssertEqual(download?.path, "/api/fs/download")
        let wrong = BotArtifactContext(connectionID: UUID(), profile: "same-profile", sessionID: "tip", generation: 1)
        await XCTAssertThrowsErrorAsync(try await client.artifactData(path: "report.json", context: wrong, limit: BotArtifactBuffer.maximumBytes),
                                        BotFailure.stale, "Wrong connection")
        client.close()
        await XCTAssertThrowsErrorAsync(try await client.artifactData(path: "report.json", context: context, limit: BotArtifactBuffer.maximumBytes),
                                        BotFailure.stale, "Closed connection")
    }

    func testRoomParticipantValidationRejectsOversizedTextAndIncompleteApprovalTuples() throws {
        func send(_ text: String) -> HermesCall { .groupsSend(roomID: "room", eventID: "event", text: text, threadID: "thread") }
        let largest = String(repeating: "é", count: 32768)
        XCTAssertEqual(try send(largest).params()["payload"], .object(["text": .string(largest), "thread_id": .string("thread")]))
        for text in [" \n", String(repeating: "é", count: 32769)] {
            XCTAssertThrowsError(try send(text).params())
        }
        func approve(generation: Int = 1, choice: BotApprovalRequest.Choice = .once, ids: [String] = ["member", "task", "request"]) -> HermesCall {
            .groupsApprove(roomID: "room", memberID: ids[0], taskID: ids[1], executionGeneration: generation, requestID: ids[2], choice: choice)
        }
        XCTAssertEqual(try approve(choice: .deny).params()["choice"], .string("deny"))
        for generation in [0, -1] { XCTAssertThrowsError(try approve(generation: generation).params()) }
        for choice: BotApprovalRequest.Choice in [.session, .always] { XCTAssertThrowsError(try approve(choice: choice).params()) }
        for ids in [["", "task", "request"], ["member", "", "request"], ["member", "task", ""]] {
            XCTAssertThrowsError(try approve(ids: ids).params(), "\(ids)")
        }
        XCTAssertThrowsError(try HermesCall.groupsStop(roomID: "room", cancelID: "").params())
    }

    private func connected(_ socket: BotScriptedSocket, record: BotConnection? = nil,
                           _ answer: @escaping (URLRequest) -> HermesHostFixture.Reply? = { _ in nil }) async throws -> BotClient {
        let client = BotClient(connection: record ?? connection(), configuration: HermesHostFixture.configuration(answer)) { _ in socket }
        try await client.connect()
        addTeardownBlock { @MainActor in client.close() }
        return client
    }

    private func assertConnectFails(_ failure: BotFailure, record: BotConnection? = nil, stoppingAfter paths: [String] = ["/api/status"],
                                    _ message: String = "", _ answer: @escaping (URLRequest) -> HermesHostFixture.Reply?) async {
        HermesHostFixture.reset()
        let client = BotClient(connection: record ?? connection(), configuration: HermesHostFixture.configuration(answer)) { _ in
            XCTFail("Must not open a socket")
            return BotScriptedSocket()
        }
        await XCTAssertThrowsErrorAsync(try await client.connect(), failure, message)
        XCTAssertEqual(HermesHostFixture.requests.map { $0.url?.path }, paths, message)
        client.close()
    }

    private func connection() -> BotConnection {
        BotConnection(id: UUID(), name: "Fixture", address: URL(string: "https://hermes.example")!, username: "user", password: "fixture")
    }
}

final class BotScriptedSocket: BotSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [URLSessionWebSocketTask.Message]
    init(ready: String? = #"{"replay_epoch":"epoch"}"#) {
        frames = ready.map { [.string(#"{"method":"event","params":{"type":"gateway.ready","payload":\#($0)}}"#)] } ?? []
    }
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var closed = false
    var reply: ((BotJSON) -> BotJSON)?
    var withholdReply: ((BotJSON) -> Bool)?
    var capabilitiesReply: ((BotJSON) -> BotJSON)?
    var onPing: (() -> Void)?
    var sendFailure: Error?
    var holdsSend: ((BotJSON) -> Bool)?
    private var heldSends: [CheckedContinuation<Void, Error>] = []
    var receiveFailure: Error?
    private(set) var sentTextFrames = 0
    private(set) var sentRequests: [BotJSON] = []
    private(set) var outbound: [BotJSON] = []
    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed { lock.unlock(); continuation.resume(throwing: BotFailure.transport) }
            else if let failure = receiveFailure { receiveFailure = nil; lock.unlock(); continuation.resume(throwing: failure) }
            else if !frames.isEmpty { let frame = frames.removeFirst(); lock.unlock(); continuation.resume(returning: frame) }
            else { waiter = continuation; lock.unlock() }
        }
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard case .string(let text) = message else { XCTFail("JSON-RPC must use text frames"); throw BotFailure.unsupported }
        let request = try JSONDecoder().decode(BotJSON.self, from: Data(text.utf8))
        logOutbound(request)
        if let sendFailure { throw sendFailure }
        if holdsSend?(request) == true {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if closed { lock.unlock(); continuation.resume(throwing: BotFailure.transport) }
                else { heldSends.append(continuation); lock.unlock() }
            }
        }
        switch request["method"].text {
        case "client.capabilities":
            let response = capabilitiesReply?(request)
                ?? .object(["id": request["id"], "result": .object(["server_requests": .array([.string("clarify")])])])
            enqueue(.string(String(decoding: try JSONEncoder().encode(response), as: UTF8.self)), counted: false)
            return
        case "gateway.ping":
            onPing?()
            let pong = BotJSON.object(["jsonrpc": .string("2.0"), "id": request["id"], "result": .object(["ok": .bool(true)])])
            enqueue(.string(String(decoding: try JSONEncoder().encode(pong), as: UTF8.self)), counted: false)
            return
        default: break
        }
        record(request)
        if withholdReply?(request) == true { return }
        let response = reply?(request) ?? BotJSON.object(["id": request["id"], "result": .object(["profiles": .array([])])])
        let frame = URLSessionWebSocketTask.Message.string(String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
        enqueue(frame)
    }
    private func logOutbound(_ request: BotJSON) {
        lock.lock(); outbound.append(request); lock.unlock()
    }
    private func record(_ request: BotJSON) {
        lock.lock(); sentRequests.append(request); lock.unlock()
    }

    func enqueue(_ frame: URLSessionWebSocketTask.Message, counted: Bool = true) {
        lock.lock(); if counted { sentTextFrames += 1 }
        let waiting = waiter; waiter = nil
        if waiting == nil { frames.append(frame) }
        lock.unlock()
        waiting?.resume(returning: frame)
    }
    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }
    func cancel() {
        lock.lock(); closed = true
        let waiting = waiter; waiter = nil
        let sends = heldSends; heldSends = []
        lock.unlock()
        waiting?.resume(throwing: BotFailure.transport)
        for send in sends { send.resume(throwing: BotFailure.transport) }
    }
}

final class BotHandshakeListener: @unchecked Sendable {
    private let listener: NWListener
    let port: UInt16

    init(reply: @escaping @Sendable (String) -> String) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            BotHandshakeListener.readRequest(on: connection, received: Data()) { request in
                let key = request.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("sec-websocket-key:") }
                    .map { $0.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces) } ?? ""
                connection.send(content: Data(reply(key).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        self.listener = listener
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    listener?.stateUpdateHandler = nil
                    continuation.resume(returning: listener?.port?.rawValue ?? 0)
                case .failed(let error):
                    listener?.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    func socketTask(on session: URLSession) -> URLSessionWebSocketTask {
        let task = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/api/ws")!)
        task.resume()
        return task
    }

    func cancel() { listener.cancel() }

    private static func readRequest(on connection: NWConnection, received: Data, then answer: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            let request = received + (data ?? Data())
            let text = String(decoding: request, as: UTF8.self)
            if text.contains("\r\n\r\n") || isComplete || error != nil { answer(text) }
            else { readRequest(on: connection, received: request, then: answer) }
        }
    }
}
