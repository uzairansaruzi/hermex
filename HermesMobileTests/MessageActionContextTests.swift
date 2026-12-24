import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class MessageActionContextTests: XCTestCase {
    func testAssistantMessageContextCopiesRawMarkdownText() throws {
        let message = ChatMessage(
            role: "assistant",
            content: "## Result\n\nUse `xcodebuild test`.",
            timestamp: 1_770_000_001,
            messageId: "message-29"
        )

        let context = try XCTUnwrap(
            MessageActionContext(message: message, visibleIndex: 4, messagesOffset: 25)
        )

        XCTAssertEqual(context.role, .assistant)
        XCTAssertEqual(context.fullHistoryIndex, 29)
        XCTAssertEqual(context.keepCountThroughMessage, 30)
        XCTAssertEqual(context.messageID, "message-29")
        XCTAssertEqual(context.copyText, "## Result\n\nUse `xcodebuild test`.")
        XCTAssertEqual(context.listenText, "Result\n\nUse xcodebuild test.")
    }

    func testMessageContextIgnoresUnsupportedOrEmptyMessages() {
        let systemMessage = ChatMessage(
            role: "system",
            content: "Hidden instruction",
            timestamp: nil,
            messageId: "system-1"
        )
        let localAssistantMessage = ChatMessage(
            role: "local_assistant",
            content: "Available mobile commands",
            timestamp: nil,
            messageId: "local-help"
        )
        let emptyUserMessage = ChatMessage(
            role: "user",
            content: "",
            timestamp: nil,
            messageId: "user-empty"
        )

        XCTAssertNil(MessageActionContext(message: systemMessage, visibleIndex: 0, messagesOffset: 0))
        XCTAssertNil(MessageActionContext(message: localAssistantMessage, visibleIndex: 0, messagesOffset: 0))
        XCTAssertNil(MessageActionContext(message: emptyUserMessage, visibleIndex: 0, messagesOffset: 0))
        XCTAssertNil(MessageActionContext(message: emptyUserMessage, visibleIndex: -1, messagesOffset: 0))
    }

    func testRegenerateReturnsNilWhenPrecedingUserIsNotLoaded() {
        let messages = [
            ChatMessage(role: "assistant", content: "Answer in truncated window", timestamp: 1, messageId: "a1"),
            ChatMessage(role: "assistant", content: "Another answer", timestamp: 2, messageId: "a2")
        ]

        let text = ChatViewModel.precedingUserMessageText(in: messages, beforeVisibleIndex: 1)

        XCTAssertNil(text)
    }
}
