import SwiftUI

enum BotAtPanelSection {
    case bots([BotMentions.Completion])
    case git([HermesGitReference])
    case sessions([HermesSessionCard])
    case files([ComposerFilePathSearch.Match])

    enum RowID: Hashable {
        case bot(String)
        case git(HermesGitReference)
        case session(String)
        case file(String)
    }

    var rowIDs: [RowID] {
        switch self {
        case .bots(let completions): completions.map { .bot($0.id) }
        case .git(let references): references.map { .git($0) }
        case .sessions(let cards): cards.map { .session($0.id) }
        case .files(let matches): matches.map { .file($0.id) }
        }
    }

    static func sections(
        botCompletions: [BotMentions.Completion],
        gitReferences: [HermesGitReference] = [],
        sessionMatches: [HermesSessionCard],
        fileMatches: [ComposerFilePathSearch.Match],
        isLoadingFiles: Bool
    ) -> [BotAtPanelSection] {
        var sections: [BotAtPanelSection] = []
        if !botCompletions.isEmpty { sections.append(.bots(botCompletions)) }
        if !gitReferences.isEmpty { sections.append(.git(gitReferences)) }
        if !sessionMatches.isEmpty { sections.append(.sessions(sessionMatches)) }
        if isLoadingFiles || !fileMatches.isEmpty { sections.append(.files(fileMatches)) }
        return sections
    }
}

extension [BotAtPanelSection] {
    func row(after current: BotAtPanelSection.RowID?, movingBy step: Int) -> BotAtPanelSection.RowID? {
        let rows = flatMap(\.rowIDs)
        guard !rows.isEmpty else { return nil }
        guard let current, let index = rows.firstIndex(of: current) else { return step > 0 ? rows.first : rows.last }
        return rows[(index + step + rows.count) % rows.count]
    }
}

struct BotAtAutocompleteView: View {
    let sections: [BotAtPanelSection]
    let avatars: [String: UIImage]
    let highlighted: BotAtPanelSection.RowID?
    let onSelectBot: (BotMentions.Completion) -> Void
    let onSelectGit: (HermesGitReference) -> Void
    let onSelectSession: (HermesSessionCard) -> Void
    let onSelectFile: (ComposerFilePathSearch.Match) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .caption) private var headerHeight: CGFloat = 28

    private var panelHeight: CGFloat {
        var height = CGFloat(sections.count) * headerHeight
        for section in sections {
            switch section {
            case .bots(let completions): height += CGFloat(completions.count) * rowHeight
            case .git(let references): height += CGFloat(references.count) * rowHeight
            case .sessions(let cards): height += CGFloat(cards.count) * rowHeight
            case .files(let matches): height += CGFloat(max(1, matches.count)) * rowHeight
            }
        }
        return height
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        switch section {
                        case .bots(let completions): botRows(completions)
                        case .git(let references): gitRows(references)
                        case .sessions(let cards): sessionRows(cards)
                        case .files(let matches): fileRows(matches)
                        }
                    }
                }
            }
            .onChange(of: highlighted) { _, row in
                if let row { proxy.scrollTo(row) }
            }
        }
        .composerPanelHeight(panelHeight)
        .clipShape(RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous))
        .adaptiveGlass(fallbackMaterial: .ultraThinMaterial,
                       in: RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .accessibilityIdentifier("bot-at-autocomplete")
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(AppFont.caption2(weight: .semibold))
            .textCase(.uppercase)
            .foregroundStyle(.appSecondary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: headerHeight)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func botRows(_ completions: [BotMentions.Completion]) -> some View {
        header("Bots")
        ForEach(completions, id: \.id) { item in
            BotMentionRow(item: item, avatars: avatars, onSelect: onSelectBot)
                .modifier(HighlightableRow(id: .bot(item.id), highlighted: highlighted))
        }
    }

    @ViewBuilder
    private func gitRows(_ references: [HermesGitReference]) -> some View {
        header("Git")
        ForEach(references, id: \.self) { reference in
            GitReferenceRow(reference: reference, onSelect: onSelectGit)
                .modifier(HighlightableRow(id: .git(reference), highlighted: highlighted))
        }
    }

    @ViewBuilder
    private func sessionRows(_ cards: [HermesSessionCard]) -> some View {
        header("Sessions")
        ForEach(cards) { card in
            SessionReferenceRow(card: card, onSelect: onSelectSession)
                .modifier(HighlightableRow(id: .session(card.id), highlighted: highlighted))
        }
    }

    @ViewBuilder
    private func fileRows(_ matches: [ComposerFilePathSearch.Match]) -> some View {
        header("Files")
        if matches.isEmpty {
            Text("Searching files…")
                .font(AppFont.subheadline())
                .foregroundStyle(.appSecondary)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: rowHeight)
        } else {
            ForEach(matches, id: \.id) { match in
                FilePathRow(match: match, onSelect: onSelectFile)
                    .modifier(HighlightableRow(id: .file(match.id), highlighted: highlighted))
            }
        }
    }
}

private struct HighlightableRow: ViewModifier {
    let id: BotAtPanelSection.RowID
    let highlighted: BotAtPanelSection.RowID?

    func body(content: Content) -> some View {
        content
            .background(id == highlighted ? Color(.appFillSecondary) : .clear)
            .accessibilityAddTraits(id == highlighted ? .isSelected : [])
            .id(id)
    }
}

private struct GitReferenceRow: View {
    let reference: HermesGitReference
    let onSelect: (HermesGitReference) -> Void

    private var title: LocalizedStringKey {
        switch reference {
        case .unstaged: "Unstaged Diff"
        case .staged: "Staged for Commit"
        }
    }

    private var spokenLabel: Text {
        switch reference {
        case .unstaged: Text("@diff, Unstaged Diff of tracked files")
        case .staged: Text(verbatim: "\(reference.rawValue), ") + Text(title)
        }
    }

    var body: some View {
        Button {
            onSelect(reference)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plusminus")
                    .font(.system(size: 16))
                    .foregroundStyle(reference == .staged ? .green : .yellow)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: reference.rawValue)
                        .font(AppFont.mono(style: .subheadline, weight: .semibold))
                        .foregroundStyle(.appPrimary)
                        .lineLimit(1)

                    Text(title)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "plus")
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
        .accessibilityLabel(spokenLabel)
    }
}

private struct SessionReferenceRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let card: HermesSessionCard
    let onSelect: (HermesSessionCard) -> Void

    var body: some View {
        Button {
            onSelect(card)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 16))
                    .foregroundStyle(Color(.appAccent))
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: card.title)
                        .font(AppFont.subheadline(weight: .semibold))
                        .foregroundStyle(.appPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)

                    if !card.subtitle.isEmpty {
                        Text(verbatim: card.subtitle)
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "plus")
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
        .accessibilityLabel(card.spokenLabel)
    }
}
