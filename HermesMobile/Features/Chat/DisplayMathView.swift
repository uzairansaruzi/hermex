import MarkdownUI
import SwiftMath
import SwiftUI
import UIKit

struct DisplayMathView: View {
    let latex: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAppearance) private var appearance
    @ScaledMetric(relativeTo: .body) private var mathFontSize: CGFloat = 18

    var body: some View {
        let spokenText = MathLaTeX.spokenText(for: latex)
        Group {
            if spokenText != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    SwiftMathLabelView(
                        latex: latex,
                        fontSize: mathFontSize,
                        colorScheme: colorScheme,
                        appearance: appearance
                    )
                    .padding(.vertical, 8)
                }
            } else {
                fallback
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText ?? latex)
        .padding(.vertical, 2)
        .forcedLeftToRight()
    }

    private var fallback: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(latex)
                .font(.system(.body, design: .serif))
                .lineSpacing(4)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.vertical, 8)
                .textSelection(.enabled)
        }
    }
}

enum MathLaTeX {
    private static let spokenTexts = MemoCache<String?>(countLimit: 256)

    static func isRenderable(_ latex: String) -> Bool {
        spokenText(for: latex) != nil
    }

    static func spokenText(for latex: String) -> String? {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return spokenTexts.value(for: trimmed) {
            var error: NSError?
            let mathList = MTMathListBuilder.build(fromString: drawable(trimmed), error: &error)
            return error == nil ? mathList?.finalized.spoken : nil
        }
    }

    static func drawable(_ latex: String) -> String {
        let unescaped = #"(?<!\\)((?:\\\\)*)"#
        let argument = #"\{((?:[^{}]|\{[^{}]*\})*)\}"#
        let replacements = [
            (#"\\(?:label\s*\{[^{}]*\}|(?:nonumber|notag)(?![A-Za-z]))"#, "$1 "),
            (#"\\tag\s*\*\s*"# + argument, #"$1\\qquad\\text{$2}"#),
            (#"\\tag\s*"# + argument, #"$1\\qquad\\text{($2)}"#),
        ]
        let numbered = replacements.reduce(latex) { result, replacement in
            result.replacingOccurrences(of: unescaped + replacement.0, with: replacement.1, options: .regularExpression)
        }
        return numbered.allSatisfy(\.isWhitespace) ? latex : numbered
    }
}

private extension MTMathList {
    var spoken: String {
        atoms.map(\.spoken).joined().split(separator: " ").joined(separator: " ")
    }

    func spokenGroup(wrapsScripts: Bool = true) -> String {
        let text = spoken
        let isCompound = atoms.filter { $0.type != .style }.count > 1 || text.contains(" ")
        return isCompound || wrapsScripts && atoms.contains(where: \.hasScripts) ? "(\(text))" : text
    }
}

private extension MTMathAtom {
    var hasScripts: Bool { subScript != nil || superScript != nil }

    var spoken: String {
        var text = switch self {
        case let fraction as MTFraction:
            fraction.leftDelimiter + (fraction.numerator?.spokenGroup(wrapsScripts: false) ?? "")
                + (fraction.hasRule ? " / " : " ")
                + (fraction.denominator?.spokenGroup(wrapsScripts: false) ?? "") + fraction.rightDelimiter
        case let root as MTRadical:
            "√" + (root.degree.map { "[\($0.spoken)]" } ?? "") + (root.radicand?.spokenGroup() ?? "")
        case let table as MTMathTable:
            table.cells.map { $0.map(\.spoken).joined(separator: " ") }.joined(separator: "; ")
        case let inner as MTInner:
            (inner.leftBoundary?.nucleus ?? "") + (inner.innerList?.spoken ?? "") + (inner.rightBoundary?.nucleus ?? "")
        default:
            (nestedList?.spokenGroup() ?? "") + ((self as? MTOverLine)?.mark ?? nucleus)
        }
        if type == .space { text = " " }
        if hasScripts, type == .fraction || type == .radical { text = "(\(text))" }
        if let subScript { text += "_" + subScript.spokenGroup() }
        if let superScript { text += "^" + superScript.spokenGroup() }
        return switch (self as? MTOverLine)?.atomClass ?? type {
        case .binaryOperator, .relation, .largeOperator, .fraction, .radical, .table: " \(text) "
        case .punctuation: text + " "
        default: text
        }
    }

    var nestedList: MTMathList? {
        switch self {
        case let atom as MTAccent: atom.innerList
        case let atom as MTOverLine: atom.innerList
        case let atom as MTUnderLine: atom.innerList
        case let atom as MTMathColor: atom.innerList
        case let atom as MTMathTextColor: atom.innerList
        case let atom as MTMathColorbox: atom.innerList
        case let atom as MTBoxed: atom.innerList
        case let atom as MTEnclose: atom.innerList
        case let atom as MTRaiseBox: atom.innerList
        case let atom as MTMathChoice: atom.display
        default: nil
        }
    }
}

private extension MTOverLine {
    var mark: String? {
        switch decoration {
        case .line: "\u{304}"
        case let .arrow(arrow): MTMathAtomFactory.atom(forLatexSymbol: String(arrow.rawValue.dropFirst()))?.nucleus
        default: nil
        }
    }
}

enum MathFenceLanguage {
    static let languages: Set<String> = ["math", "latex", "tex"]

    static func matches(_ language: String?) -> Bool {
        guard let normalized = MarkdownHighlightPolicy.normalizedLanguage(from: language) else {
            return false
        }
        return languages.contains(normalized)
    }
}

private struct SwiftMathLabelView: UIViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    let colorScheme: ColorScheme
    let appearance: AppAppearance

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.labelMode = .display
        label.textAlignment = .left
        label.displayErrorInline = false
        label.contentInsets = .zero
        configure(label)
        return label
    }

    func updateUIView(_ uiView: MTMathUILabel, context: Context) {
        configure(uiView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: MTMathUILabel,
        context: Context
    ) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: size.width.rounded(.up), height: size.height)
    }

    private func configure(_ label: MTMathUILabel) {
        if label.fontSize != fontSize {
            label.fontSize = fontSize
        }

        let textColor = Self.resolvedTextColor(for: colorScheme, appearance: appearance)
        if label.textColor != textColor {
            label.textColor = textColor
        }

        let drawable = MathLaTeX.drawable(latex)
        if label.latex != drawable {
            label.latex = drawable
        }
    }

    private static func resolvedTextColor(for colorScheme: ColorScheme, appearance: AppAppearance) -> MTColor {
        appearance.theme(for: colorScheme).resolvedText(isDark: colorScheme == .dark)
    }
}

struct InlineMathImageProvider: InlineImageProvider {
    let fontSize: CGFloat
    let colorScheme: ColorScheme
    var theme = ColorTheme.default
    let scale: CGFloat
    var fallback: any InlineImageProvider = MarkdownWebImageProvider()
    var tintImages = false

    func image(with url: URL, label: String) async throws -> Image {
        guard let latex = InlineMathSource.latex(from: url) else {
            return try await fallback.image(with: url, label: label)
        }
        try Task.checkCancellation()
        let image = try await InlineMathImageCache.shared.image(
            latex: latex, fontSize: fontSize, dark: colorScheme == .dark, theme: theme, scale: scale
        )
        try Task.checkCancellation()
        return tintImages ? Image(uiImage: image).renderingMode(.template) : Image(uiImage: image)
    }
}

enum InlineMathSource {
    static let marker = "hermex-math:///"

    static func latex(from url: URL) -> String? {
        guard url.scheme == "hermex-math", url.host == nil || url.host == "" else { return nil }
        let encoded = String(url.path.dropFirst())
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: encoded), data.count <= 512 else { return nil }
        return String(data: data, encoding: .utf8)
    }

}

actor InlineMathImageCache {
    static let shared = InlineMathImageCache()
    nonisolated(unsafe) private let storage = NSCache<NSString, UIImage>()
    private(set) var renderCount = 0

    init() {
        storage.countLimit = 256
        storage.totalCostLimit = 16 * 1024 * 1024
    }

    nonisolated func cachedImage(latex: String, fontSize: CGFloat, dark: Bool, theme: ColorTheme = .default, scale: CGFloat) -> UIImage? {
        storage.object(forKey: "\(fontSize)|\(dark)|\(theme.rawValue)|\(scale)|\(latex)" as NSString)
    }

    func image(latex: String, fontSize: CGFloat, dark: Bool, theme: ColorTheme = .default, scale: CGFloat) throws -> UIImage {
        try Task.checkCancellation()
        let key = "\(fontSize)|\(dark)|\(theme.rawValue)|\(scale)|\(latex)" as NSString
        if let cached = storage.object(forKey: key) { return cached }
        let color = theme.resolvedText(isDark: dark)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        var math = MathImage(latex: MathLaTeX.drawable(latex), fontSize: fontSize, textColor: color, labelMode: .text, textAlignment: .left)
        let (error, rendered, layout) = math.asImage()
        let image: UIImage
        if error == nil, let rendered, let layout {
            let scaled: UIImage
            if rendered.scale == scale {
                scaled = rendered
            } else {
                scaled = UIGraphicsImageRenderer(size: rendered.size, format: format).image { _ in
                    rendered.draw(at: .zero)
                }
            }
            image = scaled.withBaselineOffset(fromBottom: layout.descent)
        } else {
            let source = "$" + latex + "$" as NSString
            let font = UIFont.systemFont(ofSize: fontSize)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let bounds = source.boundingRect(with: CGSize(width: 2048, height: 2048), options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
            let size = CGSize(width: max(1, ceil(bounds.width)), height: max(1, ceil(bounds.height)))
            image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: size), withAttributes: attributes)
            }.withBaselineOffset(fromBottom: -font.descender)
        }
        try Task.checkCancellation()
        renderCount += 1
        storage.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * scale * scale * 4))
        return image
    }
}

private struct ContainsInlineMathKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var containsInlineMath: Bool {
        get { self[ContainsInlineMathKey.self] }
        set { self[ContainsInlineMathKey.self] = newValue }
    }
}

struct MathMarkdownLabel<Label: View>: View {
    let content: MarkdownContent
    let label: Label
    var separator = "\n\n"
    var tableColumn: Int?
    var fontScale: Double = 1
    var weight: Font.Weight = .regular
    var tintImages = false
    @Environment(\.containsInlineMath) private var containsMath
    @Environment(\.sessionReferences) private var sessionReferences

    var body: some View {
        if containsMath {
            let markdown = content.renderMarkdown()
            if markdown.contains(InlineMathSource.marker)
                || (sessionReferences != nil && markdown.contains(HermesSessionReference.marker))
                || MarkdownContentRenderingPolicy.hasTooManyInlineElements(markdown) {
                MathInlineText(markdown: markdown.trimmingCharacters(in: .newlines),
                               separator: separator, tableColumn: tableColumn,
                               fontScale: fontScale, weight: weight, tintImages: tintImages)
            } else {
                plainLabel
            }
        } else {
            plainLabel
        }
    }

    private var plainLabel: some View {
        label.responseSelectableText(content.renderPlainText().trimmingCharacters(in: .newlines),
                                     separator: separator, tableColumn: tableColumn)
    }
}

struct MathInlineText: View {
    let markdown: String
    var separator = "\n\n"
    var tableColumn: Int?
    var fontScale: Double = 1
    var weight: Font.Weight = .regular
    var tintImages = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAppearance) private var appearance
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sessionReferences) private var sessionReferences
    @Environment(\.openURL) private var openURL
    @State private var loaded: (style: InlineMathImageStyle, images: [URL: Image])?

    private var fontSize: CGFloat { ChatTypography(dynamicTypeSize: dynamicTypeSize).bodySize }

    private var request: InlineMathTextRequest {
        InlineMathTextRequest(markdown: markdown, fontSize: fontSize * fontScale,
                              dark: colorScheme == .dark, theme: appearance.theme(for: colorScheme), scale: displayScale, tintImages: tintImages, fontWeight: weight, sessions: sessionReferences)
    }

    var body: some View {
        let currentRequest = request
        let images = loaded?.style == currentRequest.imageStyle ? loaded?.images ?? [:] : [:]
        let cached = try? currentRequest.cachedResult(images: images)
        let loadIdentity = cached == nil ? try? currentRequest.imageLoadIdentity() : nil
        Group {
            if let rendered = cached ?? (try? currentRequest.placeholder(images: images)) {
                rendered.text
                    .responseSelectableText(rendered.selectableText, separator: separator, tableColumn: tableColumn)
                    .accessibilityLabel(rendered.accessibilityText)
                    .accessibilityActions {
                        ForEach(rendered.sessions, id: \.url) { session in
                            Button("Open \(session.label)") { openURL(session.url) }
                        }
                    }
            }
        }
        .font(AppFont.fixed(size: fontSize * fontScale, weight: weight))
        .task(id: loadIdentity) {
            guard loadIdentity != nil else { return }
            try? await currentRequest.renderWithRetries(images: images) { result in
                loaded = (currentRequest.imageStyle, result.images)
            }
        }
    }
}

struct InlineMathTextResult {
    let text: Text
    let selectableText: String
    let accessibilityText: String
    let images: [URL: Image]
    var sessions: [(url: URL, label: String)] = []
}

struct InlineMathImageStyle: Equatable {
    let fontSize: CGFloat
    let dark: Bool
    var theme = ColorTheme.default
    let scale: CGFloat
    let tintImages: Bool
}

struct InlineMathImageLoadIdentity: Equatable {
    struct Source: Equatable {
        let url: URL
        let label: String
    }
    let style: InlineMathImageStyle
    let sources: [Source]
}

struct InlineMathTextRequest: Equatable {
    let markdown: String
    let fontSize: CGFloat
    let dark: Bool
    var theme = ColorTheme.default
    let scale: CGFloat
    var tintImages = false
    var fontWeight: Font.Weight = .regular
    var sessions: HermesSessionReferenceCatalog?

    var imageStyle: InlineMathImageStyle {
        InlineMathImageStyle(fontSize: fontSize, dark: dark, theme: theme, scale: scale, tintImages: tintImages)
    }

    func imageLoadIdentity() throws -> InlineMathImageLoadIdentity {
        let attributed = try parsed()
        var seen: Set<URL> = []
        let sources = attributed.runs.compactMap { run -> InlineMathImageLoadIdentity.Source? in
            guard run.link == nil, let url = run.imageURL, seen.insert(url).inserted else { return nil }
            return .init(url: url, label: String(attributed[run.range].characters))
        }
        return InlineMathImageLoadIdentity(style: imageStyle, sources: sources)
    }

    func cachedResult(images suppliedImages: [URL: Image] = [:]) throws -> InlineMathTextResult? {
        let attributed = try parsed()
        var images = suppliedImages
        for run in attributed.runs {
            guard run.link == nil, let url = run.imageURL, images[url] == nil else { continue }
            guard let latex = InlineMathSource.latex(from: url),
                  let image = InlineMathImageCache.shared.cachedImage(latex: latex, fontSize: fontSize, dark: dark, theme: theme, scale: scale) else {
                return nil
            }
            images[url] = tintImages ? Image(uiImage: image).renderingMode(.template) : Image(uiImage: image)
        }
        return compose(attributed, images: images)
    }

    func placeholder(images suppliedImages: [URL: Image] = [:]) throws -> InlineMathTextResult {
        let attributed = try parsed()
        var images = suppliedImages
        for run in attributed.runs {
            guard let url = run.imageURL, images[url] == nil,
                  let latex = InlineMathSource.latex(from: url),
                  let image = InlineMathImageCache.shared.cachedImage(latex: latex, fontSize: fontSize, dark: dark, theme: theme, scale: scale) else { continue }
            images[url] = tintImages ? Image(uiImage: image).renderingMode(.template) : Image(uiImage: image)
        }
        return compose(attributed, images: images)
    }

    @MainActor
    func renderWithRetries(
        provider: (any InlineImageProvider)? = nil,
        images: [URL: Image] = [:],
        beforeRetry: (Int) async throws -> Void = { attempt in
            try await Task.sleep(for: .seconds(attempt == 1 ? 2 : 8))
        },
        didRender: (InlineMathTextResult) -> Void
    ) async throws {
        var available = images
        for attempt in 0..<3 {
            if attempt > 0 { try await beforeRetry(attempt) }
            try Task.checkCancellation()
            let result = try await render(provider: provider, images: available)
            try Task.checkCancellation()
            available = result.images
            didRender(result)
            if try cachedResult(images: available) != nil { return }
        }
    }

    @MainActor
    func render(provider suppliedProvider: (any InlineImageProvider)? = nil, images suppliedImages: [URL: Image] = [:]) async throws -> InlineMathTextResult {
        try Task.checkCancellation()
        let attributed = try parsed()
        let provider = suppliedProvider ?? InlineMathImageProvider(fontSize: fontSize, colorScheme: dark ? .dark : .light, theme: theme, scale: scale, tintImages: tintImages)
        var images = suppliedImages
        for run in attributed.runs {
            guard run.link == nil, let url = run.imageURL, images[url] == nil else { continue }
            try Task.checkCancellation()
            do {
                images[url] = try await provider.image(with: url, label: String(attributed[run.range].characters))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
            }
        }
        try Task.checkCancellation()
        return compose(attributed, images: images)
    }

    func parsed() throws -> AttributedString {
        var previous: UInt8 = 0
        let mayContainLink = markdown.utf8.contains { byte in
            defer { previous = byte }
            return byte == 0x5B && previous != 0x21
        }
        guard mayContainLink else {
            return try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full))
        }
        let source = markdown
        var attributed = try AttributedString(markdown: source, options: .init(
            interpretedSyntax: .full, appliesSourcePositionAttributes: true
        ))
        let bytes = Array(source.utf8)
        let lineStarts = [0] + bytes.indices.compactMap { bytes[$0] == 0x0A ? $0 + 1 : nil }
        for run in Array(attributed.runs).reversed() {
            guard run.link != nil, run.imageURL == nil, let position = run.markdownSourcePosition,
                  lineStarts.indices.contains(position.startLine - 1),
                  lineStarts.indices.contains(position.endLine - 1) else { continue }
            let start = lineStarts[position.startLine - 1] + position.startColumn - 1
            let end = lineStarts[position.endLine - 1] + position.endColumn
            guard start >= 0, end <= bytes.count, start < end else { continue }
            let imageSource = String(decoding: bytes[start..<end], as: UTF8.self)
            guard imageSource.contains("!["),
                  var label = try? AttributedString(markdown: imageSource),
                  label.runs.contains(where: { $0.imageURL != nil }) else { continue }
            label.link = run.link
            attributed.replaceSubrange(run.range, with: label)
        }
        return attributed
    }

    private func isProse(_ text: AttributedSubstring) -> Bool {
        text.runs.allSatisfy {
            $0.link == nil && $0.imageURL == nil && $0.inlinePresentationIntent?.contains(.code) != true
        }
    }

    private func codeQuotedSessions(
        in source: AttributedString
    ) -> [(range: Range<AttributedString.Index>, reference: HermesSessionReference)] {
        let marker = HermesSessionReference.marker
        return source.runs.compactMap { run in
            guard run.inlinePresentationIntent?.contains(.code) == true, run.link == nil,
                  let start = source.characters.index(run.range.lowerBound, offsetBy: -marker.count, limitedBy: source.startIndex),
                  String(source.characters[start..<run.range.lowerBound]) == marker,
                  isProse(source[start..<run.range.lowerBound]) else { return nil }
            let value = String(source.characters[run.range])
            guard !value.contains("`") else { return nil }
            let before = String(source.characters[..<start].suffix(1))
            let token = "\(marker)`\(value)`"
            let whole = NSRange(location: before.utf16.count, length: token.utf16.count)
            guard let match = HermesSessionReference.matches(in: before + token).first, match.range == whole else { return nil }
            return (start..<run.range.upperBound, match.reference)
        }
    }

    private func linkingSessions(in source: AttributedString) -> AttributedString {
        guard let sessions else { return source }
        var linked = AttributedString()
        var cursor = source.startIndex
        let unquoted = HermesSessionReference.matches(in: String(source.characters)).compactMap { match in
            Range(match.range, in: source).flatMap { isProse(source[$0]) ? (range: $0, reference: match.reference) : nil }
        }
        let matches = (unquoted + codeQuotedSessions(in: source)).sorted { $0.range.lowerBound < $1.range.lowerBound }
        for (range, reference) in matches {
            guard range.lowerBound >= cursor, let entry = sessions.entry(for: reference) else { continue }
            var label = AttributedString(entry.label)
            if let attributes = source[range].runs.first?.attributes { label.mergeAttributes(attributes) }
            label.link = reference.url
            linked.append(source[cursor..<range.lowerBound])
            linked.append(label)
            cursor = range.upperBound
        }
        linked.append(source[cursor...])
        return linked
    }

    private func compose(_ parsed: AttributedString, images: [URL: Image]) -> InlineMathTextResult {
        let attributed = linkingSessions(in: parsed)
        var openable: [(url: URL, label: String)] = []
        var text = Text("")
        var prose = AttributedString()
        var selectable = ""
        var accessible = ""
        var retainedImages: [URL: Image] = [:]
        for run in attributed.runs {
            if let url = run.imageURL {
                let alt = InlineMathSource.latex(from: url) ?? String(attributed[run.range].characters)
                let attachment: Text
                if let link = run.link {
                    var linked = AttributedString(alt)
                    linked.link = link
                    attachment = Text(linked)
                } else {
                    retainedImages[url] = images[url]
                    attachment = images[url].map { Text($0) } ?? Text(verbatim: alt)
                }
                if !prose.characters.isEmpty { text = text + Text(prose) }
                prose = AttributedString()
                text = text + attachment.customAttribute(ResponseSelectionImageAttribute())
                accessible += alt
            } else if let url = run.link, let reference = HermesSessionReference(url: url),
                      let entry = sessions?.entry(for: reference) {
                let color = Color(entry.isAvailable ? .appLink : .appTextSecondary)
                var span = AttributedString(attributed[run.range])
                span.link = entry.isAvailable ? url : nil
                span.foregroundColor = color
                let glyph = (Text(Image(systemName: "text.bubble")) + Text(verbatim: "\u{00A0}")).foregroundStyle(color)
                text = text + Text(prose) + glyph.customAttribute(ResponseSelectionImageAttribute())
                prose = span
                selectable += String(span.characters)
                accessible += entry.spokenLabel
                if entry.isAvailable, !openable.contains(where: { $0.url == url }) { openable.append((url, entry.spokenLabel)) }
            } else {
                var span = AttributedString(attributed[run.range])
                if run.link != nil { span.foregroundColor = Color(.appLink) }
                if run.inlinePresentationIntent?.contains(.code) == true {
                    span.font = .system(size: fontSize * ChatMarkdownInlineStyle.codeFontScale, weight: fontWeight, design: .monospaced)
                    span.backgroundColor = ChatMarkdownInlineStyle.codeBackground
                }
                prose.append(span)
                let plain = String(span.characters)
                selectable += plain
                accessible += plain
            }
        }
        if !prose.characters.isEmpty { text = text + Text(prose) }
        return InlineMathTextResult(text: text, selectableText: selectable, accessibilityText: accessible, images: retainedImages,
                                    sessions: openable)
    }
}
