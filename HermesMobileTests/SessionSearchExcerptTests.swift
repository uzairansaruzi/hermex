import XCTest
@testable import HermesMobile

final class SessionSearchExcerptTests: XCTestCase {
    private func boldRuns(_ excerpt: SessionSearchExcerpt) -> [String] {
        excerpt.highlighted.runs.compactMap { run in
            guard run.inlinePresentationIntent == .stronglyEmphasized else { return nil }
            return String(excerpt.highlighted[run.range].characters)
        }
    }

    private func plainText(_ excerpt: SessionSearchExcerpt) -> String {
        String(excerpt.highlighted.characters)
    }

    func testHighlightsEveryOccurrenceRegardlessOfCase() {
        let excerpt = SessionSearchExcerpt(
            text: "...Billing failed, so retry the billing job...",
            query: "billing"
        )

        XCTAssertEqual(boldRuns(excerpt), ["Billing", "billing"])
        XCTAssertEqual(plainText(excerpt), excerpt.text)
    }

    func testHighlightsAcrossComposedAndDecomposedSpellings() {
        let decomposedText = "meet at the cafe\u{0301} tonight"
        let excerpt = SessionSearchExcerpt(text: decomposedText, query: "café")

        XCTAssertEqual(boldRuns(excerpt), ["cafe\u{0301}"])
        XCTAssertEqual(plainText(excerpt), decomposedText)
    }

    func testDoesNotFoldDiacritics() {
        let excerpt = SessionSearchExcerpt(text: "meet at the café tonight", query: "cafe")

        XCTAssertTrue(boldRuns(excerpt).isEmpty)
    }

    func testEmptyQueryHighlightsNothing() {
        let excerpt = SessionSearchExcerpt(text: "...deploy the worker...", query: "")

        XCTAssertTrue(boldRuns(excerpt).isEmpty)
        XCTAssertEqual(plainText(excerpt), excerpt.text)
    }

    func testTurnsEscapedWhitespaceIntoSpaces() {
        let excerpt = SessionSearchExcerpt(
            text: #"...459k 419M 0% /\n---\nRAM: 8.0 GB", "exit_code": 0,..."#,
            query: "RAM"
        )

        XCTAssertEqual(excerpt.text, #"...459k 419M 0% / --- RAM: 8.0 GB", "exit_code": 0,..."#)
        XCTAssertEqual(boldRuns(excerpt), ["RAM"])
    }

    func testCollapsesRunsOfWhitespaceAndTrims() {
        let excerpt = SessionSearchExcerpt(text: "  deploy\tthe\t\tworker  ", query: "deploy")

        XCTAssertEqual(excerpt.text, "deploy the worker")
    }

    func testAHermesSnippetBoldsItsMarkedMatchesWithoutTheMarks() {
        let excerpt = SessionSearchExcerpt(
            hermesSnippet: "...the >>>Nimbus<<< rollout and the >>>nimbus<<<-2 cluster...", query: "nimb"
        )

        XCTAssertEqual(boldRuns(excerpt), ["Nimbus", "nimbus"])
        XCTAssertEqual(excerpt.text, "...the Nimbus rollout and the nimbus-2 cluster...")
        XCTAssertEqual(plainText(excerpt), excerpt.text)
    }

    func testAHermesSnippetNeverShowsAStrayMark() {
        let excerpt = SessionSearchExcerpt(hermesSnippet: #"<<<print >>>deploy<<<\n done>>>"#, query: "deploy")

        XCTAssertEqual(excerpt.text, "print deploy done")
        XCTAssertEqual(boldRuns(excerpt), ["deploy"])
        XCTAssertFalse(plainText(excerpt).contains(">>>") || plainText(excerpt).contains("<<<"))
    }

    func testHidingAClippedAttachmentStillLocatesTheOriginalPassage() throws {
        let excerpt = SessionSearchExcerpt(
            hermesSnippet: "Read >>>Juniper<<< [Attached files: /tmp/fieldnotes/...",
            query: "Juniper", isFromUser: true
        )
        let preview = try XCTUnwrap(excerpt.preview(hidingAttachmentPaths: true))
        XCTAssertEqual(plainText(preview), "Read Juniper")
        XCTAssertEqual(boldRuns(preview), ["Juniper"])
        XCTAssertEqual(excerpt.preview(hidingAttachmentPaths: false)?.text, "Read Juniper [Attached files: /tmp/fieldnotes/...")
        let original = "Read Juniper\n\n[Attached files: /tmp/fieldnotes/guide.pdf]"
        let other = "Read Juniper\n\n[Attached files: /tmp/other/guide.pdf]"
        XCTAssertTrue(excerpt.matches(ChatMessage(role: "user", content: original, timestamp: nil, messageId: nil)))
        XCTAssertFalse(excerpt.matches(ChatMessage(role: "user", content: other, timestamp: nil, messageId: nil)))

        let tail = SessionSearchExcerpt(hermesSnippet: "...fieldnotes/>>>guide<<<.pdf]", query: "guide")
        XCTAssertNil(tail.preview(hidingAttachmentPaths: true))
        let middle = SessionSearchExcerpt(hermesSnippet: "...fieldnotes/>>>guide<<</maps...", query: "guide")
        XCTAssertNil(middle.preview(hidingAttachmentPaths: true))
    }

    func testHidingAttachmentPathsKeepsAClippedWebLink() throws {
        let excerpt = SessionSearchExcerpt(
            hermesSnippet: "...https://example.com/>>>guide<<<...", query: "guide", isFromUser: true
        )
        let preview = try XCTUnwrap(excerpt.preview(hidingAttachmentPaths: true))
        XCTAssertEqual(plainText(preview), "...https://example.com/guide...")
        XCTAssertEqual(boldRuns(preview), ["guide"])
    }

    func testHidingAttachmentPathsKeepsFractionsInClippedPrompts() throws {
        let excerpt = SessionSearchExcerpt(
            hermesSnippet: "...mix 1/2... then add 3/4 cup of >>>flour<<<...", query: "flou", isFromUser: true
        )
        let preview = try XCTUnwrap(excerpt.preview(hidingAttachmentPaths: true))
        XCTAssertEqual(plainText(preview), "...mix 1/2... then add 3/4 cup of flour...")
        XCTAssertEqual(boldRuns(preview), ["flour"])
    }

    func testClippedQuotedFileDoesNotRevealItsFolderOrFilename() {
        let start = SessionSearchExcerpt(
            hermesSnippet: "Read >>>Cedar<<<\n\n@file:`/tmp/field notes/Lake Camp...", query: "ced", isFromUser: true
        )
        XCTAssertEqual(start.preview(hidingAttachmentPaths: true)?.text, "Read Cedar")
        let end = SessionSearchExcerpt(
            hermesSnippet: "...field notes/>>>Cedar<<< Lake.pdf`", query: "ced", isFromUser: true
        )
        XCTAssertNil(end.preview(hidingAttachmentPaths: true))
        XCTAssertEqual(end.preview(hidingAttachmentPaths: false)?.text, "...field notes/Cedar Lake.pdf`")
        for (snippet, query) in [("...field notes/>>>Cedar<<< Lake...", "ced"),
                                 ("...field notes />>>Cedar<<< Lake...", "ced"),
                                 ("...>>>2026<<</12.pdf...", "2026")] {
            let middle = SessionSearchExcerpt(hermesSnippet: snippet, query: query, isFromUser: true)
            XCTAssertNil(middle.preview(hidingAttachmentPaths: true), snippet)
        }
    }

    func testHermesPassageMatchesTheFileBehindTheChip() {
        let excerpt = SessionSearchExcerpt(
            hermesSnippet: "Read >>>Cedar<<<\n\n@file:`/tmp/field notes/guide.pdf`", query: "Cedar", isFromUser: true
        )
        func prompt(_ path: String) -> ChatMessage {
            ChatMessage(role: "user", content: "Read Cedar", timestamp: nil, messageId: nil,
                        attachments: [MessageAttachment(path: path)])
        }
        XCTAssertTrue(excerpt.matches(prompt("/tmp/field notes/guide.pdf")))
        XCTAssertFalse(excerpt.matches(prompt("/tmp/other/guide.pdf")))
    }

    func testAnUnmarkedHermesSnippetBoldsTheQuery() {
        let excerpt = SessionSearchExcerpt(hermesSnippet: "会议记录：部署计划", query: "部署")

        XCTAssertEqual(boldRuns(excerpt), ["部署"])
        XCTAssertEqual(excerpt.text, "会议记录：部署计划")
    }
}
