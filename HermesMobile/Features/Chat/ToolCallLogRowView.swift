import SwiftUI

struct ToolCallLogRowView: View {
    let entry: ToolCallLogEntry
    let renderID: String
    var startedAt: Date?

    var expansion = TranscriptDisclosure()

    private var isExpanded: Bool { expansion[.tool(renderID)] == true }

    private var row: ToolCallLogRow { entry.row }

    var body: some View {
        TranscriptLogRowView(
            summary: entry.title,
            detail: entry.detail,
            isFailure: row.isFailure,
            isActive: row.status == .running,
            monospacedDetail: ToolCallSummaryFormatter.kind(forToolNamed: entry.toolCall.name) == .shell,
            startedAt: startedAt,
            disclosureKey: .tool(renderID),
            isExpanded: isExpanded,
            accessibilityLabel: row.status == .success ? row.accessibilityLabel
                : [entry.title, entry.detail].compactMap { $0 }.joined(separator: ", "),
            copyText: { ToolCallSummaryFormatter.copyText(for: entry.toolCall) },
            toggleExpansion: { expansion[.tool(renderID)] = !isExpanded }
        ) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(symbolColor)
        } accessory: {
            if let counts = row.diffCounts {
                DiffCountsLabel(additions: counts.additions, deletions: counts.deletions)
                    .forcedLeftToRight()
            }
        } expandedBody: {
            if let clarify = row.clarify {
                ClarifyHistoryBody(result: clarify)
            } else {
                ToolCallDetailBodyView(toolCall: entry.toolCall, status: row.status, renderID: renderID)
            }
        }
    }

    private var symbol: String {
        switch row.status {
        case .failure: "xmark.circle"
        case .interrupted: "stop.circle"
        case .running, .success: row.icon
        }
    }

    private var symbolColor: Color {
        switch row.status {
        case .failure: .red
        case .running: Color(.appAccent)
        default: Color(.appTextSecondary)
        }
    }
}

struct ToolCallDetailBodyView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatDisclosureToggled) private var chatDisclosureToggled
    @Environment(\.toolCallImageContext) private var imageContext
    @AppStorage(CodeDisplaySettings.wrapsLinesKey) private var wrapsCodeBlockLines = false
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    var expansion = TranscriptDisclosure()

    let toolCall: ToolCall
    let status: ToolCallLogRow.Status
    let renderID: String

    private var showsAllDiffLines: Bool { expansion[.diff(renderID)] == true }

    var body: some View {
        let displayContent = ToolCallDisplayFormatter.openedContent(for: toolCall)

        VStack(alignment: .leading, spacing: 7) {
            if let diff = displayContent.diff {
                diffSection(diff)
            }

            if let imageContext, let image = ToolCallImage.reference(for: toolCall, status: status) {
                TranscriptMediaContentView(
                    segments: [.media(image)],
                    cacheNamespace: imageContext.cacheNamespace,
                    loadMediaImage: imageContext.loadImage,
                    loadMediaData: nil,
                    onPreviewMedia: imageContext.preview
                )
            }

            if status == .failure, let result = displayContent.result {
                resultSection(result)
            }

            if !displayContent.argumentRows.isEmpty {
                argumentsSection(displayContent.argumentRows)
            }

            if status != .failure, let result = displayContent.result {
                resultSection(result)
            }

            if shouldShowStatusDetail(displayContent: displayContent) {
                statusDetail(statusText)
            }
        }
    }

    private var usesStackedRows: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    private var statusColor: Color {
        status == .failure ? .red : Color(.appTextSecondary)
    }

    private var statusText: String {
        switch status {
        case .success:
            if let duration = toolCall.duration {
                return "Completed in \(duration.formatted(.number.precision(.fractionLength(1))))s"
            }
            return String(localized: "Completed")
        case .failure:
            return String(localized: "Failed")
        case .running:
            return String(localized: "Running")
        case .interrupted:
            return String(localized: "Interrupted")
        }
    }

    private func shouldShowStatusDetail(displayContent: ToolCallDisplayContent) -> Bool {
        let hasPrimaryContent = displayContent.diff != nil
            || !displayContent.argumentRows.isEmpty
            || displayContent.result != nil
        return !hasPrimaryContent || !toolCall.isCompleted || toolCall.isError == true || toolCall.duration != nil
    }

    private func statusDetail(_ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Status")
                .font(AppFont.footnote(weight: .medium))
                .foregroundStyle(.appSecondary)

            Text(value)
                .font(AppFont.caption())
                .foregroundStyle(statusColor)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func diffSection(_ diff: ToolCallDiff) -> some View {
        let lines = diff.document.visibleLines(showingAll: showsAllDiffLines)

        sectionHeader(String(localized: "Changes")) { diff.document.lines.map(\.text).joined(separator: "\n") }

        VStack(spacing: 0) {
            Group {
                if wrapsCodeBlockLines {
                    DiffCodeBlockText(lines: lines, wraps: true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    DiffCodeBlockScrollBody(lines: lines)
                }
            }
            .forcedLeftToRight()
            .padding(.vertical, 5)

            if diff.document.isCollapsible {
                showAllDiffLinesButton(lineCount: diff.document.lines.count)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .chatTimelineAccessoryInsetSurface()

        if diff.isTruncated {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "scissors")
                    .accessibilityHidden(true)
                Text("Partial diff. The server sent only the first part of this edit.")
            }
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
            .accessibilityElement(children: .combine)
        }
    }

    private func showAllDiffLinesButton(lineCount: Int) -> some View {
        Button {
            chatDisclosureToggled()
            expansion[.diff(renderID)] = !showsAllDiffLines
        } label: {
            HStack(spacing: 6) {
                if showsAllDiffLines {
                    Text("Show first \(MarkdownDiffFormatter.collapsedLineLimit) lines")
                } else {
                    Text("Show all \(lineCount) lines")
                }
                Image(systemName: showsAllDiffLines ? "chevron.up" : "chevron.down")
                    .accessibilityHidden(true)
            }
            .font(AppFont.subheadline(weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.top, 11)
            .padding(.bottom, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.chatTactile(.compactControl))
        .foregroundStyle(.tint)
        .overlay(alignment: .top) { Divider() }
    }

    private func argumentsSection(_ rows: [ToolCallArgumentDisplay]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Arguments")
                .font(AppFont.footnote(weight: .medium))
                .foregroundStyle(.appSecondary)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows) { row in
                    argumentRow(row)
                }
            }
            .padding(7)
            .forcedLeftToRight()
            .chatTimelineAccessoryInsetSurface()
        }
    }

    private func sectionHeader(_ title: String, copyText: @escaping () -> String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(AppFont.footnote(weight: .medium))
            Spacer(minLength: 0)
            ChatCopyButton(label: String(localized: "Copy Contents"), size: 32, glyphSize: 15) {
                UIPasteboard.general.string = copyText()
                ChatHaptics.copied(isEnabled: isHapticsEnabled)
            }
            .accessibilityHint(title)
        }
        .foregroundStyle(.appSecondary)
    }

    private func resultSection(_ result: ToolCallResultDisplay) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            sectionHeader(result.title) { result.text }

            Group {
                if result.isMonospaced, !wrapsCodeBlockLines, Self.fitsOnOneTextLine(result.text) {
                    ScrollView(.horizontal) {
                        Text(result.text)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(7)
                    }
                } else {
                    Text(result.text)
                        .padding(7)
                }
            }
            .font(result.isMonospaced ? AppFont.code(style: .footnote, customSize: customCodeSize) : AppFont.footnote())
            .foregroundStyle(.appPrimary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .forcedLeftToRight(result.isMonospaced)
            .chatTimelineAccessoryInsetSurface()
        }
    }

    private static func fitsOnOneTextLine(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).allSatisfy { $0.count <= 500 }
    }

    @ViewBuilder
    private func argumentRow(_ row: ToolCallArgumentDisplay) -> some View {
        if usesStackedRows {
            VStack(alignment: .leading, spacing: 2) {
                argumentKey(row.key)
                argumentValue(row.value)
            }
        } else {
            HStack(alignment: .top, spacing: 7) {
                argumentKey(row.key)
                    .frame(width: 78, alignment: .leading)

                argumentValue(row.value)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func argumentKey(_ value: String) -> some View {
        Text(value)
            .font(AppFont.mono(style: .caption2, weight: .semibold))
            .foregroundStyle(.appSecondary)
            .lineLimit(1)
    }

    private func argumentValue(_ value: String) -> some View {
        Text(value)
            .font(AppFont.code(style: .caption, customSize: customCodeSize))
            .foregroundStyle(.appPrimary)
            .textSelection(.enabled)
    }
}

struct ClarifyHistoryBody: View {
    let result: ClarifyResult

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(result.exchanges.enumerated()), id: \.offset) { _, exchange in
                VStack(alignment: .leading, spacing: 2) {
                    Text(exchange.question)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)

                    ClarifyText.answer(exchange)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(exchange.spokenText)
            }

            if let note = result.note {
                ClarifyText.note(note)
            }
        }
        .padding(7)
        .chatTimelineAccessoryInsetSurface()
    }
}

struct ClarifyAnswerLineView: View {
    let line: ClarifyResult.Line

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "questionmark.bubble")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.appSecondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                if dynamicTypeSize.isAccessibilitySize {
                    questionText
                    ClarifyText.answer(line.exchange)
                } else {
                    questionText + Text(" ") + ClarifyText.answer(line.exchange)
                }

                if let note = line.note {
                    ClarifyText.note(note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([line.exchange.spokenText, line.note].compactMap { $0 }.joined(separator: ". "))
    }

    private var questionText: Text {
        Text(line.exchange.question)
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
    }
}

private enum ClarifyText {
    static func answer(_ exchange: ClarifyResult.Exchange) -> Text {
        if let answer = exchange.answerText {
            return Text(answer)
                .font(AppFont.caption(weight: .semibold))
                .foregroundStyle(.appPrimary)
        }
        return Text("No answer")
            .font(AppFont.caption(weight: .medium))
            .foregroundStyle(.appSecondary)
    }

    static func note(_ note: String) -> Text {
        Text(note)
            .font(AppFont.caption2())
            .italic()
            .foregroundStyle(.appSecondary)
    }
}
