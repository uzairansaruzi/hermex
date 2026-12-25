import UIKit
import XCTest
@testable import HermesMobile

final class ComposerRecallTests: XCTestCase {
    private static let steerOpenLine = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]"
    private static let steerCloseLine = "[/OUT-OF-BAND USER MESSAGE]"

    private func message(_ role: String, _ content: String?, displayKind: String? = nil) -> ChatMessage {
        ChatMessage(role: role, content: content, timestamp: nil, messageId: UUID().uuidString, displayKind: displayKind)
    }

    func testTheAttachmentMarkerIsStripped() {
        let messages = [message("user", "Summarize it\n\n[Attached files: /tmp/workspace/report.pdf]")]

        XCTAssertEqual(ComposerRecall.lastSentText(in: messages), "Summarize it")
    }

    func testAnAttachmentOnlySendIsSkippedForTheTextMessageBeforeIt() {
        let messages = [
            message("user", "the text I typed"),
            message("assistant", "ok"),
            message("user", "I've uploaded 2 file(s): /tmp/workspace/photo.jpg, /tmp/workspace/report.pdf"),
            message("user", "\n\n[Attached files: /tmp/workspace/notes.md]")
        ]

        XCTAssertEqual(ComposerRecall.lastSentText(in: messages), "the text I typed")
    }

    func testASteerIsRecalledWithoutItsWrapper() {
        let wrapped = "\(Self.steerOpenLine)\nfocus on the tests\n\(Self.steerCloseLine)"
        let messages = [
            message("user", "fix the build"),
            message("user", wrapped, displayKind: ChatMessage.steerDisplayKind)
        ]

        XCTAssertEqual(ComposerRecall.lastSentText(in: messages), "focus on the tests")
    }

    func testAUserRowWithANonSteerDisplayKindIsSkipped() {
        let messages = [
            message("user", "what I sent"),
            message("user", "Cron job finished: 3 new emails", displayKind: "cron_delivery")
        ]

        XCTAssertEqual(ComposerRecall.lastSentText(in: messages), "what I sent")
    }

    func testCompactionMarkerRowsAreSkipped() {
        let messages = [
            message("user", "fix the build"),
            message("assistant", "Working."),
            message("user", "[Your active task list was preserved across context compression]\n- [ ] run the tests"),
            message("user", "[CONTEXT COMPACTION] Earlier turns were summarized."),
            message("assistant", "Still working.")
        ]

        XCTAssertEqual(ComposerRecall.lastSentText(in: messages), "fix the build")
    }

    private func recallCommand(in textView: ComposerChipTextView) -> UIKeyCommand? {
        textView.keyCommands?.first { $0.input == UIKeyCommand.inputUpArrow }
    }

    func testWithoutARecallSourceUpArrowIsNotClaimed() {
        let textView = ComposerChipTextView()

        XCTAssertNil(recallCommand(in: textView))
    }

    func testRecallIsAvailableOnlyInAnEmptyEditorWithTextToRecall() throws {
        let textView = ComposerChipTextView()
        var recalled: String? = "last"
        textView.recallLastSentText = { recalled }
        let action = try XCTUnwrap(recallCommand(in: textView)?.action)

        XCTAssertTrue(textView.canPerformAction(action, withSender: nil))

        textView.replaceDocument(with: "a")
        XCTAssertFalse(textView.canPerformAction(action, withSender: nil), "Text in the editor: ↑ moves the caret")

        textView.replaceDocument(with: "")
        textView.quotes = [ComposerQuote(text: "quoted")]
        XCTAssertFalse(textView.canPerformAction(action, withSender: nil), "A quote counts as a draft")

        textView.quotes = []
        recalled = nil
        XCTAssertFalse(textView.canPerformAction(action, withSender: nil), "Nothing sent in this chat")
    }

    func testUndoEmptiesARecalledDraftThatDrewAChip() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let textView = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        textView.chipFilePaths = ["README.md"]
        textView.recallLastSentText = { "check @README.md " }
        let action = try XCTUnwrap(recallCommand(in: textView)?.action)

        textView.perform(action, with: nil)
        XCTAssertEqual(textView.renderedTokens.map(\.source), ["@README.md"])
        XCTAssertEqual(textView.sourceSelection, NSRange(location: 17, length: 0))

        let undoManager = try XCTUnwrap(textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()

        XCTAssertEqual(textView.sourceText, "")
    }
}
