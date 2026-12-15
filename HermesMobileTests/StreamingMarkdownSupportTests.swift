import XCTest
import SwiftUI
import UIKit
@testable import HermesMobile

final class StreamingMarkdownBlockSplitterTests: XCTestCase {
    func testCompletedFenceSealsStableChunk() {
        let stableBody = String(repeating: "A", count: 6_100)
        let text = """
        \(stableBody)
        ```swift
        let answer = 42
        ```
        Still streaming
        """

        let segments = StreamingMarkdownBlockSplitter.split(text)

        XCTAssertEqual(segments.stableChunks.count, 1)
        XCTAssertTrue(segments.stableChunks[0].text.contains(stableBody))
        XCTAssertTrue(segments.activeMarkdown.contains("Still streaming"))
    }

    func testNestedFenceSealsOnlyAfterItsOwnClosingRun() {
        let prose = String(repeating: "Line of prose.\n", count: 400)
        for (open, close) in [("````markdown", "````"), ("~~~markdown", "~~~")] {
            let fence = "\(open)\n```swift\nlet a = 1\n\nlet b = 2\n```\n\(close)\n"
            let segments = StreamingMarkdownBlockSplitter.split(prose + fence + "After\n")

            XCTAssertEqual(segments.stableChunks.map(\.text), [prose + fence], open)
            XCTAssertEqual(segments.activeMarkdown, "After\n", open)
        }
    }

    func testHeadingBoundaryCanSealWithoutFence() {
        let prose = String(repeating: "Line of prose.\n", count: 500)
        let text = prose + "## Next section\nMore text"

        let segments = StreamingMarkdownBlockSplitter.split(text)

        XCTAssertFalse(segments.stableChunks.isEmpty)
        XCTAssertTrue(segments.activeMarkdown.contains("More text"))
    }

    func testStableChunkThresholdCountsUTF8Bytes() {
        let prose = String(repeating: "日本語の文章です。\n", count: 260)
        XCTAssertLessThan(prose.count, StreamingMarkdownBlockSplitter.stableChunkTargetUTF8Count)
        let text = prose + "## 次の節\nMore text"

        let segments = StreamingMarkdownBlockSplitter.split(text)

        XCTAssertEqual(segments.stableChunks.map(\.text), [prose + "## 次の節\n"])
        XCTAssertEqual(segments.activeMarkdown, "More text")
    }

    func testIndentedFenceWithTrailingWhitespaceKeepsItsBody() {
        let fence = "   ```swift \t\n" + String(repeating: "let x = 1\n\n", count: 700) + "\t```\t\n"
        let text = fence + "tail"

        let segments = StreamingMarkdownBlockSplitter.split(text)

        XCTAssertEqual(segments.stableChunks.map(\.text), [fence])
        XCTAssertEqual(segments.activeMarkdown, "tail")
    }
}

final class MarkdownPreviewChunkerTests: XCTestCase {
    static func largeDocument() -> String {
        (1...120).map { index in
            """
            ## Release \(index)

            \(String(repeating: "Fixed a stream reattach edge case after a tunnel idle timeout. ", count: 6))

            ```swift
            let cursor = stream.lastEventID // \(index)

            try await client.resume(from: cursor)
            ```

            """
        }.joined() + "Final paragraph.\n"
    }

    func testLargeMarkdownWithoutSafeBoundaryStaysOneDocument() {
        let oneParagraph = String(repeating: "word ", count: 2_000)

        XCTAssertNil(MarkdownPreviewChunker.chunks(for: oneParagraph))
    }

    func testLargeMarkdownSplitsLosslesslyWithoutBreakingFences() throws {
        let document = Self.largeDocument()
        let chunks = try XCTUnwrap(MarkdownPreviewChunker.chunks(for: document))

        XCTAssertGreaterThanOrEqual(chunks.count, 8)
        XCTAssertEqual(chunks.map(\.text).joined(), document)
        XCTAssertEqual(chunks.map(\.id), Array(chunks.indices))
        XCTAssertEqual(chunks.first?.topSpacing, 0)
        for chunk in chunks {
            let fences = chunk.text.split(separator: "\n").filter { $0.hasPrefix("```") }
            XCTAssertTrue(fences.count.isMultiple(of: 2), "Chunk \(chunk.id) splits a code fence.")
        }
    }
}

final class StreamingReasoningTextStateTests: XCTestCase {
    func testLargePrefixStreamReconstructsExactlyAndPreservesStableChunks() {
        let paragraph = "Hermes inspects the workspace before choosing the next step.\n\n"
        let fullText = String(String(repeating: paragraph, count: 1_500).prefix(80_000))
        var state = StreamingReasoningTextState()
        var previousChunks: [StreamingReasoningChunk] = []

        for characterCount in stride(from: 2_000, through: 80_000, by: 2_000) {
            let end = fullText.index(fullText.startIndex, offsetBy: characterCount)
            state.update(with: String(fullText[..<end]))

            XCTAssertEqual(Array(state.stableChunks.prefix(previousChunks.count)), previousChunks)
            XCTAssertLessThanOrEqual(
                state.activeTail.count,
                StreamingReasoningTextState.maximumActiveTailCharacterCount
            )
            previousChunks = state.stableChunks
        }

        XCTAssertEqual(Array(state.reconstructedText.utf8), Array(fullText.utf8))
        XCTAssertFalse(state.stableChunks.isEmpty)
    }

    func testLongUnbrokenTextUsesBoundedGraphemeSafeChunks() {
        let text = String(repeating: "x", count: 5_000)
        let state = StreamingReasoningTextState(text: text)

        XCTAssertTrue(state.stableChunks.allSatisfy {
            $0.text.count == StreamingReasoningTextState.targetChunkCharacterCount
        })
        XCTAssertLessThanOrEqual(
            state.activeTail.count,
            StreamingReasoningTextState.maximumActiveTailCharacterCount
        )
        XCTAssertEqual(state.reconstructedText, text)
    }

    func testEmojiAndMultiScalarGraphemesStayIntact() {
        let graphemes = ["👨🏽‍💻", "e\u{301}", "🇺🇸", "🫶🏻"]
        let text = String(repeating: graphemes.joined(), count: 800)
        let state = StreamingReasoningTextState(text: text)

        XCTAssertEqual(Array(state.reconstructedText.utf8), Array(text.utf8))
        XCTAssertTrue(state.stableChunks.allSatisfy { chunk in
            chunk.text.allSatisfy { graphemes.contains(String($0)) }
        })
    }

    func testPrefixAppendCanExtendTheFinalGrapheme() {
        let initialText = String(repeating: "x", count: 2_000) + "e"
        let extendedText = initialText + "\u{301}"
        var state = StreamingReasoningTextState(text: initialText)

        state.update(with: extendedText)

        XCTAssertEqual(Array(state.reconstructedText.utf8), Array(extendedText.utf8))
        XCTAssertTrue(state.activeTail.hasSuffix("e\u{301}"))
    }

    func testNonPrefixReplacementDropsPreviousChunks() {
        let original = String(repeating: "Original paragraph.\n\n", count: 200)
        let replacement = String(repeating: "Replacement paragraph.\n\n", count: 200)
        var state = StreamingReasoningTextState(text: original)

        state.update(with: replacement)

        XCTAssertEqual(state.stableChunks.first?.id, 0)
        XCTAssertTrue(state.stableChunks.first?.text.hasPrefix("Replacement") == true)
        XCTAssertFalse(state.reconstructedText.contains("Original"))
        XCTAssertEqual(state.reconstructedText, replacement)
    }

    func testTextStorageUpdateAppendsOnlyNewSuffix() {
        let rendered = String(repeating: "Long paragraph without breaks. ", count: 100)
        let newText = rendered + "Still streaming."

        XCTAssertEqual(
            StreamingReasoningTextStorageUpdate.make(
                renderedText: rendered,
                newText: newText
            ),
            .append("Still streaming.")
        )
    }

    func testTextStorageUpdateReplacesNonPrefixContent() {
        XCTAssertEqual(
            StreamingReasoningTextStorageUpdate.make(
                renderedText: "Old stream",
                newText: "Replacement stream"
            ),
            .replace("Replacement stream")
        )
    }

    func testTextStorageUpdatePreservesCrossUpdateGraphemeBytes() {
        let rendered = "Planning e"
        let newText = rendered + "\u{301}"

        XCTAssertEqual(
            StreamingReasoningTextStorageUpdate.make(
                renderedText: rendered,
                newText: newText
            ),
            .append("\u{301}")
        )
    }
}

final class TableCellWidthCapTests: XCTestCase {
    private let minWidth: CGFloat = 96
    private let maxWidth: CGFloat = 260

    func testIdealWidthAboveMaxClampsToMax() {
        let width = TableCellWidthCap.resolvedWidth(
            idealWidth: 1_200, proposedWidth: nil, minWidth: minWidth, maxWidth: maxWidth
        )
        XCTAssertEqual(width, maxWidth)
    }

    func testProposedColumnWidthOverridesIdealWidth() {
        let width = TableCellWidthCap.resolvedWidth(
            idealWidth: 40, proposedWidth: 200, minWidth: minWidth, maxWidth: maxWidth
        )
        XCTAssertEqual(width, 200)
    }
}

@MainActor final class ReasoningRenderingTests: XCTestCase {
    func testLiveReasoningFollowsOnlyWhileReadingTheNewestLines() {
        final class Reader: LiveReasoningTextView {
            var readerDragging = false
            var coasting = false
            override var isDragging: Bool { readerDragging }
            override var isDecelerating: Bool { coasting }
        }

        let view = Reader(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
        view.isEditable = false
        view.isSelectable = false
        var bottom: CGFloat { view.contentSize.height - view.bounds.height }
        func appendLines() {
            view.textStorage.append(NSAttributedString(string: String(repeating: "A thought\n", count: 20)))
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }

        appendLines()
        XCTAssertGreaterThan(bottom, 60)
        XCTAssertEqual(view.contentOffset.y, bottom, accuracy: 0.5)
        view.readerDragging = true
        view.contentOffset.y = 60
        appendLines()
        XCTAssertEqual(view.contentOffset.y, 60, accuracy: 0.5)
        view.coasting = true
        view.readerDragging = false
        view.contentOffset.y = 40
        appendLines()
        XCTAssertEqual(view.contentOffset.y, 40, accuracy: 0.5)
        view.coasting = false
        appendLines()
        XCTAssertEqual(view.contentOffset.y, 40, accuracy: 0.5)

        for coasting in [true, false] {
            view.readerDragging = !coasting
            view.coasting = coasting
            view.contentOffset.y = bottom + (coasting ? 0 : 20)
            if !coasting { view.layoutIfNeeded() }
            let reached = view.contentOffset.y
            appendLines()
            XCTAssertEqual(view.contentOffset.y, reached, accuracy: 0.5)
            view.readerDragging = false
            view.coasting = false
            appendLines()
            XCTAssertEqual(view.contentOffset.y, bottom, accuracy: 0.5)
        }
    }

    func testLiveReasoningShowsAppendsAndReplacements() async throws {
        let suite = "ReasoningRenderingTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(ThinkingAndToolCards.expanded.rawValue, forKey: ChatTranscriptDisplaySettings.thinkingAndToolCardsKey)
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = UIHostingController(rootView: ReasoningBlockView(text: "start", groupID: "thought", liveStreamID: "first").defaultAppStorage(defaults))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let long = String(repeating: "日本語と👩🏽‍💻の推論。\n\n", count: 200)
        for (text, stream) in [(long, "first"), (long + "tail", "first"), ("replacement", "first")] {
            host.rootView = ReasoningBlockView(text: text, groupID: "thought", liveStreamID: stream).defaultAppStorage(defaults)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            window.layoutIfNeeded()
            func textViews(in view: UIView) -> [UITextView] {
                (view as? UITextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
            }
            let expected = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let textView = try XCTUnwrap(textViews(in: host.view).first { $0.text == expected })
            XCTAssertEqual(textView.text, expected)
            XCTAssertEqual(textView.accessibilityLabel, expected)
        }
    }
}
