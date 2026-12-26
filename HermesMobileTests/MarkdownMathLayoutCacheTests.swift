import XCTest
@testable import HermesMobile

final class MarkdownMathLayoutCacheTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MarkdownMathLayoutCache.removeAll()
    }

    override func tearDown() {
        MarkdownMathLayoutCache.removeAll()
        super.tearDown()
    }

    func testUnclosedDisplayDelimitersStayLiteralUntilTheStreamClosesThem() {
        let partial = #"\[one \[two "#
        XCTAssertEqual(MarkdownMathSegmenter.segments(in: partial), [.markdown(partial)])
        XCTAssertEqual(MarkdownMathSegmenter.segments(in: partial + "$$x$$"),
                       [.markdown(partial), .displayMath("x")])
        XCTAssertEqual(MarkdownMathSegmenter.segments(in: partial + #"\]"#),
                       [.displayMath(#"one \[two"#)])
        let protected = #"\[one `\]` \\]"#
        XCTAssertEqual(MarkdownMathSegmenter.segments(in: protected), [.markdown(protected)])
    }

    func testUnclosedInlineDelimitersDoNotHideMathOnTheNextLine() {
        let partial = #"\(one \(two "#
        let image = MarkdownMathFormatter.inlineMathImages(in: "$x^2$")
        XCTAssertEqual(MarkdownMathFormatter.inlineMathImages(in: partial), partial)
        XCTAssertEqual(MarkdownMathFormatter.inlineMathImages(in: partial + "\n" + #"\(x^2\)"#),
                       partial + "\n" + image)
        XCTAssertEqual(MarkdownMathFormatter.inlineMathImages(in: partial + "$x^2$"), partial + image)
    }

    func testUncachedLayoutDoesNotPopulateTheCache() {
        let content = "streaming answer with no math"

        XCTAssertFalse(MarkdownMathLayoutCache.hasCachedLayout(for: content))

        let uncached = MarkdownMathLayoutCache.uncachedLayout(for: content)

        XCTAssertFalse(
            MarkdownMathLayoutCache.hasCachedLayout(for: content),
            "The streaming path must not write to the cache; per-token entries would evict settled answers."
        )

        let cached = MarkdownMathLayoutCache.layout(for: content)

        XCTAssertTrue(
            MarkdownMathLayoutCache.hasCachedLayout(for: content),
            "The settled path is expected to memoize."
        )
        XCTAssertEqual(uncached, cached, "Cached and uncached layouts must agree.")
    }
}
