import SwiftUI
import XCTest
@testable import HermesMobile

final class ChatViewModelStreamingPaceTests: APIClientTestCase {
    @MainActor
    func testHeldFragmentShowsOnTheNextTick() async throws {
        let streamClient = SpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick)

        let didStart = await viewModel.sendMessage("Stream a reply")
        XCTAssertTrue(didStart)

        streamClient.emit(.token("alpha beta gam"))
        await waitForTickRequest(ticks, 1)
        ticks.fire()
        let firstTick = await nextAssistantContent(of: viewModel)
        XCTAssertEqual(firstTick, "alpha beta ")

        await waitForTickRequest(ticks, 2)
        streamClient.emit(.token("ma"))
        ticks.fire()
        let secondTick = await nextAssistantContent(of: viewModel) { $0 != "alpha beta " }
        XCTAssertEqual(secondTick, "alpha beta gamma", "a fragment is held for one tick only")

        streamClient.emit(.token(" delta "))
        await waitForTickRequest(ticks, 3)
        ticks.fire()
        let thirdTick = await nextAssistantContent(of: viewModel) { $0 != "alpha beta gamma" }
        XCTAssertEqual(thirdTick, "alpha beta gamma delta ")
    }

    @MainActor
    func testCompletionFlushesTheHeldFragmentImmediately() async throws {
        for completion in [SSEEvent.done(DoneStreamEvent()), .cancelled] {
            let streamClient = SpySSEStreamingClient()
            let ticks = ManualRevealTicks()
            let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick)

            let didStart = await viewModel.sendMessage("Stream a reply")
            XCTAssertTrue(didStart)

            streamClient.emit(.token("alpha beta gam"))
            await waitForTickRequest(ticks, 1)
            ticks.fire()
            let firstTick = await nextAssistantContent(of: viewModel)
            XCTAssertEqual(firstTick, "alpha beta ")

            await waitForTickRequest(ticks, 2)
            streamClient.emit(completion)
            XCTAssertEqual(assistantContent(of: viewModel), "alpha beta gam", "\(completion)")

            ticks.release(2)
            await waitForTickReturn(ticks, 2)
            XCTAssertEqual(assistantContent(of: viewModel), "alpha beta gam", "\(completion)")
            XCTAssertEqual(ticks.requestCount, 2, "\(completion)")
        }
    }

    @MainActor
    func testCancelledTickReturningLateLeavesTheNewerTickInCharge() async throws {
        let streamClient = SpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick)

        let didStart = await viewModel.sendMessage("Stream a reply")
        XCTAssertTrue(didStart)

        streamClient.emit(.token("alpha beta gam"))
        await waitForTickRequest(ticks, 1)
        ticks.release(1)
        let firstTick = await nextAssistantContent(of: viewModel)
        XCTAssertEqual(firstTick, "alpha beta ")

        await waitForTickRequest(ticks, 2)
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(assistantContent(of: viewModel), "alpha beta gam")
        streamClient.emit(.token(" delta eps"))
        await waitForTickRequest(ticks, 3)

        ticks.release(2)
        await waitForTickReturn(ticks, 2)
        XCTAssertEqual(assistantContent(of: viewModel), "alpha beta gam")
        XCTAssertEqual(ticks.requestCount, 3, "a stale tick must not schedule another")

        ticks.release(3)
        let thirdTick = await nextAssistantContent(of: viewModel) { $0 != "alpha beta gam" }
        XCTAssertEqual(thirdTick, "alpha beta gam delta ")

        await waitForTickRequest(ticks, 4)
        ticks.release(4)
        let fourthTick = await nextAssistantContent(of: viewModel) { $0 != "alpha beta gam delta " }
        XCTAssertEqual(fourthTick, "alpha beta gam delta eps")
        await waitForTickReturn(ticks, 4)
        XCTAssertEqual(ticks.requestCount, 4, "the emptied buffer must not re-arm a tick")
    }

    @MainActor
    func testLargeNormalStreamConvergesByteIdenticalWithoutReplayState() async throws {
        let streamClient = SpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick)

        let didStart = await viewModel.sendMessage("Stream a long reply")
        XCTAssertTrue(didStart)

        let chunks = (0..<160).map { index in
            "## Section \(index)\n\n"
                + String(
                    repeating: "stable markdown text with **formatting** and `code`. ",
                    count: 10
                )
                + "\n"
        }
        let reasoningChunks = (0..<32).map { "reasoning-\($0) " }
        for chunk in reasoningChunks {
            streamClient.emit(.reasoning(chunk))
        }
        for chunk in chunks {
            streamClient.emit(.token(chunk))
        }

        await waitForTickRequest(ticks, 1)
        ticks.fire()

        let target = chunks.joined()
        let shown = await nextAssistantContent(of: viewModel)
        let content = try XCTUnwrap(shown)
        XCTAssertEqual(
            Array(content.utf8),
            Array(target.utf8),
            "a large normal stream must preserve every byte without replay de-duplication"
        )
        XCTAssertEqual(
            viewModel.liveReasoningText,
            reasoningChunks.joined(),
            "normal reasoning events must preserve every byte without replay de-duplication"
        )
    }

    @MainActor
    func testTextOnlyTicksPatchTheReplyWithoutReDerivingTheTranscript() async throws {
        let streamClient = SpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick, history: Self.settledTurns(3))
        await viewModel.loadMessages()

        let didStart = await viewModel.sendMessage("Stream a reply")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("alpha "))
        await waitForTickRequest(ticks, 1)
        ticks.fire()
        _ = await nextAssistantContent(of: viewModel)
        let revision = viewModel.transcriptStructureRevision

        for (offset, word) in ["beta ", "gamma ", "delta "].enumerated() {
            streamClient.emit(.token(word))
            await waitForTickRequest(ticks, offset + 2)
            ticks.fire()
            _ = await nextAssistantContent(of: viewModel) { $0.hasSuffix(word) }
            assertTranscriptMatchesFromScratch(viewModel)
        }
        XCTAssertEqual(viewModel.transcriptStructureRevision, revision, "A text-only tick must not re-derive the transcript")

        streamClient.emit(.token("epsil"))
        await waitForTickRequest(ticks, 5)
        streamClient.emit(.cancelled)
        XCTAssertEqual(assistantContent(of: viewModel), "alpha beta gamma delta epsil")
        assertTranscriptMatchesFromScratch(viewModel)
    }

    @MainActor
    func testATickThatCompletesInTextReasoningReDerivesTheTranscript() async throws {
        let streamClient = SpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: ticks.tick, history: Self.settledTurns(2))
        await viewModel.loadMessages()

        let didStart = await viewModel.sendMessage("Stream a reply")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("<think>Plan "))
        await waitForTickRequest(ticks, 1)
        ticks.fire()
        _ = await nextAssistantContent(of: viewModel)
        XCTAssertTrue(viewModel.displayedReasoningGroups.isEmpty, "An open block is not reasoning yet")

        streamClient.emit(.token("the answer.</think> Hello "))
        await waitForTickRequest(ticks, 2)
        ticks.fire()
        _ = await nextAssistantContent(of: viewModel) { $0.hasSuffix("Hello ") }
        XCTAssertEqual(viewModel.displayedReasoningGroups.map(\.text), ["Plan the answer."])
        assertTranscriptMatchesFromScratch(viewModel)
    }

    @MainActor
    func testResumingTextKeepsEachPrefaceBeforeItsTools() async throws {
        let stream = SpySSEStreamingClient()
        let chat = try makeViewModel(streamClient: stream, revealTick: {})
        _ = await chat.sendMessage("Check twice")
        defer { stream.emit(.cancelled) }

        let intro = "Let me check 👩‍💻."
        stream.emit(.token(intro))
        stream.emit(.toolStarted(activityTool("first")))
        XCTAssertEqual(try displayedParts(chat), [intro, "first"])
        stream.emit(.toolCompleted(activityTool("first")))
        stream.emit(.token(intro))
        chat.flushPendingStreamingContent()
        XCTAssertEqual(try displayedParts(chat), [intro, "first", intro])

        stream.emit(.toolStarted(activityTool("first")))
        stream.emit(.toolStarted(activityTool("second")))
        stream.emit(.toolStarted(activityTool("third")))
        stream.emit(.token("Done."))
        stream.emit(.toolCompleted(activityTool("second")))
        chat.flushPendingStreamingContent()
        XCTAssertEqual(try displayedParts(chat), [intro, "first", intro, "second", "third", "Done."])
        XCTAssertEqual(assistantContent(of: chat), intro + intro + "Done.")
    }

    @MainActor
    func testReopeningOnALaterRoundKeepsItsTextBetweenTools() async throws {
        let stream = SpySSEStreamingClient()
        let chat = try makeViewModel(streamClient: stream, revealTick: {})
        _ = await chat.sendMessage("Check twice")
        stream.emit(.token("Intro. "))
        stream.emit(.toolStarted(activityTool("first")))
        stream.emit(.toolCompleted(activityTool("first")))
        chat.suspendStreamForNavigation()
        defer { chat.removeActiveStreamSnapshot(streamID: "stream-123") }

        let reopened = try makeViewModel(
            streamClient: SpySSEStreamingClient(), revealTick: {},
            history: #"[{"role":"assistant","message_id":"later","content":"Tail updated"}]"#
        )
        await reopened.loadMessages()
        reopened.restoreActiveStreamSnapshotIfAvailable(streamID: "stream-123")
        reopened.appendToolCall(activityTool("second"))
        XCTAssertEqual(try displayedParts(reopened), ["first", "Tail updated", "second"])
    }

    @MainActor
    private func displayedParts(_ chat: ChatViewModel) throws -> [String] {
        let text = try XCTUnwrap(chat.displayedTranscriptMessages.last?.message.content)
        let layout = try XCTUnwrap(LiveTranscriptLayout(text: text, segments: chat.liveActivitySegments))
        var parts: [String] = []
        for run in layout.runs {
            if !run.preface.isEmpty { parts.append(String(run.preface)) }
            for segment in run.segments where segment.kind == .tools {
                parts += chat.liveToolCalls[segment.range].map(\.id)
            }
        }
        if !layout.reply.isEmpty { parts.append(String(layout.reply)) }
        return parts
    }

    @MainActor
    func testInterleavedActivityClosesPendingThinkingAtEachToolStartAndArchivesInOrder() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: {})
        let started = await viewModel.sendMessage("Inspect both")
        XCTAssertTrue(started)
        let first = activityTool("first")
        let second = activityTool("second")

        streamClient.emit(.reasoning("Look 👩‍💻 first."))
        streamClient.emit(.toolStarted(first))
        streamClient.emit(.reasoning("Look 👩‍💻 first."))
        streamClient.emit(.toolStarted(second))
        let anchor = try XCTUnwrap(viewModel.streamingAssistantMessageID)
        let segments = viewModel.liveActivitySegments
        XCTAssertEqual(segments.map(\.kind), [.reasoning, .tools, .reasoning, .tools])
        XCTAssertEqual(viewModel.liveReasoningText, "Look 👩‍💻 first.Look 👩‍💻 first.")
        XCTAssertEqual(viewModel.reasoningAnchorMessageID, anchor)
        XCTAssertEqual(viewModel.toolCallAnchorMessageID, anchor)
        XCTAssertEqual(viewModel.displayedTranscriptMessages.filter { $0.message.role == "assistant" }.count, 1)

        streamClient.emit(.toolCompleted(second))
        streamClient.emit(.toolCompleted(first))
        streamClient.emit(.toolStarted(first))
        streamClient.emit(.toolCompleted(first))
        XCTAssertEqual(viewModel.liveActivitySegments, segments, "completions and duplicate starts cannot move activity")
        XCTAssertEqual(viewModel.liveToolCalls.map(\.isCompleted), [true, true])

        func activity() -> [TranscriptActivity] {
            viewModel.liveActivitySegments.enumerated().map { index, segment in
                segment.activity(reasoning: viewModel.liveReasoningText, tools: viewModel.liveToolCalls,
                                 anchor: anchor, order: index)
            }
        }
        let work = activity()
        streamClient.emit(.token("Done."))
        streamClient.emit(.done(DoneStreamEvent()))
        XCTAssertEqual(activity(), work)

        viewModel.hermesTurnDidStart(prompt: nil)
        let archived = try XCTUnwrap(viewModel.activitiesByAnchorID[anchor])
        XCTAssertEqual(archived.map(\.id), segments.map(\.id))
        XCTAssertEqual(archived.compactMap { activity -> String? in
            if case .reasoning(let group) = activity { return group.text }
            return nil
        }, ["Look 👩‍💻 first.", "Look 👩‍💻 first."], "legitimately repeated rounds must not deduplicate")
        XCTAssertTrue(viewModel.liveActivitySegments.isEmpty)
    }

    @MainActor
    func testPartialDuplicateCompletionPreservesMetadataAndAllowsExplicitUpdates() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: {})
        _ = await viewModel.sendMessage("Run the check")

        streamClient.emit(.toolStarted(ToolStreamEvent(
            name: "terminal", preview: "Running", args: ["cmd": .string("check")],
            duration: nil, isError: nil, stableID: "stable-call"
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            name: "terminal", preview: "Failed", args: nil,
            duration: 2.5, isError: true, stableID: "stable-call"
        )))
        let presentationID = try XCTUnwrap(viewModel.liveToolCalls.first?.presentationID)

        streamClient.emit(.toolCompleted(ToolStreamEvent(
            name: nil, preview: nil, args: nil,
            duration: nil, isError: nil, stableID: "stable-call"
        )))
        XCTAssertEqual(viewModel.liveToolCalls.first?.duration, 2.5)
        XCTAssertEqual(viewModel.liveToolCalls.first?.isError, true)
        XCTAssertEqual(viewModel.liveToolCalls.first?.presentationID, presentationID)

        streamClient.emit(.toolCompleted(ToolStreamEvent(
            name: nil, preview: "Verified", args: nil,
            duration: 3.0, isError: false, stableID: "stable-call"
        )))
        XCTAssertEqual(viewModel.liveToolCalls.first?.duration, 3.0)
        XCTAssertEqual(viewModel.liveToolCalls.first?.isError, false)
        XCTAssertEqual(viewModel.liveToolCalls.first?.preview, "Verified")
        XCTAssertEqual(viewModel.liveToolCalls.first?.presentationID, presentationID)
        streamClient.emit(.cancelled)
    }

    @MainActor
    func testCompletionWithoutAStartDoesNotMoveExistingConcurrentTools() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: {})
        _ = await viewModel.sendMessage("Inspect")
        streamClient.emit(.reasoning(""))
        streamClient.emit(.toolStarted(activityTool("first")))
        streamClient.emit(.toolStarted(activityTool("second")))
        streamClient.emit(.reasoning("Next"))
        streamClient.emit(.toolCompleted(activityTool("first")))
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(viewModel.liveActivitySegments.map(\.kind), [.tools, .reasoning])
        XCTAssertEqual(viewModel.liveToolCalls.map(\.isCompleted), [true, false])
        streamClient.emit(.toolCompleted(activityTool("missing-start")))
        XCTAssertEqual(viewModel.liveActivitySegments.map(\.kind), [.tools, .reasoning, .tools])
        XCTAssertEqual(viewModel.liveToolCalls.map(\.id), ["first", "second", "missing-start"])
        streamClient.emit(.cancelled)
    }

    @MainActor
    func testReplayedWebUIRoundsKeepTheirSegmentsAndAppendOnlyNewActivity() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, revealTick: {})
        _ = await viewModel.sendMessage("Inspect")
        for (text, id) in [("First.", "first"), ("Second.", "second")] {
            streamClient.emit(.reasoning(text))
            streamClient.emit(.toolStarted(activityTool(id)))
            streamClient.emit(.toolCompleted(activityTool(id)))
        }
        let before = viewModel.liveActivitySegments
        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        for (text, id) in [("First.", "first"), ("Second.", "second")] {
            streamClient.emit(.reasoning(text))
            streamClient.emit(.toolStarted(activityTool(id)))
            streamClient.emit(.toolCompleted(activityTool(id)))
        }
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(viewModel.liveActivitySegments, before)
        streamClient.emit(.reasoning("Third."))
        streamClient.emit(.toolStarted(activityTool("third")))
        XCTAssertEqual(viewModel.liveReasoningText, "First.Second.Third.")
        XCTAssertEqual(viewModel.liveActivitySegments.map(\.kind), [.reasoning, .tools, .reasoning, .tools, .reasoning, .tools])
        XCTAssertEqual(Array(viewModel.liveActivitySegments.prefix(4)), before)
        streamClient.emit(.cancelled)
    }

    private func activityTool(_ id: String) -> ToolStreamEvent {
        ToolStreamEvent(name: "terminal", preview: nil, args: nil,
                        duration: nil, isError: nil, stableID: id)
    }

    private static func settledTurns(_ count: Int) -> String {
        let turns = (0..<count).map { index in
            #"{"role": "user", "content": "Question \#(index)", "timestamp": \#(1_770_000_000 + index * 10), "message_id": "user-\#(index)"}, "#
                + #"{"role": "assistant", "content": "Answer \#(index)", "timestamp": \#(1_770_000_005 + index * 10), "message_id": "assistant-\#(index)"}"#
        }
        return "[" + turns.joined(separator: ", ") + "]"
    }

    @MainActor
    private func assertTranscriptMatchesFromScratch(
        _ viewModel: ChatViewModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reasoningGroups = ChatViewModel.reasoningDisplayGroups(
            messages: viewModel.messages,
            messageOffset: viewModel.messagesOffset,
            archivedGroups: viewModel.completedReasoningGroups
        )
        XCTAssertEqual(viewModel.displayedReasoningGroups, reasoningGroups, file: file, line: line)
        let transcript = ChatViewModel.transcriptMessages(
            from: viewModel.messages,
            messageOffset: viewModel.messagesOffset,
            preservingEmptyAssistantID: viewModel.streamingAssistantMessageID,
            renderedActivityAnchorIDs: Set(reasoningGroups.compactMap(\.anchorMessageID))
                .union(viewModel.completedToolCallGroups.compactMap(\.anchorMessageID))
        )
        XCTAssertEqual(viewModel.displayedTranscriptMessages, transcript, file: file, line: line)
    }

    @MainActor
    private func makeViewModel(
        streamClient: SpySSEStreamingClient,
        revealTick: @escaping @Sendable () async throws -> Void,
        history: String = "[]"
    ) throws -> ChatViewModel {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/chat/start":
                return apiTestJSONResponse(
                    #"{"session_id": "session-abc", "stream_id": "stream-123"}"#,
                    for: request
                )
            case "/api/chat/stream/status":
                return apiTestJSONResponse(
                    #"{"active": true, "stream_id": "stream-123", "replay_available": true}"#, for: request
                )
            default:
                return apiTestJSONResponse(
                    #"{"session": {"session_id": "session-abc", "title": "Pacing", "messages": "# + history + "}}",
                    for: request
                )
            }
        }

        let server = try XCTUnwrap(URL(string: "https://example.test"))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let summary = try decoder.decode(
            SessionSummary.self,
            from: Data(
                #"{"session_id": "session-abc", "title": "Pacing", "workspace": "/tmp/workspace"}"#.utf8
            )
        )

        return ChatViewModel(
            session: summary,
            server: server,
            client: client,
            streamClient: streamClient,
            approvalStreamClient: SpySSEStreamingClient(),
            clarifyStreamClient: SpySSEStreamingClient(),
            streamingScrollCoalescingDelayNanoseconds: 1_000_000,
            streamingRevealTick: revealTick
        )
    }

    @MainActor
    private func waitForTickRequest(
        _ ticks: ManualRevealTicks,
        _ number: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let requested = ticks.expectRequest(number)
        guard await XCTWaiter().fulfillment(of: [requested], timeout: 5) == .completed else {
            return XCTFail("Reveal tick \(number) was never requested", file: file, line: line)
        }
    }

    @MainActor
    private func waitForTickReturn(
        _ ticks: ManualRevealTicks,
        _ number: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let returned = ticks.expectReturn(number)
        guard await XCTWaiter().fulfillment(of: [returned], timeout: 5) == .completed else {
            return XCTFail("Reveal tick \(number) never returned", file: file, line: line)
        }
    }

    @MainActor
    private func assistantContent(of viewModel: ChatViewModel) -> String? {
        viewModel.messages.last(where: { $0.role == "assistant" })?.content
    }

    @MainActor
    private func nextAssistantContent(
        of viewModel: ChatViewModel,
        file: StaticString = #filePath,
        line: UInt = #line,
        where predicate: (String) -> Bool = { !$0.isEmpty }
    ) async -> String? {
        while true {
            if let content = assistantContent(of: viewModel), !content.isEmpty, predicate(content) {
                return content
            }
            let changed = XCTestExpectation(description: "assistant content changed")
            withObservationTracking { _ = viewModel.messages } onChange: { changed.fulfill() }
            guard await XCTWaiter().fulfillment(of: [changed], timeout: 5) == .completed else {
                XCTFail("Assistant content never matched", file: file, line: line)
                return assistantContent(of: viewModel)
            }
        }
    }
}

@MainActor
final class ManualRevealTicks {
    private var inFlight: [Int: CheckedContinuation<Void, Never>] = [:]
    private var requestExpectations: [Int: XCTestExpectation] = [:]
    private var returnExpectations: [Int: XCTestExpectation] = [:]
    private var returned: Set<Int> = []
    private(set) var requestCount = 0

    var tick: @Sendable () async throws -> Void {
        { @MainActor [weak self] in await self?.wait() }
    }

    func expectRequest(_ number: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "reveal tick \(number) requested")
        if requestCount >= number {
            expectation.fulfill()
        } else {
            requestExpectations[number] = expectation
        }
        return expectation
    }

    func expectReturn(_ number: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "reveal tick \(number) returned")
        if returned.contains(number) {
            expectation.fulfill()
        } else {
            returnExpectations[number] = expectation
        }
        return expectation
    }

    func fire() {
        inFlight.keys.sorted().forEach(release)
    }

    func release(_ number: Int) {
        inFlight.removeValue(forKey: number)?.resume()
    }

    private func wait() async {
        let number = requestCount + 1
        await withCheckedContinuation { continuation in
            inFlight[number] = continuation
            requestCount = number
            requestExpectations.removeValue(forKey: number)?.fulfill()
        }
        returned.insert(number)
        returnExpectations.removeValue(forKey: number)?.fulfill()
    }
}
