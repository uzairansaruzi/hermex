import XCTest
import Observation
@testable import HermesMobile

final class StreamReconnectContractTests: APIClientTestCase {
    @MainActor
    func testReconnectWithOverlappingReplayRendersEachTokenExactlyOnce() async throws {
        let streamClient = ScriptedSSEStreamingClient(connectionScripts: [
            [
                .init(.token("Alpha "), lastEventID: "stream-123:1"),
                .init(.token("bravo "), lastEventID: "stream-123:2"),
                .init(.transportError("The network connection was lost."))
            ],
            [
                .init(.token("Alpha "), lastEventID: "stream-123:1"),
                .init(.token("bravo "), lastEventID: "stream-123:2"),
                .init(.token("charlie "), lastEventID: "stream-123:3"),
                .init(.token("delta."), lastEventID: "stream-123:4"),
                .init(.done(DoneStreamEvent())),
                .init(.streamEnd)
            ]
        ])
        let viewModel = makeScriptedChatViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply(#"{"active": false, "stream_id": "stream-123", "replay_available": true}"#),
            "/api/session": jsonReply(#"{"session": {"session_id": "session-abc", "title": "Planning"}}"#),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.playArmedConnectionScript()

        XCTAssertEqual(assistantContents(of: viewModel), ["Alpha bravo "])
        XCTAssertTrue(viewModel.isActiveStreamConnectionSuspended)

        await waitUntil("the replay connection starts") { streamClient.startedURLs.count == 2 }

        let replayURL = try XCTUnwrap(streamClient.startedURLs.last)
        let query = queryDictionary(of: replayURL)
        XCTAssertEqual(replayURL.path, "/api/chat/stream")
        XCTAssertEqual(query["stream_id"], "stream-123")
        XCTAssertEqual(query["replay"], "1")
        XCTAssertEqual(query["after_seq"], "2")

        streamClient.playArmedConnectionScript()

        XCTAssertEqual(assistantContents(of: viewModel), ["Alpha bravo charlie delta."])
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertFalse(viewModel.isActiveStreamConnectionSuspended)
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertEqual(streamClient.droppedEventCount, 0)
    }

    @MainActor
    func testServerRestartMidStreamRecoversToConsistentCompletedState() async throws {
        let streamClient = ScriptedSSEStreamingClient(connectionScripts: [
            [
                .init(.token("Alpha "), lastEventID: "stream-123:1"),
                .init(.token("bravo "), lastEventID: "stream-123:2"),
                .init(.transportError("The network connection was lost."))
            ]
        ])
        let viewModel = makeScriptedChatViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply(#"{"active": false, "stream_id": "stream-123", "replay_available": false}"#),
            "/api/session": sessionReply([
                messageRow("user", "Keep working", "user-1", at: 1770000100),
                messageRow("assistant", "Alpha bravo charlie delta.", "assistant-1", at: 1770000101),
            ], title: "Planning"),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.playArmedConnectionScript()

        XCTAssertEqual(assistantContents(of: viewModel), ["Alpha bravo "])
        XCTAssertTrue(viewModel.isActiveStreamConnectionSuspended)

        await waitUntil("the response completes") { viewModel.activeStreamID == nil }

        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(
            viewModel.messages.compactMap(\.content),
            ["Keep working", "Alpha bravo charlie delta."]
        )
        XCTAssertEqual(assistantContents(of: viewModel), ["Alpha bravo charlie delta."])
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertFalse(viewModel.isActiveStreamConnectionSuspended)
        XCTAssertNil(viewModel.streamingAssistantMessageID)
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertEqual(streamClient.droppedEventCount, 0)
    }

    @MainActor
    func testDuplicateStartReconnectsExistingStreamWithoutKeepingOptimisticMessage() async throws {
        let streamClient = ScriptedSSEStreamingClient(connectionScripts: [[
            .init(.token(" continuation"), lastEventID: "stream-existing:1")
        ]])
        let viewModel = makeScriptedChatViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": jsonReply(#"{"error":"session already has an active stream","active_stream_id":"stream-existing"}"#, status: 409),
            "/api/session": sessionReply([
                messageRow("user", "Already accepted", "user-existing", at: 1770000100),
                messageRow("assistant", "Partial answer", "assistant-existing", at: 1770000101),
            ], title: "Planning", stream: "stream-existing"),
        ]))

        let didStart = await viewModel.sendMessage("Duplicate request")

        XCTAssertFalse(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-existing")
        XCTAssertEqual(
            viewModel.messages.compactMap(\.content),
            ["Already accepted", "Partial answer"]
        )
        XCTAssertEqual(viewModel.streamingAssistantMessageID, "assistant-existing")
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertEqual(queryDictionary(of: try XCTUnwrap(streamClient.startedURLs.first))["stream_id"], "stream-existing")

        streamClient.playArmedConnectionScript()
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(
            assistantContents(of: viewModel),
            ["Partial answer continuation"]
        )
    }

    @MainActor
    func testDuplicateStartReconnectDoesNotReusePreviousTurnAssistantAnchor() async throws {
        let streamClient = ScriptedSSEStreamingClient(connectionScripts: [[
            .init(.token("new response"), lastEventID: "stream-existing:1")
        ]])
        let viewModel = makeScriptedChatViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": jsonReply(#"{"error":"session already has an active stream","active_stream_id":"stream-existing"}"#, status: 409),
            "/api/session": sessionReply([
                messageRow("assistant", "Previous response", "assistant-previous", at: 1770000099),
                messageRow("user", "Already accepted", "user-existing", at: 1770000100),
            ], title: "Planning", stream: "stream-existing"),
        ]))

        let didStart = await viewModel.sendMessage("Duplicate request")

        XCTAssertFalse(didStart)
        XCTAssertEqual(
            viewModel.messages.compactMap(\.content),
            ["Previous response", "Already accepted"]
        )
        XCTAssertNil(viewModel.streamingAssistantMessageID)

        streamClient.playArmedConnectionScript()
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(
            assistantContents(of: viewModel),
            ["Previous response", "new response"]
        )
    }

    func testOnlySpecificMissingStream404IsTerminal() {
        XCTAssertTrue(
            APIError.http(statusCode: 404, body: #"{"error":"stream not found"}"#).indicatesMissingStream
        )
        XCTAssertFalse(
            APIError.http(statusCode: 404, body: #"{"error":"endpoint not found"}"#).indicatesMissingStream
        )
        XCTAssertFalse(APIError.http(statusCode: 404, body: nil).indicatesMissingStream)
    }

    @MainActor
    func testMissingStatusAfterDisconnectFinalizesInsteadOfRetryingStaleStream() async throws {
        let streamClient = ScriptedSSEStreamingClient(connectionScripts: [[
            .init(.token("Partial"), lastEventID: "stream-123:1"),
            .init(.transportError("Connection lost"))
        ]])
        let viewModel = makeScriptedChatViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": jsonReply(#"{"session_id":"session-abc","stream_id":"stream-123"}"#),
            "/api/chat/stream/status": jsonReply(#"{"error":"stream not found"}"#, status: 404),
            "/api/session": jsonReply(#"{"session":{"session_id":"session-abc","title":"Planning","messages":[]}}"#),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.playArmedConnectionScript()
        await waitUntil("the response finalizes") { viewModel.activeStreamID == nil }

        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertFalse(viewModel.isActiveStreamConnectionSuspended)
        XCTAssertNil(viewModel.sendErrorMessage)
    }

    @MainActor
    private func assistantContents(of viewModel: ChatViewModel) -> [String] {
        viewModel.messages.filter { $0.role == "assistant" }.compactMap(\.content)
    }

    private func queryDictionary(of url: URL) -> [String: String] {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
    }
}
