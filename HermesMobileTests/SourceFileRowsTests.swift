import XCTest
@testable import HermesMobile

final class SourceFileRowsTests: XCTestCase {
    func testLinesDropTheTrailingNewlineStripCarriageReturnsAndExpandTabs() {
        XCTAssertEqual(SourceFileRows.lines(in: "a\n\tb\r\nc\n"), ["a", "    b", "c"])
        XCTAssertEqual(SourceFileRows.lines(in: ""), [""], "An empty file is one blank line, not none.")
        XCTAssertEqual(SourceFileRows.lines(in: "\n"), [""], "A lone newline is one blank line.")
        XCTAssertEqual(SourceFileRows.lines(in: "a\n\n"), ["a", ""], "Only the final newline is dropped.")
    }
}
