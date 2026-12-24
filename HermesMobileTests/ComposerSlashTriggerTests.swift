import UIKit
import XCTest

@testable import HermesMobile

final class ComposerSlashTriggerTests: XCTestCase {
    func testDetectsTriggerMidSentence() {
        let trigger = ComposerSlashTrigger.detect(in: "please run /mod", selection: caret(15))

        XCTAssertEqual(trigger?.text, "/mod")
        XCTAssertEqual(trigger?.range, NSRange(location: 11, length: 4))
        XCTAssertEqual(trigger?.startsDraft, false)
    }

    func testLeadingWhitespaceStillCountsAsTheStartOfTheDraft() {
        let trigger = ComposerSlashTrigger.detect(in: "  /mod", selection: caret(6))

        XCTAssertEqual(trigger?.text, "/mod")
        XCTAssertEqual(trigger?.startsDraft, true)
    }

    func testAMidSentenceSubArgumentCommandClosesAtItsFirstSpace() {
        XCTAssertNil(
            ComposerSlashTrigger.detect(in: "check /workspace ~/proj", selection: caret(23))
        )
    }

    func testAHermesChatOffersOnlyAMatchingSkillMidSentence() {
        let scope = SlashCommandScope(builtins: SlashCommandCatalog.hermesCommands, isHermes: true)
        let skills = [SkillSlashSuggestion(name: "demo-skill", category: nil, description: nil)]
        func panelQuery(_ draft: String) -> String? {
            ComposerSlashTrigger.detect(in: draft, selection: caret(draft.utf16.count), scope: scope)?
                .panelQuery(scope: scope, skills: skills, hasLoadedSkills: true, hostCompletion: nil)
        }

        XCTAssertEqual(panelQuery("use /dem"), "/dem")
        XCTAssertNil(panelQuery("check /tmp"))
    }

    func testTriggerStopsAtTheCaretRatherThanTheEndOfTheDraft() {
        let trigger = ComposerSlashTrigger.detect(in: "/model gpt", selection: caret(3))

        XCTAssertEqual(trigger?.text, "/mo")
        XCTAssertEqual(trigger?.range, NSRange(location: 0, length: 3))
    }

    func testSlashGluedToPrecedingTextIsNotATrigger() {
        XCTAssertNil(ComposerSlashTrigger.detect(in: "hermex/main", selection: caret(11)))
    }

    func testTheOutermostTriggerWinsOnlyWhenItHoldsUp() {
        let trigger = ComposerSlashTrigger.detect(in: "notes /rough draft /mod", selection: caret(23))

        XCTAssertEqual(trigger?.text, "/mod")
        XCTAssertEqual(trigger?.range, NSRange(location: 19, length: 4))
    }

    func testASubArgumentKeepsTheTriggerOpen() {
        for draft in ["/workspace /Users/me/My App", "/skills read files", "/workspace "] {
            let trigger = ComposerSlashTrigger.detect(in: draft, selection: caret((draft as NSString).length))

            XCTAssertEqual(trigger?.text, draft)
        }
    }

    func testTriggerNeverCrossesALineBreak() {
        XCTAssertNil(ComposerSlashTrigger.detect(in: "/model\nnow", selection: caret(10)))
    }

    func testSelectionWithALengthIsNeverATrigger() {
        XCTAssertNil(
            ComposerSlashTrigger.detect(in: "/model", selection: NSRange(location: 1, length: 3))
        )
    }

    func testCaretPastTheEndOfTheDraftIsNotATrigger() {
        XCTAssertNil(ComposerSlashTrigger.detect(in: "/mod", selection: caret(9)))
    }

    func testAcceptingReplacesOnlyTheTriggerAndParksTheCaretAfterIt() {
        let draft = "please run /mod for me"
        let trigger = ComposerSlashTrigger.detect(in: draft, selection: caret(15))

        let completed = trigger?.applying("/model ", to: draft)

        XCTAssertEqual(completed?.draft, "please run /model for me")
        XCTAssertEqual(completed?.selection, caret(18))
    }

    func testAcceptingBeforeALineBreakKeepsTheCompletionsSpace() {
        let draft = "/mod\nnext line"
        let trigger = ComposerSlashTrigger.detect(in: draft, selection: caret(4))

        let completed = trigger?.applying("/model ", to: draft)

        XCTAssertEqual(completed?.draft, "/model \nnext line")
        XCTAssertEqual(completed?.selection, caret(7))
    }

    func testAcceptingAtTheEndOfTheDraftKeepsItsTrailingSpace() {
        let trigger = ComposerSlashTrigger.detect(in: "/mod", selection: caret(4))

        let completed = trigger?.applying("/model ", to: "/mod")

        XCTAssertEqual(completed?.draft, "/model ")
        XCTAssertEqual(completed?.selection, caret(7))
    }

    func testEditTouchesOnlyWhatChanged() {
        let edit = ComposerTextEdit.between(current: "please run /mod for me", target: "please run /model for me")

        XCTAssertEqual(edit?.range, NSRange(location: 15, length: 0))
        XCTAssertEqual(edit?.replacement, "el")
    }

    func testEditNeverSplitsASurrogatePair() {
        let edit = ComposerTextEdit.between(current: "hi 👍", target: "hi 👋")

        XCTAssertEqual(edit?.range, NSRange(location: 3, length: 2))
        XCTAssertEqual(edit?.replacement, "👋")
    }

    func testOnlyACurrentBindingThatDiffersReplacesAComposition() {
        let rows: [(binding: String, editor: String, marked: NSRange, isCurrent: Bool, replaces: Bool)] = [
            ("안녕 ", "안녕 ㅈ", NSRange(location: 3, length: 1), false, false),
            ("안녕 ㅈ", "안녕 ㅈ", NSRange(location: 3, length: 1), true, false),
            ("", "\u{3148}", NSRange(location: 0, length: 1), true, true),
            ("", "\u{3148}", NSRange(location: 0, length: 1), false, false)
        ]
        for row in rows {
            XCTAssertEqual(
                ComposerMarkedText.isDeliberateReplacement(
                    row.binding, editorText: row.editor, marked: row.marked, isCurrent: row.isCurrent
                ),
                row.replaces,
                "\(row)"
            )
        }
    }

    private func caret(_ location: Int) -> NSRange {
        NSRange(location: location, length: 0)
    }
}
