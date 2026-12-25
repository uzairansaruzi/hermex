import Foundation
import OSLog

@MainActor
@Observable
final class SourceFileViewModel {
    private(set) var rows: [ReviewDiffRow] = []
    private(set) var rowsVersion = 0
    var selection = ReviewDiffSelection()
    var commentComposer = ReviewCommentComposer()

    let language: String?
    let highlights = ReviewDiffHighlightModel()

    init(path: String, serverLanguage: String?) {
        language = SourceHighlightLanguage.resolve(path: path, serverLanguage: serverLanguage)
    }

    func load(content: String) async {
        let built = await Task.detached(priority: .userInitiated) {
            let state = reviewDiffSignposter.beginInterval("BuildSourceRows")
            let rows = SourceFileRows.rows(for: SourceFileRows.lines(in: content))
            reviewDiffSignposter.endInterval("BuildSourceRows", state, "rows=\(rows.count)")
            return rows
        }.value
        guard !Task.isCancelled else { return }
        rows = built
        rowsVersion += 1
        dropSelection()
        highlights.reset()
        highlights.setRows(built, language: language)
    }

    func dropSelection() {
        selection.clear()
        commentComposer.discard()
    }
}
