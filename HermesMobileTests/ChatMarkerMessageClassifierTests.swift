import XCTest
@testable import HermesMobile

final class ChatMarkerMessageClassifierTests: XCTestCase {
    func testWebUIWakeupsSeparateAssistantRepliesWithoutOutgoingBubbles() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for source in ["delegation_wakeup", "process_wakeup"] {
            let json = """
            [
              {"role":"assistant","message_id":"before","content":"Started"},
              {"role":"user","_source":"\(source)","content":"Exit code 1"},
              {"role":"assistant","message_id":"after","content":"Failed"}
            ]
            """
            let messages = try decoder.decode([ChatMessage].self, from: Data(json.utf8))
            let rows = ChatViewModel.transcriptMessages(from: messages, renderedActivityAnchorIDs: [])
            XCTAssertEqual(rows.map(\.message.content), ["Started", "Exit code 1", "Failed"])
            XCTAssertFalse(rows.contains { $0.message.role == "user" })
            XCTAssertNotNil(ChatMarkerMessageClassifier.classify(messages[1]))
            let keys = TranscriptTurnClassifier.assistantTurnKeysByAnchorID(messages)
            XCTAssertNotEqual(try XCTUnwrap(keys["before"]), try XCTUnwrap(keys["after"]))
        }
    }

    func testWebUIWakeupsRequireKnownSourceAndUserRole() throws {
        let json = """
        [
          {"role":"user","content":"[ASYNC DELEGATION BATCH COMPLETE …]"},
          {"role":"user","_source":"unknown","content":"[IMPORTANT: Background process …]"},
          {"role":"assistant","_source":"process_wakeup","content":"Reply"}
        ]
        """
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(json.utf8))
        XCTAssertEqual(messages.map(\.role), ["user", "user", "assistant"])
        XCTAssertTrue(messages.compactMap(ChatMarkerMessageClassifier.classify).isEmpty)
    }

    func testBracketedCompactionPrefixMatches() {
        let message = makeMessage(role: "user", content: "[Context compaction] Summary of earlier conversation…")
        XCTAssertEqual(ChatMarkerMessageClassifier.classify(message), .contextCompaction)
    }

    func testUnbracketedCompactionPrefixMatches() {
        let message = makeMessage(role: "assistant", content: "Context compaction: the prior history was summarized.")
        XCTAssertEqual(ChatMarkerMessageClassifier.classify(message), .contextCompaction)
    }

    func testToolRoleNeverMatches() {
        let message = makeMessage(role: "tool", content: "[context compaction] details")
        XCTAssertNil(ChatMarkerMessageClassifier.classify(message))
    }

    func testNonMarkerTextStartingWithContextDoesNotMatch() {
        let message = makeMessage(role: "user", content: "Context windows are interesting — explain compaction.")
        XCTAssertNil(ChatMarkerMessageClassifier.classify(message))
    }

    func testPreservedTaskListPrefixMatchesForUserRole() {
        let message = makeMessage(
            role: "user",
            content: "[Your active task list was preserved across context compression]\n1. Do the thing"
        )
        XCTAssertEqual(ChatMarkerMessageClassifier.classify(message), .preservedTaskList)
    }

    func testPreservedTaskListPrefixDoesNotMatchNonUserRoles() {
        let message = makeMessage(
            role: "assistant",
            content: "[Your active task list was preserved across context compression] tasks"
        )
        XCTAssertNil(ChatMarkerMessageClassifier.classify(message))
    }

    func testCardBodyStripsPreservedTaskListMarker() {
        let body = ChatMarkerMessageClassifier.cardBody(
            for: .preservedTaskList,
            content: "[Your active task list was preserved across context compression]\n1. First task\n2. Second task"
        )
        XCTAssertEqual(body, "1. First task\n2. Second task")
    }

    private func makeMessage(role: String?, content: String?) -> ChatMessage {
        ChatMessage(role: role, content: content, timestamp: nil, messageId: "test-id")
    }
}
