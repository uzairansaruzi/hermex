import SwiftUI
import UIKit

@MainActor @Observable
final class TranscriptMotion {
    var isScrolling = false
}

extension EnvironmentValues {
    @Entry var transcriptMotion: TranscriptMotion?
}

private struct PreparesSelectionAtRest: ViewModifier {
    @State private var motion = TranscriptMotion()

    func body(content: Content) -> some View {
        content
            .environment(\.transcriptMotion, motion)
            .onScrollPhaseChange { _, phase in
                if phase != .tracking { motion.isScrolling = phase != .idle }
            }
    }
}

extension View {
    func preparesResponseSelectionAtRest() -> some View { modifier(PreparesSelectionAtRest()) }
}

struct ResponseTextSelection<Content: View>: UIViewControllerRepresentable {
    let identity: String
    var inputs: AnyHashable?
    var reach = ScrollReach.visible
    var onAskHermex: ((String) -> Void)?
    var onReply: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    @Environment(\.previewsHermesDocuments) private var previewsHermesDocuments
    @Environment(\.transcriptHTMLReportLoader) private var htmlReportLoader
    @Environment(\.markdownTableEdgeFadeColor) private var tableEdgeFadeColor
    @Environment(\.chatDisclosureToggled) private var chatDisclosureToggled
    @Environment(\.openURL) private var openURL
    @Environment(\.chatFindMatch) private var searchHighlight
    @Environment(\.sessionReferences) private var sessionReferences
    @Environment(\.transcriptMotion) private var motion
    @State private var contentHeight: CGFloat = 0

    func makeUIViewController(context: Context) -> ResponseSelectionController {
        let controller = ResponseSelectionController()
        controller.scope.collectsGlyphs = false
        return controller
    }

    func updateUIViewController(_ controller: ResponseSelectionController, context: Context) {
        RenderProbe.hit(.responseSelectionUpdate)
        controller.scope.follow(reach, in: motion)
        controller.input.onAskHermex = onAskHermex
        controller.input.onReply = onReply
        controller.openURL = openURL
        if controller.identity != identity {
            controller.input.selectedTextRange = nil
            controller.identity = identity
        }
        _ = contentHeight
        let rendering = ResponseSelectionRendering(identity: identity, inputs: inputs, environment: ResponseSelectionEnvironment(
            colorScheme: colorScheme,
            layoutDirection: layoutDirection,
            dynamicTypeSize: dynamicTypeSize,
            displayScale: displayScale,
            locale: locale,
            previewsHermesDocuments: previewsHermesDocuments,
            htmlReportLoader: htmlReportLoader,
            tableEdgeFadeColor: tableEdgeFadeColor,
            chatDisclosureToggled: chatDisclosureToggled,
            searchHighlight: searchHighlight,
            sessionReferences: HermesSessionReference.matches(in: identity).isEmpty ? nil : sessionReferences
        ))
        guard controller.rendering != rendering else { return }
        controller.rendering = rendering
        let contentHeight = $contentHeight
        let environment = rendering.environment
        controller.host.rootView = AnyView(content()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight.wrappedValue = $0 }
            .responseSelectionDocument(controller.scope)
            .textSelection(.disabled)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
            .environment(\.displayScale, environment.displayScale)
            .environment(\.locale, environment.locale)
            .environment(\.previewsHermesDocuments, environment.previewsHermesDocuments)
            .environment(\.transcriptHTMLReportLoader, environment.htmlReportLoader)
            .environment(\.markdownTableEdgeFadeColor, environment.tableEdgeFadeColor)
            .environment(\.chatDisclosureToggled, environment.chatDisclosureToggled)
            .environment(\.chatFindMatch, environment.searchHighlight)
            .environment(\.sessionReferences, environment.sessionReferences)
            .environment(\.openURL, controller.forwardedOpenURL))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: ResponseSelectionController, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiViewController.host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

struct ResponseSelectionEnvironment: Equatable {
    let colorScheme: ColorScheme
    let layoutDirection: LayoutDirection
    let dynamicTypeSize: DynamicTypeSize
    let displayScale: CGFloat
    let locale: Locale
    let previewsHermesDocuments: Bool
    let htmlReportLoader: TranscriptHTMLReportLoader?
    let tableEdgeFadeColor: Color?
    let chatDisclosureToggled: ChatDisclosureToggleAction
    let searchHighlight: TranscriptHighlight?
    let sessionReferences: HermesSessionReferenceCatalog?
}

struct ResponseSelectionRendering: Equatable {
    let identity: String
    let inputs: AnyHashable?
    let environment: ResponseSelectionEnvironment
}

final class ResponseSelectionController: UIViewController {
    let input = ResponseSelectionInput()
    lazy var scope = ResponseSelectionScope(input: input)
    let host = UIHostingController(rootView: AnyView(EmptyView()))
    var identity = ""
    var rendering: ResponseSelectionRendering?
    var openURL = OpenURLAction { _ in .systemAction }
    private(set) lazy var forwardedOpenURL = OpenURLAction { [weak self] url in
        guard let self else { return .systemAction }
        openURL(url)
        return .handled
    }

    override func loadView() {
        view = input
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        input.addSubview(host.view)
        host.view.addInteraction(input.selectionInteraction)
        input.accessibilityElements = [host.view!]
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: input.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: input.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: input.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: input.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

@MainActor @Observable
final class ResponseSelectionScope {
    private(set) var reach = ScrollReach.visible
    var collectsGlyphs = true
    weak var input: ResponseSelectionInput?
    init(input: ResponseSelectionInput) { self.input = input }

    func follow(_ reach: ScrollReach, in motion: TranscriptMotion?) {
        if self.reach != reach { self.reach = reach }
        let collects = reach == .visible || reach == .nearby && collectsGlyphs
        if collectsGlyphs != collects, motion?.isScrolling != true { collectsGlyphs = collects }
    }
}

private struct ResponseSelectionScopeKey: EnvironmentKey {
    static let defaultValue: ResponseSelectionScope? = nil
}

private indirect enum ResponseSelectionOrder: Equatable {
    case empty
    case leaf(UUID)
    case pair(ResponseSelectionOrder, ResponseSelectionOrder)

    var ids: [UUID] {
        var ids: [UUID] = []
        collect(into: &ids)
        return ids
    }

    private func collect(into ids: inout [UUID]) {
        switch self {
        case .empty: break
        case .leaf(let id): ids.append(id)
        case .pair(let first, let second):
            first.collect(into: &ids)
            second.collect(into: &ids)
        }
    }
}

private struct ResponseSelectionOrderKey: PreferenceKey {
    static let defaultValue = ResponseSelectionOrder.empty
    static func reduce(value: inout ResponseSelectionOrder, nextValue: () -> ResponseSelectionOrder) {
        let next = nextValue()
        if case .empty = next { return }
        if case .empty = value { value = next } else { value = .pair(value, next) }
    }
}

extension EnvironmentValues {
    var responseSelectionScope: ResponseSelectionScope? {
        get { self[ResponseSelectionScopeKey.self] }
        set { self[ResponseSelectionScopeKey.self] = newValue }
    }
}

extension View {
    func responseSelectionDocument(_ scope: ResponseSelectionScope) -> some View {
        environment(\.responseSelectionScope, scope)
            .onPreferenceChange(ResponseSelectionOrderKey.self) { [weak input = scope.input] order in
                input?.leafOrder = order.ids
            }
    }
}

extension View {
    func responseSelectableText(_ text: String, separator: String = "\n", tableColumn: Int? = nil,
                                matchOffsets: IndexSet? = nil) -> some View {
        modifier(ResponseSelectionLeaf(text: text, separator: separator, tableColumn: tableColumn, matchOffsets: matchOffsets))
    }
}

private struct ResponseSelectionLeaf: ViewModifier {
    let text: String
    let separator: String
    let tableColumn: Int?
    let matchOffsets: IndexSet?
    @Environment(\.responseSelectionScope) private var scope
    @Environment(\.chatFindMatch) private var highlight

    @ViewBuilder
    func body(content: Content) -> some View {
        if let highlight, let matches = matchOffsets ?? highlight.offsets(in: text), !matches.isEmpty {
            selectable(content).modifier(MatchedText(highlight: highlight, matches: matches, text: text))
        } else {
            selectable(content)
        }
    }

    @ViewBuilder
    private func selectable(_ content: Content) -> some View {
        if let scope {
            content.modifier(RegisteredResponseSelectionLeaf(text: text, separator: separator, tableColumn: tableColumn, scope: scope))
        } else {
            content
        }
    }
}

extension TranscriptHighlight {
    func segmentOffsets(in segments: [String]) -> [IndexSet] {
        let matches = offsets(in: segments.joined()) ?? []
        var start = 0
        return segments.map { segment in
            let end = start + segment.utf16.count
            var local = matches.intersection(IndexSet(integersIn: start..<end))
            local.shift(startingAt: start, by: -start)
            start = end
            return local
        }
    }

    func offsets(in text: String) -> IndexSet? {
        guard !term.isEmpty else { return nil }
        let source = text as NSString
        var hits = IndexSet()
        var range = NSRange(location: 0, length: source.length)
        while range.length > 0 {
            let found = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                     range: range, locale: .current)
            guard found.location != NSNotFound, found.length > 0 else { break }
            hits.insert(integersIn: found.location..<NSMaxRange(found))
            range = NSRange(location: NSMaxRange(found), length: source.length - NSMaxRange(found))
        }
        return hits.isEmpty ? nil : hits
    }
}

private struct RegisteredResponseSelectionLeaf: ViewModifier {
    let text: String
    let separator: String
    let tableColumn: Int?
    let scope: ResponseSelectionScope
    @State private var geometry = ResponseGlyphGeometry()
    @State private var id = UUID()
    @State private var isTooTallForRenderer = false

    func body(content: Content) -> some View {
        Group {
            if scope.collectsGlyphs, isTooTallForRenderer {
                content.onPreferenceChange(Text.LayoutKey.self) { [geometry, text] layouts in
                    geometry.measure(layouts.first?.layout, text: text)
                }
            } else if scope.collectsGlyphs {
                content.textRenderer(ResponseSelectionRenderer(geometry: geometry, text: text))
            } else {
                content
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.height > ResponseSelectionRenderer.maxHeight } action: { isTooTallForRenderer = $0 }
        .background(ResponseSelectionMarker(scope: scope, id: id, text: text, separator: separator, tableColumn: tableColumn, geometry: geometry))
        .preference(key: ResponseSelectionOrderKey.self, value: .leaf(id))
    }
}

private struct MatchedText: ViewModifier {
    let highlight: TranscriptHighlight
    let matches: IndexSet
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
            if let layout = layouts.first {
                let rects = layout.layout.responseGlyphs(in: text).compactMap { glyph in
                    matches.intersects(integersIn: glyph.range.location..<NSMaxRange(glyph.range)) ? glyph.rect : nil
                }
                if let first = rects.first {
                    GeometryReader { frame in
                        let origin = frame[layout.origin]
                        Path { $0.addRects(rects) }
                            .fill(Color.yellow.opacity(highlight.selected ? (colorScheme == .dark ? 0.46 : 0.7) : 0.23))
                            .offset(x: origin.x, y: origin.y)
                        if highlight.selected {
                            MatchAnchor(highlight: highlight)
                                .frame(width: 1, height: 1)
                                .position(x: origin.x + first.midX, y: origin.y + first.midY)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }
}

private struct MatchAnchor: UIViewRepresentable {
    let highlight: TranscriptHighlight

    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) { highlight.markers.add(view) }
}

struct ResponseSelectionGlyph {
    let range: NSRange
    let rect: CGRect
    let rightToLeft: Bool
}

final class ResponseGlyphGeometry: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ResponseSelectionGlyph] = []
    private var measured: Text.Layout?

    var glyphs: [ResponseSelectionGlyph] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func measure(_ layout: Text.Layout?, text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard layout != measured else { return }
        measured = layout
        storage = layout?.responseGlyphs(in: text) ?? []
    }
}

struct ResponseSelectionImageAttribute: TextAttribute {}

private struct ResponseSelectionRenderer: TextRenderer {
    static let maxHeight: CGFloat = 2_000

    let geometry: ResponseGlyphGeometry
    let text: String

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
        geometry.measure(layout, text: text)
    }
}

private extension Text.Layout {
    func responseGlyphs(in text: String) -> [ResponseSelectionGlyph] {
        let indices = flatMap { $0.flatMap(\.characterIndices) }
        guard let start = indices.min() else { return [] }
        var paragraphs: [Int] = []
        if count > 1, text.rangeOfCharacter(from: .newlines) != nil {
            let source = text as NSString
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length),
                                       options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
                if range.length > 0 { paragraphs.append(range.location) }
            }
        }
        var paragraph = paragraphs.makeIterator()
        var base = 0
        var glyphs: [ResponseSelectionGlyph] = []
        glyphs.reserveCapacity(indices.count)
        for line in self {
            if !paragraphs.isEmpty, line.contains(where: { $0.characterIndices.contains(start) }),
               let offset = paragraph.next() {
                base = offset
            }
            let images = line.filter { $0[ResponseSelectionImageAttribute.self] != nil }
                .flatMap(\.characterIndices).sorted()
            func offset(_ index: CharacterIndex) -> Int {
                var lower = 0
                var upper = images.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if images[middle] < index { lower = middle + 1 } else { upper = middle }
                }
                return base + start.distance(to: index) - lower
            }
            for run in line where run[ResponseSelectionImageAttribute.self] == nil {
                for slice in run {
                    guard let lower = slice.characterIndices.min(), let upper = slice.characterIndices.max() else { continue }
                    let location = offset(lower)
                    glyphs.append(ResponseSelectionGlyph(
                        range: NSRange(location: location, length: offset(upper) + 1 - location),
                        rect: slice.typographicBounds.rect,
                        rightToLeft: run.layoutDirection == .rightToLeft
                    ))
                }
            }
            base -= images.count
        }
        return glyphs
    }
}

private struct ResponseSelectionMarker: UIViewRepresentable {
    let scope: ResponseSelectionScope
    let id: UUID
    let text: String
    let separator: String
    let tableColumn: Int?
    let geometry: ResponseGlyphGeometry
    @Environment(\.layoutDirection) private var layoutDirection

    func makeUIView(context: Context) -> ResponseSelectionLeafView {
        let view = ResponseSelectionLeafView()
        view.isUserInteractionEnabled = false
        scope.input?.leaves.add(view)
        return view
    }

    func updateUIView(_ view: ResponseSelectionLeafView, context: Context) {
        view.id = id
        view.text = text
        view.separator = separator
        view.tableColumn = tableColumn
        view.geometry = geometry
        view.rightToLeft = layoutDirection == .rightToLeft
    }
}

final class ResponseSelectionLeafView: UIView {
    var id = UUID()
    var text = ""
    var separator = "\n"
    var tableColumn: Int?
    var geometry: ResponseGlyphGeometry?
    var rightToLeft = false
}

final class ResponseTextPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
}

final class ResponseTextRange: UITextRange {
    let range: NSRange
    init(_ range: NSRange) { self.range = range }
    override var start: UITextPosition { ResponseTextPosition(range.location) }
    override var end: UITextPosition { ResponseTextPosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

final class ResponseSelectionRect: UITextSelectionRect {
    let glyph: ResponseSelectionGlyph
    let starts: Bool
    let ends: Bool
    init(_ glyph: ResponseSelectionGlyph, starts: Bool, ends: Bool) {
        self.glyph = glyph
        self.starts = starts
        self.ends = ends
    }
    override var rect: CGRect { glyph.rect }
    override var writingDirection: NSWritingDirection { glyph.rightToLeft ? .rightToLeft : .leftToRight }
    override var containsStart: Bool { starts }
    override var containsEnd: Bool { ends }
    override var isVertical: Bool { false }
}

private struct ResponseTextSelectionPolicy: ViewModifier {
    @Environment(\.responseSelectionScope) private var scope
    @ViewBuilder func body(content: Content) -> some View {
        if scope == nil { content.textSelection(.enabled) }
        else { content.textSelection(.disabled) }
    }
}

extension View {
    func responseTextSelectionPolicy() -> some View { modifier(ResponseTextSelectionPolicy()) }
}
