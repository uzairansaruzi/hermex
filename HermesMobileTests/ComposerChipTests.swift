import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import HermesMobile

final class ComposerChipTokenizerTests: XCTestCase {
    private let catalog = ComposerChipCatalog(skills: [
        SkillSlashSuggestion(name: "ask-matt", category: nil, description: nil),
        SkillSlashSuggestion(name: "babysit-pr", category: nil, description: nil)
    ])

    func testHalfTypedReferenceStaysPlainText() {
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "/ask-ma", catalog: catalog).isEmpty)
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "/ask-matt", catalog: catalog).isEmpty)
    }

    func testUnknownSlugStaysPlainText() {
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "/unknown-skill hello", catalog: catalog).isEmpty)
    }

    func testBuiltInCommandIsNeverAChip() {
        let catalog = ComposerChipCatalog(skills: [
            SkillSlashSuggestion(name: "model", category: nil, description: nil)
        ])

        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "/model gpt-5 ", catalog: catalog).isEmpty)
    }

    func testReferenceGluedToPrecedingTextIsNotAChip() {
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "docs/ask-matt now", catalog: catalog).isEmpty)
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "~/proj/ask-matt now", catalog: catalog).isEmpty)
    }

    func testFindsEveryReferenceInTheDraft() {
        let tokens = ComposerChipTokenizer.tokens(
            in: "run /ask-matt\nthen /babysit-pr please",
            catalog: catalog
        )

        XCTAssertEqual(tokens.map(\.source), ["/ask-matt", "/babysit-pr"])
        XCTAssertEqual(tokens.first?.range, NSRange(location: 4, length: 9))
        XCTAssertEqual(tokens.last?.range, NSRange(location: 19, length: 11))
    }

    func testTrailingChipSurvivesDeletingTheSpaceAfterIt() {
        let confirmed = ComposerChipTokenizer.tokens(in: "/ask-matt ", catalog: catalog)
        XCTAssertEqual(confirmed.map(\.source), ["/ask-matt"])

        let afterBackspace = ComposerChipTokenizer.tokens(
            in: "/ask-matt",
            catalog: catalog,
            preservingTrailing: confirmed
        )
        XCTAssertEqual(afterBackspace.map(\.source), ["/ask-matt"])
    }

    func testFileReferenceCandidatesSkipTheOneStillBeingTyped() {
        XCTAssertEqual(
            ComposerChipTokenizer.fileReferenceCandidates(in: "read @a/b.md and @c.md now"),
            ["a/b.md", "c.md"]
        )
        XCTAssertEqual(ComposerChipTokenizer.fileReferenceCandidates(in: "read @a/b"), [])
        XCTAssertEqual(
            ComposerChipTokenizer.fileReferenceCandidates(in: "read @a/b", isComplete: true),
            ["a/b"]
        )
    }

    func testSessionReferencesKeepPunctuationCodeAndLinksOutOfTheChip() {
        var sessions = HermesSessionReferenceCatalog(profile: "default")
        sessions.entries["abc_1"] = .init(label: "Route cache", spokenLabel: "Route cache, Session", isAvailable: true)
        let catalog = ComposerChipCatalog(skills: [], sessions: sessions)
        let text = """
        See (@session:default/abc_1), @session:abc_1. and @session:`default/abc_1`!
        `@session:default/abc_1` [x](@session:default/abc_1) [@session:abc_1](https://a.example) [see [prior] @session:abc_1](https://a.example) [@session:abc_1][ref] @session:abc_1/ https://a.example/@session:default/abc_1
        ```
        @session:default/abc_1
        ```
        @session:work/abc_1
        """

        let tokens = ComposerChipTokenizer.tokens(in: text, catalog: catalog, isComplete: true)

        XCTAssertEqual(tokens.map(\.source), ["@session:default/abc_1", "@session:abc_1", "@session:`default/abc_1`",
                                              "@session:work/abc_1"])
        XCTAssertEqual(tokens.map { $0.sessionReference?.key }, ["abc_1", "abc_1", "abc_1", nil])
        XCTAssertFalse(tokens.last?.label.contains("Route cache") ?? true, "Another Profile's title never shows")
    }

    @MainActor func testASessionReferenceTakesTheFileNameInsideItAndCompletesOnlyOutsideTyping() {
        let editor = ComposerChipTextView()
        editor.chipSessions = HermesSessionReferenceCatalog(profile: "default")
        editor.chipFilePaths = ["README.md"]
        let quoted = "@session:\"other/abc @README.md end\" "

        editor.replaceDocument(with: quoted)
        XCTAssertEqual(editor.sourceText, quoted)
        XCTAssertEqual(editor.renderedTokens.count, 1)

        editor.replaceDocument(with: "@session:other/abc")
        XCTAssertEqual(editor.renderedTokens, [])
        editor.refreshChipsIfNeeded()
        XCTAssertEqual(editor.renderedTokens.map(\.source), ["@session:other/abc"])
    }

    func testFileReferenceCandidatesIgnoreAnEmailAddressAndRepeats() {
        XCTAssertEqual(ComposerChipTokenizer.fileReferenceCandidates(in: "me@example.com now"), [])
        XCTAssertEqual(
            ComposerChipTokenizer.fileReferenceCandidates(in: "@a.md and @a.md again"),
            ["a.md"]
        )
    }

    func testMayContainReferenceSpotsACandidateWithoutTheCatalog() {
        XCTAssertTrue(ComposerChipTokenizer.mayContainReference("/ask-matt hello"))
        XCTAssertTrue(ComposerChipTokenizer.mayContainReference("please run /x"))
        XCTAssertTrue(ComposerChipTokenizer.mayContainReference("open @src/main.swift"))
        XCTAssertFalse(ComposerChipTokenizer.mayContainReference("no references here"))
        XCTAssertFalse(ComposerChipTokenizer.mayContainReference("docs/ask-matt"))
        XCTAssertFalse(ComposerChipTokenizer.mayContainReference("mail me at me@example.com"))
        XCTAssertFalse(ComposerChipTokenizer.mayContainReference(""))
    }
}

extension ComposerChipTokenizerTests {
    private var fileCatalog: ComposerChipCatalog {
        ComposerChipCatalog(
            skills: [SkillSlashSuggestion(name: "ask-matt", category: nil, description: nil)],
            filePaths: ["src/Chat/ChatView.swift", "README.md"]
        )
    }

    func testFileReferenceInTheCatalogBecomesAChipLabelledByItsFilename() {
        let tokens = ComposerChipTokenizer.tokens(in: "read @src/Chat/ChatView.swift now", catalog: fileCatalog)

        XCTAssertEqual(tokens.map(\.source), ["@src/Chat/ChatView.swift"])
        XCTAssertEqual(tokens.first?.label, "ChatView.swift")
        XCTAssertEqual(tokens.first?.kind, .file)
        XCTAssertEqual(tokens.first?.filePath, "src/Chat/ChatView.swift")
        XCTAssertEqual(tokens.first?.range, NSRange(location: 5, length: 24))
    }

    func testFilePathOutsideTheCatalogStaysPlainText() {
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "@src/Other.swift now", catalog: fileCatalog).isEmpty)
        XCTAssertTrue(ComposerChipTokenizer.tokens(in: "@README.md here", catalog: .empty).isEmpty)
    }
}

extension ComposerChipTokenizerTests {
    func testSentMessageEndingInAReferenceDrawsAChip() {
        let tokens = ComposerChipTokenizer.tokens(in: "please run /ask-matt", catalog: catalog, isComplete: true)

        XCTAssertEqual(tokens.map(\.source), ["/ask-matt"])
        XCTAssertEqual(tokens.first?.range, NSRange(location: 11, length: 9))
    }

    func testStaleChipsAreDroppedRatherThanDrawnInTheWrongPlace() {
        let tokens = ComposerChipTokenizer.tokens(in: "/ask-matt now", catalog: catalog)

        XCTAssertEqual(ComposerChipTextLine.validTokens(tokens, in: "/ask-matt now"), tokens)
        XCTAssertTrue(ComposerChipTextLine.validTokens(tokens, in: "hi").isEmpty)
        XCTAssertTrue(ComposerChipTextLine.validTokens(tokens, in: "/babysit-pr now").isEmpty)
    }
}

extension ComposerChipTokenizerTests {
    func testSpokenTextKeepsTextOnBothSidesOfEveryChip() {
        let draft = "/ask-matt then /babysit-pr now"
        let tokens = ComposerChipTokenizer.tokens(in: draft, catalog: catalog)

        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(
            ComposerChipTokenizer.spokenText(in: draft, tokens: tokens),
            "ask-matt then babysit-pr now"
        )
    }
}

final class ComposerChipDocumentTests: XCTestCase {
    private func document() -> NSAttributedString {
        let result = NSMutableAttributedString(string: "run ")
        result.append(
            NSAttributedString(
                attachment: ComposerChipAttachment(
                    token: ComposerChipToken(
                        range: NSRange(location: 4, length: 9),
                        source: "/ask-matt",
                        label: "ask-matt",
                        kind: .skill
                    ),
                    image: UIImage(),
                    baselineOffset: 0
                )
            )
        )
        result.append(NSAttributedString(string: " now"))
        return result
    }

    func testAForeignAttachmentIsWorthNoDraftOffsets() {
        let document = NSMutableAttributedString(string: "ab")
        document.append(NSAttributedString(attachment: NSTextAttachment(image: UIImage())))
        document.append(NSAttributedString(string: "cd"))

        XCTAssertEqual(document.composerSourceText, "abcd")
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 5), 4)
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 3), 2)
    }

    func testSerializesOnlyTheSelectedRange() {
        XCTAssertEqual(
            document().composerSourceText(in: NSRange(location: 4, length: 2)),
            "/ask-matt "
        )
        XCTAssertEqual(document().composerSourceText(in: NSRange(location: 0, length: 0)), "")
    }

    func testMapsDisplayOffsetsOntoTheDraft() {
        let document = document()

        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 0), 0)
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 4), 4)
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 5), 13)
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 9), 17)
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 99), 17)
    }

    func testMapsDraftOffsetsOntoTheDisplay() {
        let document = document()

        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 0), 0)
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 4), 4)
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 8), 5, "inside the chip lands after it")
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 13), 5)
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 17), 9)
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 99), 9)
    }

    func testQuoteMetadataIsExcludedAndTheDraftStartsAfterItsPrefix() {
        let quote = ComposerQuote(text: "Selected passage")
        let document = NSMutableAttributedString(
            attachment: ComposerQuoteAttachment(quote: quote, image: UIImage(), baselineOffset: 0)
        )
        document.append(NSAttributedString(
            string: " ",
            attributes: [.composerQuoteSpacer: true]
        ))
        document.append(NSAttributedString(string: "/ask-matt next"))

        XCTAssertEqual(document.composerSourceText, "/ask-matt next")
        XCTAssertEqual(document.composerSourceOffset(forDisplayOffset: 2), 0)
        XCTAssertEqual(document.composerDisplayOffset(forSourceOffset: 0), 2)
        XCTAssertEqual(
            document.composerDisplayRange(forSourceRange: NSRange(location: 0, length: 9)),
            NSRange(location: 2, length: 9)
        )
    }
}

final class ComposerQuoteTests: XCTestCase {
    func testFormatterPreservesFullPassagesAndOrderAsMarkdownBlockquotes() {
        let quotes = [
            ComposerQuote(text: "## First line\n\nThird line"),
            ComposerQuote(text: "Repeated"),
            ComposerQuote(text: "Repeated")
        ]

        XCTAssertEqual(quotes[0].preview, "First line")
        XCTAssertEqual(
            ComposerQuoteMessageFormatter.message(text: "What does this mean?", quotes: quotes),
            "> ## First line\n>\n> Third line\n\n> Repeated\n\n> Repeated\n\nWhat does this mean?"
        )
    }

    func testFormatterAllowsAQuoteOnlyMessage() {
        XCTAssertEqual(
            ComposerQuoteMessageFormatter.message(
                text: "",
                quotes: [ComposerQuote(text: "Keep trailing space ")]
            ),
            "> Keep trailing space "
        )
    }

    func testAHermesQuoteKeepsHostReferencesInertAndALegacyQuoteIsSentUnchanged() {
        let quote = ComposerQuote(text: """
        Run `@diff`, then:
        ```
            @file:secrets.env @url:https://example.com (@staged)
        ```
        Mail me@example.com or clone git@host:repo, @differently.
        """)

        XCTAssertEqual(
            ComposerQuoteMessageFormatter.message(text: "Compare with @file:notes.md", quotes: [quote], forHermes: true),
            """
            > Run `@\u{2060}diff`, then:
            > ```
            >     @\u{2060}file:secrets.env @\u{2060}url:https://example.com (@\u{2060}staged)
            > ```
            > Mail me@example.com or clone git@host:repo, @differently.

            Compare with @file:notes.md
            """
        )
        XCTAssertEqual(ComposerQuoteMessageFormatter.message(text: "", quotes: [ComposerQuote(text: "Run @diff")]), "> Run @diff")
    }
}

@MainActor
final class ComposerChipGestureTests: XCTestCase {
    private final class TouchStub: UITouch {
        private let point: CGPoint

        init(point: CGPoint) {
            self.point = point
            super.init()
        }

        override func location(in view: UIView?) -> CGPoint {
            point
        }
    }

    private let skills = [
        SkillSlashSuggestion(name: "ask-matt", category: nil, description: nil),
        SkillSlashSuggestion(name: "babysit-pr", category: nil, description: nil)
    ]

    func testMultipleWrappedChipsUseTheirOwnGlyphBounds() throws {
        let textView = makeTextView(
            width: 190,
            text: "/ask-matt some text that wraps onto another line before /babysit-pr trailing text"
        )
        let recognizer = try chipRecognizer(in: textView)
        let chips = chipRanges(in: textView)

        XCTAssertEqual(chips.count, 2)
        XCTAssertNotEqual(chips[0].rect.minY, chips[1].rect.minY)
        XCTAssertTrue(
            textView.gestureRecognizer(recognizer, shouldReceive: TouchStub(point: center(of: chips[0].rect)))
        )
        XCTAssertTrue(
            textView.gestureRecognizer(recognizer, shouldReceive: TouchStub(point: center(of: chips[1].rect)))
        )

        let betweenRange = try XCTUnwrap(textView.textRange(from: NSRange(location: 2, length: 1)))
        XCTAssertFalse(
            textView.gestureRecognizer(
                recognizer,
                shouldReceive: TouchStub(point: center(of: textView.firstRect(for: betweenRange)))
            )
        )
        let spaceRange = try XCTUnwrap(textView.textRange(from: NSRange(location: chips[0].range.upperBound, length: 1)))
        XCTAssertFalse(
            textView.gestureRecognizer(
                recognizer,
                shouldReceive: TouchStub(point: center(of: textView.firstRect(for: spaceRange)))
            )
        )
    }

    func testRemovingAMiddleQuoteKeepsOrderedMetadataAndSourceBackedChipsStable() {
        let first = ComposerQuote(text: "Repeated passage")
        let middle = ComposerQuote(text: "Middle passage")
        let last = ComposerQuote(text: "Repeated passage")
        let source = "/ask-matt @Docs/Guide.md typed text"
        let caret = NSRange(location: (source as NSString).length, length: 0)
        let textView = makeTextView(
            text: source,
            quotes: [first, middle, last],
            filePaths: ["Docs/Guide.md"]
        )
        textView.sourceSelection = caret
        let displayOffsetBeforeRemoval = textView.selectedRange.location

        textView.quotes.removeAll { $0.id == middle.id }
        textView.refreshChipsIfNeeded()

        XCTAssertEqual(textView.renderedQuotes.map(\.id), [first.id, last.id])
        XCTAssertNotEqual(first.id, last.id)
        XCTAssertEqual(quoteIDs(in: textView), [first.id, last.id])
        XCTAssertEqual(textView.renderedTokens.map(\.source), ["/ask-matt", "@Docs/Guide.md"])
        XCTAssertEqual(textView.sourceText, source)
        XCTAssertEqual(textView.sourceSelection, caret)
        XCTAssertEqual(textView.selectedRange.location, displayOffsetBeforeRemoval - 2)
    }

    func testAccessibilityPreviewsOpenCurrentChipsAndRejectRemovedOnes() throws {
        let quote = ComposerQuote(text: "The trail climbs here")
        let textView = makeTextView(
            text: "@Docs/Map.md alongside @Docs/Map.md ",
            quotes: [quote],
            filePaths: ["Docs/Map.md"]
        )
        var openedQuote: ComposerQuote?
        var openedPaths: [String] = []
        textView.onTapQuote = { openedQuote = $0 }
        textView.onTapChip = { if let path = $0.filePath { openedPaths.append(path) } }

        let actions = try XCTUnwrap(textView.accessibilityCustomActions)
        for action in actions { _ = action.actionHandler?(action) }
        XCTAssertEqual(openedQuote, quote)
        XCTAssertEqual(openedPaths, ["Docs/Map.md"])

        textView.quotes = []
        textView.replaceDocument(with: "A different draft")
        openedQuote = nil
        openedPaths = []
        for action in actions { _ = action.actionHandler?(action) }
        XCTAssertNil(openedQuote)
        XCTAssertTrue(openedPaths.isEmpty)
    }

    func testBackspaceAtDraftStartRemovesOnlyTheLastQuote() {
        let first = ComposerQuote(text: "First passage")
        let last = ComposerQuote(text: "Last passage")
        let source = "typed content"
        let textView = makeTextView(text: source, quotes: [first, last])
        textView.sourceSelection = NSRange(location: 0, length: 0)
        var removedIDs: [UUID] = []
        textView.onRemoveQuote = { id in
            removedIDs.append(id)
            textView.quotes.removeAll { $0.id == id }
            textView.refreshChipsIfNeeded()
        }

        textView.deleteBackward()

        XCTAssertEqual(removedIDs, [last.id])
        XCTAssertEqual(textView.renderedQuotes.map(\.id), [first.id])
        XCTAssertEqual(textView.sourceText, source)
        XCTAssertEqual(textView.sourceSelection, NSRange(location: 0, length: 0))
    }

    private func makeTextView(
        width: CGFloat = 320,
        text: String,
        quotes: [ComposerQuote] = [],
        filePaths: Set<String> = []
    ) -> ComposerChipTextView {
        let textView = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: width, height: 240))
        textView.font = .preferredFont(forTextStyle: .body)
        textView.chipSkills = skills
        textView.chipFilePaths = filePaths
        textView.quotes = quotes
        textView.replaceDocument(with: text)
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        return textView
    }

    private func chipRecognizer(in textView: ComposerChipTextView) throws -> UITapGestureRecognizer {
        try XCTUnwrap(
            textView.gestureRecognizers?
                .compactMap { $0 as? UITapGestureRecognizer }
                .first { $0.delegate === textView }
        )
    }

    private func chipRanges(in textView: ComposerChipTextView) -> [(range: NSRange, rect: CGRect)] {
        var chips: [(range: NSRange, rect: CGRect)] = []
        textView.textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textView.textStorage.length)
        ) { attachment, range, _ in
            guard attachment is ComposerChipAttachment,
                  let textRange = textView.textRange(from: range)
            else {
                return
            }
            chips.append((range, textView.firstRect(for: textRange)))
        }
        return chips
    }

    private func quoteIDs(in textView: ComposerChipTextView) -> [UUID] {
        var ids: [UUID] = []
        textView.textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textView.textStorage.length)
        ) { attachment, _, _ in
            if let quote = attachment as? ComposerQuoteAttachment {
                ids.append(quote.quote.id)
            }
        }
        return ids
    }

    private func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}

@MainActor
final class ComposerChipPresentationTests: XCTestCase {
    func testChipRenderingTracksDisplayScaleWithoutChangingPointSize() {
        let metrics = ComposerChipMetrics(editorFont: .systemFont(ofSize: 17))
        func render(scale: CGFloat) -> UIImage {
            ComposerChipRenderer.image(
                label: "Workspace", icon: .symbol("folder"),
                metrics: metrics,
                traits: UITraitCollection { $0.displayScale = scale },
                isRightToLeft: false
            )
        }
        let first = render(scale: 2)
        let second = render(scale: 3)
        XCTAssertEqual(first.scale, 2)
        XCTAssertEqual(second.scale, 3)
        XCTAssertEqual(first.size, second.size)
    }

    func testHostedRedundantUpdateKeepsFocusedManualScrollOffset() async throws {
        let state = ComposerPresentationHarnessState()
        let host = UIHostingController(
            rootView: ComposerPresentationHarness(state: state, updateRevision: 0)
        )
        let window = try show(host, size: CGSize(width: 390, height: 844))
        defer { cleanUp(window) }

        host.view.layoutIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        host.rootView = ComposerPresentationHarness(state: state, updateRevision: 1)
        await Task.yield()
        host.view.layoutIfNeeded()
        editor.layoutIfNeeded()
        XCTAssertGreaterThan(editor.contentSize.height, editor.bounds.height)

        let manualOffset = CGPoint(x: 0, y: 120)
        editor.setContentOffset(manualOffset, animated: false)
        let editObserver = TextStorageEditObserver()
        editor.textStorage.delegate = editObserver

        host.rootView = ComposerPresentationHarness(state: state, updateRevision: 2)
        await Task.yield()
        host.view.layoutIfNeeded()

        let updatedEditor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(updatedEditor === editor)
        XCTAssertTrue(updatedEditor.isFirstResponder)
        XCTAssertEqual(editObserver.processedEditCount, 0)
        XCTAssertEqual(updatedEditor.contentOffset.y, manualOffset.y, accuracy: 0.001)
    }

    func testHostedResigningForDictationCommitsAComposition() throws {
        let state = ComposerPresentationHarnessState()
        state.text = "draft "
        state.selection = ComposerSelection(range: NSRange(location: 6, length: 0))
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        let window = try show(host, size: CGSize(width: 390, height: 844))
        defer { cleanUp(window) }
        host.view.layoutIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(editor.markedTextRange)

        UIApplication.shared.sendAction(#selector(ComposerChipTextView.resignForDictation), to: nil, from: nil, for: nil)
        XCTAssertNil(editor.markedTextRange)
        XCTAssertEqual(state.text, "draft にほん")
    }

    func testHostedEditorKeepsTheTextAndUndoOfTwoDocumentsApart() throws {
        let draft = ComposerPresentationHarnessState()
        draft.text = "draft"
        let followUp = ComposerPresentationHarnessState()
        followUp.text = "reply"
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: draft, updateRevision: 0))
        let window = try show(host, size: CGSize(width: 390, height: 844))
        defer { cleanUp(window) }
        host.view.layoutIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        let undoManager = try XCTUnwrap(editor.undoManager)
        undoManager.groupsByEvent = false
        func type(_ text: String) {
            undoManager.beginUndoGrouping()
            editor.insertText(text)
            undoManager.endUndoGrouping()
        }

        type("!")
        host.rootView = ComposerPresentationHarness(state: followUp, updateRevision: 1, documentID: UUID())
        host.view.layoutIfNeeded()
        XCTAssertEqual(editor.sourceText, "reply")
        XCTAssertFalse(undoManager.canUndo)
        type("?")
        XCTAssertEqual(followUp.text, "reply?")
        XCTAssertEqual(draft.text, "draft!")

        host.rootView = ComposerPresentationHarness(state: draft, updateRevision: 2)
        host.view.layoutIfNeeded()
        XCTAssertEqual(editor.sourceText, "draft!")
        XCTAssertFalse(undoManager.canUndo)
    }

    func testHostedDictationWritesAreNotUserEditsButTypingIs() async throws {
        let state = ComposerPresentationHarnessState()
        state.text = "one two"
        state.selection = ComposerSelection(range: NSRange(location: 3, length: 0))
        state.isFocused = false
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        let window = try show(host, size: CGSize(width: 390, height: 844))
        defer { cleanUp(window) }
        host.view.layoutIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host.view))
        func draft() -> ComposerVoiceDraftState {
            ComposerVoiceDraftState(text: state.text, selection: state.selection)
        }

        var session = ComposerVoiceDraftUpdateSession()
        session.begin(draft())
        for (revision, transcript) in ["and", "and then"].enumerated() {
            let update = try XCTUnwrap(session.update(for: transcript, current: draft()))
            state.text = update.text
            state.selection = state.selection.moved(to: update.caret)
            host.rootView = ComposerPresentationHarness(state: state, updateRevision: revision + 1)
            host.view.layoutIfNeeded()
            await Task.yield()
            XCTAssertEqual(editor.sourceText, update.text)
            XCTAssertEqual(editor.sourceSelection, update.caret)
        }
        XCTAssertEqual(state.text, "one and then two")

        XCTAssertTrue(editor.becomeFirstResponder())
        editor.insertText("x")
        XCTAssertNil(session.update(for: "late", current: draft()))
    }
}

private final class ComposerPresentationHarnessState {
    var text = Array(repeating: "A long draft line", count: 30).joined(separator: "\n")
    var selection: ComposerSelection
    var isFocused = true
    var inputHeight: CGFloat = 160

    init() {
        selection = ComposerSelection(range: NSRange(location: (text as NSString).length, length: 0))
    }
}

private struct ComposerPresentationHarness: View {
    let state: ComposerPresentationHarnessState
    let updateRevision: Int
    var documentID: UUID?

    var body: some View {
        let _ = updateRevision
        ComposerTextInputView(
            text: binding(\ComposerPresentationHarnessState.text),
            selection: binding(\ComposerPresentationHarnessState.selection),
            isFocused: binding(\ComposerPresentationHarnessState.isFocused),
            inputHeight: binding(\ComposerPresentationHarnessState.inputHeight),
            isDisabled: false,
            isCollapsed: false,
            keyboardCommands: ComposerKeyboardCommands(),
            verticalPadding: 0,
            chipSkills: [],
            chipFilePaths: [],
            quotes: [],
            onAttach: { _ in },
            onTapChip: { _ in },
            onTapQuote: { _ in },
            onRemoveQuote: { _ in },
            documentID: documentID
        )
        .frame(width: 350)
    }

    private func binding<Value>(_ keyPath: ReferenceWritableKeyPath<ComposerPresentationHarnessState, Value>) -> Binding<Value> {
        Binding(
            get: { state[keyPath: keyPath] },
            set: { state[keyPath: keyPath] = $0 }
        )
    }
}

private final class TextStorageEditObserver: NSObject, NSTextStorageDelegate {
    private(set) var processedEditCount = 0

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        processedEditCount += 1
    }
}

final class ComposerDropRouteTests: XCTestCase {
    func testRoutesAMixOfFilesAndImages() throws {
        let route = try XCTUnwrap(
            ComposerDropRoute(providers: [fileProvider(), imageProvider(), fileProvider()])
        )

        XCTAssertEqual(route.files.count, 2)
        XCTAssertEqual(route.images.count, 1)
    }

    func testLeavesADropWithAnythingUnroutableToUIKit() {
        XCTAssertNil(ComposerDropRoute(providers: [imageProvider(), NSItemProvider(object: "hello" as NSString)]))
        XCTAssertNil(ComposerDropRoute(providers: []))
    }

    func testPastingFilesCopiedTogetherAttachesEveryOne() {
        let pasteboard = UIPasteboard.withUniqueName()
        addTeardownBlock { UIPasteboard.remove(withName: pasteboard.name) }
        let textView = ComposerChipTextView()
        textView.pasteboard = pasteboard
        var pasted: ComposerDropRoute?
        textView.onAttach = { pasted = $0 }
        pasteboard.itemProviders = [
            provider(offering: [.pdf], named: "report.pdf"),
            provider(offering: [.plainText], named: "notes.txt"),
            provider(offering: [.png], named: "photo.png"),
        ]

        textView.paste(nil)

        XCTAssertEqual(pasted?.files.count, 2)
        XCTAssertEqual(pasted?.images.count, 1)
    }

    func testTextIsNeverRoutedAsAFile() {
        let copies = [
            provider(offering: [.webArchive, .flatRTFD, .html, .utf8PlainText]),
            provider(offering: [.flatRTFD]),
            provider(offering: [.webArchive]),
            provider(offering: [.url, .utf8PlainText]),
            provider(offering: [.plainText], named: "notes.txt"),
        ]
        for copy in copies {
            XCTAssertNil(ComposerDropRoute(providers: [copy], skipsUnroutable: true), "\(copy)")
        }
    }

    private func provider(offering types: [UTType], named name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        for type in types {
            provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                completion(Data("x".utf8), nil)
                return nil
            }
        }
        provider.suggestedName = name
        return provider
    }

    private func imageProvider() -> NSItemProvider {
        NSItemProvider(object: UIImage(systemName: "star") ?? UIImage())
    }

    private func fileProvider() -> NSItemProvider {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: url.path, contents: Data("hi".utf8))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return NSItemProvider(contentsOf: url) ?? NSItemProvider()
    }
}

@MainActor
final class ComposerFocusTransitionTests: XCTestCase {
    private final class AppearingController: UIViewController {
        var onAppearance: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let appeared = onAppearance
            onAppearance = nil
            DispatchQueue.main.async { appeared?() }
        }
    }

    func testHostedSuccessfulSendDismissesTheEditor() throws {
        let state = ComposerPresentationHarnessState()
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        let window = try show(host)
        defer { cleanUp(window) }
        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        let draft = state.text
        let blurred = XCTNSNotificationExpectation(name: UITextView.textDidEndEditingNotification, object: editor)
        state.isFocused = false
        host.rootView = ComposerPresentationHarness(state: state, updateRevision: 1)
        host.view.layoutIfNeeded()
        wait(for: [blurred], timeout: transitionTimeout)
        XCTAssertFalse(editor.isFirstResponder)
        XCTAssertEqual(state.text, draft)
    }

    func testHostedQueuedSendBlurCannotDismissNewerEditingSession() throws {
        let state = ComposerPresentationHarnessState()
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        let window = try show(host)
        defer { cleanUp(window) }
        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        state.isFocused = false
        host.rootView = ComposerPresentationHarness(state: state, updateRevision: 1)
        host.view.layoutIfNeeded()
        XCTAssertTrue(editor.resignFirstResponder())
        state.isFocused = true
        XCTAssertTrue(editor.becomeFirstResponder())
        let settled = expectation(description: "queued blur rechecks focus")
        Task { @MainActor in
            await Task.yield()
            settled.fulfill()
        }
        wait(for: [settled], timeout: transitionTimeout)
        XCTAssertTrue(editor.isFirstResponder)
        XCTAssertTrue(state.isFocused)
    }

    func testFocusDuringAPopWaitsUntilTheTransitionFinishes() throws {
        let textView = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        try withPopTransition(content: textView) { _ in
            XCTAssertFalse(textView.becomeFirstResponder())
            XCTAssertFalse(textView.isFirstResponder)
        } after: {
            XCTAssertTrue(textView.isFirstResponder)
        }
    }

    func testBoundBlurDuringAPopCancelsDeferredFocus() throws {
        let state = ComposerPresentationHarnessState()
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        var editor: ComposerChipTextView?
        try withPopTransition(content: host.view, child: host, beforePush: {
            editor = findEditor(in: host.view)
            XCTAssertEqual(editor?.becomeFirstResponder(), true)
        }) { root in
            XCTAssertEqual(editor?.becomeFirstResponder(), false)
            state.isFocused = false
            host.rootView = ComposerPresentationHarness(state: state, updateRevision: 1)
            root.view.layoutIfNeeded()
            XCTAssertEqual(editor?.becomeFirstResponder(), false)
        } after: {
            XCTAssertEqual(editor?.isFirstResponder, false)
            XCTAssertFalse(state.isFocused)
        }
    }

    func testFocusedComposerRestoresFocusAfterNavigationRoundTrip() throws {
        let state = ComposerPresentationHarnessState()
        let host = UIHostingController(rootView: ComposerPresentationHarness(state: state, updateRevision: 0))
        var editor: ComposerChipTextView?
        try withPopTransition(content: host.view, child: host, beforePush: {
            editor = findEditor(in: host.view)
            XCTAssertEqual(editor?.becomeFirstResponder(), true)
            XCTAssertTrue(state.isFocused)
        }) { root in
            host.rootView = ComposerPresentationHarness(state: state, updateRevision: 1)
            root.view.layoutIfNeeded()
        } after: {
            XCTAssertEqual(editor?.isFirstResponder, true)
            XCTAssertTrue(state.isFocused)
        }
    }

    private let transitionTimeout: TimeInterval = 30

    private func withPopTransition(
        content: UIView,
        child: UIViewController? = nil,
        beforePush: () -> Void = {},
        during: @escaping (UIViewController) -> Void,
        after: () -> Void
    ) throws {
        let root = AppearingController()
        if let child { root.addChild(child) }
        root.view.addSubview(content)
        content.frame = CGRect(x: 0, y: 0, width: 350, height: 200)
        child?.didMove(toParent: root)
        let navigation = UINavigationController(rootViewController: root)
        let appeared = expectation(description: "root appeared")
        root.onAppearance = { appeared.fulfill() }
        let window = try show(navigation)
        defer { cleanUp(window) }
        wait(for: [appeared], timeout: transitionTimeout)

        beforePush()
        let destination = AppearingController()
        let pushed = expectation(description: "destination appeared")
        destination.onAppearance = { pushed.fulfill() }
        navigation.pushViewController(destination, animated: true)
        wait(for: [pushed], timeout: transitionTimeout)
        navigation.popViewController(animated: true)
        let coordinator = try XCTUnwrap(root.transitionCoordinator)
        let settled = expectation(description: "pop finished")
        coordinator.animate(alongsideTransition: { _ in
            XCTAssertNotNil(content.window)
            during(root)
        }, completion: { _ in
            DispatchQueue.main.async { settled.fulfill() }
        })
        wait(for: [settled], timeout: transitionTimeout)
        after()
    }
}

@MainActor
private func findEditor(in view: UIView) -> ComposerChipTextView? {
    (view as? ComposerChipTextView) ?? view.subviews.lazy.compactMap { findEditor(in: $0) }.first
}

@MainActor
private func show(_ root: UIViewController, size: CGSize? = nil) throws -> UIWindow {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    if let size { window.frame.size = size }
    window.rootViewController = root
    window.makeKeyAndVisible()
    root.view.layoutIfNeeded()
    return window
}

@MainActor
private func cleanUp(_ window: UIWindow) {
    window.endEditing(true)
    window.isHidden = true
    window.rootViewController = nil
}

@MainActor
final class ComposerUndoTests: XCTestCase {
    func testNarrowingTheEditorKeepsTheReferenceAndCanUndoTypingAfterIt() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 460, height: 480))
        let editor = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: 440, height: 120))
        window.addSubview(editor)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let path = "Source/WorkspaceProjectConfiguration.swift"
        editor.chipFilePaths = [path]
        editor.font = .systemFont(ofSize: 22)
        XCTAssertTrue(editor.becomeFirstResponder())
        editor.replaceDocument(with: "@\(path) ")
        editor.layoutIfNeeded()
        editor.insertText("check")
        let caret = editor.sourceSelection

        editor.frame.size.width = 190
        editor.layoutIfNeeded()
        editor.refreshChipsIfNeeded()

        let reference = try XCTUnwrap(editor.attributedText.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertLessThanOrEqual(reference.bounds.width, editor.bounds.width)
        XCTAssertEqual(editor.sourceText, "@\(path) check")
        XCTAssertEqual(editor.sourceSelection, caret)
        try XCTUnwrap(editor.undoManager).undo()
        XCTAssertEqual(editor.sourceText, "@\(path) ")
    }

    func testRedrawingMidDictationLeavesItsUndoGroupOpen() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let textView = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        textView.chipFilePaths = ["README.md"]
        XCTAssertTrue(textView.becomeFirstResponder())
        let undoManager = try XCTUnwrap(textView.undoManager)

        undoManager.beginUndoGrouping()
        let dictationLevel = undoManager.groupingLevel
        textView.insertText("check ")
        textView.replaceDocument(with: "check @README.md ")

        XCTAssertEqual(undoManager.groupingLevel, dictationLevel)
        guard undoManager.groupingLevel == dictationLevel else { return }
        let idle = XCTNSNotificationExpectation(name: .NSUndoManagerDidCloseUndoGroup, object: undoManager)
        idle.handler = { _ in undoManager.groupingLevel == 0 }
        undoManager.endUndoGrouping()
        wait(for: [idle], timeout: 5)

        let turned = expectation(description: "main queue turns after the last group closes")
        DispatchQueue.main.async { turned.fulfill() }
        wait(for: [turned], timeout: 5)
        XCTAssertFalse(undoManager.canUndo, "Undo must not put back text the redrawn chips no longer describe")
    }
}

@MainActor final class ComposerKeyboardCommandTests: XCTestCase {
    func testKeyboardCommandsWaitForIMECompositionToFinish() throws {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.keyboardCommands = commands { performed.append($0) }
        let keys = try XCTUnwrap(editor.keyCommands?.filter { $0.title.hasPrefix("test-") })
        XCTAssertEqual(keys.count, 3)

        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        _ = try XCTUnwrap(editor.markedTextRange)
        for key in keys {
            let action = try XCTUnwrap(key.action)
            XCTAssertFalse(editor.canPerformAction(action, withSender: key))
            editor.perform(action)
        }
        XCTAssertEqual(performed, [])

        editor.unmarkText()
        for key in keys {
            editor.perform(try XCTUnwrap(key.action))
        }
        XCTAssertEqual(performed, ["test-send", "test-alternate", "test-escape"])
    }

    func testAKeyListedEarlierDoesNothingOnceTheEditorLocksOrTheGateCloses() throws {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.keyboardCommands = commands { performed.append($0) }
        let send = try XCTUnwrap(editor.keyCommands?.first { $0.title == "test-send" }?.action)

        editor.isEditable = false
        editor.perform(send)
        editor.isEditable = true
        editor.keyboardCommands = ComposerKeyboardCommands()
        XCTAssertFalse(editor.canPerformAction(send, withSender: nil))
        editor.perform(send)

        XCTAssertEqual(performed, [])
    }

    func testTheGitAccentLeavesTextTypingColorAndUndoAlone() throws {
        let editor = ComposerChipTextView()
        editor.chipSessions = HermesSessionReferenceCatalog(profile: "default")
        editor.textColor = .appText
        editor.text = "Review @staged"
        let layout = try XCTUnwrap(editor.textLayoutManager)
        func accented() -> [String] {
            var tokens: [String] = []
            layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { _, attributes, range in
                if attributes[.foregroundColor] != nil {
                    let start = layout.offset(from: layout.documentRange.location, to: range.location)
                    let length = layout.offset(from: range.location, to: range.endLocation)
                    tokens.append((editor.text as NSString).substring(with: NSRange(location: start, length: length)))
                }
                return true
            }
            return tokens
        }

        editor.refreshChipsIfNeeded()
        editor.selectedRange = NSRange(location: 14, length: 0)
        XCTAssertEqual(accented(), ["@staged"])
        XCTAssertEqual(editor.textColor, .appText)
        XCTAssertEqual(editor.typingAttributes[.foregroundColor] as? UIColor, .appText)

        editor.insertText("x")
        editor.refreshChipsIfNeeded()
        XCTAssertEqual(accented(), [])
        editor.undoManager?.undo()
        editor.refreshChipsIfNeeded()
        XCTAssertEqual(editor.sourceText, "Review @staged")
        XCTAssertEqual(accented(), ["@staged"])
    }

    func testArrowsAndReturnServeTheMentionListOnlyWhileItAsksAndNeverDuringComposition() throws {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.returnSends = true
        editor.recallLastSentText = { "last" }
        editor.keyboardCommands = commands { performed.append($0) }
        func press(_ input: String) throws {
            editor.perform(try XCTUnwrap(editor.keyCommands?.first { $0.input == input && $0.modifierFlags == [] }?.action))
        }

        editor.keyboardCommands.moveHighlight = { performed.append("move \($0)") }
        try press(UIKeyCommand.inputDownArrow)
        try press(UIKeyCommand.inputUpArrow)
        try press("\r")
        editor.keyboardCommands.acceptHighlight = { performed.append("accept") }
        try press("\r")
        XCTAssertEqual(performed, ["move 1", "move -1", "test-send", "accept"])

        let accept = try XCTUnwrap(returnKey(in: editor, modifiers: [])?.action)
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertFalse(editor.canPerformAction(accept, withSender: nil))
        XCTAssertNil(editor.keyCommands?.first { $0.input == UIKeyCommand.inputDownArrow })
    }

    func testReturnSendsOnlyWhenTurnedOnAndShiftOrOptionReturnTypesANewline() throws {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.keyboardCommands = commands { performed.append($0) }
        XCTAssertNil(returnKey(in: editor, modifiers: []))

        editor.returnSends = true
        editor.perform(try XCTUnwrap(returnKey(in: editor, modifiers: [])?.action))
        editor.perform(try XCTUnwrap(returnKey(in: editor, modifiers: .shift)?.action))
        editor.perform(try XCTUnwrap(returnKey(in: editor, modifiers: .alternate)?.action))

        XCTAssertEqual(performed, ["test-send"])
        XCTAssertEqual(editor.text, "\n\n")
    }

    func testReturnDoesNothingWhileSendIsUnavailable() throws {
        let editor = ComposerChipTextView()
        editor.returnSends = true
        let send = try XCTUnwrap(returnKey(in: editor, modifiers: [])?.action)

        XCTAssertTrue(editor.canPerformAction(send, withSender: nil))
        editor.perform(send)
        editor.insertText("\n")

        XCTAssertEqual(editor.text, "")
    }

    func testReturnConfirmsAnIMECompositionInsteadOfSending() throws {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.keyboardCommands = commands { performed.append($0) }
        editor.returnSends = true
        let send = try XCTUnwrap(returnKey(in: editor, modifiers: [])?.action)

        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNil(returnKey(in: editor, modifiers: []))
        XCTAssertFalse(editor.canPerformAction(send, withSender: nil))
        editor.perform(send)
        editor.insertText("\n")

        XCTAssertEqual(performed, [])
    }

    func testOnScreenReturnSendsAndShowsSendOnlyWhenTurnedOn() {
        let editor = ComposerChipTextView()
        var performed: [String] = []
        editor.keyboardCommands = commands { performed.append($0) }

        editor.insertText("\n")
        XCTAssertEqual(editor.returnKeyType, .default)

        editor.returnSends = true
        editor.insertText("\n")

        XCTAssertEqual(editor.returnKeyType, .send)
        XCTAssertEqual(performed, ["test-send"])
        XCTAssertEqual(editor.text, "\n")
    }

    private func returnKey(in editor: ComposerChipTextView, modifiers: UIKeyModifierFlags) -> UIKeyCommand? {
        editor.keyCommands?.first { $0.input == "\r" && $0.modifierFlags == modifiers }
    }

    private func commands(_ record: @escaping (String) -> Void) -> ComposerKeyboardCommands {
        ComposerKeyboardCommands(
            send: .init(title: "test-send") { record("test-send") },
            alternateSend: .init(title: "test-alternate") { record("test-alternate") },
            escape: .init(title: "test-escape") { record("test-escape") }
        )
    }
}

@MainActor
final class ComposerLargePasteTests: XCTestCase {
    func testAPastePastTheLimitStagesAFileAndLeavesTheEditorAlone() {
        XCTAssertFalse(ComposerLargePaste.converts(String(repeating: "😀", count: 1_500)))
        let (textView, pasteboard) = makeEditor()
        textView.replaceDocument(with: "Why does this crash?")
        var staged: [String] = []
        textView.onPasteLargeText = { staged.append($0) }
        let log = String(repeating: "😀", count: 1_501)
        pasteboard.string = log

        textView.paste(nil)

        XCTAssertEqual(staged, [log])
        XCTAssertEqual(textView.sourceText, "Why does this crash?")
    }

    func testPasteAsTextInsertsInlineAndUndoes() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let (textView, pasteboard) = makeEditor()
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.isHidden = true
        }
        XCTAssertNil(pasteAsTextCommand(in: textView), "Rooms and webui keep plain paste only")
        textView.onPasteLargeText = { _ in XCTFail("Paste as Text never stages a file") }
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.replaceDocument(with: "Why? ")
        let log = String(repeating: "x", count: 3_001)
        pasteboard.string = log
        let action = try XCTUnwrap(pasteAsTextCommand(in: textView)?.action)

        textView.perform(action, with: nil)
        XCTAssertEqual(textView.sourceText, "Why? " + log)

        try XCTUnwrap(textView.undoManager).undo()
        XCTAssertEqual(textView.sourceText, "Why? ")
    }

    private func makeEditor() -> (ComposerChipTextView, UIPasteboard) {
        let pasteboard = UIPasteboard.withUniqueName()
        addTeardownBlock { UIPasteboard.remove(withName: pasteboard.name) }
        let textView = ComposerChipTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        textView.pasteboard = pasteboard
        return (textView, pasteboard)
    }

    private func pasteAsTextCommand(in textView: ComposerChipTextView) -> UIKeyCommand? {
        textView.keyCommands?.first { $0.input == "v" && $0.modifierFlags == [.command, .shift] }
    }
}
