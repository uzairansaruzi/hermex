import XCTest
@testable import HermesMobile

@MainActor
final class SourceFileViewModelTests: XCTestCase {
    private func loadedModel(lineCount: Int, path: String = "data.json") async -> SourceFileViewModel {
        let model = SourceFileViewModel(path: path, serverLanguage: nil)
        let content = (0..<lineCount).map { "{\"n\": \($0)}" }.joined(separator: "\n")
        await model.load(content: content)
        return model
    }

    func testNewRowsDropTheSelectionAndOpenComment() async {
        let model = await loadedModel(lineCount: 3)
        model.selection.tap(rowID: SourceFileRows.rowID(forLineIndex: 0), fileID: SourceFileRows.fileID)
        model.commentComposer.context = model.selection.sourceCommentContext(in: model.rows, path: "data.json", language: "json")

        await model.load(content: "{}")

        XCTAssertTrue(model.selection.isEmpty)
        XCTAssertNil(model.commentComposer.add(comment: "stale"))
    }

    func testUnsupportedFileNeverRequestsHighlighting() async {
        let model = await loadedModel(lineCount: 5, path: "notes.txt")
        model.highlights.visibleRowRangeChanged(0...4)
        XCTAssertNil(model.highlights.highlightTask)
    }

    func testVisibleRowsAreColouredAndSmallScrollsDoNotReRequest() async {
        let highlights = await loadedModel(lineCount: 500).highlights

        highlights.visibleRowRangeChanged(0...30)
        await highlights.highlightTask?.value

        XCTAssertNotNil(highlights.tokensByRowID["source:line:0"])
        XCTAssertNil(highlights.tokensByRowID["source:line:400"])

        highlights.visibleRowRangeChanged(5...35)
        XCTAssertNil(highlights.highlightTask, "Moving fewer than twenty rows keeps the last request.")

        highlights.visibleRowRangeChanged(300...330)
        await highlights.highlightTask?.value
        XCTAssertNotNil(highlights.tokensByRowID["source:line:300"])
        XCTAssertNotNil(highlights.tokensByRowID["source:line:0"], "Earlier colour survives later requests.")
    }
}
