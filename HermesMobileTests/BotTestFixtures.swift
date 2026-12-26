import XCTest
import Observation
import SwiftUI
@testable import HermesMobile

final class BotSocketHost: @unchecked Sendable {
    struct Reply {
        var result: BotJSON = .object([:])
        var error: Int?
        var message = "refused"
        var data: BotJSON = .null
        var before: [BotJSON] = []
    }

    private let lock = NSLock()
    private var standing: [String: Reply] = [
        "session.list": Reply(result: .object(["sessions": .array([.object(["id": .string("root"), "resolved_id": .string("tip")])])])),
        "subagent.list": Reply(result: .object(["subagents": .array([]), "delegations": .array([])]))
    ]
    private struct HeldReply {
        weak var socket: BotScriptedSocket?
        let message: URLSessionWebSocketTask.Message
    }

    private var queued: [String: [Reply]] = [:]
    private var withheld: Set<String> = []
    private var heldReplies: [String: [HeldReply]] = [:]
    private var stalledOpen: XCTestExpectation?
    private var log: [BotJSON] = []
    private var waiters: [(method: String, expectation: XCTestExpectation)] = []

    var requests: [BotJSON] { lock.withLock { log } }

    func always(_ method: String, _ reply: Reply) { lock.withLock { standing[method] = reply } }
    func next(_ method: String, _ reply: Reply) { lock.withLock { queued[method, default: []].append(reply) } }
    func withhold(_ method: String) { lock.withLock { _ = withheld.insert(method) } }
    func allow(_ method: String) { lock.withLock { _ = withheld.remove(method) } }
    func releaseWithheld(_ method: String) {
        let pending = lock.withLock { heldReplies.removeValue(forKey: method) ?? [] }
        for item in pending { item.socket?.enqueue(item.message) }
    }
    func stallReady(_ opened: XCTestExpectation) { lock.withLock { stalledOpen = opened } }
    func expect(_ expectation: XCTestExpectation, onNext method: String) {
        lock.withLock { waiters.append((method, expectation)) }
    }

    func transcriptReads(since index: Int) -> [Bool] {
        requests.dropFirst(index).filter { $0["method"].text == "session.resume" }
            .map { $0["params"]["omit_messages"].flag != true }
    }

    @MainActor func connection(_ record: BotConnection, rpcDeadline: Duration = .seconds(30),
                               callDeadline: ((HermesCall) -> Duration?)? = nil, canonical: Bool = false,
                               rest: @escaping (URLRequest) -> HermesHostFixture.Reply? = { _ in nil }) -> HermesConnection {
        let ready = canonical ? #"{"replay_epoch":"socket-epoch","session_authority":true}"# : #"{"replay_epoch":"epoch"}"#
        return HermesConnection(connection: record, configuration: HermesHostFixture.configuration(rest),
                         gateway: .init(rpcDeadline: rpcDeadline, callDeadline: callDeadline, socketFactory: { [self] _ in
                             let stalled = lock.withLock { defer { stalledOpen = nil }; return stalledOpen }
                             stalled?.fulfill()
                             let socket = BotScriptedSocket(ready: stalled == nil ? ready : nil)
                             socket.reply = { [weak socket, self] request in answer(request, on: socket) }
                             socket.withholdReply = { [weak socket, self] request in
                                 let method = request["method"].text ?? ""
                                 guard lock.withLock({ withheld.contains(method) }) else { return false }
                                 _ = answer(request, on: nil, holdFor: socket)
                                 return true
                             }
                             return socket
                         }))
    }

    private func answer(_ request: BotJSON, on socket: BotScriptedSocket?, holdFor withheldSocket: BotScriptedSocket? = nil) -> BotJSON {
        let method = request["method"].text ?? ""
        let (reply, fulfilled): (Reply?, [XCTestExpectation]) = lock.withLock {
            log.append(request)
            let fulfilled = waiters.filter { $0.method == method }.map(\.expectation)
            waiters.removeAll { $0.method == method }
            if var replies = queued[method], !replies.isEmpty {
                let reply = replies.removeFirst()
                queued[method] = replies
                return (reply, fulfilled)
            }
            return (standing[method], fulfilled)
        }
        let response: BotJSON
        if let code = reply?.error {
            response = .object(["id": request["id"], "error": .object(["code": .number(Double(code)), "message": .string(reply?.message ?? "refused"),
                                                                       "data": reply?.data ?? .null])])
        } else if let reply {
            response = .object(["id": request["id"], "result": reply.result])
        } else if method == "session.resume" {
            let omitted = request["params"]["omit_messages"].flag == true
            response = .object(["id": request["id"], "result": .object([
                "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(true),
                "messages": .array(omitted ? [] : [.object(["role": .string("assistant"), "text": .string("saved")])]),
                "messages_omitted": .bool(omitted), "info": .object(["profile_name": .string("inbox-triage")])
            ])])
        } else {
            response = .object(["id": request["id"], "error": .object(["code": .number(-32601), "message": .string("unknown method")])])
        }
        if let withheldSocket {
            let encoded = URLSessionWebSocketTask.Message.string(
                String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
            )
            lock.withLock { heldReplies[method, default: []].append(HeldReply(socket: withheldSocket, message: encoded)) }
        }
        fulfilled.forEach { $0.fulfill() }
        for frame in reply?.before ?? [] {
            socket?.enqueue(Self.message(["method": .string("event"), "params": frame]))
        }
        return response
    }

    private static func message(_ fields: [String: BotJSON]) -> URLSessionWebSocketTask.Message {
        .string(String(decoding: (try? JSONEncoder().encode(BotJSON.object(fields))) ?? Data(), as: UTF8.self))
    }
}

extension XCTestCase {
    @MainActor func settle(_ window: UIWindow, passes: Int = 3) async {
        for _ in 0..<passes {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            window.layoutIfNeeded()
        }
    }

    @MainActor static func warmUpSoftwareKeyboard() {
        guard !softwareKeyboardIsWarm,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        softwareKeyboardIsWarm = true
        let window = UIWindow(windowScene: scene)
        let field = UITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        window.addSubview(field)
        window.makeKeyAndVisible()
        let shown = XCTNSNotificationExpectation(name: UIResponder.keyboardWillShowNotification)
        field.becomeFirstResponder()
        _ = XCTWaiter().wait(for: [shown], timeout: 60)
        field.resignFirstResponder()
        window.isHidden = true
    }

    @MainActor private static var softwareKeyboardIsWarm = false

    @MainActor func host(_ content: some View, phase driver: ScenePhaseDriver) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: ScenePhased(driver: driver, content: content))
        window.makeKeyAndVisible()
        return window
    }
}

@MainActor @Observable final class ScenePhaseDriver {
    var phase: ScenePhase
    init(_ phase: ScenePhase) { self.phase = phase }
}

private struct ScenePhased<Content: View>: View {
    let driver: ScenePhaseDriver
    let content: Content
    var body: some View { content.environment(\.scenePhase, driver.phase) }
}

func account(_ server: URL, _ kind: ServerKind, named name: String = "", version: String? = nil, moved sources: [URL] = []) -> ServerAccount {
    ServerAccount(id: server.absoluteString, urlString: server.absoluteString, displayName: name, initials: "",
                  headerLogoColorHex: HeaderLogoColor.defaultHex, createdAt: Date(timeIntervalSince1970: 0),
                  updatedAt: Date(timeIntervalSince1970: 0), kind: kind, serverVersion: version,
                  movedWebuiServers: sources.map {
                      MovedWebuiServer(sourceServerID: $0.absoluteString,
                                       profiles: [MovedWebuiProfile(source: "default", destination: .hermes(profile: "work"))])
                  })
}

actor BotMemoryDrafts: ChatDraftPersisting {
    var values: [ChatDraftKey: ChatDraft] = [:]
    func seed(_ drafts: [ChatDraftKey: ChatDraft]) { values = drafts }
    func load() -> [ChatDraftKey: ChatDraft] { values }
    func write(_ drafts: [ChatDraftKey: ChatDraft]) { values = drafts }
}

@MainActor class BotTestWire: BotTransport {
    var replayEpoch: String? = "epoch"
    var speaksCanonicalProtocol = false
    var serverVersion: String?
    var serverInstallID: String?
    var unavailableMethods: Set<String> = []
    var lastAttempt: HermesAttemptRecord?
    var attachedRuntimes: Set<String> = []
    var onEvent: ((BotJSON) -> Void)?
    var onDisconnect: ((Error) -> Void)?
    var onSpeechInvalidated: (() -> Void)?
    var beforeDispatch: ((String) -> Void)?
    var onCall: ((String) -> Void)?
    var calls: [(method: String, params: [String: BotJSON])] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    var methods: [String] { calls.map(\.method) }

    func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON { throw BotFailure.unsupported }

    func admit(_ call: HermesCall, _ validateDispatch: (() throws -> Void)?) throws -> [String: BotJSON] {
        let params = try call.params()
        beforeDispatch?(call.method)
        try validateDispatch?()
        calls.append((call.method, params))
        onCall?(call.method)
        return params
    }

    func call(_ call: HermesCall, validateDispatch: (() throws -> Void)?) async throws -> BotJSON {
        try await reply(call.method, admit(call, validateDispatch))
    }

    func hold(reached: () -> Void = {}) async {
        await withCheckedContinuation { held.append($0); reached() }
    }

    func release() {
        let waiting = held; held = []
        for continuation in waiting { continuation.resume() }
    }

    func emit(_ type: String, profiles: [String]? = nil) {
        let payload = profiles.map { ["profiles": BotJSON.array($0.map(BotJSON.string))] } ?? [:]
        onEvent?(.object(["type": .string(type), "session_id": .string(""), "payload": .object(payload)]))
    }

    func connect() async throws {}
    func close() {}
    func release(profile: String, sessionID: String) {}
    func keepPlatformNote(profile: String) async {}
    func respond(toRequest id: String, result: BotJSON, validateDispatch: (() throws -> Void)?) async throws { throw BotFailure.unsupported }
    func uploadImage(data: Data, filename: String, context: BotArtifactContext) async throws -> BotUploadedImage { throw BotFailure.unsupported }
    func artifactData(path: String, context: BotArtifactContext, limit: Int?) async throws -> Data { throw BotArtifactFailure.unavailable }
    func mediaFile(path: String, context: BotArtifactContext,
                   validate: @escaping @MainActor @Sendable () throws -> Void) throws -> HermesMediaFile { throw BotArtifactFailure.unavailable }
    func deleteProfile(_ name: String) async throws { throw BotFailure.unsupported }
    func currentProfile() async throws -> String { throw BotFailure.unsupported }
    func sessionTimeline(_ key: String, profile: String, after: Int) async throws -> HermesPromptTimelinePage { throw BotFailure.unsupported }
    func promptWindow(_ key: String, profile: String, start: HermesPromptWindow.Start) async throws -> HermesPromptWindow { throw BotFailure.unsupported }
    func sessionMessages(_ key: String, profile: String, offset: Int?, limit: Int) async throws -> [BotJSON]? { throw BotFailure.unsupported }
    func speechSocket(profile: String) async throws -> any BotSocket { throw BotFailure.unsupported }
    func sessionPage(profile: String, offset: Int, limit: Int, archived: Bool, scheduled: Bool) async throws -> HermesSessionPage { throw BotFailure.unsupported }
    func archivedSessionCount(profile: String) async throws -> Int { throw BotFailure.unsupported }
    func sessionScanPage(profile: String, offset: Int) async throws -> HermesScanPage { throw BotFailure.unsupported }
    func updateSession(_ change: HermesSessionChange, key: String, profile: String) async throws -> String? { throw BotFailure.unsupported }
    func exportSession(key: String, profile: String) async throws -> Data { throw BotFailure.unsupported }
    func sessionRow(key: String, profile: String) async throws -> BotJSON? { throw BotFailure.unsupported }
    func importSessions(body: Data) async throws -> BotJSON { throw BotFailure.unsupported }
    func searchSessions(query: String, profile: String, limit: Int, scheduled: Bool) async throws -> [HermesSessionSearchResult] { throw BotFailure.unsupported }
}

@MainActor final class BotFixtureWire: BotTestWire {
    var root = "root"
    var tip = "tip"
    var runtimeID = "runtime"
    var running = false
    var inflight = BotJSON.null
    var turnStartedAt: Double?
    var queued = BotJSON.null
    var attention = false
    var pendingApproval: BotJSON?
    var openClarify = BotJSON.null
    var openRequests = BotJSON.null
    var pendingConnection = BotJSON.null
    var connectionRespond: (([String: BotJSON]) throws -> BotJSON)?
    var answerRequest: ((String, [String: BotJSON]) throws -> BotJSON)?
    var approvalResolved = 1
    var answerStatus = "ok"
    var respondFailure: BotFailure?
    var todoState = BotJSON.null
    var history: [BotJSON] = [.object(["role": .string("assistant"), "text": .string("saved")])]
    var replay = BotFixtureWire.replay()
    var settingsCall: ((String, [String: BotJSON]) -> BotJSON)?
    var lookupFailure: BotFailure?
    var submitFailure: BotFailure?
    var catalog: BotJSON?
    var catalogQueue: [BotJSON] = []
    var catalogFailure: BotFailure?
    var dispatch: BotJSON?
    var dispatchFailure: BotFailure?
    var promptReply: BotJSON?
    var stopFailure: BotFailure?
    var beforeSubmit: (() async -> Void)?
    var beforeResume: (() async -> Void)?
    var transformResume: ((BotJSON) -> BotJSON)?
    var attachFile: (([String: BotJSON]) async throws -> BotJSON)?
    var imageUpload: ((Data, String, BotArtifactContext) async throws -> BotUploadedImage)?
    override func uploadImage(data: Data, filename: String, context: BotArtifactContext) async throws -> BotUploadedImage {
        guard let imageUpload else { throw BotFailure.unsupported }
        return try await imageUpload(data, filename, context)
    }
    var downloadArtifact: ((String, BotArtifactContext) async throws -> Data)?
    override func artifactData(path: String, context: BotArtifactContext, limit: Int?) async throws -> Data {
        guard let downloadArtifact else { throw BotArtifactFailure.unavailable }
        return try await downloadArtifact(path, context)
    }
    var platformNotes: [String] = []
    override func keepPlatformNote(profile: String) async { platformNotes.append("\(profile) after \(calls.count) calls") }
    var connectCount = 0
    var onConnect: (() -> Void)?
    override func connect() async throws { connectCount += 1; onConnect?() }
    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        switch method {
        case "file.attach":
            guard let attachFile else { throw BotFailure.unsupported }
            return try await attachFile(params)
        case "session.list":
            if let lookupFailure {
                if lookupFailure == .missingChat { return .object(["sessions": .array([])]) }
                throw lookupFailure
            }
            return .object(["sessions": .array([.object(["id": .string(root), "resolved_id": .string(tip)])])])
        case "session.resume":
            await beforeResume?()
            let snapshot = BotJSON.object([
                "session_id": .string(runtimeID), "session_key": .string(tip), "running": .bool(running),
                "messages": .array(history), "inflight": inflight, "queued": queued,
                "turn_started_at": turnStartedAt.map(BotJSON.number) ?? .null,
                "pending_approval": pendingApproval ?? (attention ? BotFixtureWire.approval() : .null),
                "open_requests": openRequestsWithClarify,
                "pending_connection": pendingConnection,
                "todo_state": todoState,
                "info": .object(["profile_name": .string("inbox-triage")])
            ])
            return transformResume?(snapshot) ?? snapshot
        case "request.answer", "clarify.lock":
            if let respondFailure { throw respondFailure }
            if let answerRequest { return try answerRequest(method, params) }
            if answerStatus == "ok" { openRequests = .array([]); openClarify = .null }
            return .object(["status": .string(answerStatus), "remaining": .array([])])
        case "connection.respond":
            if let respondFailure { throw respondFailure }
            if let connectionRespond { return try connectionRespond(params) }
            return .object(["status": .string("ok"), "settled": .bool(false)])
        case "approval.respond":
            if let respondFailure { throw respondFailure }
            if approvalResolved > 0 { attention = false; pendingApproval = nil }
            return .object(["resolved": .number(Double(approvalResolved))])
        case "session.events.since": return replay
        case "subagent.list": return .object(["subagents": .array([]), "delegations": .array([])])
        case "commands.catalog":
            if let catalogFailure { throw catalogFailure }
            if !catalogQueue.isEmpty { return catalogQueue.removeFirst() }
            guard let catalog else { throw BotFailure.unsupported }
            return catalog
        case "command.dispatch":
            if let dispatchFailure { throw dispatchFailure }
            guard let dispatch else { throw BotFailure.unsupported }
            return dispatch
        case "prompt.submit", "session.steer", "session.redirect":
            await beforeSubmit?()
            if let submitFailure { throw submitFailure }
            running = true
            return promptReply ?? .object(["status": .string(method == "prompt.submit" ? "streaming" : "queued")])
        case "session.interrupt":
            if let stopFailure { throw stopFailure }
            return .object(["interrupted": .bool(true)])
        default:
            if let settingsCall { return settingsCall(method, params) }
            throw BotFailure.unsupported
        }
    }
    private var openRequestsWithClarify: BotJSON {
        guard var params = openClarify.fields else { return openRequests }
        let id = params.removeValue(forKey: "request_id") ?? .string("clr")
        params["session_id"] = .string(runtimeID)
        let frame = BotJSON.object(["id": id, "method": .string("clarify"), "params": .object(params)])
        return .array((openRequests.list ?? []) + [frame])
    }

    static func approval(id: String = "req-1", command: String = "rm -rf build",
                         choices: [String] = ["once", "session", "always", "deny"]) -> BotJSON {
        .object([
            "request_id": .string(id), "command": .string(command),
            "description": .string("recursive delete"), "pattern_key": .string("rm"),
            "choices": .array(choices.map(BotJSON.string))
        ])
    }

    static func clarify(id: String = "clr-1", question: String = "Which mailbox first?",
                        choices: [String] = ["Primary (Recommended)", "Follow-ups"],
                        multiSelect: Bool = false) -> BotJSON {
        .object([
            "request_id": .string(id), "question": .string(question),
            "choices": .array(choices.map(BotJSON.string)), "multi_select": .bool(multiSelect)
        ])
    }

    static func replay(latest: Int = 0, truncated: Bool = false, epoch: String = "epoch", events: [BotJSON] = []) -> BotJSON {
        .object(["latest_seq": .number(Double(latest)), "truncated": .bool(truncated), "epoch": .string(epoch), "events": .array(events)])
    }
}

@MainActor protocol HermesChatHarness {
    var host: BotSocketHost { get }
    var client: BotClient { get }
}

extension HermesChatHarness {
    func receive(_ frame: BotJSON) { client.onEvent?(frame["method"].text == "event" ? frame["params"] : frame) }

    func writes(_ method: String) -> [[String: BotJSON]] {
        host.requests.filter { $0["method"].text == method }.compactMap { $0["params"].fields }
    }
}

extension BotSocketHost {
    @MainActor func answerIdleChat(canonical: Bool = false, profile: String = "default", info: [String: BotJSON] = [:]) {
        let info = BotJSON.object(info.merging(["profile_name": .string(profile)]) { $1 })
        always("session.resume", .init(result: canonical ? .object([
            "session_id": .string("tip"), "stored_session_id": .string("tip"), "replay_epoch": .string("epoch"),
            "subscription_id": .string("sub-1"), "revision": .number(2), "execution_generation": .number(1),
            "running": .bool(false), "messages": .array([]), "pending": .array([]), "prompts": .array([]), "info": info
        ]) : .object([
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
            "messages": .array([]), "info": info
        ])))
        always("session.events.since", .init(result: BotFixtureWire.replay(latest: 0)))
    }
}

@MainActor class HermesChatTestCase: XCTestCase {
    override func tearDown() {
        HermesHostFixture.reset()
        super.tearDown()
    }

    let server = URL(string: "https://hermes.example")!
    let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "http://hermes.local:9120")!,
                                   username: "user", password: "fixture")

    func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:], runtime: String = "runtime",
               admission: String? = nil) -> BotJSON {
        var frame: [String: BotJSON] = ["session_id": .string(runtime), "seq": .number(Double(seq)), "type": .string(type),
                                        "payload": .object(payload)]
        frame["admission_id"] = admission.map { .string($0) }
        return .object(frame)
    }

    func conversation(_ client: BotClient, target: ConversationTarget = .session(profile: "default", key: "tip")) -> HermesConversation {
        HermesConversation(server: server, connection: connection, target: target, wire: client)
    }

    func open(_ engine: HermesConversation, drafts: ChatDraftStore? = nil, connects: Bool = true) async -> (HermesChatTurnCoordinator, ChatViewModel) {
        let turn = HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true })
        return (turn, await open(turn, drafts: drafts, connects: connects))
    }

    func open(_ turn: HermesChatTurnCoordinator, copies: any ChatDraftAttachmentStoring = ChatDraftAttachmentStore.shared,
              drafts: ChatDraftStore? = nil, connects: Bool = true) async -> ChatViewModel {
        let model = ChatViewModel(
            session: SessionSummary(profile: turn.engine.target.profile), server: server, streamingScrollCoalescingDelayNanoseconds: 0,
            draftAttachmentStore: copies,
            draftStore: drafts ?? ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60)), backend: .hermes(turn)
        )
        await model.loadMessages()
        XCTAssertEqual(turn.engine.connectionState == .connected, connects)
        return model
    }
}

func recording(_ name: String) throws -> BotJSON {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/HermesAgent/\(name).json")
    guard let data = try? Data(contentsOf: file) else { throw XCTSkip("The source tree is not present (physical device or remote runner).") }
    return try JSONDecoder().decode(BotJSON.self, from: data)
}
