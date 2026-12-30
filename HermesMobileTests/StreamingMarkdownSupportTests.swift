import XCTest
import SwiftUI
import UIKit
@testable import HermesMobile

final class StreamingMarkdownBlockSplitterTests: XCTestCase {
    func testTableAppearsWithItsSeparatorAndStreamsBodyRowsImmediately() {
        let sealed = String(repeating: "Line of prose.\n", count: 400) + "\n"
        let prose = "Lunch\n\n"
        let header = "| Stop | Walk | Stay |\n| --- | --- | "
        let initial = StreamingMarkdownBlockSplitter.split(sealed + prose)
        for candidate in [
            header, "| Stop | Walk\n--- | ", "| Stop |\n| ",
            "| A || C |\n| --- | --- | ", "| A \\| B | C |\n| --- | ", "| A | B |\r\n| :--- | "
        ] {
            for length in 1...candidate.count {
                let split = StreamingMarkdownBlockSplitter.split(sealed + prose + candidate.prefix(length))
                XCTAssertEqual(split.stableChunks, initial.stableChunks)
                XCTAssertEqual(split.streamingMarkdown(releasedTableStart: nil), prose, String(candidate.prefix(length)))
            }
            let complete = prose + candidate + "-"
            XCTAssertEqual(StreamingMarkdownBlockSplitter.split(complete).streamingMarkdown(releasedTableStart: nil), complete)
        }
        let table = prose + "| Walking directions from the ferry landing | Walk | Stay |\n| --- | --- | --- |\n"
            + String(repeating: "| Pier | 5 min | 10 min |\n", count: 24)
        let marker = StreamingMarkdownBlockSplitter.split(table + "| ")
        XCTAssertEqual(marker.streamingMarkdown(releasedTableStart: nil), table)
        let row = StreamingMarkdownBlockSplitter.split(table + "| Ferry")
        XCTAssertEqual(row.streamingMarkdown(releasedTableStart: nil), table + "| Ferry")
    }

    @MainActor
    func testUnconfirmedHeaderAppearsOnStopOrWhileWaitingForMoreTokens() async {
        let held = expectation(description: "The partial header takes no space")
        let visible = expectation(description: "The stalled header becomes visible")
        func reply(_ text: String) -> some View {
            MarkdownRenderer(content: text, isStreaming: true)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { shown in
                    (shown ? visible : held).fulfill()
                }
                .frame(maxHeight: .infinity, alignment: .top)
        }
        let host = UIHostingController(rootView: reply("| Stop "))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await fulfillment(of: [held], timeout: 5)
        let text = "| Stop | Walk |\n| --"
        host.rootView = reply(text)
        await fulfillment(of: [visible], timeout: 5)

        let stopped = UIHostingController(rootView: MarkdownRenderer(content: text, isStreaming: true))
        XCTAssertEqual(stopped.sizeThatFits(in: window.bounds.size).height, 0)
        stopped.rootView = MarkdownRenderer(content: text, isStreaming: false)
        XCTAssertGreaterThan(stopped.sizeThatFits(in: window.bounds.size).height, 0)
    }

    func testLiteralPipesCodeAndDisprovedTablesRemainVisible() {
        for text in [
            "Use a | b",
            "| A long line of prose that is already visible |",
            "| H | " + String(repeating: "value | ", count: 96) + "\n|",
            "    | Stop | Walk |",
            "```text\n\n| Stop | Walk |",
            "| A | B |\nJust prose",
            "| A | B |\nJust prose\n|",
            "| A | B |\n| - |\n|"
        ] {
            let split = StreamingMarkdownBlockSplitter.split(text)
            XCTAssertEqual(split.streamingMarkdown(releasedTableStart: nil), text)
        }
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
