import Foundation
import Observation
@testable import HermesMobile

@MainActor @Observable
final class ScriptedSSEStreamingClient: SSEStreamingClient {
    struct ScriptedEvent {
        let event: SSEEvent
        let lastEventID: String?

        init(_ event: SSEEvent, lastEventID: String? = nil) {
            self.event = event
            self.lastEventID = lastEventID
        }
    }

    private var connectionScripts: [[ScriptedEvent]]
    private var nextScriptIndex = 0
    private var armedScript: [ScriptedEvent]?
    private var onEvent: (@MainActor (SSEEvent) -> Void)?

    private(set) var startedURLs: [URL] = []
    private(set) var stopCount = 0
    private(set) var lastEventID: String?
    private(set) var droppedEventCount = 0

    var flushPendingStreamingContent: (() -> Void)?

    init(connectionScripts: [[ScriptedEvent]] = []) {
        self.connectionScripts = connectionScripts
    }

    func start(url: URL, onEvent: @escaping @MainActor (SSEEvent) -> Void) {
        startedURLs.append(url)
        lastEventID = nil
        self.onEvent = onEvent
        if nextScriptIndex < connectionScripts.count {
            armedScript = connectionScripts[nextScriptIndex]
            nextScriptIndex += 1
        } else {
            armedScript = nil
        }
    }

    func stop() {
        stopCount += 1
        onEvent = nil
    }

    func playArmedConnectionScript() {
        guard let script = armedScript else { return }

        armedScript = nil
        for step in script {
            deliver(step)
        }
    }

    func emit(_ event: SSEEvent, lastEventID: String? = nil) {
        deliver(ScriptedEvent(event, lastEventID: lastEventID))
    }

    private func deliver(_ step: ScriptedEvent) {
        guard let onEvent else {
            droppedEventCount += 1
            return
        }

        if let eventID = step.lastEventID {
            lastEventID = eventID
        }
        onEvent(step.event)
        flushPendingStreamingContent?()
    }
}

@MainActor
func makeScriptedChatViewModel(
    streamClient: ScriptedSSEStreamingClient,
    handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
) -> ChatViewModel {
    MockURLProtocol.requestHandler = handler
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    let server = URL(string: "https://example.test")!

    let viewModel = ChatViewModel(
        session: SessionSummary(sessionId: "session-abc", title: "Planning", workspace: "/tmp/workspace"),
        server: server,
        client: APIClient(baseURL: server, session: URLSession(configuration: configuration)),
        streamClient: streamClient,
        approvalStreamClient: ScriptedSSEStreamingClient(),
        clarifyStreamClient: ScriptedSSEStreamingClient(),
        btwStreamClient: ScriptedSSEStreamingClient()
    )
    streamClient.flushPendingStreamingContent = { [weak viewModel] in
        viewModel?.flushPendingStreamingContent()
    }
    return viewModel
}

@Observable final class SpySSEStreamingClient: SSEStreamingClient {
    private(set) var startedURLs: [URL] = []
    private(set) var stopCount = 0
    private(set) var lastEventID: String?
    @ObservationIgnored private var onEvent: (@MainActor (SSEEvent) -> Void)?
    @ObservationIgnored var automaticallyFlushPendingStreamingContent = true
    @ObservationIgnored var flushPendingStreamingContent: (() -> Void)?
    @ObservationIgnored var onStart: ((URL) -> Void)?

    func start(url: URL, onEvent: @escaping @MainActor (SSEEvent) -> Void) {
        startedURLs.append(url)
        lastEventID = nil
        self.onEvent = onEvent
        onStart?(url)
    }

    func stop() {
        stopCount += 1
    }

    @MainActor
    func emit(_ event: SSEEvent, lastEventID: String? = nil) {
        self.lastEventID = lastEventID
        onEvent?(event)
        if automaticallyFlushPendingStreamingContent {
            flushPendingStreamingContent?()
        }
    }
}

@MainActor
final class SpyLiveActivityManager: AgentLiveActivityManaging {
    struct Start: Equatable {
        let sessionID: String
        let sessionTitle: String
        let streamID: String?
    }

    struct End: Equatable {
        let status: AgentRunActivityStatus
        let activity: String
        let errorSummary: String?
    }

    private(set) var starts: [Start] = []
    private(set) var startedAts: [Date] = []
    private(set) var servers: [URL] = []
    private(set) var updates: [AgentLiveActivityEvent] = []
    private(set) var markStaleCount = 0
    private(set) var ends: [End] = []

    func start(sessionID: String, server: URL, sessionTitle: String, streamID: String?, startedAt: Date) {
        starts.append(Start(sessionID: sessionID, sessionTitle: sessionTitle, streamID: streamID))
        startedAts.append(startedAt)
        servers.append(server)
    }

    func update(_ event: AgentLiveActivityEvent) {
        updates.append(event)
    }

    func markStale() {
        markStaleCount += 1
    }

    func end(status: AgentRunActivityStatus, activity: String, errorSummary: String?) {
        ends.append(End(status: status, activity: activity, errorSummary: errorSummary))
    }
}
