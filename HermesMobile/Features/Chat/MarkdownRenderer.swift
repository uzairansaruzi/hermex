import Highlightr
import JavaScriptCore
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
        } else if MarkdownContentRenderingPolicy.isTooLarge(content) {
            PlainMarkdownFallbackView(content: content)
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
        } else if MarkdownContentRenderingPolicy.isTooLarge(content) {
            PlainMarkdownFallbackView(content: content)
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
    @State private var highlightedCode: NSAttributedString?
    @State private var showsAllDiffLines = false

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
                    label: String(localized: "Copy Code"),
                    copiedLabel: String(localized: "Copied code"),
                    size: 36,
                    glyphSize: 18,
                    glyphWeight: .semibold
                ) {
                    UIPasteboard.general.string = content
                    AppHaptics.play(.light)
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
            CodeBlockText(code: .highlighted(highlightedCode), wraps: wrapsCodeBlockLines)
        } else {
            CodeBlockText(code: .plain(content), wraps: wrapsCodeBlockLines)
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
            ShowAllDiffLinesButton(isExpanded: showsAllDiffLines, lineCount: diff.lines.count) {
                showsAllDiffLines.toggle()
            }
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
        highlightedCode = result
    }

    private var displayLanguage: String {
        guard let name = MarkdownHighlightPolicy.languageToken(from: language) else {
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

struct UnwrappedCodeLine: View {
    @Environment(\.chatFindMatch) private var highlight
    let segments: [CodeText]

    var body: some View {
        let offsets = segments.count > 1 ? highlight?.segmentOffsets(in: segments.map(\.string)) : nil
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(segments.indices, id: \.self) { index in
                segments[index].text
                    .responseSelectableText(segments[index].string, separator: index == segments.indices.last ? "\n" : "",
                                            matchOffsets: offsets?[index])
            }
        }
    }
}

private struct CodeBlockText: View {
    let code: CodeText
    let wraps: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: CodeText.lineSpacing) {
            ForEach(Array(code.joinedLines.enumerated()), id: \.offset) { _, line in
                if wraps {
                    line.text
                        .responseSelectableText(line.string)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                } else {
                    UnwrappedCodeLine(segments: line.segments)
                }
            }
        }
        .lineSpacing(CodeText.lineSpacing)
        .font(ChatTypography(dynamicTypeSize: dynamicTypeSize).codeFont(customSize: customCodeSize))
        .foregroundStyle(.appPrimary)
    }
}

enum CodeText: Equatable {
    case plain(String)
    case highlighted(NSAttributedString)

    static let maxSegmentLength = 80
    static let maxJoinedLines = 8
    static let maxJoinedLength = 240
    static let lineSpacing: CGFloat = 3

    var string: String {
        switch self {
        case let .plain(code): code
        case let .highlighted(code): code.string
        }
    }

    var text: Text {
        switch self {
        case let .plain(code): Text(verbatim: code)
        case let .highlighted(code): Text(AttributedString(code))
        }
    }

    var lines: [CodeText] {
        slices(Self.rawLines(in:)).map { $0.string.isEmpty ? .plain(" ") : $0 }
    }

    var joinedLines: [CodeText] {
        var groups: [[CodeText]] = []
        var room = 0
        for line in lines {
            let isLong = line.string.count > Self.maxSegmentLength
            let length = line.string.utf16.count
            if !isLong, length <= room, let last = groups.indices.last, groups[last].count < Self.maxJoinedLines {
                groups[last].append(line)
                room -= length
            } else {
                groups.append([line])
                room = isLong ? 0 : Self.maxJoinedLength - length
            }
        }
        return groups.map { $0.count == 1 ? $0[0] : joined($0) }
    }

    var segments: [CodeText] {
        guard !string.contains("\n") else { return [self] }
        return slices { line in
            var segments: [Substring] = []
            var rest = line[...]
            while !rest.isEmpty {
                segments.append(rest.prefix(Self.maxSegmentLength))
                rest = rest.dropFirst(Self.maxSegmentLength)
            }
            return segments
        }
    }

    static func rawLines(in code: String) -> [Substring] {
        code.split(omittingEmptySubsequences: false) {
            switch $0 {
            case "\n", "\r\n", "\r", "\u{2028}", "\u{2029}": true
            default: false
            }
        }
    }

    private func joined(_ lines: [CodeText]) -> CodeText {
        guard case .highlighted = self else { return .plain(lines.map(\.string).joined(separator: "\n")) }
        let code = NSMutableAttributedString()
        for line in lines {
            if code.length > 0 { code.append(NSAttributedString(string: "\n")) }
            switch line {
            case let .plain(text): code.append(NSAttributedString(string: text))
            case let .highlighted(text): code.append(text)
            }
        }
        return .highlighted(code)
    }

    private func slices(_ split: (String) -> [Substring]) -> [CodeText] {
        switch self {
        case let .plain(code):
            return split(code).map { .plain(String($0)) }
        case let .highlighted(code):
            var string = code.string
            string.makeContiguousUTF8()
            return split(string).map {
                .highlighted(code.attributedSubstring(from: NSRange($0.startIndex..<$0.endIndex, in: string)))
            }
        }
    }
}

enum MarkdownContentRenderingPolicy {
    static let maxMarkdownCharacterCount = 80_000
    static let maxMarkdownLineCount = 2_000
    static let maxInlineElementsPerParagraph = 300

    static func isTooLarge(_ content: String) -> Bool {
        content.count > maxMarkdownCharacterCount
            || MarkdownHighlightPolicy.lineMetrics(of: content).count > maxMarkdownLineCount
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

enum MarkdownHighlightPolicy {
    static let maxHighlightedCodeCharacterCount = 80_000
    static let maxHighlightedCodeLineCount = 2_000
    static let maxHighlightedCodeLineLength = 4_000
    static let maxSplashLineLength = 200

    private static let splashSwiftLanguages: Set<String> = ["swift"]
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

    static func fitsSizeLimits(_ code: String) -> Bool {
        guard code.count <= maxHighlightedCodeCharacterCount else { return false }
        let lines = lineMetrics(of: code)
        return lines.count <= maxHighlightedCodeLineCount && lines.longest <= maxHighlightedCodeLineLength
    }

    static func canHighlight(language: String?) -> Bool {
        guard let normalized = normalizedLanguage(from: language) else { return false }
        return splashSwiftLanguages.contains(normalized) || highlightrLanguages.contains(normalized)
    }

    static func normalizedLanguage(from language: String?) -> String? {
        languageToken(from: language).map { languageAliases[$0] ?? $0 }
    }

    static func languageToken(from language: String?) -> String? {
        language?.split(whereSeparator: \.isWhitespace).first?.lowercased()
    }

    static func lineMetrics(of text: String) -> (count: Int, longest: Int) {
        var count = 1
        var longest = 0
        var length = 0
        var previous: Unicode.Scalar = "\0"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n" where previous == "\r":
                break
            case "\n", "\r", "\u{2028}", "\u{2029}":
                count += 1
                longest = max(longest, length)
                length = 0
            default:
                length += 1
            }
            previous = scalar
        }
        return (count, max(longest, length))
    }
}

struct MarkdownCodeHighlightRequest: Equatable {
    let code: String
    let language: String?
    let colorScheme: ColorScheme
    let isStreaming: Bool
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

    nonisolated func cachedHighlight(for request: MarkdownCodeHighlightRequest) -> NSAttributedString? {
        guard !request.isStreaming,
              MarkdownHighlightPolicy.canHighlight(language: request.language) else { return nil }
        return cache.object(forKey: Self.cacheKey(for: request))
    }

    func highlightedCode(for request: MarkdownCodeHighlightRequest) -> NSAttributedString? {
        if let cached = cachedHighlight(for: request) { return cached }

        guard !request.isStreaming, !request.code.isEmpty, !Task.isCancelled,
              let language = MarkdownHighlightPolicy.normalizedLanguage(from: request.language),
              MarkdownHighlightPolicy.canHighlight(language: language),
              MarkdownHighlightPolicy.fitsSizeLimits(request.code)
        else { return nil }

        let usesSplash = language == "swift"
            && MarkdownHighlightPolicy.lineMetrics(of: request.code).longest <= MarkdownHighlightPolicy.maxSplashLineLength
        let result = usesSplash
            ? SplashSwiftCodeHighlighter.highlightedAttributedString(for: request.code, colorScheme: request.colorScheme)
            : highlightr(for: request.colorScheme)?.highlight(request.code, as: language, fastRender: true)
        guard let highlighted = result else { return nil }

        let frozen = Self.removingAbsoluteFonts(from: highlighted)
        let key = Self.cacheKey(for: request)
        cache.setObject(frozen, forKey: key, cost: key.length + frozen.length)
        return frozen
    }

    private func highlightr(for colorScheme: ColorScheme) -> Highlightr? {
        if let highlightr = highlightrsByAppearance[colorScheme] {
            return highlightr
        }

        let highlightr = Highlightr.themed(isDark: colorScheme == .dark)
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

extension Highlightr {
    static func themed(isDark: Bool) -> Highlightr? {
        guard let highlightr = Highlightr() else { return nil }
        highlightr.setTheme(to: isDark ? "vs2015" : "xcode")
        let singleRuleClasses = isDark
            ? ["keyword": "literal", "meta": "string", "regexp": "string"]
            : ["meta": "section"]
        let hljs = Mirror(reflecting: highlightr).descendant("hljs") as? JSValue
        hljs?.context.evaluateScript("""
        renames => hljs.addPlugin({ "after:highlight": result => {
            for (const name in renames) {
                result.value = result.value.replaceAll(`class="hljs-${name}"`, `class="hljs-${renames[name]}"`)
            }
        }})
        """).call(withArguments: [singleRuleClasses])
        return highlightr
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

    var body: some View {
        Text(verbatim: content)
            .responseSelectableText(content)
            .font(AppFont.body())
            .foregroundStyle(.appPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .responseTextSelectionPolicy()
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
