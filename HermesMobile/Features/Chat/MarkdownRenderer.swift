import Highlightr
import MarkdownUI
import OSLog
import Splash
import SwiftUI
import UIKit

struct MarkdownRenderer: View {
    let content: String
    let isStreaming: Bool

    @Environment(\.colorScheme) private var colorScheme

    init(content: String, isStreaming: Bool = false) {
        self.content = content
        self.isStreaming = isStreaming
    }

    var body: some View {
        let _ = RenderProbe.hit(.markdownRenderer)
        if isStreaming {
            StreamingMarkdownRenderer(content: content)
        } else if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(verbatim: " ")
        } else if let fallbackReason = MarkdownContentRenderingPolicy.fallbackReason(for: content) {
            PlainMarkdownFallbackView(
                content: content,
                reason: fallbackReason
            )
        } else {
            markdownContent
        }
    }

    @ViewBuilder
    private var markdownContent: some View {
        switch MarkdownMathLayoutCache.layout(for: content) {
        case .segmented(let segments):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .markdown(let markdown):
                        if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ChatMarkdownView(
                                content: markdown,
                                colorScheme: colorScheme,
                                isStreaming: isStreaming
                            )
                        }
                    case .displayMath(let latex):
                        DisplayMathView(latex: latex)
                    }
                }
            }
            .responseTextSelectionPolicy()
        case .plain(let markdown):
            ChatMarkdownView(
                content: markdown,
                colorScheme: colorScheme,
                isStreaming: isStreaming
            )
            .responseTextSelectionPolicy()
        }
    }
}

struct StreamingMarkdownRenderer: View {
    let content: String

    @State private var displayedContent: String

    init(content: String) {
        self.content = content
        _displayedContent = State(initialValue: content)
    }

    var body: some View {
        StreamingMarkdownDisplayedContentView(content: displayedContent)
            .equatable()
            .task(id: content) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                guard displayedContent != content else { return }
                performanceSignposter.emitEvent("Streaming Text Shown", "bytes=\(content.utf8.count, privacy: .public)")
                displayedContent = content
            }
    }
}

private struct StreamingMarkdownDisplayedContentView: View, Equatable {
    let content: String

    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content
    }

    var body: some View {
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(verbatim: " ")
        } else if let fallbackReason = MarkdownContentRenderingPolicy.fallbackReason(for: content) {
            PlainMarkdownFallbackView(
                content: content,
                reason: fallbackReason
            )
        } else {
            streamingMarkdownContent
        }
    }

    @ViewBuilder
    private var streamingMarkdownContent: some View {
        switch MarkdownMathLayoutCache.uncachedLayout(for: content) {
        case .segmented(let segments):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .markdown(let markdown):
                        if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            StreamingMarkdownChunkedView(
                                content: markdown,
                                colorScheme: colorScheme
                            )
                        }
                    case .displayMath(let latex):
                        DisplayMathView(latex: latex)
                    }
                }
            }
        case .plain(let markdown):
            StreamingMarkdownChunkedView(
                content: markdown,
                colorScheme: colorScheme
            )
        }
    }

}

struct MarkdownTableEdgeFadeColorKey: EnvironmentKey {
    static let defaultValue: SwiftUI.Color? = SwiftUI.Color(.appCanvas)
}

extension EnvironmentValues {
    var markdownTableEdgeFadeColor: SwiftUI.Color? {
        get { self[MarkdownTableEdgeFadeColorKey.self] }
        set { self[MarkdownTableEdgeFadeColorKey.self] = newValue }
    }
}

private struct StreamingMarkdownChunkedView: View {
    let content: String
    let colorScheme: ColorScheme

    var body: some View {
        let segments = StreamingMarkdownBlockSplitter.split(content)

        VStack(alignment: .leading, spacing: 0) {
            ForEach(segments.stableChunks) { chunk in
                ChatMarkdownView(
                    content: chunk.text,
                    colorScheme: colorScheme,
                    isStreaming: false
                )
            }

            if !segments.activeMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ChatMarkdownView(
                    content: segments.activeMarkdown,
                    colorScheme: colorScheme,
                    isStreaming: true
                )
            }
        }
        .environment(\.markdownReplyIsStreaming, true)
    }
}

extension EnvironmentValues {
    @Entry var markdownReplyIsStreaming = false
}

private struct ChatMarkdownView: View {
    let content: String
    let colorScheme: ColorScheme
    let isStreaming: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let signpost = performanceSignposter.beginInterval("Markdown Parse")
        let parsedContent = MarkdownContent(content)
        performanceSignposter.endInterval("Markdown Parse", signpost, "chars=\(content.count, privacy: .public)")

        return Markdown(parsedContent)
            .environment(\.containsInlineMath, content.contains(InlineMathSource.marker)
                || MarkdownContentRenderingPolicy.hasTooManyInlineElements(content))
            .markdownTheme(MarkdownUI.Theme.chat(
                colorScheme: colorScheme,
                isStreaming: isStreaming,
                baseSize: ChatTypography(dynamicTypeSize: dynamicTypeSize).markdownBaseSize
            ))
            .markdownTextStyle {
                ForegroundColor(Color(.appText))
                BackgroundColor(nil)
            }
            .markdownCodeSyntaxHighlighter(.plainText)
            .markdownImageProvider(MarkdownWebImageProvider())
            .markdownInlineImageProvider(MarkdownWebImageProvider())
    }
}

struct MarkdownWebImageProvider: ImageProvider, InlineImageProvider {
    func makeImage(url: URL?) -> some View { MarkdownWebImage(url: url) }

    func image(with url: URL, label: String) async throws -> SwiftUI.Image {
        guard let image = await MarkdownWebImage.load(url), let pixels = image.cgImage else {
            throw URLError(.cannotDecodeContentData)
        }
        return SwiftUI.Image(pixels, scale: image.scale, label: SwiftUI.Text(label))
    }
}

private struct MathFenceOrCodeBlock: View {
    let language: String?
    let content: String
    let isStreaming: Bool
    @Environment(\.markdownReplyIsStreaming) private var replyIsStreaming

    var body: some View {
        if MathFenceLanguage.matches(language), MathLaTeX.isRenderable(content) {
            DisplayMathView(latex: content)
        } else {
            ChatCodeBlock(
                language: language,
                content: content,
                isStreaming: isStreaming,
                drawableFence: DrawableFence(language: language, isStreaming: isStreaming || replyIsStreaming)
            )
        }
    }
}

private struct ChatCodeBlock: View {
    let language: String?
    let content: String
    let isStreaming: Bool
    let drawableFence: DrawableFence?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CodeDisplaySettings.wrapsLinesKey) private var wrapsCodeBlockLines = false
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @Environment(\.chatDisclosureToggled) private var chatDisclosureToggled
    @State private var highlightedCode: NSAttributedString?
    @State private var showsAllDiffLines = false

    private let logger = Logger.hermesMarkdownRendering

    var body: some View {
        let diff = MarkdownDiffFormatter.document(for: content, language: language, isStreaming: isStreaming)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(displayLanguage)
                    .font(AppFont.subheadline(weight: .semibold))

                if let diff {
                    DiffCountsLabel(additions: diff.additions, deletions: diff.deletions)
                }

                Spacer()

                if let drawableFence {
                    DrawableFenceViewButton(fence: drawableFence, source: content)
                }

                Button {
                    wrapsCodeBlockLines.toggle()
                } label: {
                    Image(systemName: wrapsCodeBlockLines ? "arrow.turn.down.left" : "arrow.left.and.right")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                .buttonStyle(.chatTactile(.icon))
                .foregroundStyle(SwiftUI.Color(.appText))
                .accessibilityLabel(wrapsCodeBlockLines ? "Disable code line wrapping" : "Enable code line wrapping")

                ChatCopyButton(
                    label: String(localized: "Copy code"),
                    copiedLabel: String(localized: "Copied code"),
                    size: 36,
                    glyphSize: 18,
                    glyphWeight: .semibold
                ) {
                    UIPasteboard.general.string = content
                    ChatHaptics.copied(isEnabled: isHapticsEnabled)
                }
                .foregroundStyle(SwiftUI.Color(.appText))
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) { Divider() }

            if let diff {
                diffBody(diff)
            } else if wrapsCodeBlockLines {
                styledCodeText(fixedHorizontal: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    styledCodeText(fixedHorizontal: true)
                }
            }
        }
        .background(codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(SwiftUI.Color(.appSeparator).opacity(0.4), lineWidth: 0.5)
        }
        .task(id: highlightRequest) {
            await updateHighlightedCode(for: highlightRequest)
        }
        .forcedLeftToRight()
    }

    private var codeBlockBackground: SwiftUI.Color {
        SwiftUI.Color(.appCode)
    }

    @ViewBuilder
    private var codeText: some View {
        if let highlightedCode = highlightedCode
            ?? MarkdownCodeHighlighter.shared.cachedHighlight(for: highlightRequest) {
            HighlightedCodeBlockText(content: highlightedCode, wraps: wrapsCodeBlockLines)
        } else {
            PlainCodeBlockText(content: content, wraps: wrapsCodeBlockLines)
        }
    }

    @ViewBuilder
    private func diffBody(_ diff: MarkdownDiffDocument) -> some View {
        let lines = diff.visibleLines(showingAll: showsAllDiffLines)

        Group {
            if wrapsCodeBlockLines {
                DiffCodeBlockText(lines: lines, wraps: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                DiffCodeBlockScrollBody(lines: lines)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, diff.isCollapsible ? 12 : 16)

        if diff.isCollapsible {
            Button {
                chatDisclosureToggled()
                showsAllDiffLines.toggle()
            } label: {
                HStack(spacing: 6) {
                    if showsAllDiffLines {
                        Text("Show first \(MarkdownDiffFormatter.collapsedLineLimit) lines")
                    } else {
                        Text("Show all \(diff.lines.count) lines")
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
            .accessibilityHint("Copy includes every line.")
        }
    }

    private func styledCodeText(fixedHorizontal: Bool) -> some View {
        codeText
            .fixedSize(horizontal: fixedHorizontal, vertical: true)
            .markdownTextStyle {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.84))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
    }

    private var highlightRequest: MarkdownCodeHighlightRequest {
        MarkdownCodeHighlightRequest(
            code: content,
            language: language,
            colorScheme: colorScheme,
            isStreaming: isStreaming
        )
    }

    @MainActor
    private func updateHighlightedCode(for request: MarkdownCodeHighlightRequest) async {
        guard !MarkdownDiffFormatter.isDiffLanguage(request.language) else { return }
        let highlighter = MarkdownCodeHighlighter.shared
        if let cached = highlighter.cachedHighlight(for: request) {
            highlightedCode = cached
            return
        }

        highlightedCode = nil
        let result = await highlighter.highlightedCode(for: request)
        guard !Task.isCancelled, request == highlightRequest else { return }

        switch result {
        case .highlighted(let attributedString):
            highlightedCode = attributedString
        case .plain(let reason, let normalizedLanguage):
            highlightedCode = nil
            logFallback(
                reason: reason,
                normalizedLanguage: normalizedLanguage,
                code: request.code
            )
        }
    }

    private var displayLanguage: String {
        guard let name = normalizedLanguage else {
            return String(localized: "Code")
        }

        switch name {
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "py": return "Python"
        case "cpp", "c++": return "C++"
        case "objc", "objectivec": return "Objective-C"
        case "htm": return "HTML"
        case "yml": return "YAML"
        case "css", "html", "json", "jsonc", "jsx", "scss", "sql", "toml", "tsx", "xml", "yaml":
            return name.uppercased()
        default: return name.capitalized
        }
    }

    private var normalizedLanguage: String? {
        language?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
    }

    private func logFallback(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?, code: String) {
        guard reason != .empty else { return }

        logger.info(
            "Syntax highlighting fallback reason=\(reason.rawValue, privacy: .public) languageCategory=\(MarkdownHighlightPolicy.languageLogCategory(for: normalizedLanguage), privacy: .public) characters=\(code.count, privacy: .public) lines=\(MarkdownHighlightPolicy.lineCount(in: code), privacy: .public)"
        )
    }
}

private struct DrawableFenceViewButton: View {
    let fence: DrawableFence
    let source: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "eye")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.chatTactile(.icon))
        .foregroundStyle(SwiftUI.Color(.appText))
        .accessibilityLabel(label)
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                DrawableFenceSheetPage(fence: fence, source: source)
                    .themedPageBackground()
                    .navigationTitle(Text(verbatim: title))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isPresented = false }
                        }
                    }
            }
            .environment(\.layoutDirection,
                         UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight)
        }
    }

    private var label: LocalizedStringKey {
        switch fence {
        case .svg: "View image"
        case .mermaid: "View diagram"
        case .html: "View page"
        }
    }

    private var title: String {
        switch fence {
        case .svg: "SVG"
        case .mermaid: "Mermaid"
        case .html: "HTML"
        }
    }
}

private struct DrawableFenceSheetPage: View {
    private enum Drawing {
        case pending
        case drawn(String?)
    }

    let fence: DrawableFence
    let source: String
    @State private var width: CGFloat = 0
    @State private var drawing = Drawing.pending

    var body: some View {
        ZStack {
            if case let .drawn(html) = drawing {
                HTMLReportSheetPage(html: html)
            } else {
                SwiftUI.Color.clear
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if width == 0 { width = newWidth }
        }
        .task(id: width) {
            guard width > 0 else { return }
            let (fence, source, width) = (fence, source, width)
            let html = await Task.detached(priority: .userInitiated) {
                fence.page(for: source, width: width)
            }.value
            guard !Task.isCancelled else { return }
            drawing = .drawn(html)
        }
    }
}

struct UnwrappedCodeLine<Segment>: View {
    @Environment(\.chatFindMatch) private var highlight
    let segments: [Segment]
    let text: KeyPath<Segment, String>
    let render: (Segment) -> Text

    var body: some View {
        let offsets = segments.count > 1 ? highlight?.segmentOffsets(in: segments.map { $0[keyPath: text] }) : nil
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(segments.indices, id: \.self) { index in
                let segment = segments[index]
                render(segment)
                    .responseSelectableText(segment[keyPath: text], separator: index == segments.indices.last ? "\n" : "",
                                            matchOffsets: offsets?[index])
            }
        }
    }
}

private struct PlainCodeBlockText: View {
    let content: String
    var wraps = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?

    private var lines: [MarkdownPlainCodeLine] {
        MarkdownPlainCodeFormatter.joinedLines(in: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CodeLineRuns.lineSpacing) {
            ForEach(lines) { line in
                if wraps {
                    let text = line.segments.map(\.text).joined()
                    Text(verbatim: text)
                        .responseSelectableText(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                } else {
                    UnwrappedCodeLine(segments: line.segments, text: \.text) {
                        Text(verbatim: $0.text)
                    }
                }
            }
        }
        .lineSpacing(CodeLineRuns.lineSpacing)
        .font(ChatTypography(dynamicTypeSize: dynamicTypeSize).codeFont(customSize: customCodeSize))
        .foregroundStyle(.appPrimary)
    }
}

private struct HighlightedCodeBlockText: View {
    let content: NSAttributedString
    var wraps = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?

    private var lines: [MarkdownAttributedCodeLine] {
        MarkdownAttributedCodeFormatter.joinedLines(in: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CodeLineRuns.lineSpacing) {
            ForEach(lines) { line in
                if wraps {
                    combinedText(for: line)
                        .responseSelectableText(line.segments.map { $0.attributedText.string }.joined())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                } else {
                    UnwrappedCodeLine(segments: line.segments, text: \.attributedText.string) {
                        Text(AttributedString($0.attributedText))
                    }
                }
            }
        }
        .lineSpacing(CodeLineRuns.lineSpacing)
        .font(ChatTypography(dynamicTypeSize: dynamicTypeSize).codeFont(customSize: customCodeSize))
    }

    private func combinedText(for line: MarkdownAttributedCodeLine) -> Text {
        let text = line.segments.reduce(into: AttributedString()) { result, segment in
            result.append(AttributedString(segment.attributedText))
        }
        return Text(text)
    }
}

struct MarkdownPlainCodeLine: Equatable, Identifiable {
    let id: Int
    let segments: [MarkdownPlainCodeSegment]
}

struct MarkdownPlainCodeSegment: Equatable, Identifiable {
    let id: Int
    let text: String
}

struct MarkdownAttributedCodeLine: Identifiable {
    let id: Int
    let segments: [MarkdownAttributedCodeSegment]
}

struct MarkdownAttributedCodeSegment: Identifiable {
    let id: Int
    let attributedText: NSAttributedString
}

enum CodeLineRuns {
    static let maxLines = 8
    static let maxLength = 240
    static let lineSpacing: CGFloat = 3

    static func joined<Line>(_ lines: [Line], shortLength: (Line) -> Int?, join: ([Line]) -> Line) -> [Line] {
        var runs: [[Line]] = []
        var room = 0
        for line in lines {
            let length = shortLength(line)
            if let length, length <= room, let last = runs.indices.last, runs[last].count < maxLines {
                runs[last].append(line)
                room -= length
            } else {
                runs.append([line])
                room = length.map { maxLength - $0 } ?? 0
            }
        }
        return runs.map { $0.count == 1 ? $0[0] : join($0) }
    }
}

enum MarkdownPlainCodeFormatter {
    static let maxSegmentLength = 80

    static func lines(in code: String) -> [MarkdownPlainCodeLine] {
        rawLines(in: code).enumerated().map { lineIndex, line in
            MarkdownPlainCodeLine(
                id: lineIndex,
                segments: segments(in: line)
            )
        }
    }

    static func joinedLines(in code: String) -> [MarkdownPlainCodeLine] {
        CodeLineRuns.joined(
            lines(in: code),
            shortLength: { $0.segments.count == 1 ? $0.segments[0].text.utf16.count : nil }
        ) { run in
            let text = run.map { $0.segments[0].text }.joined(separator: "\n")
            return MarkdownPlainCodeLine(id: run[0].id, segments: [MarkdownPlainCodeSegment(id: 0, text: text)])
        }
    }

    static func rawLines(in code: String) -> [String] {
        let normalizedCode = code
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")

        let lines = normalizedCode
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        return lines.isEmpty ? [""] : lines
    }

    static func segments(in line: String) -> [MarkdownPlainCodeSegment] {
        guard !line.isEmpty else {
            return [MarkdownPlainCodeSegment(id: 0, text: " ")]
        }

        var segments: [MarkdownPlainCodeSegment] = []
        var startIndex = line.startIndex
        var segmentID = 0

        while startIndex < line.endIndex {
            let endIndex = line.index(
                startIndex,
                offsetBy: maxSegmentLength,
                limitedBy: line.endIndex
            ) ?? line.endIndex
            segments.append(
                MarkdownPlainCodeSegment(
                    id: segmentID,
                    text: String(line[startIndex..<endIndex])
                )
            )
            startIndex = endIndex
            segmentID += 1
        }

        return segments
    }
}

enum MarkdownAttributedCodeFormatter {
    static let maxSegmentLength = MarkdownPlainCodeFormatter.maxSegmentLength

    static func lines(in attributedCode: NSAttributedString) -> [MarkdownAttributedCodeLine] {
        let string = attributedCode.string as NSString
        guard string.length > 0 else {
            return [
                MarkdownAttributedCodeLine(
                    id: 0,
                    segments: [MarkdownAttributedCodeSegment(id: 0, attributedText: NSAttributedString(string: " "))]
                )
            ]
        }

        var lines: [MarkdownAttributedCodeLine] = []
        var lineStart = 0
        var index = 0

        while index < string.length {
            let character = string.character(at: index)
            if isLineSeparator(character) {
                lines.append(
                    MarkdownAttributedCodeLine(
                        id: lines.count,
                        segments: segments(in: NSRange(location: lineStart, length: index - lineStart), of: attributedCode)
                    )
                )

                if character == 13,
                   index + 1 < string.length,
                   string.character(at: index + 1) == 10 {
                    index += 1
                }
                lineStart = index + 1
            }

            index += 1
        }

        lines.append(
            MarkdownAttributedCodeLine(
                id: lines.count,
                segments: segments(
                    in: NSRange(location: lineStart, length: string.length - lineStart),
                    of: attributedCode
                )
            )
        )

        return lines
    }

    static func joinedLines(in attributedCode: NSAttributedString) -> [MarkdownAttributedCodeLine] {
        CodeLineRuns.joined(
            lines(in: attributedCode),
            shortLength: { $0.segments.count == 1 ? $0.segments[0].attributedText.length : nil }
        ) { run in
            let text = NSMutableAttributedString(attributedString: run[0].segments[0].attributedText)
            for line in run.dropFirst() {
                text.append(NSAttributedString(string: "\n"))
                text.append(line.segments[0].attributedText)
            }
            return MarkdownAttributedCodeLine(id: run[0].id, segments: [MarkdownAttributedCodeSegment(id: 0, attributedText: text)])
        }
    }

    private static func segments(in range: NSRange, of attributedCode: NSAttributedString) -> [MarkdownAttributedCodeSegment] {
        guard range.length > 0 else {
            return [MarkdownAttributedCodeSegment(id: 0, attributedText: NSAttributedString(string: " "))]
        }

        var segments: [MarkdownAttributedCodeSegment] = []
        var location = range.location
        let upperBound = range.location + range.length

        while location < upperBound {
            let length = min(maxSegmentLength, upperBound - location)
            let proposed = NSRange(location: location, length: length)
            let segmentRange = NSMaxRange(proposed) == upperBound ? proposed
                : (attributedCode.string as NSString).rangeOfComposedCharacterSequences(for: proposed)
            segments.append(
                MarkdownAttributedCodeSegment(
                    id: segments.count,
                    attributedText: attributedCode.attributedSubstring(from: segmentRange)
                )
            )
            location = NSMaxRange(segmentRange)
        }

        return segments
    }

    private static func isLineSeparator(_ character: unichar) -> Bool {
        switch character {
        case 10, 13, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }
}

enum MarkdownContentFallbackReason: String, Equatable {
    case tooManyCharacters
    case tooManyLines
}

enum MarkdownContentRenderingPolicy {
    static let maxMarkdownCharacterCount = 80_000
    static let maxMarkdownLineCount = 2_000
    static let maxInlineElementsPerParagraph = 300

    static func fallbackReason(for content: String) -> MarkdownContentFallbackReason? {
        if content.count > maxMarkdownCharacterCount {
            return .tooManyCharacters
        }

        if MarkdownHighlightPolicy.lineCount(in: content, stoppingAfter: maxMarkdownLineCount) > maxMarkdownLineCount {
            return .tooManyLines
        }

        return nil
    }

    static func hasTooManyInlineElements(_ markdown: String) -> Bool {
        var count = 0
        var trailingWs = 0
        for byte in markdown.utf8 {
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                count += 2
            } else if byte == UInt8(ascii: ":") || byte == UInt8(ascii: "@") {
                count += 2
            } else if byte == UInt8(ascii: "."), trailingWs >= 3 {
                count += 2
            } else if inlineDelimiters.contains(byte) {
                count += 1
            }
            trailingWs = byte == UInt8(ascii: "w") ? trailingWs + 1 : 0
            if count > maxInlineElementsPerParagraph { return true }
        }
        return false
    }

    private static let inlineDelimiters = Set("`*_~[]<>!$\\".utf8)
}

enum MarkdownHighlightEngine: Equatable {
    case splashSwift
    case highlightr
}

enum MarkdownHighlightFallbackReason: String, Equatable {
    case streaming
    case empty
    case missingLanguage
    case unsupportedLanguage
    case highRiskLanguage
    case tooManyCharacters
    case tooManyLines
    case lineTooLong
    case highlighterUnavailable
    case cancelled
}

enum MarkdownHighlightDecision: Equatable {
    case highlight(language: String, engine: MarkdownHighlightEngine)
    case plain(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?)
}

enum MarkdownHighlightPolicy {
    static let maxHighlightedCodeCharacterCount = 80_000
    static let maxHighlightedCodeLineCount = 2_000
    static let maxHighlightedCodeLineLength = 4_000
    private static let maxSplashLineLength = 200

    private static let splashSwiftLanguages: Set<String> = ["swift"]
    private static let highRiskLanguages: Set<String> = [
        "ansi",
        "console",
        "diff",
        "log",
        "logs",
        "output",
        "patch",
        "plain",
        "terminal",
        "text",
        "txt"
    ]
    static let highlightrLanguages: Set<String> = [
        "bash",
        "c",
        "cpp",
        "css",
        "go",
        "html",
        "java",
        "javascript",
        "json",
        "kotlin",
        "markdown",
        "objectivec",
        "python",
        "ruby",
        "rust",
        "scss",
        "sql",
        "toml",
        "typescript",
        "xml",
        "yaml"
    ]
    private static let languageAliases: [String: String] = [
        "c++": "cpp",
        "htm": "html",
        "js": "javascript",
        "jsx": "javascript",
        "jsonc": "json",
        "kt": "kotlin",
        "m": "objectivec",
        "md": "markdown",
        "mm": "objectivec",
        "objc": "objectivec",
        "py": "python",
        "rb": "ruby",
        "rs": "rust",
        "sh": "bash",
        "shell": "bash",
        "ts": "typescript",
        "tsx": "typescript",
        "yml": "yaml",
        "zsh": "bash"
    ]

    static func decision(for code: String, language: String?, isStreaming: Bool) -> MarkdownHighlightDecision {
        if isStreaming {
            return .plain(reason: .streaming, normalizedLanguage: normalizedLanguage(from: language))
        }

        if code.isEmpty {
            return .plain(reason: .empty, normalizedLanguage: normalizedLanguage(from: language))
        }

        if code.count > maxHighlightedCodeCharacterCount {
            return .plain(reason: .tooManyCharacters, normalizedLanguage: normalizedLanguage(from: language))
        }

        if lineCount(in: code, stoppingAfter: maxHighlightedCodeLineCount) > maxHighlightedCodeLineCount {
            return .plain(reason: .tooManyLines, normalizedLanguage: normalizedLanguage(from: language))
        }

        if containsLineLongerThan(maxHighlightedCodeLineLength, in: code) {
            return .plain(reason: .lineTooLong, normalizedLanguage: normalizedLanguage(from: language))
        }

        guard let normalizedLanguage = normalizedLanguage(from: language) else {
            return .plain(reason: .missingLanguage, normalizedLanguage: nil)
        }

        if highRiskLanguages.contains(normalizedLanguage) {
            return .plain(reason: .highRiskLanguage, normalizedLanguage: normalizedLanguage)
        }

        if splashSwiftLanguages.contains(normalizedLanguage) {
            let engine: MarkdownHighlightEngine = containsLineLongerThan(maxSplashLineLength, in: code) ? .highlightr : .splashSwift
            return .highlight(language: normalizedLanguage, engine: engine)
        }

        if highlightrLanguages.contains(normalizedLanguage) {
            return .highlight(language: normalizedLanguage, engine: .highlightr)
        }

        return .plain(reason: .unsupportedLanguage, normalizedLanguage: normalizedLanguage)
    }

    static func canHighlight(language: String?) -> Bool {
        guard let normalized = normalizedLanguage(from: language) else { return false }
        return splashSwiftLanguages.contains(normalized) || highlightrLanguages.contains(normalized)
    }

    static func normalizedLanguage(from language: String?) -> String? {
        guard let token = language?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
        else {
            return nil
        }

        return languageAliases[token] ?? token
    }

    static func languageLogCategory(for normalizedLanguage: String?) -> String {
        guard let normalizedLanguage else {
            return "missing"
        }

        if splashSwiftLanguages.contains(normalizedLanguage) {
            return "splashSwift"
        }

        if highlightrLanguages.contains(normalizedLanguage) {
            return "highlightr"
        }

        if highRiskLanguages.contains(normalizedLanguage) {
            return "highRisk"
        }

        return "unsupported"
    }

    static func lineCount(in text: String, stoppingAfter limit: Int? = nil) -> Int {
        guard !text.isEmpty else { return 0 }

        var count = 1
        var index = text.unicodeScalars.startIndex

        while index < text.unicodeScalars.endIndex {
            let scalar = text.unicodeScalars[index]
            let nextIndex = text.unicodeScalars.index(after: index)

            if isLineSeparator(scalar) {
                count += 1
                if let limit, count > limit {
                    return count
                }

                if scalar.value == 13,
                   nextIndex < text.unicodeScalars.endIndex,
                   text.unicodeScalars[nextIndex].value == 10 {
                    index = text.unicodeScalars.index(after: nextIndex)
                } else {
                    index = nextIndex
                }
            } else {
                index = nextIndex
            }
        }

        return count
    }

    static func containsLineLongerThan(_ maxLength: Int, in text: String) -> Bool {
        guard maxLength >= 0 else { return true }

        var currentLength = 0
        var index = text.unicodeScalars.startIndex

        while index < text.unicodeScalars.endIndex {
            let scalar = text.unicodeScalars[index]
            let nextIndex = text.unicodeScalars.index(after: index)

            if isLineSeparator(scalar) {
                currentLength = 0
                if scalar.value == 13,
                   nextIndex < text.unicodeScalars.endIndex,
                   text.unicodeScalars[nextIndex].value == 10 {
                    index = text.unicodeScalars.index(after: nextIndex)
                } else {
                    index = nextIndex
                }
            } else {
                currentLength += 1
                if currentLength > maxLength {
                    return true
                }
                index = nextIndex
            }
        }

        return false
    }

    private static func isLineSeparator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 10, 13, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }
}

struct MarkdownCodeHighlightRequest: Equatable {
    let code: String
    let language: String?
    let colorScheme: ColorScheme
    let isStreaming: Bool
}

enum MarkdownCodeHighlightResult {
    case highlighted(NSAttributedString)
    case plain(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?)
}

actor MarkdownCodeHighlighter {
    static let shared = MarkdownCodeHighlighter()

    private nonisolated(unsafe) let cache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 256
        cache.totalCostLimit = 2_000_000
        return cache
    }()
    private var highlightrsByAppearance: [ColorScheme: Highlightr] = [:]

    init() {}

    nonisolated func cachedHighlight(for request: MarkdownCodeHighlightRequest) -> NSAttributedString? {
        guard !request.isStreaming,
              MarkdownHighlightPolicy.canHighlight(language: request.language) else { return nil }
        return cache.object(forKey: Self.cacheKey(for: request))
    }

    func highlightedCode(for request: MarkdownCodeHighlightRequest) -> MarkdownCodeHighlightResult {
        if let cached = cachedHighlight(for: request) {
            return .highlighted(cached)
        }

        let decision = MarkdownHighlightPolicy.decision(
            for: request.code,
            language: request.language,
            isStreaming: request.isStreaming
        )

        if case .highlight(let normalizedLanguage, _) = decision, Task.isCancelled {
            return .plain(reason: .cancelled, normalizedLanguage: normalizedLanguage)
        }

        let highlighted: NSAttributedString
        switch decision {
        case .highlight(_, .splashSwift):
            highlighted = SplashSwiftCodeHighlighter.highlightedAttributedString(
                for: request.code,
                colorScheme: request.colorScheme
            )
        case .highlight(let normalizedLanguage, .highlightr):
            guard let result = highlightr(for: request.colorScheme)?.highlight(
                request.code,
                as: normalizedLanguage,
                fastRender: true
            ) else {
                return .plain(reason: .highlighterUnavailable, normalizedLanguage: normalizedLanguage)
            }
            highlighted = result
        case .plain(let reason, let normalizedLanguage):
            return .plain(reason: reason, normalizedLanguage: normalizedLanguage)
        }

        let frozen = Self.removingAbsoluteFonts(from: highlighted)
        let key = Self.cacheKey(for: request)
        cache.setObject(frozen, forKey: key, cost: key.length + frozen.length)
        return .highlighted(frozen)
    }

    private func highlightr(for colorScheme: ColorScheme) -> Highlightr? {
        if let highlightr = highlightrsByAppearance[colorScheme] {
            return highlightr
        }

        guard let highlightr = Highlightr() else {
            return nil
        }

        highlightr.setTheme(to: colorScheme == .dark ? "github-dark" : "xcode")
        highlightrsByAppearance[colorScheme] = highlightr
        return highlightr
    }

    private static func removingAbsoluteFonts(from highlighted: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: highlighted)
        let range = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.font, in: range) { value, runRange, _ in
            guard let font = value as? UIFont else { return }
            result.removeAttribute(.font, range: runRange)
            let traits = font.fontDescriptor.symbolicTraits
            var intent: InlinePresentationIntent = []
            if traits.contains(.traitBold) { intent.insert(.stronglyEmphasized) }
            if traits.contains(.traitItalic) { intent.insert(.emphasized) }
            if !intent.isEmpty {
                result.addAttribute(.inlinePresentationIntent, value: intent.rawValue, range: runRange)
            }
        }
        return result.copy() as? NSAttributedString ?? result
    }

    private static func cacheKey(for request: MarkdownCodeHighlightRequest) -> NSString {
        let scheme = request.colorScheme == .dark ? "dark" : "light"
        let language = request.language ?? ""
        return "\(scheme)|\(language.utf16.count):\(language)|\(request.code)" as NSString
    }
}

private enum SplashSwiftCodeHighlighter {
    static func highlightedAttributedString(for code: String, colorScheme: ColorScheme) -> NSAttributedString {
        let font = Splash.Font(size: 13)
        let theme = colorScheme == .dark
            ? Splash.Theme.wwdc17(withFont: font)
            : Splash.Theme.presentation(withFont: font)
        let highlighter = SyntaxHighlighter(
            format: AttributedStringOutputFormat(theme: theme)
        )
        return highlighter.highlight(code)
    }
}

private struct PlainMarkdownFallbackView: View {
    let content: String
    let reason: MarkdownContentFallbackReason

    private let logger = Logger.hermesMarkdownRendering

    var body: some View {
        Text(verbatim: content)
            .responseSelectableText(content)
            .font(AppFont.body())
            .foregroundStyle(.appPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .responseTextSelectionPolicy()
            .onAppear {
                logger.info(
                    "Markdown plain fallback reason=\(reason.rawValue, privacy: .public) characters=\(content.count, privacy: .public) lines=\(MarkdownHighlightPolicy.lineCount(in: content), privacy: .public)"
                )
            }
    }
}

struct ChatTypography: Equatable {
    static let maximumScale: CGFloat = 2.2

    let bodySize: CGFloat
    let markdownBaseSize: CGFloat
    let codeSize: CGFloat

    private static let bySize: [DynamicTypeSize: ChatTypography] = Dictionary(
        uniqueKeysWithValues: DynamicTypeSize.allCases.map { ($0, ChatTypography(resolving: $0)) }
    )

    init(dynamicTypeSize: DynamicTypeSize) {
        self = Self.bySize[dynamicTypeSize] ?? ChatTypography(resolving: dynamicTypeSize)
    }

    private init(resolving dynamicTypeSize: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let metrics = UIFontMetrics(forTextStyle: .body)
        let base: CGFloat = 17
        let scaled = metrics.scaledValue(for: base, compatibleWith: traits)
        bodySize = min(scaled, base * Self.maximumScale)
        markdownBaseSize = base * (bodySize / scaled)
        codeSize = min(metrics.scaledValue(for: 13, compatibleWith: traits), 13 * Self.maximumScale)
    }

    func codeFont(customSize: Double?) -> SwiftUI.Font {
        .system(size: customSize.map { CGFloat($0) } ?? codeSize, weight: .regular, design: .monospaced)
    }
}

enum ChatMarkdownInlineStyle {
    static let codeFontScale = 0.85

    static let codeBackground = SwiftUI.Color(.appInlineCode)
}

private extension MarkdownUI.Theme {
    static func chat(colorScheme: ColorScheme, isStreaming: Bool, baseSize: CGFloat) -> MarkdownUI.Theme {
        MarkdownUI.Theme.gitHub
            .text {
                ForegroundColor(Color(.appText))
                BackgroundColor(nil)
                FontFamily(AppFont.markdownFamily)
                FontSize(baseSize)
            }
            .link {
                ForegroundColor(Color(.appLink))
            }
            .paragraph { configuration in
                MathMarkdownLabel(content: configuration.content, label: configuration.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.21))
                    .markdownMargin(top: 0, bottom: 12)
            }
            .heading1 { SelectableMarkdownHeading(configuration: $0, level: 1, colorScheme: colorScheme) }
            .heading2 { SelectableMarkdownHeading(configuration: $0, level: 2, colorScheme: colorScheme) }
            .heading3 { SelectableMarkdownHeading(configuration: $0, level: 3, colorScheme: colorScheme) }
            .heading4 { SelectableMarkdownHeading(configuration: $0, level: 4, colorScheme: colorScheme) }
            .heading5 { SelectableMarkdownHeading(configuration: $0, level: 5, colorScheme: colorScheme) }
            .heading6 { SelectableMarkdownHeading(configuration: $0, level: 6, colorScheme: colorScheme) }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(ChatMarkdownInlineStyle.codeFontScale))
                BackgroundColor(ChatMarkdownInlineStyle.codeBackground)
            }
            .codeBlock { configuration in
                MathFenceOrCodeBlock(
                    language: configuration.language,
                    content: configuration.content,
                    isStreaming: isStreaming
                )
                .markdownMargin(top: 4, bottom: 12)
            }
            .blockquote { ChatMarkdownQuote(configuration: $0, colorScheme: colorScheme) }
            .table { configuration in
                ChatMarkdownTable(
                    label: configuration.label,
                    colorScheme: colorScheme
                )
                .markdownMargin(top: 0, bottom: 16)
            }
            .tableCell { configuration in
                TableCellWidthCap(
                    minWidth: ChatMarkdownTable.cellMinWidth,
                    maxWidth: ChatMarkdownTable.cellMaxWidth
                ) {
                    MathMarkdownLabel(content: configuration.content, label: configuration.label,
                                      separator: "\t", tableColumn: configuration.column,
                                      weight: configuration.row == 0 ? .semibold : .regular)
                        .markdownTextStyle {
                            if configuration.row == 0 {
                                FontWeight(.semibold)
                            }
                            BackgroundColor(nil)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 13)
                .relativeLineSpacing(.em(0.25))
            }
    }
}

private struct ChatMarkdownTable: View {
    static let cellMinWidth: CGFloat = 96
    static let cellMaxWidth: CGFloat = 260

    let label: MarkdownUI.BlockConfiguration.Label
    let colorScheme: ColorScheme

    @Environment(\.markdownTableEdgeFadeColor) private var edgeFadeColor
    @Environment(\.isAppThemed) private var isThemed

    @ViewBuilder
    var body: some View {
        let scroller = ScrollView(.horizontal) {
            label
                .fixedSize(horizontal: true, vertical: true)
                .markdownTableBorderStyle(.init(color: borderColor))
                .markdownTableBackgroundStyle(
                    .alternatingRows(backgroundColor, secondaryBackgroundColor)
                )
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

        if let edgeFadeColor {
            scroller.horizontalOverflowFades(.overlay(edgeFadeColor))
        } else {
            scroller
        }
    }

    private var backgroundColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appCanvas) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 0.094, green: 0.098, blue: 0.114)
            : SwiftUI.Color.white
    }

    private var secondaryBackgroundColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appSurface) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 0.145, green: 0.149, blue: 0.165)
            : SwiftUI.Color(red: 0.969, green: 0.969, blue: 0.976)
    }

    private var borderColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appSeparator) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 0.259, green: 0.267, blue: 0.306)
            : SwiftUI.Color(red: 0.894, green: 0.894, blue: 0.91)
    }
}

private struct ChatMarkdownQuote: View {
    let configuration: BlockConfiguration
    let colorScheme: ColorScheme

    @Environment(\.isAppThemed) private var isThemed

    private var barColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appSeparator) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 66 / 255, green: 68 / 255, blue: 78 / 255)
            : SwiftUI.Color(red: 228 / 255, green: 228 / 255, blue: 232 / 255)
    }

    private var textColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appTextSecondary) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 146 / 255, green: 148 / 255, blue: 160 / 255)
            : SwiftUI.Color(red: 107 / 255, green: 110 / 255, blue: 123 / 255)
    }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 6)
                .fill(barColor)
                .relativeFrame(width: .em(0.2))
            configuration.label
                .markdownTextStyle { ForegroundColor(textColor) }
                .relativePadding(.horizontal, length: .em(1))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct TableCellWidthCap: Layout {
    let minWidth: CGFloat
    let maxWidth: CGFloat

    static func resolvedWidth(
        idealWidth: CGFloat,
        proposedWidth: CGFloat?,
        minWidth: CGFloat,
        maxWidth: CGFloat
    ) -> CGFloat {
        min(max(proposedWidth ?? idealWidth, minWidth), maxWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let idealWidth = subview.sizeThatFits(.unspecified).width
        let width = Self.resolvedWidth(
            idealWidth: idealWidth,
            proposedWidth: proposal.width,
            minWidth: minWidth,
            maxWidth: maxWidth
        )
        let measured = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: measured.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension Logger {
    static let hermesMarkdownRendering = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HermesMobile",
        category: "MarkdownRendering"
    )
}

private struct SelectableMarkdownHeading: View {
    let configuration: BlockConfiguration
    let level: Int
    let colorScheme: ColorScheme

    @Environment(\.isAppThemed) private var isThemed

    private var fontScale: Double { [1.42, 1.2, 1.09, 1, 0.94, 0.9][level - 1] }
    private var tertiaryColor: SwiftUI.Color {
        if isThemed { return SwiftUI.Color(.appTextSecondary) }
        return colorScheme == .dark
            ? SwiftUI.Color(red: 109 / 255, green: 112 / 255, blue: 125 / 255)
            : SwiftUI.Color(red: 107 / 255, green: 110 / 255, blue: 123 / 255)
    }
    var body: some View {
        MathMarkdownLabel(content: configuration.content, label: configuration.label,
                          fontScale: fontScale, weight: .semibold, tintImages: level == 6)
            .foregroundStyle(level == 6 ? tertiaryColor : SwiftUI.Color(.appText))
            .relativeLineSpacing(.em(0.125))
            .markdownMargin(top: 18, bottom: 10)
            .accessibilityAddTraits(.isHeader)
            .markdownTextStyle {
                FontWeight(.semibold)
                FontSize(.em(fontScale))
                if level == 6 { ForegroundColor(tertiaryColor) }
            }
    }
}
