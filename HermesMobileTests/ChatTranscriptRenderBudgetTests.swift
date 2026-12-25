import SwiftData
import SwiftUI
import XCTest
@testable import HermesMobile

@MainActor
final class ChatTranscriptRenderBudgetTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testTextOnlyTicksReRenderOnlyTheStreamingRow() async throws {
        let streamClient = PacingSpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(settledReplies: 10, streamClient: streamClient, revealTick: ticks.tick)
        await viewModel.loadMessages()
        let settledRenderIDs = viewModel.displayedTranscriptMessages.map(\.renderID)
        XCTAssertEqual(settledRenderIDs.count, 20, "Each settled turn must show its prompt and reply")

        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let window = host(BudgetTranscriptHost(viewModel: viewModel))
        defer { window.isHidden = true; window.rootViewController = nil; streamClient.emit(.cancelled) }

        let didStart = await viewModel.sendMessage("Stream a long reply")
        XCTAssertTrue(didStart)
        try await revealTick(1, text: "word1 ", streamClient: streamClient, ticks: ticks, viewModel: viewModel, window: window)
        let streamingRenderID = try XCTUnwrap(
            viewModel.displayedTranscriptMessages.last { $0.message.messageId == viewModel.streamingAssistantMessageID }?.renderID
        )
        RenderProbe.reset()
        BudgetTranscriptHost.passes = 0

        for tick in 2...31 {
            try await revealTick(tick, text: "word\(tick) ", streamClient: streamClient, ticks: ticks, viewModel: viewModel, window: window)
        }

        let streamingEvaluations = RenderProbe.count(renderID: streamingRenderID)
        XCTAssertGreaterThan(streamingEvaluations, 0, "The streaming row must render, or the budget proves nothing")
        let settledEvaluations = settledRenderIDs.reduce(0) { $0 + RenderProbe.count(renderID: $1) }
        let settledRowsRendered = settledRenderIDs.filter { RenderProbe.count(renderID: $0) > 0 }.count
        XCTAssertEqual(
            settledEvaluations, 0,
            "Text-only ticks re-rendered \(settledRowsRendered) of \(settledRenderIDs.count) settled rows "
                + "(streaming row: \(streamingEvaluations), host passes: \(BudgetTranscriptHost.passes)); "
                + "row comparisons: \(RenderProbe.count(.transcriptMessageBlockCompared)), "
                + "unequal: \(RenderProbe.count(.transcriptMessageBlockUnequal))"
        )
    }

    func testReasoningTicksReRenderOnlyTheActivityAnchor() async throws {
        let streamClient = PacingSpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let viewModel = try makeViewModel(settledReplies: 10, streamClient: streamClient, revealTick: ticks.tick)
        await viewModel.loadMessages()
        let settledRenderIDs = viewModel.displayedTranscriptMessages.map(\.renderID)
        XCTAssertEqual(settledRenderIDs.count, 20, "Each settled turn must show its prompt and reply")
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let window = host(BudgetTranscriptHost(viewModel: viewModel))
        defer { window.isHidden = true; window.rootViewController = nil; streamClient.emit(.cancelled) }
        _ = await viewModel.sendMessage("Think between tools")
        streamClient.emit(.toolStarted(ToolStreamEvent(eventType: nil, name: "terminal", preview: nil,
                                                     args: nil, duration: nil, isError: nil, stableID: "first")))
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
        let anchor = try XCTUnwrap(viewModel.displayedTranscriptMessages.last?.renderID)
        RenderProbe.reset()
        for number in 1...10 {
            streamClient.emit(.reasoning("Thought \(number). "))
            let requested = ticks.expectRequest(number)
            guard await XCTWaiter().fulfillment(of: [requested], timeout: 5) == .completed else {
                return XCTFail("Reasoning tick was not requested")
            }
            ticks.fire()
            let returned = ticks.expectReturn(number)
            guard await XCTWaiter().fulfillment(of: [returned], timeout: 5) == .completed else {
                return XCTFail("Reasoning tick did not return")
            }
            window.rootViewController?.view.setNeedsLayout()
            window.layoutIfNeeded()
        }
        XCTAssertGreaterThan(RenderProbe.count(renderID: anchor), 0)
        XCTAssertEqual(settledRenderIDs.reduce(0) { $0 + RenderProbe.count(renderID: $1) }, 0)
        XCTAssertEqual(viewModel.liveActivitySegments.map(\.kind), [.tools, .reasoning])
    }

    func testSettledReplyUsesTheLatestAskHermexHandlerWithoutRerendering() async throws {
        let controls = TranscriptHostControls()
        controls.attachmentLoadKey = 3
        let (window, row) = try await hostSettledReply(controls: controls)
        defer { window.isHidden = true; window.rootViewController = nil }
        let reply = try XCTUnwrap(replies(in: window).first)
        reply.selectAll(nil)
        let selection = try XCTUnwrap(reply.selectedTextRange)
        let passage = try XCTUnwrap(reply.text(in: selection))

        RenderProbe.reset()
        var quoted: String?
        controls.onAskHermex = { quoted = $0 }
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
        reply.askHermex(nil)

        XCTAssertEqual(quoted, passage)
        XCTAssertEqual(RenderProbe.count(renderID: row), 0)
    }

    func testATranscriptRowRerendersWhenOnlyTheAudioLoadKeyChanges() async throws {
        let controls = TranscriptHostControls()
        let (window, row) = try await hostSettledReply(controls: controls)
        defer { window.isHidden = true; window.rootViewController = nil }

        for key in [3, 4] {
            RenderProbe.reset()
            controls.attachmentLoadKey = key
            window.rootViewController?.view.setNeedsLayout()
            window.layoutIfNeeded()
            XCTAssertGreaterThan(RenderProbe.count(renderID: row), 0)
        }
    }

    private func hostSettledReply(controls: TranscriptHostControls) async throws -> (UIWindow, String) {
        let viewModel = try makeViewModel(settledReplies: 1, streamClient: PacingSpySSEStreamingClient(), revealTick: {})
        await viewModel.loadMessages()
        let row = try XCTUnwrap(viewModel.displayedTranscriptMessages.last?.renderID)
        return (host(BudgetTranscriptHost(viewModel: viewModel, controls: controls)), row)
    }

    private func revealTick(
        _ number: Int,
        text: String,
        streamClient: PacingSpySSEStreamingClient,
        ticks: ManualRevealTicks,
        viewModel: ChatViewModel,
        window: UIWindow
    ) async throws {
        streamClient.emit(.token(text))
        let requested = ticks.expectRequest(number)
        guard await XCTWaiter().fulfillment(of: [requested], timeout: 5) == .completed else {
            return XCTFail("Reveal tick \(number) was never requested")
        }
        ticks.fire()
        let returned = ticks.expectReturn(number)
        guard await XCTWaiter().fulfillment(of: [returned], timeout: 5) == .completed else {
            return XCTFail("Reveal tick \(number) never returned")
        }
        let reply = try XCTUnwrap(viewModel.messages.last { $0.role == "assistant" }?.content)
        XCTAssertTrue(reply.hasSuffix(text), "Tick \(number) must reveal its text")
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
    }

    private func host(_ view: some View) -> UIWindow {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            .map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    func testFindAddsAnIncomingMatchInTheSameRowWithoutMovingTheReader() async throws {
        let stream = PacingSpySSEStreamingClient()
        let ticks = ManualRevealTicks()
        let model = try makeViewModel(settledReplies: 2, streamClient: stream, revealTick: ticks.tick)
        await model.loadMessages()
        _ = await model.sendMessage("Keep going")
        let find = ChatFind()
        find.open()
        find.query = "Answer"
        find.search()
        let window = host(BudgetTranscriptHost(viewModel: model)
            .background { ChatFindDriver(find: find, model: model) }
            .environment(\.chatFind, find)
            .environment(\.sidebarFind, find))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitUntil("first result displayed") { find.revealedTarget != nil }
        XCTAssertEqual(find.visible.count, 2)
        find.step(1)
        let reading = try XCTUnwrap(find.target)
        await waitUntil("second result displayed") { find.revealedTarget == reading }
        try await revealTick(1, text: "Another ", streamClient: stream, ticks: ticks, viewModel: model, window: window)
        let reply = try XCTUnwrap(model.displayedTranscriptMessages.last?.renderID)
        try await revealTick(2, text: "answer ", streamClient: stream, ticks: ticks, viewModel: model, window: window)
        await waitUntil("the live reply is searchable") { find.newMatchID == reply }
        XCTAssertEqual(find.visible.count, 3)
        XCTAssertEqual(find.target, reading)
        stream.emit(.cancelled)
        await waitUntil("the reply has settled") { find.visible.first { $0.id == reply }?.isWriting == false }
        XCTAssertEqual(find.target, reading)
    }

    func testFindKeepsItsSelectedMessageWhenEarlierHistoryLoads() async throws {
        let model = try makeViewModel(settledReplies: 0, streamClient: PacingSpySSEStreamingClient(), revealTick: ManualRevealTicks().tick)
        MockURLProtocol.requestHandler = { request in
            let earlier = request.url?.query?.contains("msg_before") == true
            return apiTestJSONResponse("""
            {"session":{"session_id":"session-abc","messages":[
                {"role":"assistant","content":"Answer \(earlier ? 1 : 2)","message_id":"\(earlier ? "old" : "new")"}
            ],"_messages_truncated":\(!earlier),"_messages_offset":\(earlier ? 0 : 1)}}
            """, for: request)
        }
        await model.loadMessages()
        let find = ChatFind()
        find.open()
        find.query = "Answer"
        find.search()
        let window = host(BudgetTranscriptHost(viewModel: model)
            .background { ChatFindDriver(find: find, model: model) }
            .environment(\.chatFind, find)
            .environment(\.sidebarFind, find))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitUntil("the current answer is selected") { find.revealedTarget != nil }
        let reading = try XCTUnwrap(find.target)
        _ = await model.loadOlderMessages()
        await waitUntil("the earlier answer is searchable") { find.visible.count == 2 }
        XCTAssertEqual(find.target, reading)
        XCTAssertEqual(find.index, 1)
    }

    func testSteppingBetweenFindMatchesDoesNotRedrawUnrelatedMessages() async throws {
        let ticks = ManualRevealTicks()
        let model = try makeViewModel(settledReplies: 10, streamClient: PacingSpySSEStreamingClient(), revealTick: ticks.tick)
        await model.loadMessages()
        let find = ChatFind()
        find.open()
        find.query = "Answer"
        find.search()
        let window = host(BudgetTranscriptHost(viewModel: model)
            .background { ChatFindDriver(find: find, model: model) }
            .environment(\.chatFind, find)
            .environment(\.sidebarFind, find))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitUntil("first match displayed") { find.revealedTarget != nil }
        window.layoutIfNeeded()
        let first = try XCTUnwrap(find.target?.renderID)
        RenderProbe.reset()
        find.step(1)
        let second = try XCTUnwrap(find.target?.renderID)
        XCTAssertNotEqual(first, second)
        await waitUntil("second match displayed") { find.revealedTarget?.renderID == second }
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
        let rendered = model.displayedTranscriptMessages.filter { RenderProbe.count(renderID: $0.renderID) > 0 }
        let unrelated = Set(rendered.map(\.renderID)).subtracting([first, second])
        XCTAssertEqual(unrelated.count, 0, "Stepping to the next result redrew unrelated messages. \(RenderProbe.snapshot)")
    }

    private func makeViewModel(
        settledReplies: Int,
        streamClient: PacingSpySSEStreamingClient,
        revealTick: @escaping @Sendable () async throws -> Void
    ) throws -> ChatViewModel {
        let turns = (0..<settledReplies).map { index in
            """
            {"role": "user", "content": "Question \(index)", "timestamp": \(1_770_000_000 + index * 10), "message_id": "user-\(index)"},
            {"role": "assistant", "content": "## Answer \(index)\\n\\nSettled **markdown** with `code` and a list:\\n\\n- one\\n- two", "timestamp": \(1_770_000_005 + index * 10), "message_id": "assistant-\(index)"}
            """
        }
        let session = #"{"session": {"session_id": "session-abc", "title": "Budget", "messages": ["#
            + turns.joined(separator: ",") + "]}}"
        MockURLProtocol.requestHandler = { request in
            switch request.url?.path {
            case "/api/chat/start":
                return apiTestJSONResponse(#"{"session_id": "session-abc", "stream_id": "stream-123"}"#, for: request)
            default:
                return apiTestJSONResponse(session, for: request)
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let server = try XCTUnwrap(URL(string: "https://example.test"))
        return ChatViewModel(
            session: SessionSummary(sessionId: "session-abc", title: "Budget", workspace: "/tmp/workspace"),
            server: server,
            client: APIClient(baseURL: server, session: URLSession(configuration: configuration)),
            streamClient: streamClient,
            approvalStreamClient: PacingSpySSEStreamingClient(),
            clarifyStreamClient: PacingSpySSEStreamingClient(),
            streamingScrollCoalescingDelayNanoseconds: 1_000_000,
            streamingRevealTick: revealTick
        )
    }
}

@Observable
@MainActor
private final class TranscriptHostControls {
    var dynamicTypeSize = DynamicTypeSize.large
    var attachmentLoadKey: Int?
    var onAskHermex: (String) -> Void = { _ in }
    var proxy: ScrollViewProxy?
    var settledPlan: HermesPlan?
    var settledPlanAfterRenderID: String?
}

private struct BudgetTranscriptHost: View {
    static var passes = 0

    let viewModel: ChatViewModel
    var controls = TranscriptHostControls()
    @State private var reader = TranscriptReader()

    var body: some View {
        let _ = Self.passes += 1
        let transcript = viewModel.displayedTranscriptMessages
        ChatTranscriptView(
            isLoading: viewModel.isLoading,
            loadFailure: viewModel.errorMessage.map { ChatTranscriptLoadFailure(message: $0) },
            messages: viewModel.messages,
            displayedTranscriptMessages: transcript,
            compressionReferenceCard: viewModel.compressionReferenceCard,
            reasoningGroupsByAnchorID: viewModel.reasoningGroupsByAnchorID,
            completedToolCallGroupsForAnchor: { viewModel.completedToolCallGroupsForAnchor($0) },
            liveActivitySegments: viewModel.liveActivitySegments,
            activitiesByAnchorID: viewModel.activitiesByAnchorID,
            liveReasoningText: viewModel.liveReasoningText,
            reasoningAnchorMessageID: viewModel.reasoningAnchorMessageID,
            liveToolCalls: viewModel.liveToolCalls,
            isReplayingLiveToolCalls: viewModel.isActiveStreamReplayConnection,
            toolCallAnchorMessageID: viewModel.toolCallAnchorMessageID,
            streamingAssistantMessageID: viewModel.streamingAssistantMessageID,
            liveTokensPerSecond: viewModel.liveTokensPerSecond,
            activeStreamRecoveryState: viewModel.activeStreamRecoveryState,
            clarificationPromptID: nil,
            hidesRunStatusAccessibility: false,
            showsThinkingAndToolCards: true,
            workingRowStartedAt: nil,
            isCompacting: false,
            requestWithdrawal: nil,
            showsScrollToBottomButton: false,
            shouldFollowLatestMessage: false,
            isDisclosureSettling: false,
            isScrolledNearBottom: true,
            activeStreamID: viewModel.activeStreamID,
            streamingScrollTrigger: { viewModel.streamingScrollTrigger },
            transcriptRelayoutScrollToken: viewModel.transcriptRelayoutScrollToken,
            completedResponseRenderID: nil,
            bottomAnchorID: "bottom",
            transcriptSpacing: 8,
            transcriptBottomInsetHeight: 0,
            scrollToBottomButtonBottomPadding: 0,
            localAttachmentPreviews: viewModel.localAttachmentPreviews,
            listeningMessageID: viewModel.listeningMessageID,
            isViewingCachedData: viewModel.isViewingCachedData,
            hasOlderMessages: viewModel.hasOlderMessages,
            isLoadingOlderMessages: viewModel.isLoadingOlderMessages,
            isRegeneratingMessage: viewModel.isRegeneratingMessage,
            isEditingMessage: viewModel.isEditingMessage,
            isForkingMessage: viewModel.isForkingMessage,
            loadAttachmentImage: { _ in nil },
            attachmentAudio: AttachmentAudioSource(
                load: { await viewModel.attachmentRawData(path: $0) }, isHost: true, loadKey: controls.attachmentLoadKey
            ),
            loadTranscriptMediaImage: { _ in nil },
            loadTranscriptMediaData: { _ in nil },
            transcriptMediaCacheNamespace: "render-budget",
            actionContext: { viewModel.actionContext(for: $0, visibleIndex: $1) },
            shouldRenderMessageRow: { $0.content?.isEmpty == false },
            onLoadMessages: {},
            onLoadOlderMessages: { false },
            onUpdateScrollMetrics: { _ in },
            onFollowEvent: { _ in },
            onDisclosureToggle: {},
            turnFolds: .none,
            terminalReplyRenderIDs: TranscriptMessageMetaPolicy.terminalReplyRenderIDs(
                transcriptMessages: transcript,
                messages: viewModel.messages,
                messageOffset: viewModel.messagesOffset,
                rendersBubble: { $0.content?.isEmpty == false },
                isStreamActive: viewModel.activeStreamID != nil,
                streamingAssistantMessageID: viewModel.streamingAssistantMessageID
            ),
            expandedTurnKeys: [],
            onToggleTurnFold: { _ in },
            onDismissKeyboard: {},
            onScrollToBottom: { _ in },
            onScrollToLatestContent: { controls.proxy = $0 },
            onPreviewAttachment: { _, _ in },
            onPreviewTranscriptMedia: { _, _ in },
            onAskHermex: controls.onAskHermex,
            onToggleListening: { _ in },
            onRegenerate: { _ in },
            onEdit: { _ in },
            onFork: { _ in },
            onCopy: { _ in },
            settledPlan: controls.settledPlan,
            settledPlanAfterRenderID: controls.settledPlanAfterRenderID,
            reader: reader
        )
        .environment(\.dynamicTypeSize, controls.dynamicTypeSize)
    }
}

@MainActor
private func replies(in view: UIView) -> [ResponseSelectionInput] {
    [view as? ResponseSelectionInput].compactMap { $0 } + view.subviews.flatMap(replies(in:))
}

private struct WidthCrossingHome: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let list: HermesSessionListView

    var body: some View {
        if horizontalSizeClass == .regular { list } else { NavigationStack { list } }
    }
}

@MainActor
final class ChatTranscriptReflowTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testRewrapKeepsTheReaderAtTheSameShareOfTheirRow() async throws {
        let viewModel = try makeViewModel(turns: 10)
        await viewModel.loadMessages()
        let rows = viewModel.displayedTranscriptMessages.map(\.renderID)
        XCTAssertEqual(rows.count, 20)
        let controls = TranscriptHostControls()
        controls.settledPlan = HermesPlan(.object(["todos": .array([
            .object(["id": .string("a"), "content": .string("Read the replies"), "status": .string("in_progress")])
        ])]))
        controls.settledPlanAfterRenderID = rows[15]
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: BudgetTranscriptHost(viewModel: viewModel, controls: controls))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await layOut(window)

        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        await layOut(window)
        let proxy = try XCTUnwrap(controls.proxy)
        let scrollView = try XCTUnwrap(transcriptScrollView(in: window))
        func span(of id: String, before next: String) async -> (top: CGFloat, height: CGFloat) {
            proxy.scrollTo(next, anchor: .top)
            await layOut(window)
            let nextTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            proxy.scrollTo(id, anchor: .top)
            await layOut(window)
            let top = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            return (top, nextTop - top - 8)
        }
        func shareAfter(in id: String, before next: String, _ rewrap: () -> Void) async -> CGFloat {
            let parked = await span(of: id, before: next)
            scrollView.setContentOffset(
                CGPoint(x: 0, y: parked.top + 0.4 * parked.height - scrollView.adjustedContentInset.top),
                animated: false
            )
            await layOut(window)
            rewrap()
            await layOut(window)
            let readingLine = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let rewrapped = await span(of: id, before: next)
            return (readingLine - rewrapped.top) / rewrapped.height
        }

        let rotated = await shareAfter(in: rows[11], before: rows[12]) { window.frame = CGRect(x: 0, y: 0, width: 844, height: 390) }
        XCTAssertEqual(rotated, 0.4, accuracy: 0.02, "Rotation moved the reader off their passage")
        let largerText = await shareAfter(in: rows[11], before: rows[12]) { controls.dynamicTypeSize = .xxxLarge }
        XCTAssertEqual(largerText, 0.4, accuracy: 0.02, "A text-size change moved the reader off their passage")
        let onPlan = await shareAfter(in: "hermes-plan", before: rows[16]) { window.frame = CGRect(x: 0, y: 0, width: 390, height: 844) }
        XCTAssertEqual(onPlan, 0.4, accuracy: 0.02, "Rotation moved the reader off the plan they were reading")
    }

    func testFindLandsOnHiddenMatchesAndStaysWhileOlderMessagesFillIn() async throws {
        let model = try makeViewModel(turns: 60, reply: "A short reply that takes a few lines on a phone, so many messages are still hidden near the match.")
        await model.loadMessages()
        let find = ChatFind()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: BudgetTranscriptHost(viewModel: model)
            .background { ChatFindDriver(find: find, model: model) }
            .environment(\.chatFind, find)
            .environment(\.sidebarFind, find))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await settle(window) { self.reply(startingWith: "Answer 59.", in: window) != nil }
        XCTAssertNil(reply(startingWith: "Answer 20.", in: window), "A chat must open without drawing its older messages")

        find.open()
        find.query = "0."
        find.search()
        await settle(window) { find.revealedTarget != nil }
        for _ in 0..<3 {
            find.step(-1)
            await settle(window) { find.revealedTarget == find.target }
        }
        await settle(window) { self.reply(startingWith: "Answer 0.", in: window) != nil }

        XCTAssertNotNil(reply(startingWith: "Answer 0.", in: window), "Older messages must fill in near the reader")
        let match = try XCTUnwrap(reply(startingWith: "Answer 20.", in: window))
        XCTAssertEqual(match.convert(match.bounds, to: window).midY, window.bounds.height * 0.35, accuracy: 60)
    }

    func testTheDrawnRowsStartWhereTheyDidWhenHistoryChanges() {
        func rows(_ indices: Range<Int>, prefix: String = "row") -> [TranscriptMessage] {
            indices.map { index in
                TranscriptMessage(loadedIndex: index, renderID: "\(prefix)-\(index)", anchorID: "\(index)",
                                  message: ChatMessage(role: "user", content: "\(index)", timestamp: nil, messageId: nil))
            }
        }
        let window = TranscriptWindow()

        XCTAssertEqual(window.start(in: rows(100..<200)) { $0.loadedIndex != 190 }, 79, "A folded row takes no space")
        XCTAssertEqual(window.start(in: rows(0..<202)) { _ in true }, 179)
        XCTAssertEqual(window.start(in: rows(0..<50, prefix: "rebuilt")) { _ in true }, 30)
    }

    func testRightToLeftReplyWithCodeStaysOnScreen() async throws {
        let viewModel = try makeViewModel(turns: 1, reply: "שלום עולם\\n\\n```\\n\(String(repeating: "ls -la ", count: 60))\\n```\\n\\nעוד טקסט")
        await viewModel.loadMessages()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(
            rootView: BudgetTranscriptHost(viewModel: viewModel).environment(\.layoutDirection, .rightToLeft)
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await layOut(window)

        func replies(in view: UIView) -> [UIView] {
            (view is ResponseSelectionInput ? [view] : []) + view.subviews.flatMap(replies(in:))
        }
        let reply = try XCTUnwrap(replies(in: window).first)
        let frame = reply.convert(reply.bounds, to: window)
        XCTAssertGreaterThanOrEqual(frame.minX, 0)
        XCTAssertLessThanOrEqual(frame.maxX, window.bounds.width)
        let scrollView = try XCTUnwrap(transcriptScrollView(in: window))
        XCTAssertLessThanOrEqual(scrollView.contentSize.width, scrollView.bounds.width)
    }

    func testNarrowForcedLeftToRightContentHugsTheRightToLeftLeadingEdge() async throws {
        var frame = CGRect.null
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: VStack(alignment: .leading) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
            Color.clear.frame(width: 100, height: 10)
                .forcedLeftToRight()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        }
        .environment(\.layoutDirection, .rightToLeft))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await layOut(window)

        XCTAssertEqual(frame.maxX, window.bounds.width, accuracy: 0.5)
    }

    func testRebuildingAnOpenToolResultKeepsItsOwnReadingPosition() async throws {
        let reader = TranscriptReader()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }

        func show(_ id: String, height: CGFloat) async throws -> UIScrollView {
            let measured = expectation(description: "Result is visible")
            let result = TranscriptLogRowBodyWindow(disclosureKey: .tool(id)) {
                Color.clear.frame(height: height)
            }
            .environment(\.transcriptDisclosures, reader.disclosures)
            .transaction { $0.animation = nil }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.containerSize.height >= TranscriptLogRowMetrics.bodyWindowHeight
            } action: { _, ready in
                if ready { measured.fulfill() }
            }
            window.rootViewController = UIHostingController(rootView: result)
            window.makeKeyAndVisible()
            await fulfillment(of: [measured], timeout: 5)
            await settle(window)
            return try XCTUnwrap(transcriptScrollView(in: window), id)
        }

        let first = try await show("first", height: 2_000)
        first.contentOffset.y = (first.contentSize.height - first.bounds.height) * 0.4
        await settle(window)
        let other = try await show("other", height: 2_000)
        XCTAssertEqual(other.contentOffset.y, 0, accuracy: 1)
        let restored = try await show("first", height: 1_200)
        XCTAssertEqual(restored.contentOffset.y, (restored.contentSize.height - restored.bounds.height) * 0.4, accuracy: 1)
    }

    func testCrossingTheWidthClassKeepsTheModelAndTheReadersPlace() async throws {
        let model = try makeViewModel(turns: 20)
        await model.loadMessages()
        let loaded = model.messages.count
        let hosted = try hostHermesHome(openChatOn: model)
        let window = hosted.window
        defer { window.isHidden = true; window.rootViewController = nil }
        func transcript() -> UIScrollView? {
            transcriptScrollView(in: window).flatMap { scrollView in
                replies(in: scrollView).contains { text(of: $0)?.hasPrefix("Answer 19.") == true } ? scrollView : nil
            }
        }
        await settle(window) { transcript() != nil }
        let compact = try XCTUnwrap(transcript())

        window.traitOverrides.horizontalSizeClass = .regular
        window.frame = CGRect(x: 0, y: 0, width: 932, height: 844)
        await settle(window) {
            guard let scrollView = transcript(), scrollView !== compact else { return false }
            return self.distanceFromBottom(of: scrollView) <= 2
        }

        XCTAssertTrue(model.followLatch.isFollowing)
        let regular = try XCTUnwrap(transcript())
        XCTAssertFalse(regular === compact, "The chat wasn't rebuilt in the regular branch")
        XCTAssertEqual(distanceFromBottom(of: regular), 0, accuracy: 2, "The follower left the live edge")

        model.followLatch.isFollowing = false
        try await parkReader(in: window, onReply: "Answer 12.")
        window.traitOverrides.horizontalSizeClass = .compact
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 844)
        await settle(window) {
            self.transcriptScrollView(in: window) !== regular
                && self.replyAtReadingLine(in: window)?.hasPrefix("Answer 12.") == true
        }
        XCTAssertFalse(transcriptScrollView(in: window) === regular, "The chat wasn't rebuilt in the compact branch")
        XCTAssertEqual(replyAtReadingLine(in: window)?.hasPrefix("Answer 12."), true, "The crossing moved the reader")
        XCTAssertTrue(hosted.continuity.model === model, "The rebuilt chat made a new model")
        XCTAssertEqual(model.messages.count, loaded, "Crossing the width class dropped loaded history")
        XCTAssertFalse(model.followLatch.isFollowing, "The rebuilt transcript's bottom re-armed follow")
    }

    func testEmptyChatOpeningKeepsTheActiveCommandSearch() async throws {
        let model = try makeViewModel(turns: 0)
        let caret = NSRange(location: 0, length: 0)
        let position = ComposerEditorPosition(
            draft: "", selection: caret, focused: false, expanded: false,
            search: ComposerToolSearch(tool: .commands, draft: "", selection: caret, text: "wor")
        )
        let (window, continuity) = try hostHermesHome(openChatOn: model, position: position)
        defer { window.isHidden = true; window.rootViewController = nil }
        await settle(window) { continuity.didApplyInitialComposerFocusPolicy }
        await layOut(window)

        func focusedField(_ view: UIView) -> UITextField? {
            if view.isFirstResponder { return view as? UITextField }
            for child in view.subviews {
                if let field = focusedField(child) { return field }
            }
            return nil
        }
        XCTAssertEqual(focusedField(window)?.text, "wor")
    }

    func testOnlyTheLastViewOnScreenStopsTheChat() throws {
        let model = try makeViewModel(turns: 1)
        let continuity = ChatContinuity()
        let onScreen = UUID(), extra = UUID(), successor = UUID()

        continuity.viewAppeared(onScreen, model: model) { _, _ in }
        continuity.viewAppeared(extra, model: model) { _, _ in }
        XCTAssertFalse(continuity.viewDisappeared(extra), "An extra view leaving stopped the chat under the one on screen")

        continuity.viewAppeared(successor, model: model) { _, _ in }
        XCTAssertFalse(continuity.viewDisappeared(onScreen))
        XCTAssertTrue(continuity.viewDisappeared(successor))
    }

    func testAReturnedWaitingSendReachesTheViewThatStays() throws {
        let model = try makeViewModel(turns: 1)
        let continuity = ChatContinuity()
        let onScreen = UUID(), extra = UUID()
        var reached: [UUID] = []

        continuity.viewAppeared(onScreen, model: model) { _, _ in reached.append(onScreen) }
        continuity.viewAppeared(extra, model: model) { _, _ in reached.append(extra) }
        _ = continuity.viewDisappeared(extra)
        model.onWaitingSendReturned?("Text", .cancelled)

        XCTAssertEqual(reached, [onScreen])
    }

    private func hostHermesHome(
        openChatOn model: ChatViewModel, position: ComposerEditorPosition? = nil
    ) throws -> (window: UIWindow, continuity: ChatContinuity) {
        let server = try XCTUnwrap(URL(string: "http://127.0.0.1:9"))
        let connection = BotConnection(id: UUID(), name: "Width test", address: server, username: "fixture", password: "fixture-only")
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        let wire = HermesSessionListWire()
        let list = SessionListViewModel(server: server, hermes: HermesSessionListSource(
            connection: connection, profile: "default", makeWire: { _ in wire }))
        let navigation = HermesSessionListNavigation()
        navigation.covers.chat = HermesSessionChat(server: server, connection: connection, target: .session(profile: "default", key: "session-abc"))
        let continuity = navigation.covers.chatContinuity
        let view = UUID()
        continuity.viewAppeared(view, model: model) { _, _ in }
        continuity.editorPosition(for: view).wrappedValue = position
        continuity.didLoadMessages = true
        let avatar = SessionsHeader.Avatar(initials: "QA", color: .blue, foreground: .white,
            servers: .init(servers: [], activeServerID: nil), openSettings: {},
            switchToServer: { _ in }, addServer: {}, manageServers: {})
        let home = HermesHome(title: "Width test", avatar: avatar, tab: .constant(.sessions))
        let container = try ModelContainer(for: CachedSession.self, CachedMessage.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let auth = AuthManager(keychain: InMemoryKeychainStore(), serverRegistry: .inMemory(),
                               hermesConnections: HermesConnections(keychain: InMemoryKeychainStore()))
        let root = WidthCrossingHome(list: HermesSessionListView(entry: entry, model: list, home: home, navigation: navigation))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .compact
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 844)
        window.rootViewController = UIHostingController(rootView: root.modelContainer(container).environment(auth))
        window.makeKeyAndVisible()
        return (window, continuity)
    }

    private func parkReader(in window: UIWindow, onReply prefix: String) async throws {
        await settle(window) { self.reply(startingWith: prefix, in: window) != nil }
        let scrollView = try XCTUnwrap(transcriptScrollView(in: window))
        let reply = try XCTUnwrap(reply(startingWith: prefix, in: window))
        let frame = reply.convert(reply.bounds, to: scrollView)
        scrollView.setContentOffset(
            CGPoint(x: 0, y: frame.minY + 0.4 * frame.height - scrollView.adjustedContentInset.top),
            animated: false
        )
        await settle(window) { self.replyAtReadingLine(in: window)?.hasPrefix(prefix) == true }
    }

    private func text(of reply: ResponseSelectionInput) -> String? {
        reply.textRange(from: reply.beginningOfDocument, to: reply.endOfDocument).flatMap(reply.text(in:))
    }

    private func reply(startingWith prefix: String, in window: UIWindow) -> ResponseSelectionInput? {
        replies(in: window).first { text(of: $0)?.hasPrefix(prefix) == true }
    }

    private func distanceFromBottom(of scrollView: UIScrollView) -> CGFloat {
        abs(scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom - scrollView.contentOffset.y)
    }

    private func replyAtReadingLine(in window: UIWindow) -> String? {
        guard let scrollView = transcriptScrollView(in: window) else { return nil }
        let line = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        return replies(in: scrollView)
            .first { let frame = $0.convert($0.bounds, to: scrollView); return frame.minY <= line && line <= frame.maxY }
            .flatMap(text(of:))
    }

    private func settle(_ window: UIWindow, until condition: @escaping @MainActor () -> Bool) async {
        let landed = expectation(description: "layout landed")
        @MainActor func check(_ remaining: Int) {
            window.layoutIfNeeded()
            if condition() || remaining == 0 { landed.fulfill(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { MainActor.assumeIsolated { check(remaining - 1) } }
        }
        check(250)
        await fulfillment(of: [landed], timeout: 10)
    }

    private func layOut(_ window: UIWindow) async {
        for _ in 0..<3 {
            await Task.yield()
            window.rootViewController?.view.setNeedsLayout()
            window.layoutIfNeeded()
        }
    }

    private func transcriptScrollView(in window: UIWindow) -> UIScrollView? {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            [view as? UIScrollView].compactMap { $0 } + view.subviews.flatMap(scrollViews(in:))
        }
        return scrollViews(in: window).max { $0.contentSize.height < $1.contentSize.height }
    }

    private func makeViewModel(turns count: Int, reply customReply: String? = nil) throws -> ChatViewModel {
        let paragraph = "This settled reply wraps across many lines at phone width and far fewer at the capped reading width, so a rewrap changes every row height above the reader."
        let reply = customReply ?? (0..<5).map { "Paragraph \($0). " + paragraph }.joined(separator: "\\n\\n")
        let turns = (0..<count).map { index in
            """
            {"role": "user", "content": "Question \(index)", "timestamp": \(1_770_000_000 + index * 10), "message_id": "user-\(index)"},
            {"role": "assistant", "content": "Answer \(index). \(reply)", "timestamp": \(1_770_000_005 + index * 10), "message_id": "assistant-\(index)"}
            """
        }
        let session = #"{"session": {"session_id": "session-abc", "title": "Reflow", "messages": ["#
            + turns.joined(separator: ",") + "]}}"
        MockURLProtocol.requestHandler = { request in apiTestJSONResponse(session, for: request) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let server = try XCTUnwrap(URL(string: "https://example.test"))
        return ChatViewModel(
            session: SessionSummary(sessionId: "session-abc", title: "Reflow", workspace: "/tmp/workspace"),
            server: server,
            client: APIClient(baseURL: server, session: URLSession(configuration: configuration)),
            streamClient: PacingSpySSEStreamingClient(),
            approvalStreamClient: PacingSpySSEStreamingClient(),
            clarifyStreamClient: PacingSpySSEStreamingClient()
        )
    }
}
