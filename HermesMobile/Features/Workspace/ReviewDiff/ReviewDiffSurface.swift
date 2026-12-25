import SwiftUI

struct ReviewDiffScrollTarget: Equatable {
    enum Anchor: Equatable {
        case fileHeader(String)
        case row(String)
    }

    let anchor: Anchor
    let token = UUID()
}

struct ReviewDiffSurface: UIViewRepresentable {
    let rows: [ReviewDiffRow]
    let rowsVersion: Int
    let collapsedFileIDs: Set<String>
    let viewedFileIDs: Set<String>
    let selectedRowIDs: Set<String>
    let isRefreshing: Bool
    let scrollTarget: ReviewDiffScrollTarget?
    var presentation: ReviewDiffPresentation = .diff
    var wrapsLines = false
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?
    var tokensByRowID: [String: [SourceHighlightRun]] = [:]
    var tokensVersion = 0
    var onVisibleRowRangeChange: ((ClosedRange<Int>?) -> Void)? = nil
    let onToggleFile: (String) -> Void
    let onToggleViewed: (String) -> Void
    let onLinePress: (ReviewDiffLinePress) -> Void
    let onRefresh: () -> Void

    final class Coordinator {
        var appliedRowsVersion = -1
        var appliedTokensVersion = -1
        var appliedScrollToken: UUID?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ReviewDiffSurfaceView {
        ReviewDiffSurfaceView(presentation: presentation)
    }

    func updateUIView(_ view: ReviewDiffSurfaceView, context: Context) {
        let coordinator = context.coordinator
        let canvas = view.canvas
        canvas.onToggleFile = onToggleFile
        canvas.onToggleViewed = onToggleViewed
        canvas.onLinePress = onLinePress
        view.onPullToRefresh = onRefresh
        view.onVisibleRowRangeChange = onVisibleRowRangeChange

        if coordinator.appliedRowsVersion != rowsVersion {
            coordinator.appliedRowsVersion = rowsVersion
            view.setRows(rows)
        }
        view.setAppearance(
            wrapsLines: wrapsLines, customCodeSize: customCodeSize.map { CGFloat($0) }, fontFamily: AppFontSettings.shared.family
        )
        if coordinator.appliedTokensVersion != tokensVersion {
            coordinator.appliedTokensVersion = tokensVersion
            canvas.tokensByRowID = tokensByRowID
        }
        view.setCollapsedFileIDs(collapsedFileIDs)
        if canvas.viewedFileIDs != viewedFileIDs { canvas.viewedFileIDs = viewedFileIDs }
        if canvas.selectedRowIDs != selectedRowIDs { canvas.selectedRowIDs = selectedRowIDs }
        view.setRefreshing(isRefreshing)

        if let scrollTarget, coordinator.appliedScrollToken != scrollTarget.token {
            coordinator.appliedScrollToken = scrollTarget.token
            view.scroll(to: scrollTarget.anchor)
        }
    }
}
