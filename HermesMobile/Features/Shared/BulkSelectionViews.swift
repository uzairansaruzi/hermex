import SwiftUI

struct BulkSelectionList: Equatable {
    let selection: BulkSelection
    let candidates: BulkCandidates

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selection === rhs.selection && lhs.candidates == rhs.candidates
    }
}

extension EnvironmentValues {
    @Entry var bulkSelectionList: BulkSelectionList?
}

struct BulkSelectableLabel<Content: View>: View {
    let item: BulkItem
    let list: BulkSelectionList
    var contentInset: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        let isSelected = list.selection.selected.contains(item)
        let canPick = list.selection.canPick(item, in: list.candidates)
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(AppFont.title3())
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.appSecondary))
                .opacity(canPick || isSelected ? 1 : 0)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                content
                if let failure = list.selection.failure(for: item) {
                    Text(verbatim: failure)
                        .font(AppFont.footnote())
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, contentInset)
                        .padding(.bottom, contentInset)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(canPick ? 1 : 0.5)
        }
        .contentShape(Rectangle())
    }
}

extension View {
    func bulkSelectable(_ item: BulkItem, in list: BulkSelectionList) -> some View {
        disabled(!list.selection.canPick(item, in: list.candidates))
            .accessibilityAddTraits(list.selection.selected.contains(item) ? .isSelected : [])
    }

    func bulkSelectionPanel(_ list: BulkSelectionList?, actions: [BulkAction], showsClose: Bool = true) -> some View {
        modifier(BulkSelectionPanelInset(list: list, actions: actions, showsClose: showsClose))
    }
}

struct BulkSelectionCloseButton: View {
    let selection: BulkSelection

    var body: some View {
        Button(selection.outcome == nil ? "Cancel" : "Done", action: close)
            .disabled(selection.isStopping)
    }

    private func close() {
        if selection.isRunning { selection.stop() } else { selection.end() }
    }
}

private struct BulkSelectionPanelInset: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let list: BulkSelectionList?
    let actions: [BulkAction]
    let showsClose: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let list {
                    BulkSelectionPanel(selection: list.selection, candidates: list.candidates, actions: actions, showsClose: showsClose)
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .transition(ActionToastState.transition(reduceMotion: reduceMotion))
                }
            }
            .animation(ActionToastState.animation(reduceMotion: reduceMotion), value: list == nil)
            .onChange(of: list?.candidates) { _, candidates in
                if let candidates { list?.selection.keepOnly(candidates) }
            }
    }
}

private struct BulkSelectionPanel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var isTitleFocused: Bool
    let selection: BulkSelection
    let candidates: BulkCandidates
    let actions: [BulkAction]
    let showsClose: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let progress = selection.progress {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                    .accessibilityHidden(true)
            } else {
                hiddenFailures
                buttons
            }
        }
        .padding(16)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) {
            if selection.isRunning { selection.stop() } else { selection.end() }
        }
        .onAppear { isTitleFocused = true }
        .onChange(of: selection.outcome) { _, outcome in
            guard let outcome else { return }
            isTitleFocused = true
            AppHaptics.play(outcome.failures.isEmpty ? .success : .warning)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(AppFont.headline())
                    .foregroundStyle(.appPrimary)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($isTitleFocused)
            Spacer(minLength: 0)
            if showsClose {
                BulkSelectionCloseButton(selection: selection)
                    .font(AppFont.body())
                    .frame(minHeight: 44)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var title: String {
        if let progress = selection.progress { return String(localized: "\(progress.done) of \(progress.total)") }
        guard let outcome = selection.outcome else { return String(localized: "\(selection.selected.count) selected") }
        var parts: [String] = []
        if !outcome.changed.isEmpty { parts.append(outcome.action.result(outcome.changed.count)) }
        if !outcome.failures.isEmpty { parts.append(String(localized: "\(outcome.failures.count) failed")) }
        if parts.isEmpty { parts.append(outcome.action.inverse.result(selection.leftToUndo.count)) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    private var subtitle: String? {
        if let outcome = selection.outcome, !(outcome.changed.isEmpty && outcome.failures.isEmpty), !selection.leftToUndo.isEmpty {
            return outcome.action.inverse.result(selection.leftToUndo.count)
        }
        if selection.outcome != nil, selection.unchangedCount > 0 {
            return String(localized: "\(selection.unchangedCount) unchanged, still selected")
        }
        return selection.profile.map(HermesProfileName.display)
    }

    @ViewBuilder private var hiddenFailures: some View {
        let hidden = selection.outcome?.failures.filter { candidates[$0.item] == nil } ?? []
        let messages = hidden.reduce(into: [String]()) { if !$0.contains($1.message) { $0.append($1.message) } }
        ForEach(messages, id: \.self) { message in
            Text(verbatim: message)
                .font(AppFont.footnote())
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        let retryCount = selection.retryable(in: candidates).count
        let offered = actions.filter { selection.count(of: $0, in: candidates) > 0 }
        return layout {
            if !selection.undoable.isEmpty {
                Button { selection.undo() } label: { label("Undo", systemImage: "arrow.uturn.backward") }
            }
            if retryCount > 0 {
                Button { selection.retry() } label: { label("Retry \(retryCount)", systemImage: "arrow.clockwise") }
                    .buttonStyle(.appProminent)
            } else if !offered.isEmpty {
                ForEach(offered, id: \.self) { action in
                    Button { selection.run(action) } label: {
                        label(action.title(selection.count(of: action, in: candidates)), systemImage: action.systemImage)
                    }
                }
            } else if selection.outcome == nil {
                ForEach(actions, id: \.self) { action in
                    Button {} label: { label(action.title, systemImage: action.systemImage) }
                }
                .disabled(true)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private func label(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(AppFont.subheadline(weight: .semibold))
            .frame(maxWidth: .infinity)
    }
}

private extension BulkAction {
    var title: LocalizedStringKey {
        switch self {
        case .archive: "Archive"
        case .unarchive: "Unarchive"
        case .pause: "Pause"
        case .resume: "Resume"
        }
    }

    func title(_ count: Int) -> LocalizedStringKey {
        switch self {
        case .archive: "Archive \(count)"
        case .unarchive: "Unarchive \(count)"
        case .pause: "Pause \(count)"
        case .resume: "Resume \(count)"
        }
    }

    func result(_ count: Int) -> String {
        switch self {
        case .archive: String(localized: "\(count) archived")
        case .unarchive: String(localized: "\(count) unarchived")
        case .pause: String(localized: "\(count) paused")
        case .resume: String(localized: "\(count) resumed")
        }
    }

    var systemImage: String {
        switch self {
        case .archive: "archivebox"
        case .unarchive: "arrow.up.bin"
        case .pause: "pause.fill"
        case .resume: "play.circle"
        }
    }
}
