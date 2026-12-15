import SwiftUI

struct FilePathAutocompleteView: View {
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var emptyPanelHeight: CGFloat = 64

    @State private var displayed: LoadKey?

    let query: String
    let search: ComposerFilePathSearch
    let load: (String) async -> Void
    let onSelect: (ComposerFilePathSearch.Match) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !isCurrent || search.matches.isEmpty {
                emptyText
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(search.matches, id: \.id) { match in
                            FilePathRow(
                                match: match,
                                showsFolder: !query.hasPrefix("\(match.parentPath)/"),
                                onSelect: onSelect
                            )
                        }
                    }
                }
            }
        }
        .composerPanelHeight(panelHeight)
        .modifier(ComposerSuggestionSurface())
        .task(id: loadKey) {
            let request = loadKey
            await load(query)
            guard !Task.isCancelled, request == loadKey else { return }
            displayed = request
        }
    }

    private var loadKey: LoadKey { LoadKey(query: query, scope: search.scopeRevision) }
    private var isCurrent: Bool { displayed == loadKey }

    private struct LoadKey: Equatable {
        let query: String
        let scope: Int
    }

    @ViewBuilder
    private var emptyText: some View {
        if !isCurrent || search.isLoading {
            Text("Searching files…")
        } else {
            Text("No matching files or folders.")
        }
    }

    private var panelHeight: CGFloat {
        guard isCurrent && !search.matches.isEmpty else { return emptyPanelHeight }
        return CGFloat(search.matches.count) * rowHeight
    }
}

struct FilePathRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let match: ComposerFilePathSearch.Match
    var showsFolder = true
    let onSelect: (ComposerFilePathSearch.Match) -> Void

    var body: some View {
        Button {
            onSelect(match)
        } label: {
            HStack(spacing: 12) {
                icon(for: match)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: match.name)
                        .font(AppFont.subheadline(weight: .semibold))
                        .foregroundStyle(.appPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.middle)

                    if showsFolder && !match.parentPath.isEmpty {
                        Text(verbatim: match.parentPath)
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: match.isDirectory ? "chevron.forward" : "plus")
                    .font(AppFont.caption2(weight: .semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.appTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: match))
        .accessibilityValue(Text(verbatim: match.parentPath))
    }

    @ViewBuilder
    private func icon(for match: ComposerFilePathSearch.Match) -> some View {
        if match.isDirectory {
            Image(systemName: "folder")
                .font(.system(size: 18))
                .foregroundStyle(Color(.appAccent))
        } else {
            FileIcon.resolve(match.name).image
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
        }
    }

    private func accessibilityLabel(for match: ComposerFilePathSearch.Match) -> String {
        let kind = match.isDirectory ? String(localized: "Folder") : String(localized: "File")
        return String(localized: "\(kind), \(match.name)")
    }
}
