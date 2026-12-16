import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import SwiftUI
import UniformTypeIdentifiers
@testable import HermesMobile

@MainActor final class ChatFindTests: XCTestCase {
    func testFindVisitsMatchingMessagesOnceAndWrapsWithinTheSelectedSpeaker() async throws {
        let rows = [
            ChatMessage(role: "user", content: "Café CAFÉ", timestamp: nil, messageId: "prompt"),
            ChatMessage(role: "tool", content: "cafe", timestamp: nil, messageId: "tool"),
            ChatMessage(role: "assistant", content: "Ready", timestamp: nil, messageId: "reason", reasoning: "cafe"),
            ChatMessage(role: "assistant", content: "By the café.", timestamp: nil, messageId: "reply"),
            ChatMessage(role: "assistant", content: "New cafe", timestamp: nil, messageId: "stream")
        ].enumerated().map { index, message in
            TranscriptMessage(loadedIndex: index, renderID: "row-\(index)", anchorID: message.id, message: message)
        }
        let find = ChatFind()
        find.open()
        find.query = "CAFE"
        find.search()
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: "stream", hidesAttachmentPaths: true)
        XCTAssertEqual(find.visible.map(\.id), ["row-0", "row-3", "row-4"])
        XCTAssertTrue(try XCTUnwrap(find.visible.last).isWriting)
        find.speaker = .assistant
        find.select("row-3")
        find.step(-1)
        XCTAssertEqual(find.target?.renderID, "row-4")
        find.step(1)
        XCTAssertEqual(find.target?.renderID, "row-3")
    }

    func testAReplyArrivingInOneUpdateOffersANewMatchWithoutMovingTheReader() async throws {
        let rows = ["The first stop", "The next stop"].enumerated().map { index, text in
            let message = ChatMessage(role: "assistant", content: text, timestamp: nil, messageId: "reply-\(index)")
            return TranscriptMessage(loadedIndex: index, renderID: message.id, anchorID: message.id, message: message)
        }
        let find = ChatFind()
        find.open()
        find.query = "stop"
        let request = try XCTUnwrap(find.request)
        await find.run(request, rows: [rows[0]], streamingID: nil, hidesAttachmentPaths: true)
        find.select(rows[0].renderID)
        await find.run(request, rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        await find.updateStream(rows[1], for: request, hidesAttachmentPaths: true)
        XCTAssertFalse(try XCTUnwrap(find.visible.last).isWriting)
        XCTAssertEqual(find.target?.renderID, rows[0].renderID)
        find.select(try XCTUnwrap(find.newMatchID))
        XCTAssertEqual(find.target?.renderID, rows[1].renderID)
        XCTAssertNil(find.newMatchID)
    }

    func testCodeHighlightSpansSegmentsWithLocalUTF16Offsets() {
        let highlight = TranscriptHighlight(term: "xyz", selected: true)
        let offsets = highlight.segmentOffsets(in: ["📍X", "YZ next"])
        XCTAssertEqual(offsets, [IndexSet(integer: 2), IndexSet(integersIn: 0..<2)])
    }

    func testSessionHitWaitsForTheOriginalSpeakerThenKeepsBothSpeakersInReach() async throws {
        let rows = [
            ChatMessage(role: "user", content: "Is the tunnel open?", timestamp: nil, messageId: "prompt"),
            ChatMessage(role: "user", content: "What about the tunnel tomorrow?", timestamp: nil, messageId: "later"),
            ChatMessage(role: "assistant", content: "> Is the tunnel open?\n\nYes.", timestamp: nil, messageId: "reply")
        ].enumerated().map { index, message in
            TranscriptMessage(loadedIndex: index, renderID: message.id, anchorID: message.id, message: message)
        }
        let find = ChatFind()
        find.open(SessionSearchExcerpt(hermesSnippet: "Is the >>>tunnel<<< open?", query: "tunnel", isFromUser: true))
        await find.run(try XCTUnwrap(find.request), rows: Array(rows.dropFirst()), streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertNil(find.target)
        XCTAssertNotNil(find.pendingExcerpt)
        find.refresh()
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertEqual(find.target?.renderID, rows.first?.renderID)
        find.step(-1)
        XCTAssertEqual(find.target?.renderID, rows.last?.renderID)
    }

    func testFindKeepsTheTypedQueryWhenHermesExpandsAPrefixInsideAnAttachment() async throws {
        let find = ChatFind()
        find.open(SessionSearchExcerpt(
            hermesSnippet: "Review this [Attached files: /tmp/>>>JuniperLedger<<</>>>report<<<.pdf]",
            query: "juni rep", isFromUser: true
        ))
        XCTAssertEqual(find.query, "juni rep")
        let message = ChatMessage(role: "user", content: "Review this [Attached files: /tmp/JuniperLedger/report.pdf]",
                                  timestamp: nil, messageId: "prompt")
        let row = TranscriptMessage(loadedIndex: 0, renderID: message.id, anchorID: message.id, message: message)
        await find.run(try XCTUnwrap(find.request), rows: [row], streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertTrue(find.visible.isEmpty)
        await find.run(try XCTUnwrap(find.request), rows: [row], streamingID: nil, hidesAttachmentPaths: false)
        XCTAssertEqual(find.target?.renderID, row.renderID)
        XCTAssertEqual(find.query, "juni rep")
    }

    func testSessionHitInsideAnAttachmentKeepsTheRightPromptSelectedWithoutShowingItsPath() async throws {
        let messages = ["Cedar Lake", "Cedar Grove"].map { (folder: String) in
            HermesChatTurnCoordinator.displayed(ChatMessage(
                role: "user", content: "Read this\n\n@file:`/tmp/\(folder)/guide.pdf`", timestamp: nil, messageId: folder
            ))
        }
        let rows = ChatViewModel.transcriptMessages(from: messages)
        let find = ChatFind()
        find.open(SessionSearchExcerpt(
            hermesSnippet: "Read this\n\n@file:`/tmp/>>>Cedar<<< Lake/guide.pdf`", query: "ced", isFromUser: true
        ))
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertEqual(find.target?.renderID, rows.first?.renderID)
        XCTAssertEqual(find.visible.map(\.excerpt), ["Read this"])
        XCTAssertEqual(find.query, "ced")

        find.refresh()
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertEqual(find.target?.renderID, rows.first?.renderID)
        find.query = "Lake"
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertTrue(find.visible.isEmpty)
    }

    func testRepeatedSessionExcerptLeavesBothOccurrencesForTheReaderToChoose() async throws {
        let rows = ["Snow at Pine Ridge?", "Snow at\nPine Ridge?"].enumerated().map { index, text in
            let message = ChatMessage(role: "user", content: text, timestamp: nil, messageId: "prompt-\(index)")
            return TranscriptMessage(loadedIndex: index, renderID: message.id, anchorID: message.id, message: message)
        }
        let find = ChatFind()
        find.open(SessionSearchExcerpt(hermesSnippet: "Snow at Pine >>>Ridge<<<?", query: "Ridge", isFromUser: true))
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertNil(find.pendingExcerpt)
        XCTAssertNil(find.target)
        XCTAssertEqual(find.visible.map(\.id), rows.map(\.renderID))
        find.refresh()
        await find.run(try XCTUnwrap(find.request), rows: rows, streamingID: nil, hidesAttachmentPaths: true)
        XCTAssertNil(find.target)
        find.select(rows[0].renderID)
        XCTAssertEqual(find.target?.renderID, rows[0].renderID)
        XCTAssertTrue(find.returnsToSessions)
    }
}

final class TranscriptMessageTests: XCTestCase {
    @MainActor
    func testOnlyTheTrailingThinkingSegmentIsLive() {
        let first = LiveActivitySegment(id: "first", kind: .reasoning, range: 0..<3)
        let tools = LiveActivitySegment(id: "tools", kind: .tools, range: 0..<1)
        let second = LiveActivitySegment(id: "second", kind: .reasoning, range: 3..<6)
        func cards(_ segments: [LiveActivitySegment], stream: String? = "stream") -> LiveTranscriptActivityCards {
            LiveTranscriptActivityCards(segments: segments, reasoning: "onetwo", tools: [], streamID: stream, isReplaying: false)
        }
        XCTAssertEqual(cards([first]).liveReasoningID, "first")
        XCTAssertNil(cards([first, tools]).liveReasoningID, "a tool closes thinking immediately")
        XCTAssertEqual(cards([first, tools, second]).liveReasoningID, "second")
        XCTAssertNil(cards([first, tools, second], stream: nil).liveReasoningID, "completion settles all thinking")
    }

    func testOrderedReasoningStillStripsVisibleAssistantEchoes() {
        let answer = "This is the final answer, not a separate thought."
        let groups = [ReasoningGroup(id: "round", anchorMessageID: "reply", text: "Inspect.\n\n" + answer, activityOrder: 0)]
        let displayed = ChatViewModel.reasoningDisplayGroups(
            messages: [ChatMessage(role: "assistant", content: answer, timestamp: nil, messageId: "reply")],
            archivedGroups: groups
        )
        XCTAssertEqual(displayed.map(\.text), ["Inspect."])
        XCTAssertEqual(displayed.map(\.id), ["round"])
        XCTAssertEqual(displayed.map(\.activityOrder), [0])
    }

    func testLiveSegmentsStayWithTheirOwnAnchorAfterInterruptSeparatesThem() {
        let tool = LiveActivitySegment(id: "tool", kind: .tools, range: 0..<1)
        let reasoning = LiveActivitySegment(id: "reasoning", kind: .reasoning, range: 0..<3)
        func segments(on anchor: String) -> [String] {
            [tool, reasoning].filter {
                $0.belongs(to: anchor, reasoningAnchorMessageID: "new-reply", toolCallAnchorMessageID: "old-reply")
            }.map(\.id)
        }

        XCTAssertEqual(segments(on: "old-reply"), ["tool"])
        XCTAssertEqual(segments(on: "new-reply"), ["reasoning"])
    }

    func testMessageReasoningIsKeptUnlessAnArchivedSegmentRepeatsIt() {
        func displayed(loaded: String, archived: String) -> [ReasoningGroup] {
            ChatViewModel.reasoningDisplayGroups(
                messages: [ChatMessage(role: "assistant", content: "Done", timestamp: nil, messageId: "reply", reasoning: loaded)],
                archivedGroups: [ReasoningGroup(id: "archived", anchorMessageID: "reply", text: archived, activityOrder: 0)]
            )
        }

        let suffix = displayed(loaded: "Loaded reasoning", archived: "New suffix")
        XCTAssertEqual(TranscriptActivity.ordered(reasoning: suffix, tools: []).compactMap { activity -> String? in
            if case .reasoning(let group) = activity { return group.text }
            return nil
        }, ["Loaded reasoning", "New suffix"])
        XCTAssertEqual(displayed(loaded: "Complete reasoning", archived: "Complete reasoning").map(\.id), ["archived"])
    }

    func testTranscriptMessagesHideToolRowsAndPreserveLoadedIndices() {
        let messages = [
            ChatMessage(role: "user", content: "Plan it", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "Working on it", timestamp: 2, messageId: "a1"),
            ChatMessage(
                role: "tool",
                content: #"{"success":true,"diff":"..."}"#,
                timestamp: 3,
                messageId: "t1",
                toolCallId: "tool-1"
            ),
            ChatMessage(role: "assistant", content: "Done. Here's what changed.", timestamp: 4, messageId: "a2")
        ]

        let transcriptMessages = ChatViewModel.transcriptMessages(from: messages)

        XCTAssertEqual(transcriptMessages.map(\.loadedIndex), [0, 1, 3])
        XCTAssertEqual(transcriptMessages.map(\.message.id), ["u1", "a1", "a2"])
    }

    func testTranscriptMessagesDropEmptyBlocksButKeepAssistantActivity() {
        let messages = [
            ChatMessage(role: "user", content: "Use tools", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "  ", timestamp: 2, messageId: "empty"),
            ChatMessage(
                role: "assistant",
                content: "",
                timestamp: 3,
                messageId: "reasoning",
                reasoning: "Inspecting the transcript"
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 4,
                messageId: "tool-call",
                toolCalls: [.object(["id": .string("call-1")])]
            )
        ]

        let transcriptMessages = ChatViewModel.transcriptMessages(from: messages)

        XCTAssertEqual(transcriptMessages.map(\.message.id), ["u1", "reasoning", "tool-call"])
    }

    func testTranscriptMessagesDropShellsAfterActivityGroupingAndReasoningDeduplication() {
        func assistant(_ id: String, reasoning: String?, toolID: String) -> ChatMessage {
            ChatMessage(
                role: "assistant",
                content: "",
                timestamp: 2,
                messageId: id,
                toolCalls: [
                    .object([
                        "id": .string(toolID),
                        "function": .object([
                            "name": .string("browser_console"),
                            "arguments": .string("{}")
                        ])
                    ])
                ],
                reasoning: reasoning
            )
        }

        func toolResult(_ id: String) -> ChatMessage {
            ChatMessage(
                role: "tool",
                content: "result",
                timestamp: 3,
                messageId: "result-\(id)",
                toolCallId: id
            )
        }

        let messages = [
            ChatMessage(role: "user", content: "Inspect the app", timestamp: 1, messageId: "u1"),
            assistant("a1", reasoning: "First visible thought", toolID: "call-1"),
            toolResult("call-1"),
            assistant("a2", reasoning: nil, toolID: "call-2"),
            toolResult("call-2"),
            assistant("a3", reasoning: nil, toolID: "call-3"),
            toolResult("call-3"),
            assistant("a4", reasoning: "Repeated thought", toolID: "call-4"),
            toolResult("call-4"),
            assistant("a5", reasoning: "Repeated thought", toolID: "call-5"),
            toolResult("call-5")
        ]

        let transcriptMessages = ChatViewModel.transcriptMessages(from: messages)

        XCTAssertEqual(transcriptMessages.map(\.message.id), ["u1", "a1", "a5"])
    }

    func testTranscriptMessagesCanHideActiveStreamingAssistantTurn() {
        let messages = [
            ChatMessage(role: "user", content: "Use tools", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "", timestamp: 2, messageId: "stream-1"),
            ChatMessage(
                role: "tool",
                content: #"{"success":true}"#,
                timestamp: 3,
                messageId: "t1",
                toolCallId: "tool-1"
            ),
            ChatMessage(role: "assistant", content: "Older answer", timestamp: 4, messageId: "a2")
        ]

        let transcriptMessages = ChatViewModel.transcriptMessages(
            from: messages,
            hidingStreamingAssistantID: "stream-1"
        )

        XCTAssertEqual(transcriptMessages.map(\.loadedIndex), [0, 3])
        XCTAssertEqual(transcriptMessages.map(\.message.id), ["u1", "a2"])
    }

    func testTranscriptMessagesKeepStreamingAssistantAnchorStableAcrossContentUpdates() {
        let initialMessages = [
            ChatMessage(role: "user", content: "Write a long answer", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "", timestamp: 2, messageId: "stream-1")
        ]
        let updatedMessages = [
            ChatMessage(role: "user", content: "Write a long answer", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "First streamed token.", timestamp: 2, messageId: "stream-1")
        ]

        let initialTranscriptMessages = ChatViewModel.transcriptMessages(
            from: initialMessages,
            preservingEmptyAssistantID: "stream-1"
        )
        let updatedTranscriptMessages = ChatViewModel.transcriptMessages(
            from: updatedMessages,
            preservingEmptyAssistantID: "stream-1"
        )

        XCTAssertEqual(initialTranscriptMessages.map(\.anchorID), ["u1", "stream-1"])
        XCTAssertEqual(updatedTranscriptMessages.map(\.anchorID), ["u1", "stream-1"])
        XCTAssertEqual(initialTranscriptMessages.map(\.id), updatedTranscriptMessages.map(\.id))
        XCTAssertEqual(initialTranscriptMessages.map(\.loadedIndex), updatedTranscriptMessages.map(\.loadedIndex))
    }

    func testTranscriptMessagesKeepRenderIDStableWhenServerReplacesStreamingAssistantID() {
        let streamingMessages = [
            ChatMessage(role: "user", content: "Finish the summary", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "Working summary", timestamp: 2, messageId: "stream-1")
        ]
        let completedMessages = [
            ChatMessage(role: "user", content: "Finish the summary", timestamp: 1, messageId: "u1"),
            ChatMessage(role: "assistant", content: "Final summary", timestamp: 2, messageId: "assistant-1")
        ]

        let streamingTranscriptMessages = ChatViewModel.transcriptMessages(from: streamingMessages)
        let completedTranscriptMessages = ChatViewModel.transcriptMessages(from: completedMessages)

        XCTAssertEqual(streamingTranscriptMessages.map(\.id), completedTranscriptMessages.map(\.id))
        XCTAssertEqual(streamingTranscriptMessages.map(\.anchorID), ["u1", "stream-1"])
        XCTAssertEqual(completedTranscriptMessages.map(\.anchorID), ["u1", "assistant-1"])
    }

    func testTranscriptMessagesUseRawAnchorForNilMessageIDsIndependentOfContent() {
        let initialMessages = [
            ChatMessage(role: "user", content: "Hello", timestamp: 1, messageId: nil),
            ChatMessage(role: "assistant", content: "", timestamp: 2, messageId: nil)
        ]
        let updatedMessages = [
            ChatMessage(role: "user", content: "Hello", timestamp: 1, messageId: nil),
            ChatMessage(role: "assistant", content: "A streamed response.", timestamp: 2, messageId: nil)
        ]

        let initialTranscriptMessages = ChatViewModel.transcriptMessages(
            from: initialMessages,
            messageOffset: 10,
            preservingEmptyAssistantID: "raw:11"
        )
        let updatedTranscriptMessages = ChatViewModel.transcriptMessages(
            from: updatedMessages,
            messageOffset: 10,
            preservingEmptyAssistantID: "raw:11"
        )

        XCTAssertEqual(initialTranscriptMessages.map(\.anchorID), ["raw:10", "raw:11"])
        XCTAssertEqual(updatedTranscriptMessages.map(\.anchorID), ["raw:10", "raw:11"])
        XCTAssertEqual(initialTranscriptMessages.map(\.id), updatedTranscriptMessages.map(\.id))
    }

    func testTranscriptMessagesKeepRenderIDsStableWhenOlderMessagesPrepend() {
        let initialWindow = [
            ChatMessage(role: "assistant", content: "Earlier answer", timestamp: 1, messageId: "a1"),
            ChatMessage(role: "user", content: "Follow up", timestamp: 2, messageId: "u2"),
            ChatMessage(role: "assistant", content: "Latest answer", timestamp: 3, messageId: "a2")
        ]
        let expandedWindow = [
            ChatMessage(role: "user", content: "First question", timestamp: 0, messageId: "u1"),
            ChatMessage(role: "assistant", content: "Earlier answer", timestamp: 1, messageId: "a1"),
            ChatMessage(role: "user", content: "Follow up", timestamp: 2, messageId: "u2"),
            ChatMessage(role: "assistant", content: "Latest answer", timestamp: 3, messageId: "a2")
        ]

        let initialTranscriptMessages = ChatViewModel.transcriptMessages(
            from: initialWindow,
            messageOffset: 1
        )
        let expandedTranscriptMessages = ChatViewModel.transcriptMessages(
            from: expandedWindow,
            messageOffset: 0
        )

        XCTAssertEqual(initialTranscriptMessages.map(\.id), ["transcript:1", "transcript:2", "transcript:3"])
        XCTAssertEqual(expandedTranscriptMessages.map(\.id), ["transcript:0", "transcript:1", "transcript:2", "transcript:3"])

        let initialRenderIDsByMessageID = Dictionary(
            uniqueKeysWithValues: initialTranscriptMessages.compactMap { transcriptMessage in
                transcriptMessage.message.messageId.map { ($0, transcriptMessage.id) }
            }
        )
        for expandedTranscriptMessage in expandedTranscriptMessages {
            guard let messageID = expandedTranscriptMessage.message.messageId,
                  let initialRenderID = initialRenderIDsByMessageID[messageID]
            else { continue }

            XCTAssertEqual(
                expandedTranscriptMessage.id,
                initialRenderID,
                "renderID should stay stable for message \(messageID)"
            )
        }
    }
}

final class ChatTranscriptDisplaySettingsTests: XCTestCase {
    func testWorkingRowShowsForActiveRunOnly() {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertEqual(
            ChatWorkingRowPolicy.startedAt(
                activeRunStartedAt: startedAt,
                isCancellingStream: false,
                hasPendingClarificationPrompt: false
            ),
            startedAt
        )
        XCTAssertNil(ChatWorkingRowPolicy.startedAt(
            activeRunStartedAt: nil,
            isCancellingStream: false,
            hasPendingClarificationPrompt: false
        ))
    }

    func testWorkingRowHidesWhileStoppingOrAwaitingClarification() {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertNil(ChatWorkingRowPolicy.startedAt(
            activeRunStartedAt: startedAt,
            isCancellingStream: true,
            hasPendingClarificationPrompt: false
        ))
        XCTAssertNil(ChatWorkingRowPolicy.startedAt(
            activeRunStartedAt: startedAt,
            isCancellingStream: false,
            hasPendingClarificationPrompt: true
        ))
    }

    func testWorkingElapsedLabelUsesCompactUnits() {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertEqual(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: startedAt), "0s")
        XCTAssertEqual(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: startedAt.addingTimeInterval(5.9)), "5s")
        XCTAssertEqual(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: startedAt.addingTimeInterval(64)), "1m 4s")
        XCTAssertEqual(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: startedAt.addingTimeInterval(3_723)), "1h 2m 3s")
        XCTAssertEqual(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: startedAt.addingTimeInterval(-30)), "0s")
        XCTAssertEqual(
            ChatWorkingElapsedFormatter.spokenLabel(startedAt: startedAt, now: startedAt.addingTimeInterval(64)),
            "1 minute, 4 seconds"
        )
    }

    func testStreamingBubbleRenderingDoesNotMatchNilMessageIDs() {
        XCTAssertFalse(ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
            hasActiveStream: true,
            messageRole: "user",
            messageID: nil,
            streamingAssistantMessageID: nil
        ))

        XCTAssertFalse(ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
            hasActiveStream: true,
            messageRole: "assistant",
            messageID: nil,
            streamingAssistantMessageID: nil
        ))
    }

    func testStreamingBubbleRenderingMatchesActiveStreamingAssistant() {
        XCTAssertTrue(ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
            hasActiveStream: true,
            messageRole: "assistant",
            messageID: "stream-1",
            streamingAssistantMessageID: "stream-1"
        ))

        XCTAssertFalse(ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
            hasActiveStream: true,
            messageRole: "assistant",
            messageID: "assistant-1",
            streamingAssistantMessageID: "stream-1"
        ))
    }

    func testThinkingAndToolCardsMigrationMapsEveryLegacyCombination() throws {
        let cases: [(shows: Bool, thinking: Bool, tools: Bool, expected: ThinkingAndToolCards)] = [
            (false, false, false, .hidden), (false, true, false, .hidden),
            (false, false, true, .hidden), (false, true, true, .hidden),
            (true, false, false, .collapsed), (true, true, false, .expanded),
            (true, false, true, .expanded), (true, true, true, .expanded),
        ]
        for item in cases {
            let defaults = try makeDefaults()
            defaults.set(item.shows, forKey: "chatTranscript.showsThinkingAndToolCards")
            defaults.set(item.thinking, forKey: "chatTranscript.thinkingCardsStartExpanded")
            defaults.set(item.tools, forKey: "chatTranscript.toolCardsStartExpanded")

            ChatTranscriptDisplaySettings.migrateThinkingAndToolCards(in: defaults)

            XCTAssertEqual(defaults.string(forKey: "chatTranscript.thinkingAndToolCards"), item.expected.rawValue, "\(item)")
            XCTAssertNil(defaults.object(forKey: "chatTranscript.showsThinkingAndToolCards"))
            XCTAssertNil(defaults.object(forKey: "chatTranscript.thinkingCardsStartExpanded"))
            XCTAssertNil(defaults.object(forKey: "chatTranscript.toolCardsStartExpanded"))
        }
    }

    func testThinkingAndToolCardsMigrationTreatsUnsetShowToggleAsOn() throws {
        let defaults = try makeDefaults()
        defaults.set(true, forKey: "chatTranscript.toolCardsStartExpanded")

        ChatTranscriptDisplaySettings.migrateThinkingAndToolCards(in: defaults)

        XCTAssertEqual(defaults.string(forKey: "chatTranscript.thinkingAndToolCards"), "expanded")
    }

    func testThinkingAndToolCardsMigrationKeepsAChoiceAlreadyMade() throws {
        let defaults = try makeDefaults()
        defaults.set("hidden", forKey: "chatTranscript.thinkingAndToolCards")
        defaults.set(true, forKey: "chatTranscript.thinkingCardsStartExpanded")

        ChatTranscriptDisplaySettings.migrateThinkingAndToolCards(in: defaults)

        XCTAssertEqual(defaults.string(forKey: "chatTranscript.thinkingAndToolCards"), "hidden")
        XCTAssertNil(defaults.object(forKey: "chatTranscript.thinkingCardsStartExpanded"))
    }

    func testThinkingAndToolCardsMigrationLeavesAFreshInstallOnTheDefault() throws {
        let defaults = try makeDefaults()

        ChatTranscriptDisplaySettings.migrateThinkingAndToolCards(in: defaults)

        XCTAssertNil(defaults.object(forKey: "chatTranscript.thinkingAndToolCards"))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "TranscriptDisplayModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testAssistantTurnHeaderIsOnlyTheResponseSpeedMarker() {
        XCTAssertTrue(ChatTranscriptDisplaySettings.showsAssistantTurnHeader(
            role: "assistant",
            hasTextContent: true,
            showsResponseSpeed: true,
            hasResponseSpeed: true
        ))
        XCTAssertFalse(ChatTranscriptDisplaySettings.showsAssistantTurnHeader(
            role: "assistant",
            hasTextContent: true,
            showsResponseSpeed: false,
            hasResponseSpeed: true
        ))
    }

    func testAssistantTurnHeaderHiddenForNonAssistantRoles() {
        for role in ["user", "system", "tool", "local_assistant", "local_notice"] {
            XCTAssertFalse(
                ChatTranscriptDisplaySettings.showsAssistantTurnHeader(
                    role: role,
                    hasTextContent: true,
                    showsResponseSpeed: true,
                    hasResponseSpeed: true
                ),
                "Header must not render for role \(role)"
            )
        }

        XCTAssertFalse(ChatTranscriptDisplaySettings.showsAssistantTurnHeader(
            role: nil,
            hasTextContent: true,
            showsResponseSpeed: true,
            hasResponseSpeed: true
        ))
    }

    func testContentWithoutAttachedFilesMarkerStripsTrailingMarker() {
        let sent = "Analyze these files\n\n[Attached files: /tmp/workspace/sample.html, /tmp/workspace/image.jpg]"
        XCTAssertEqual(
            MessageAttachment.contentWithoutAttachedFilesMarker(in: sent),
            "Analyze these files"
        )
    }

    func testContentWithoutAttachedFilesMarkerReturnsEmptyForAttachmentOnlyMessage() {
        let sent = "\n\n[Attached files: /tmp/workspace/image.jpg]"
        XCTAssertEqual(MessageAttachment.contentWithoutAttachedFilesMarker(in: sent), "")
    }

    func testContentWithoutAttachedFilesMarkerIgnoresMarkerWithTrailingText() {
        let content = "hello\n\n[Attached files: /tmp/a.png] and then more text"
        XCTAssertEqual(MessageAttachment.contentWithoutAttachedFilesMarker(in: content), content)
    }
}

final class ChatActiveRunStatusPolicyTests: XCTestCase {
    func testStatusHidesWhenTranscriptBottomIsVisible() {
        XCTAssertNil(ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: true,
            activeStreamRecoveryState: .idle,
            isCancellingStream: false,
            isScrolledNearBottom: true,
            activeRunStartedAt: nil
        ))
    }

    func testStatusShowsActiveRunWhenScrolledAwayFromBottom() {
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: true,
            activeStreamRecoveryState: .idle,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil
        )

        XCTAssertEqual(presentation?.kind, .active)
        XCTAssertEqual(presentation?.label(now: Date()), "Hermes is working")
    }

    func testStatusShowsStartingBeforeStreamIDExists() {
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: true,
            hasActiveStream: false,
            activeStreamRecoveryState: .idle,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil
        )

        XCTAssertEqual(presentation?.kind, .starting)
    }

    func testStatusPrioritizesRecoveryStateOverGenericActiveRun() {
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: true,
            activeStreamRecoveryState: .reconnecting,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil
        )

        XCTAssertEqual(presentation?.kind, .reconnecting)
        XCTAssertEqual(presentation?.accessibilityLabel(now: Date()), "Hermes is reconnecting the response stream")
    }

    func testStatusPrioritizesCancellationOverOtherStates() {
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: true,
            hasActiveStream: true,
            activeStreamRecoveryState: .checking,
            isCancellingStream: true,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil
        )

        XCTAssertEqual(presentation?.kind, .stopping)
    }

    func testStatusHidesWhenIdleAndNoRunIsStarting() {
        XCTAssertNil(ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: false,
            activeStreamRecoveryState: .idle,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil
        ))
    }

    func testActivePresentationShowsElapsedSinceRunStart() {
        let now = Date(timeIntervalSince1970: 1_700_000_133)
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: true,
            activeStreamRecoveryState: .idle,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: now.addingTimeInterval(-133)
        )

        XCTAssertEqual(presentation?.label(now: now), "Hermes is working · 2m 13s")
        XCTAssertEqual(
            presentation?.accessibilityLabel(now: now),
            "Hermes has been working for 2 minutes, 13 seconds"
        )
    }

    func testActivePresentationCarriesTheCompactingLineWhileCompacting() {
        let now = Date(timeIntervalSince1970: 1_700_000_133)
        func presentation(isCompacting: Bool) -> ChatActiveRunStatusPresentation? {
            ChatActiveRunStatusPolicy.presentation(
                isStartingChat: false,
                hasActiveStream: true,
                activeStreamRecoveryState: .idle,
                isCancellingStream: false,
                isScrolledNearBottom: false,
                activeRunStartedAt: now.addingTimeInterval(-133),
                isCompacting: isCompacting
            )
        }
        let compacting = presentation(isCompacting: true)
        let working = presentation(isCompacting: false)

        XCTAssertEqual(compacting?.isCompacting, true)
        XCTAssertNotEqual(compacting?.label(now: now), working?.label(now: now))
        XCTAssertNotEqual(compacting?.accessibilityLabel(now: now), working?.accessibilityLabel(now: now))
        XCTAssertEqual(
            compacting?.label(now: now),
            ChatWorkingRowLabel.text(startedAt: now.addingTimeInterval(-133), now: now, isCompacting: true),
            "the pill and the transcript's tail row read the same"
        )
    }

    func testRecoveryKindsIgnoreRunStart() {
        let now = Date(timeIntervalSince1970: 1_700_000_133)
        let expectations: [(ActiveStreamRecoveryState, String)] = [
            (.checking, "Checking stream"),
            (.reconnecting, "Reconnecting stream")
        ]

        for (recoveryState, expectedLabel) in expectations {
            let presentation = ChatActiveRunStatusPolicy.presentation(
                isStartingChat: false,
                hasActiveStream: true,
                activeStreamRecoveryState: recoveryState,
                isCancellingStream: false,
                isScrolledNearBottom: false,
                activeRunStartedAt: now.addingTimeInterval(-133)
            )

            XCTAssertEqual(presentation?.label(now: now), expectedLabel)
            XCTAssertNil(presentation?.startedAt, "\(recoveryState) must not tick an elapsed counter")
        }
    }

    func testWaitingForNetworkMapsToItsOwnKind() {
        let now = Date(timeIntervalSince1970: 1_700_000_133)
        let presentation = ChatActiveRunStatusPolicy.presentation(
            isStartingChat: false,
            hasActiveStream: true,
            activeStreamRecoveryState: .waitingForNetwork,
            isCancellingStream: false,
            isScrolledNearBottom: false,
            activeRunStartedAt: now.addingTimeInterval(-133)
        )

        XCTAssertEqual(presentation?.kind, .waitingForNetwork)
        XCTAssertEqual(presentation?.label(now: now), "Waiting for network")
        XCTAssertNil(presentation?.startedAt)
    }
}

final class ChatMessageTimestampFormatterTests: XCTestCase {
    private let fixedTimestamp: Double = 1_609_510_440
    private let utc = TimeZone(identifier: "UTC")!

    func testFormatsTwelveHourLocaleAsShortTime() {
        let result = ChatMessageTimestampFormatter.shortTime(
            forUnixTimestamp: fixedTimestamp,
            locale: Locale(identifier: "en_US"),
            timeZone: utc
        )

        XCTAssertNotNil(result)
        XCTAssertTrue(result?.contains("2:14") == true, "Expected 12h time, got \(result ?? "nil")")
        XCTAssertTrue(result?.contains("PM") == true, "Expected PM marker, got \(result ?? "nil")")
    }

    func testFormatsTwentyFourHourLocaleAsShortTime() {
        let result = ChatMessageTimestampFormatter.shortTime(
            forUnixTimestamp: fixedTimestamp,
            locale: Locale(identifier: "en_GB"),
            timeZone: utc
        )

        XCTAssertNotNil(result)
        XCTAssertTrue(result?.contains("14:14") == true, "Expected 24h time, got \(result ?? "nil")")
        XCTAssertFalse(result?.contains("PM") == true, "24h time must not carry a PM marker")
    }

    func testReturnsNilForNonFiniteTimestamp() {
        XCTAssertNil(ChatMessageTimestampFormatter.shortTime(forUnixTimestamp: .nan))
        XCTAssertNil(ChatMessageTimestampFormatter.shortTime(forUnixTimestamp: .infinity))
    }
}

final class ResponseSpeedFormatterTests: XCTestCase {
    func testFormatsOneDecimalWithCompactAndAccessibleUnits() {
        let locale = Locale(identifier: "en_US")

        XCTAssertEqual(ResponseSpeedFormatter.compactText(12.34, locale: locale), "12.3 t/s")
        XCTAssertEqual(
            ResponseSpeedFormatter.accessibilityText(12.34, locale: locale),
            "12.3 tokens per second"
        )
    }

    func testReturnsNilForMissingNonPositiveOrNonFiniteValues() {
        XCTAssertNil(ResponseSpeedFormatter.compactText(nil))
        XCTAssertNil(ResponseSpeedFormatter.compactText(0))
        XCTAssertNil(ResponseSpeedFormatter.compactText(-1))
        XCTAssertNil(ResponseSpeedFormatter.compactText(.infinity))
        XCTAssertNil(ResponseSpeedFormatter.compactText(.nan))
    }
}

final class ClarificationRequestPresentationTests: XCTestCase {
    func testBarSummaryIsFirstNonEmptyLineOfQuestion() {
        XCTAssertEqual(ClarificationRequestBar.summary(for: "Which branch?"), "Which branch?")
        XCTAssertEqual(
            ClarificationRequestBar.summary(for: "\n  Which branch should I use?  \n1. main\n2. release"),
            "Which branch should I use?"
        )
        XCTAssertEqual(ClarificationRequestBar.summary(for: "   "), "")
    }

    func testHeightPolicyFitsContentWithoutGrowingTheCard() {
        XCTAssertEqual(
            ClarificationRequestHeightPolicy.bodyHeight(
                maximumExpandedHeight: 500,
                fixedContentHeight: 160,
                bodyContentHeight: 180,
                minimumBodyHeight: 44
            ),
            180
        )
    }

    func testHeightPolicyClampsBodyToSafeGapAndCap() {
        XCTAssertEqual(
            ClarificationRequestHeightPolicy.bodyHeight(
                maximumExpandedHeight: 360,
                fixedContentHeight: 160,
                bodyContentHeight: 500,
                minimumBodyHeight: 44
            ),
            200
        )
        XCTAssertEqual(
            ClarificationRequestHeightPolicy.bodyHeight(
                maximumExpandedHeight: 600,
                fixedContentHeight: 160,
                bodyContentHeight: 500,
                minimumBodyHeight: 44
            ),
            300
        )
    }

    func testHeightPolicyCollapsesWhenOneScaledChoiceCannotFit() {
        XCTAssertNil(
            ClarificationRequestHeightPolicy.bodyHeight(
                maximumExpandedHeight: 247,
                fixedContentHeight: 160,
                bodyContentHeight: 500,
                minimumBodyHeight: 88
            )
        )
        XCTAssertEqual(
            ClarificationRequestHeightPolicy.bodyHeight(
                maximumExpandedHeight: 248,
                fixedContentHeight: 160,
                bodyContentHeight: 500,
                minimumBodyHeight: 88
            ),
            88
        )
    }
}

final class ChatMotionTests: XCTestCase {
    func testEveryCurveSnapsUnderReduceMotion() {
        XCTAssertNil(ChatMotion.press(duration: 0.2, reduceMotion: true))
        XCTAssertNil(ChatMotion.quickState(reduceMotion: true))
        XCTAssertNil(ChatMotion.disclosure(reduceMotion: true))
        XCTAssertNil(ChatMotion.composerChrome(reduceMotion: true))
        XCTAssertNil(ChatMotion.scrollToLatest(reduceMotion: true))
        XCTAssertNil(ChatMotion.clarificationToggle(reduceMotion: true))
    }
}
