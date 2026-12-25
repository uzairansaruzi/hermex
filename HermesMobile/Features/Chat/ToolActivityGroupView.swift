import SwiftUI

extension ToolCallGroup {
    func transcriptRenderID(for call: ToolCall) -> String {
        "tool:\(id):\(call.presentationID)"
    }
}

extension EnvironmentValues {
    @Entry var revealedToolRenderID: String? = nil
    @Entry var transcriptDisclosures: TranscriptDisclosures? = nil
}

@MainActor final class TranscriptDisclosures {
    enum Key: Hashable {
        case thought(String)
        case previous(String)
        case tool(String)
        case diff(String)
        case failure(String)
        case prompt(String)
    }

    fileprivate var choices: [Key: Bool] = [:]
    var readingAnchors: [Key: UnitPoint] = [:]

    nonisolated init() {}
}

@MainActor struct TranscriptDisclosure: DynamicProperty {
    @Environment(\.transcriptDisclosures) private var disclosures
    @State private var choice: (key: TranscriptDisclosures.Key, value: Bool?)?

    subscript(key: TranscriptDisclosures.Key) -> Bool? {
        get { (choice?.key == key ? choice?.value : nil) ?? disclosures?.choices[key] }
        nonmutating set {
            choice = (key, newValue)
            disclosures?.choices[key] = newValue
            if newValue != true { disclosures?.readingAnchors[key] = nil }
        }
    }
}

enum ToolActivityEntrance {
    static func animatesNewestRow(isLive: Bool, isReplaying: Bool, reduceMotion: Bool) -> Bool {
        isLive && !isReplaying && !reduceMotion
    }
}

struct TranscriptActivityProgress: Equatable {
    let id: String
    let title: String
    let startedAt: Date

    static func current(
        segments: [LiveActivitySegment],
        reasoning: String,
        tools: [ToolCall],
        startedAt: Date
    ) -> Self? {
        guard let latest = segments.last else { return nil }
        switch latest.kind {
        case .reasoning:
            guard !latest.precedesReply,
                  latest.reasoningSlice(in: reasoning).contains(where: { !$0.isWhitespace }) else { return nil }
            return Self(id: latest.id, title: String(localized: "Thinking"), startedAt: startedAt)
        case .tools:
            guard let call = tools.last(where: { !$0.isCompleted && $0.isError != true }) else { return nil }
            return Self(id: call.presentationID, title: ToolCallSummaryFormatter.runningTitle(for: call), startedAt: startedAt)
        }
    }
}

struct ToolActivityRows {
    let entries: [ToolCallLogEntry]
    let previous: [ToolCallLogEntry]

    init(group: ToolCallGroup, isLive: Bool) {
        entries = ToolCallSummaryFormatter.entries(for: group.toolCalls, isLive: isLive)
        previous = entries.dropLast().filter { $0.row.status == .success }
    }

    func visible(expanded: Bool) -> [ToolCallLogEntry] {
        guard !expanded, !previous.isEmpty else { return entries }
        return entries.filter { $0.row.status != .success || $0.id == entries.last?.id }
    }
}

struct ToolActivityGroupView: View {
    let group: ToolCallGroup
    var isLive = false
    var isReplaying = false
    var progress: TranscriptActivityProgress?
    var turnExpanded = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatDisclosureToggled) private var chatDisclosureToggled
    @Environment(\.revealedToolRenderID) private var revealedToolRenderID
    @AppStorage(ChatTranscriptDisplaySettings.thinkingAndToolCardsKey) private var thinkingAndToolCards = ThinkingAndToolCards.collapsed
    var expansion = TranscriptDisclosure()

    private var isExpanded: Bool {
        ChatTranscriptDisplaySettings.isCardExpanded(
            userToggled: expansion[.previous(group.id)],
            startsExpanded: turnExpanded || thinkingAndToolCards.startsExpanded
        )
    }

    @ViewBuilder
    var body: some View {
        let _ = RenderProbe.hit(.toolActivityGroup)
        let rows = ToolActivityRows(group: group, isLive: isLive)
        let revealsPrevious = revealedToolRenderID.map { target in
            rows.previous.contains { group.transcriptRenderID(for: $0.toolCall) == target }
        } ?? false
        let showsPrevious = isExpanded || revealsPrevious
        let visible = rows.visible(expanded: showsPrevious).map { (entry: $0, renderID: group.transcriptRenderID(for: $0.toolCall)) }

        VStack(alignment: .leading, spacing: 0) {
            if !rows.previous.isEmpty && (!turnExpanded || !showsPrevious) {
                previousRowsToggle(hiddenEntries: rows.previous, isExpanded: showsPrevious)
            }
            ForEach(visible, id: \.renderID) { entry, renderID in
                ToolCallLogRowView(entry: entry, renderID: renderID, startedAt: entry.id == progress?.id ? progress?.startedAt : nil)
                    .transition(entry.id == rows.entries.last?.id
                                ? newestRowTransition : ChatMotion.disclosureTransition(reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onChange(of: revealsPrevious, initial: true) {
            if revealsPrevious && !isExpanded { expansion[.previous(group.id)] = true }
        }
    }

    private var newestRowTransition: AnyTransition {
        guard ToolActivityEntrance.animatesNewestRow(
            isLive: isLive,
            isReplaying: isReplaying,
            reduceMotion: reduceMotion
        ) else {
            return .identity
        }
        return ChatMotion.freshRowTransition(isUserRow: false, reduceMotion: reduceMotion)
    }

    private func toggleExpansion() {
        chatDisclosureToggled()
        withAnimation(ChatMotion.disclosure(reduceMotion: reduceMotion)) {
            expansion[.previous(group.id)] = !isExpanded
        }
    }

    private func previousRowsToggle(hiddenEntries: [ToolCallLogEntry], isExpanded: Bool) -> some View {
        let summary = isExpanded ? nil : ToolCallGroupSummary(entries: hiddenEntries)
        let title = if isExpanded {
            String(localized: "Show fewer tool calls")
        } else {
            summary?.sentence ?? String(localized: "+\(hiddenEntries.count) previous tool calls")
        }

        return Button(action: toggleExpansion) {
            HStack(spacing: 9) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 20)

                Text(title)
                    .font(AppFont.subheadline(weight: .medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.appPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.appSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: TranscriptLogRowMetrics.minimumHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
    }
}
