import SwiftUI

struct TranscriptTurnRunOutcome: Equatable {
    enum Ending: Equatable {
        case completed
        case cancelled
        case failed
    }

    let turnKey: String
    let startedAt: Date
    let endedAt: Date?
    let ending: Ending

    var elapsed: TimeInterval? {
        endedAt.map { max(0, $0.timeIntervalSince(startedAt)) }
    }
}

struct TranscriptTurnFold: Equatable, Identifiable {
    enum Label: Equatable {
        case worked(elapsed: String?)
        case stopped(elapsed: String?)

        var title: String {
            switch self {
            case .worked(let elapsed?):
                String(localized: "Worked for \(elapsed)")
            case .worked(nil):
                String(localized: "Worked")
            case .stopped(let elapsed?):
                String(localized: "You stopped after \(elapsed)")
            case .stopped(nil):
                String(localized: "You stopped this response")
            }
        }
    }

    let turnKey: String
    let hostRenderID: String
    let label: Label
    let summary: ToolCallGroupSummary

    var id: String { turnKey }
}

struct TranscriptTurnFoldRowState: Equatable {
    let fold: TranscriptTurnFold?
    let isExpanded: Bool
    let hidesBubble: Bool
    let hidesActivity: Bool
}

struct TranscriptTurnFolds: Equatable {
    private struct Membership: Equatable {
        let foldIndex: Int
        let isHost: Bool
        let foldsBubble: Bool
        let foldsActivity: Bool
    }

    private(set) var folds: [TranscriptTurnFold] = []
    private var membershipByRenderID: [String: Membership] = [:]

    static let none = TranscriptTurnFolds()

    static func derive(
        transcriptMessages: [TranscriptMessage],
        messages: [ChatMessage],
        messageOffset: Int?,
        activityAnchorIDs: Set<String>,
        toolsForAnchor: (String) -> [ToolCallGroup] = { _ in [] },
        rendersBubble: (ChatMessage) -> Bool,
        isStreamActive: Bool,
        streamingAssistantMessageID: String?,
        latestRunOutcome: TranscriptTurnRunOutcome?
    ) -> TranscriptTurnFolds {
        let offset = max(0, messageOffset ?? 0)
        let turnKeyByAnchorID = TranscriptTurnClassifier.assistantTurnKeysByAnchorID(
            messages,
            messageOffset: messageOffset
        )

        var startTimestampByTurnKey: [String: Double] = [:]
        for (index, message) in messages.enumerated()
        where TranscriptTurnClassifier.isTurnBoundary(message) {
            startTimestampByTurnKey[TranscriptTurnClassifier.userTurnKey(absoluteIndex: offset + index)] = message.timestamp
        }

        let unsettledTurnKey = isStreamActive
            ? TranscriptTurnClassifier.latestTurnKey(in: messages, messageOffset: messageOffset)
            : nil
        let streamingTurnKey = streamingAssistantMessageID.flatMap { turnKeyByAnchorID[$0] }

        struct Row {
            let renderID: String
            let anchorID: String
            let message: ChatMessage
            let hasActivity: Bool
            let hasBubble: Bool
        }

        var turnKeys: [String] = []
        var rowsByTurnKey: [String: [Row]] = [:]
        for transcriptMessage in transcriptMessages where transcriptMessage.message.role == "assistant" {
            guard let turnKey = turnKeyByAnchorID[transcriptMessage.anchorID] else { continue }
            if rowsByTurnKey[turnKey] == nil {
                turnKeys.append(turnKey)
                rowsByTurnKey[turnKey] = []
            }
            rowsByTurnKey[turnKey]?.append(Row(
                renderID: transcriptMessage.renderID,
                anchorID: transcriptMessage.anchorID,
                message: transcriptMessage.message,
                hasActivity: activityAnchorIDs.contains(transcriptMessage.anchorID),
                hasBubble: rendersBubble(transcriptMessage.message)
            ))
        }

        var result = TranscriptTurnFolds()
        for turnKey in turnKeys {
            guard turnKey != unsettledTurnKey, turnKey != streamingTurnKey,
                  let rows = rowsByTurnKey[turnKey]
            else { continue }

            let bubbleRows = rows.filter(\.hasBubble)
            let tools = rows.flatMap { $0.hasActivity ? toolsForAnchor($0.anchorID) : [] }
            let firstBubbleID = bubbleRows.first?.renderID
            let lastBubbleID = bubbleRows.last?.renderID

            var memberships: [(renderID: String, foldsBubble: Bool, foldsActivity: Bool)] = []
            for row in rows {
                let foldsBubble = row.hasBubble
                    && row.renderID != lastBubbleID
                    && (row.renderID != firstBubbleID || !tools.isEmpty)
                    && row.message.attachments?.isEmpty != false
                    && row.message.displayKind == nil
                memberships.append((row.renderID, foldsBubble, row.hasActivity))
            }

            guard let host = memberships.first(where: { $0.foldsBubble || $0.foldsActivity }) else {
                continue
            }

            let outcome = latestRunOutcome?.turnKey == turnKey ? latestRunOutcome : nil
            let elapsed = elapsedSeconds(
                rows: rows.map(\.message),
                startTimestamp: startTimestampByTurnKey[turnKey],
                outcome: outcome
            )
            let elapsedLabel = elapsed.map(ChatWorkingElapsedFormatter.label(seconds:))
            let label: TranscriptTurnFold.Label = outcome?.ending == .cancelled
                ? .stopped(elapsed: elapsedLabel)
                : .worked(elapsed: elapsedLabel)

            let foldIndex = result.folds.count
            result.folds.append(TranscriptTurnFold(
                turnKey: turnKey,
                hostRenderID: host.renderID,
                label: label,
                summary: ToolCallGroupSummary(groups: tools)
            ))
            for membership in memberships {
                result.membershipByRenderID[membership.renderID] = Membership(
                    foldIndex: foldIndex,
                    isHost: membership.renderID == host.renderID,
                    foldsBubble: membership.foldsBubble,
                    foldsActivity: membership.foldsActivity
                )
            }
        }

        return result
    }

    func collapsedTurn(hiding renderID: String, expanded: Set<String>) -> String? {
        guard let membership = membershipByRenderID[renderID], membership.foldsBubble else { return nil }
        let key = folds[membership.foldIndex].turnKey
        return expanded.contains(key) ? nil : key
    }

    func rowState(for renderID: String, expandedTurnKeys: Set<String>) -> TranscriptTurnFoldRowState? {
        guard let membership = membershipByRenderID[renderID] else { return nil }

        let fold = folds[membership.foldIndex]
        let isExpanded = expandedTurnKeys.contains(fold.turnKey)
        return TranscriptTurnFoldRowState(
            fold: membership.isHost ? fold : nil,
            isExpanded: isExpanded,
            hidesBubble: membership.foldsBubble && !isExpanded,
            hidesActivity: membership.foldsActivity && !isExpanded
        )
    }

    func turnHidingOutput(at renderID: String, tool: Bool, expanded: Set<String>) -> String? {
        guard let row = membershipByRenderID[renderID], row.foldsBubble || (tool && row.foldsActivity) else { return nil }
        let key = folds[row.foldIndex].turnKey
        return expanded.contains(key) ? nil : key
    }

    private static func elapsedSeconds(
        rows: [ChatMessage],
        startTimestamp: Double?,
        outcome: TranscriptTurnRunOutcome?
    ) -> TimeInterval? {
        if let duration = rows.reversed().lazy.compactMap(\.turnDuration).first, duration >= 0 {
            return duration
        }

        if let elapsed = outcome?.elapsed {
            return elapsed
        }

        guard let startTimestamp,
              let endTimestamp = rows.compactMap(\.timestamp).max(),
              endTimestamp >= startTimestamp
        else {
            return nil
        }

        return endTimestamp - startTimestamp
    }
}

struct TranscriptTurnFoldRowView: View {
    let fold: TranscriptTurnFold
    let isExpanded: Bool
    let onToggle: () -> Void

    static let minimumHeight: CGFloat = 44

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var expansion = TranscriptDisclosure()

    var body: some View {
        let summary = fold.summary
        if !isExpanded, let call = summary.finalFailedCall,
           let row = ToolCallSummaryFormatter.row(for: call, isLive: false) {
            failurePreview(ToolCallLogEntry(toolCall: call, row: row), summary: summary)
        } else {
            workButton(summary)
        }
    }

    private func failurePreview(_ entry: ToolCallLogEntry, summary: ToolCallGroupSummary) -> some View {
        let key = TranscriptDisclosures.Key.failure(fold.hostRenderID)
        let isOpen = expansion[key] == true
        let title = summary.failedCount == 1 ? entry.title : String(localized: "\(summary.failedCount) failed")
        return VStack(spacing: 0) {
            TranscriptLogRowView(
                summary: title,
                detail: entry.detail,
                isFailure: true,
                monospacedDetail: ToolCallSummaryFormatter.kind(forToolNamed: entry.toolCall.name) == .shell,
                disclosureKey: key,
                isExpanded: isOpen,
                accessibilityLabel: [title, entry.detail, fold.label.title].compactMap { $0 }.joined(separator: ", "),
                copyText: { ToolCallSummaryFormatter.copyText(for: entry.toolCall) },
                toggleExpansion: { expansion[key] = !isOpen }
            ) {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.red)
            } accessory: {
                elapsed.foregroundStyle(.appSecondary)
            } expandedBody: {
                ToolCallDetailBodyView(toolCall: entry.toolCall, status: .failure, renderID: fold.hostRenderID)
            }

            if isOpen { workButton(summary) }
        }
    }

    private func workButton(_ summary: ToolCallGroupSummary) -> some View {
        let title = fold.label.title
        let details = [title, summary.sentence].compactMap { $0 }.joined(separator: ", ")
        return Button(action: onToggle) {
            HStack(spacing: 9) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 17, weight: .medium))
                summaryLine(title: title, summary: summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color(.appText).opacity(0.63))
            .multilineTextAlignment(.leading)
            .frame(minHeight: Self.minimumHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(summary.accessibilityLabel(title: details))
        .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityHint(
            isExpanded
                ? String(localized: "Double tap to hide this turn's work.")
                : String(localized: "Double tap to show this turn's work.")
        )
    }

    @ViewBuilder
    private var elapsed: some View {
        switch fold.label {
        case .worked(let value):
            if let value { Text(value).font(AppFont.footnote().monospacedDigit()) }
        case .stopped:
            Text(fold.label.title).font(AppFont.footnote())
        }
    }

    @ViewBuilder
    private func summaryLine(title: String, summary: ToolCallGroupSummary) -> some View {
        let heading = Text(title).font(AppFont.subheadline(weight: .medium).monospacedDigit())
        if summary.failedCount > 0 {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(spacing: 7))
            layout {
                heading
                Label("\(summary.failedCount) failed", systemImage: "exclamationmark.circle")
                    .font(AppFont.footnote(weight: .medium))
                    .foregroundStyle(.appPrimary)
            }
        } else if let first = summary.parts.first {
            let detail = summary.parts.map(\.compactLabel).joined(separator: " · ")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    heading
                    Text(verbatim: "· \(detail)").font(AppFont.footnote())
                }
                .fixedSize(horizontal: true, vertical: false)
                HStack(spacing: 7) {
                    heading
                    Text(verbatim: "· \(first.compactLabel)").font(AppFont.footnote())
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 3) {
                    heading
                    Text(detail).font(AppFont.footnote())
                }
                .padding(.vertical, 6)
            }
        } else {
            heading
        }
    }
}

enum TranscriptTurnSpeaker: Equatable {
    case user
    case agent
}

enum TranscriptTurnHeadings {
    static func derive(
        transcriptMessages: [TranscriptMessage],
        activityAnchorIDs: Set<String>,
        rendersBubble: (ChatMessage) -> Bool
    ) -> [String: TranscriptTurnSpeaker] {
        var headings: [String: TranscriptTurnSpeaker] = [:]
        var awaitsAgentHeading = true
        for transcriptMessage in transcriptMessages {
            let message = transcriptMessage.message
            if TranscriptTurnClassifier.isTurnBoundary(message) {
                awaitsAgentHeading = true
                if message.role == "user", rendersBubble(message) {
                    headings[transcriptMessage.renderID] = .user
                }
            } else if awaitsAgentHeading, message.role == "assistant",
                      rendersBubble(message) || activityAnchorIDs.contains(transcriptMessage.anchorID) {
                headings[transcriptMessage.renderID] = .agent
                awaitsAgentHeading = false
            }
        }
        return headings
    }
}

@MainActor
final class TranscriptStructureMemo {
    struct Inputs: Equatable {
        let structureRevision: Int
        let activityAnchorIDs: Set<String>
        let foldsSettledTurns: Bool
        let isStreamActive: Bool
        let streamingAssistantMessageID: String?
        let latestRunOutcome: TranscriptTurnRunOutcome?

        func derive(rows: [TranscriptMessage], messages: [ChatMessage], offset: Int?,
                    toolsForAnchor: (String) -> [ToolCallGroup]) -> Structure {
            let rendersBubble = ChatViewModel.hasTranscriptMessageRowContent
            return Structure(
                folds: foldsSettledTurns ? TranscriptTurnFolds.derive(
                    transcriptMessages: rows, messages: messages, messageOffset: offset,
                    activityAnchorIDs: activityAnchorIDs, toolsForAnchor: toolsForAnchor, rendersBubble: rendersBubble,
                    isStreamActive: isStreamActive, streamingAssistantMessageID: streamingAssistantMessageID,
                    latestRunOutcome: latestRunOutcome
                ) : .none,
                terminalReplyRenderIDs: TranscriptMessageMetaPolicy.terminalReplyRenderIDs(
                    transcriptMessages: rows, messages: messages, messageOffset: offset, rendersBubble: rendersBubble,
                    isStreamActive: isStreamActive, streamingAssistantMessageID: streamingAssistantMessageID
                ),
                turnHeadings: TranscriptTurnHeadings.derive(
                    transcriptMessages: rows, activityAnchorIDs: activityAnchorIDs, rendersBubble: rendersBubble
                )
            )
        }
    }

    struct Structure {
        let folds: TranscriptTurnFolds
        let terminalReplyRenderIDs: Set<String>
        let turnHeadings: [String: TranscriptTurnSpeaker]
    }

    private var last: (inputs: Inputs, structure: Structure)?

    func structure(for inputs: Inputs, derive: () -> Structure) -> Structure {
        if let last, last.inputs == inputs { return last.structure }

        let structure = derive()
        last = (inputs, structure)
        return structure
    }
}
