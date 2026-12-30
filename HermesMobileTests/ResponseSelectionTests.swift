import SwiftUI
import XCTest
@testable import HermesMobile

@MainActor
final class ResponseSelectionTests: XCTestCase {
    func testAskHermexReturnsExactSelectionAndClearsIt() throws {
        let input = ResponseSelectionInput()
        let controller = UIViewController()
        controller.view = input
        let window = try showWindow(controller, height: 200)
        defer { window.isHidden = true }
        input.leafOrder = []
        let leaf = ResponseSelectionLeafView()
        leaf.text = "  First line\nSecond line  "
        input.addSubview(leaf)
        input.leaves.add(leaf)
        input.selectedTextRange = ResponseTextRange(
            NSRange(location: 0, length: leaf.text.utf16.count)
        )
        XCTAssertFalse(input.canPerformAction(#selector(input.askHermex(_:)), withSender: nil), "No composer to quote into, no Ask Hermex")
        var passage: String?
        input.onAskHermex = { passage = $0 }

        XCTAssertTrue(input.canPerformAction(#selector(input.askHermex(_:)), withSender: nil))
        input.askHermex(nil)

        XCTAssertEqual(passage, "  First line\nSecond line  ")
        XCTAssertNil(input.selectedTextRange)
    }

    func testReplyIsOfferedOnlyWithAHandlerAndClearsTheSelection() {
        let input = ResponseSelectionInput()
        let leaf = ResponseSelectionLeafView()
        leaf.text = "Deploy is green."
        input.addSubview(leaf)
        input.leaves.add(leaf)
        input.selectedTextRange = ResponseTextRange(NSRange(location: 0, length: 6))
        XCTAssertFalse(input.canPerformAction(#selector(input.reply(_:)), withSender: nil))
        var replies = 0
        input.onReply = { replies += 1 }

        XCTAssertTrue(input.canPerformAction(#selector(input.reply(_:)), withSender: nil))
        input.reply(nil)

        XCTAssertEqual(replies, 1)
        XCTAssertNil(input.selectedTextRange)
    }

    func testSwiftUIResponseBoundaryRegistersItsHostedText() async throws {
        let controller = UIHostingController(rootView: ResponseTextSelection(identity: "response") {
            Text("A completed response").responseSelectableText("A completed response")
        })
        let window = try showWindow(controller, height: 400)
        defer { window.isHidden = true }
        await render(window)
        func selectionInput(in view: UIView) -> ResponseSelectionInput? {
            if let input = view as? ResponseSelectionInput { return input }
            return view.subviews.lazy.compactMap { selectionInput(in: $0) }.first
        }
        let input = try XCTUnwrap(selectionInput(in: controller.view))
        input.selectAll(nil)
        let range = try XCTUnwrap(input.selectedTextRange)
        XCTAssertEqual(input.text(in: range), "A completed response\n")
        let rect = try XCTUnwrap(input.selectionRects(for: range).first).rect
        XCTAssertTrue(input.interactionShouldBegin(UITextInteraction(for: .nonEditable), at: CGPoint(x: rect.midX, y: rect.midY)))
        XCTAssertFalse(input.isAccessibilityElement)
        XCTAssertFalse(try XCTUnwrap(input.accessibilityElements).isEmpty)
    }

    func testRealMarkdownRegistersHeadingsListsCodeAndTableButNotEquations() async throws {
        _ = try await InlineMathImageCache.shared.image(latex: "M_S", fontSize: 16, dark: false, scale: 3)
        let markdown = """
        # Heading

        First **paragraph** with a [link](https://example.com).

        - List entry
        - Another entry

        ```
        let value = 1
        ```

        $$x^2$$

        Inline $M_S$ after.

        | Column | Value |
        | --- | --- |
        | Row | Cell |
        """
        let controller = ResponseSelectionController()
        controller.loadViewIfNeeded()
        controller.host.rootView = AnyView(MarkdownRenderer(content: markdown)
            .responseSelectionDocument(controller.scope))
        let window = try showWindow(controller, height: 900)
        defer { window.isHidden = true }
        await render(window)
        await render(window)
        controller.input.selectAll(nil)
        let text = try XCTUnwrap(controller.input.text(in: XCTUnwrap(controller.input.selectedTextRange)))
        for expected in ["Heading", "First paragraph with a link.", "List entry", "Another entry", "let value = 1", "Column", "Value", "Row", "Cell", "Inline  after."] {
            XCTAssertTrue(text.contains(expected), "Missing \(expected) in \(text)")
        }
        XCTAssertTrue(text.contains("Column\tValue\nRow\tCell\n\n"), text)
        XCTAssertFalse(text.contains("x^2"))
        XCTAssertFalse(text.contains("x²"))
        XCTAssertFalse(text.contains("Copy Code"))
        XCTAssertTrue(controller.input.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))
        XCTAssertFalse(controller.input.selectionRects(for: try XCTUnwrap(controller.input.selectedTextRange)).isEmpty)
    }

    func testCodeLinesKeepTheirTextAndPlaceAroundBlankAndLongLines() async throws {
        let long = String(repeating: "abcdefghi ", count: 12)
        let short = (5...20).map { "line\($0) = \($0)" }
        let code = ["line1 = 1", "", "line3 = 3", long] + short
        let input = await selectionInput(for: "```\n\(code.joined(separator: "\n"))\n```")
        XCTAssertLessThan(input.leaves.allObjects.count, code.count / 2, "Each view adds to the cost of every streamed update")
        input.selectAll(nil)
        let text = try XCTUnwrap(input.text(in: XCTUnwrap(input.selectedTextRange))) as NSString
        XCTAssertEqual(text.components(separatedBy: "\n").map { $0 == " " ? "" : $0 }.prefix(code.count), code[...])

        let rects = try ([1, 3] + (5...20)).map { line in
            try XCTUnwrap(input.selectionRects(for: ResponseTextRange(text.range(of: "line\(line) "))).first).rect
        }
        let rowHeight = (rects[1].minY - rects[0].minY) / 2
        XCTAssertGreaterThan(rowHeight, rects[0].height)
        XCTAssertEqual(rects[2].minY - rects[1].minY, rowHeight * 2, accuracy: 1)
        for (above, below) in zip(rects.dropFirst(2), rects.dropFirst(3)) {
            XCTAssertEqual(below.minY - above.minY, rowHeight, accuracy: 1)
            XCTAssertEqual(below.minX, rects[0].minX, accuracy: 0.5)
        }
    }

    func testLargeWrappedCodeIsDrawnInPiecesSmallEnoughToShow() async throws {
        let suite = "code-pieces-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: CodeDisplaySettings.wrapsLinesKey)
        defaults.set(CodeDisplaySettings.customSizeRange.upperBound, forKey: CodeDisplaySettings.customSizeKey)
        let code = Array(repeating: String(repeating: "界", count: 80), count: 8) + Array(repeating: "}", count: 100)
        let nested = (["```"] + code + ["```"]).map { "      " + $0 }.joined(separator: "\n")

        let input = await selectionInput(for: "- one\n  - two\n    - three\n\n" + nested, width: 358, defaults: defaults)

        let tallest = try XCTUnwrap(input.leaves.allObjects.map(\.bounds.height).max())
        XCTAssertGreaterThan(tallest, 300, "The sample must wrap at the largest size")
        XCTAssertLessThan(tallest * 3, 8_000, "iOS leaves out a text view taller than about 8,000 pixels")
    }

    func testATallParagraphIsDrawnAndSelectable() async throws {
        let text = Array(repeating: "A line of a long log", count: 600).joined(separator: "\n")
        let controller = ResponseSelectionController()
        controller.loadViewIfNeeded()
        controller.host.rootView = AnyView(ScrollView { Text(verbatim: text).responseSelectableText(text) }
            .scrollIndicators(.hidden)
            .responseSelectionDocument(controller.scope))
        let window = try showWindow(controller, height: 400)
        window.backgroundColor = .systemBackground
        defer { window.isHidden = true }
        await render(window)
        await render(window)

        let leaf = try XCTUnwrap(controller.input.leaves.allObjects.first)
        XCTAssertGreaterThan(leaf.bounds.height * window.traitCollection.displayScale, 16_384, "The sample must be taller than any texture")
        XCTAssertTrue(try drawsAnything(window))
        let line = controller.input.selectionRects(for: ResponseTextRange(NSRange(location: 0, length: 6)))
        XCTAssertFalse(line.isEmpty)
    }

    private func drawsAnything(_ window: UIWindow) throws -> Bool {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let source = try XCTUnwrap(image.cgImage)
        let area = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        var pixels = [UInt8](repeating: 0, count: source.width * source.height)
        let context = CGContext(data: &pixels, width: source.width, height: source.height, bitsPerComponent: 8,
                                bytesPerRow: source.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        try XCTUnwrap(context).draw(source, in: area)
        return pixels.contains { abs(Int($0) - Int(pixels[0])) > 64 }
    }

    private func selectionInput(
        for markdown: String, width: CGFloat = 390, defaults: UserDefaults = .standard
    ) async -> ResponseSelectionInput {
        let controller = ResponseSelectionController()
        controller.loadViewIfNeeded()
        controller.host.rootView = AnyView(MarkdownRenderer(content: markdown)
            .defaultAppStorage(defaults)
            .responseSelectionDocument(controller.scope))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 900))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        await render(window)
        await render(window)
        return controller.input
    }

    func testRenderedGlyphOffsetsMatchUTF16IncludingEmojiAndCombiningCharacters() async throws {
        let text = "A 👩🏽‍💻 é שלום"
        let controller = ResponseSelectionController()
        controller.loadViewIfNeeded()
        controller.host.rootView = AnyView(Text(verbatim: text).responseSelectableText(text)
            .responseSelectionDocument(controller.scope))
        let window = try showWindow(controller, height: 200)
        defer { window.isHidden = true }
        await render(window)
        let leaf = try XCTUnwrap(controller.input.leaves.allObjects.first)
        let glyphs = try XCTUnwrap(leaf.geometry).glyphs
        XCTAssertFalse(glyphs.isEmpty)
        XCTAssertEqual(glyphs.map { NSMaxRange($0.range) }.max(), text.utf16.count)
        XCTAssertTrue(glyphs.contains(where: \.rightToLeft))
        let emoji = try XCTUnwrap(controller.input.characterRange(byExtending: ResponseTextPosition(2), in: .right))
        XCTAssertEqual(controller.input.text(in: emoji), "👩🏽‍💻")
    }
}

@MainActor
final class ResponseSelectionVisibilityTests: XCTestCase {
    func testResponsesBecomeSelectableOnceTheyRestOnScreen() async throws {
        let motion = TranscriptMotion()
        let messages = (0..<40).map { index in
            ChatMessage(role: "assistant", content: String(repeating: "Response \(index). Text that wraps onto several lines.\n\n", count: index == 0 ? 30 : 6), timestamp: 1, messageId: "selection-\(index)")
        }
        let host = UIHostingController(rootView: ScrollView {
            VStack {
                ForEach(messages) { MessageBubbleView(message: $0, transcriptMediaCacheNamespace: "https://webui.example|test") }
            }
            .padding(12)
        }.environment(\.transcriptMotion, motion))
        let window = try showWindow(host, height: 844)
        defer { window.isHidden = true; window.rootViewController = nil }
        await renderVisibleRows(window)
        let scroll = try XCTUnwrap(descendants(host.view, of: UIScrollView.self).first)
        let originalHeight = scroll.contentSize.height
        let leaves = descendants(host.view, of: ResponseSelectionLeafView.self)
        XCTAssertGreaterThan(leaves.count, 100, "The fixture must materialize offscreen text too")
        let collected = leaves.filter { !($0.geometry?.glyphs.isEmpty ?? true) }
        XCTAssertLessThan(collected.count, leaves.count / 2, "Scrolling must not rasterize selection text throughout the transcript")
        XCTAssertTrue(try isSelectable(messages[0], in: host.view))

        motion.isScrolling = true
        scroll.setContentOffset(CGPoint(x: 0, y: originalHeight - scroll.bounds.height + scroll.adjustedContentInset.bottom), animated: false)
        await renderVisibleRows(window)
        XCTAssertFalse(try isSelectable(messages[39], in: host.view), "A moving transcript must not rebuild the text of the rows it reaches")

        motion.isScrolling = false
        await renderVisibleRows(window)
        XCTAssertTrue(try isSelectable(messages[39], in: host.view))
        XCTAssertEqual(scroll.contentSize.height, originalHeight, accuracy: 1, "Enabling selection must not change text layout")

        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        await renderVisibleRows(window)
        XCTAssertTrue(try isSelectable(messages[0], in: host.view))
        XCTAssertEqual(scroll.contentSize.height, originalHeight, accuracy: 1)
    }

    func testATranscriptCountsAsMovingUntilItsScrollEnds() async throws {
        let transcript = MovingTranscript()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: transcript)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await render(window)
        XCTAssertEqual(transcript.log.isMoving, [])

        let ended = expectation(description: "the scroll ended")
        transcript.log.onEnd = ended.fulfill
        withAnimation(.linear(duration: 0.1)) { transcript.log.position.scrollTo(edge: .bottom) }
        await fulfillment(of: [ended], timeout: 5)

        XCTAssertEqual(transcript.log.isMoving, [true, false])
    }

    private func isSelectable(_ message: ChatMessage, in view: UIView) throws -> Bool {
        let text = try XCTUnwrap(message.content)
        let prefix = String(text.prefix(12))
        let leaf = try XCTUnwrap(descendants(view, of: ResponseSelectionLeafView.self).first { $0.text.hasPrefix(prefix) })
        var ancestor = leaf.superview
        while ancestor != nil && !(ancestor is ResponseSelectionInput) { ancestor = ancestor?.superview }
        let input = try XCTUnwrap(ancestor as? ResponseSelectionInput)
        input.selectAll(nil)
        let range = try XCTUnwrap(input.selectedTextRange)
        XCTAssertEqual(input.text(in: range)?.trimmingCharacters(in: .whitespacesAndNewlines), text.trimmingCharacters(in: .whitespacesAndNewlines))
        input.selectedTextRange = nil
        return !input.selectionRects(for: range).isEmpty
    }
}

@MainActor
private func showWindow(_ root: UIViewController, height: CGFloat) throws -> UIWindow {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: height)
    window.rootViewController = root
    window.makeKeyAndVisible()
    return window
}

@MainActor
private func descendants<T: UIView>(_ view: UIView, of type: T.Type) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
}

@MainActor
private func renderVisibleRows(_ window: UIWindow) async {
    await render(window)
    await render(window)
}

private struct MovingTranscript: View {
    @MainActor @Observable
    final class Log {
        var position = ScrollPosition(edge: .top)
        @ObservationIgnored var isMoving: [Bool] = []
        @ObservationIgnored var onEnd: () -> Void = {}
    }

    private struct Reply: View {
        let log: Log
        @Environment(\.transcriptMotion) private var motion

        var body: some View {
            Color.clear.frame(height: 5_000).onChange(of: motion?.isScrolling) { _, isScrolling in
                log.isMoving.append(isScrolling ?? false)
                if isScrolling == false { log.onEnd() }
            }
        }
    }

    @State var log = Log()

    var body: some View {
        @Bindable var log = log
        ScrollView { Reply(log: log) }
            .scrollPosition($log.position)
            .preparesResponseSelectionAtRest()
    }
}

@MainActor
final class TranscriptMediaVisibilityTests: XCTestCase {
    func testOffscreenMediaWaitsUntilItScrollsIntoView() async throws {
        let log = MediaLoadLog()
        let transcript = MediaTranscript(log: log, top: Self.mediaMessages("near"), bottom: Self.mediaMessages("far"))
        let near = ["/u/near.png", "/u/near.m4a", "/tmp/media/near-shot.png", "https://cdn.example/media/near-probe"]
        let far = ["/u/far.png", "/u/far.m4a", "/tmp/media/far-shot.png", "https://cdn.example/media/far-probe"]
        let nearLoads = near.map { log.expect($0) }
        let (window, scroll) = try await show(transcript)
        defer { window.isHidden = true; window.rootViewController = nil }

        await fulfillment(of: nearLoads, timeout: 5)
        await render(window)
        for path in far {
            XCTAssertEqual(log.calls[path, default: 0], 0, "\(path) loaded before it scrolled into view")
        }

        let farLoads = far.map { log.expect($0) }
        scrollToBottom(scroll)
        await renderVisibleRows(window)
        await fulfillment(of: farLoads, timeout: 5)
        for path in near + far {
            XCTAssertEqual(log.calls[path], 1, path)
        }
    }

    func testRemountRetriesACancelledLoadAndScrollingAwayKeepsIt() async throws {
        let log = MediaLoadLog()
        log.heldPath = "/u/near.m4a"
        let transcript = MediaTranscript(log: log, top: Self.mediaMessages("near"), bottom: [])
        let started = log.expect("/u/near.m4a")
        let (window, scroll) = try await show(transcript)
        defer { window.isHidden = true; window.rootViewController = nil }
        await fulfillment(of: [started], timeout: 5)

        let cancelled = log.expectFinish("/u/near.m4a")
        transcript.showsTop = false
        await renderVisibleRows(window)
        await fulfillment(of: [cancelled], timeout: 5)
        let retried = log.expect("/u/near.m4a")
        transcript.showsTop = true
        await renderVisibleRows(window)
        await fulfillment(of: [retried], timeout: 5)

        let finished = log.expectFinish("/u/near.m4a")
        scrollToBottom(scroll)
        await renderVisibleRows(window)
        log.releaseHeldLoads()
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(log.cancelled["/u/near.m4a"], 1, "Scrolling away must not cancel the remounted row's load")
    }

    func testAPosterScrolledFarPastStopsDownloadingAndAFailedOneIsNotDownloadedAgain() async throws {
        let passed = "/tmp/media/passed-clip.mp4", failed = "/tmp/media/failed-clip.mp4"
        let log = MediaLoadLog()
        log.heldPath = passed
        let transcript = MediaTranscript(
            log: log, top: [Self.videoReply("passed"), Self.videoReply("failed")], bottom: Self.fillers("after")
        )
        let started = [log.expect(passed), log.expect(failed)]
        let (window, scroll) = try await show(transcript)
        defer { window.isHidden = true; window.rootViewController = nil }
        await fulfillment(of: started, timeout: 5)
        await render(window)

        let finished = log.expectFinish(passed)
        scrollToBottom(scroll)
        await renderVisibleRows(window)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(log.cancelled[passed], 1, "A poster scrolled far past must stop downloading its clip")

        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        await renderVisibleRows(window)
        await renderVisibleRows(window)
        XCTAssertEqual(log.calls[failed], 1, "A clip whose poster failed is not downloaded again")
    }

    private static func videoReply(_ name: String) -> ChatMessage {
        ChatMessage(role: "assistant", content: "Clip: MEDIA:/tmp/media/\(name)-clip.mp4", timestamp: 1, messageId: "\(name)-video")
    }

    private static func fillers(_ name: String) -> [ChatMessage] {
        (0..<12).map { index in
            ChatMessage(
                role: "assistant",
                content: String(repeating: "More filler \(index) that wraps onto several lines.\n\n", count: 6),
                timestamp: 1,
                messageId: "\(name)-filler-\(index)"
            )
        }
    }

    private static func mediaMessages(_ name: String) -> [ChatMessage] {
        [
            ChatMessage(role: "user", content: "", timestamp: 1, messageId: "\(name)-user", attachments: [
                MessageAttachment(name: "\(name).png", path: "/u/\(name).png", mime: "image/png", isImage: true),
                MessageAttachment(name: "\(name).m4a", path: "/u/\(name).m4a", mime: "audio/mp4")
            ]),
            ChatMessage(role: "assistant", content: "Here: ![Shot](/tmp/media/\(name)-shot.png) MEDIA:https://cdn.example/media/\(name)-probe", timestamp: 1, messageId: "\(name)-reply")
        ]
    }

    private func show(_ transcript: MediaTranscript) async throws -> (UIWindow, UIScrollView) {
        let host = UIHostingController(rootView: MediaTranscriptView(transcript: transcript))
        let window = try showWindow(host, height: 844)
        await renderVisibleRows(window)
        let scroll = try XCTUnwrap(descendants(host.view, of: UIScrollView.self).first)
        return (window, scroll)
    }

    private func scrollToBottom(_ scroll: UIScrollView) {
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }
}

@MainActor
private final class MediaLoadLog {
    private(set) var calls: [String: Int] = [:]
    private(set) var cancelled: [String: Int] = [:]
    var heldPath: String?
    private var started: [String: XCTestExpectation] = [:]
    private var finished: [String: XCTestExpectation] = [:]
    private var held: [UUID: CheckedContinuation<Void, Never>] = [:]

    func expect(_ path: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "load \(path)")
        started[path] = expectation
        return expectation
    }

    func expectFinish(_ path: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "finish \(path)")
        finished[path] = expectation
        return expectation
    }

    func releaseHeldLoads() {
        let continuations = held.values
        held = [:]
        continuations.forEach { $0.resume() }
    }

    func load(_ path: String) async -> Data? {
        calls[path, default: 0] += 1
        started.removeValue(forKey: path)?.fulfill()
        if path == heldPath {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { held[id] = $0 }
            } onCancel: {
                Task { @MainActor in self.held.removeValue(forKey: id)?.resume() }
            }
            if Task.isCancelled { cancelled[path, default: 0] += 1 }
        }
        finished.removeValue(forKey: path)?.fulfill()
        return nil
    }
}

@MainActor @Observable
private final class MediaTranscript {
    let log: MediaLoadLog
    let top: [ChatMessage]
    let bottom: [ChatMessage]
    let namespace = "https://webui.example|visibility-\(UUID().uuidString)"
    var showsTop = true
    var audioLoadKey: Int? = 0

    init(log: MediaLoadLog, top: [ChatMessage], bottom: [ChatMessage]) {
        self.log = log
        self.top = top
        self.bottom = bottom
    }
}

private struct MediaTranscriptView: View {
    let transcript: MediaTranscript

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if transcript.showsTop {
                    ForEach(transcript.top) { bubble($0) }
                }
                ForEach(0..<12, id: \.self) { index in
                    bubble(ChatMessage(role: "assistant", content: String(repeating: "Filler \(index) that wraps onto several lines.\n\n", count: 6), timestamp: 1, messageId: "filler-\(index)"))
                }
                ForEach(transcript.bottom) { bubble($0) }
            }
            .padding(12)
        }
    }

    private func bubble(_ message: ChatMessage) -> MessageBubbleView {
        let log = transcript.log
        return MessageBubbleView(
            message: message,
            loadAttachmentImage: { await log.load($0) },
            attachmentAudio: AttachmentAudioSource(load: { await log.load($0) }, isHost: false, loadKey: transcript.audioLoadKey),
            loadTranscriptMediaImage: { await log.load($0.rawReference) },
            loadTranscriptMediaData: { await log.load($0.rawReference) },
            transcriptMediaCacheNamespace: transcript.namespace
        )
    }
}

@MainActor
private func render(_ window: UIWindow) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
    window.layoutIfNeeded()
    _ = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
}

extension ResponseSelectionTests {
    func testInlineMathBaselineAndSelectionLeaveAnImageGap() async throws {
        let result = try await InlineMathTextRequest(
            markdown: MarkdownMathFormatter.inlineMathImages(in: "A $M_S$ Z"),
            fontSize: 16, dark: false, scale: 3
        ).render()
        let controller = ResponseSelectionController()
        controller.loadViewIfNeeded()
        controller.host.rootView = AnyView(result.text.font(.system(size: 16))
            .responseSelectableText(result.selectableText)
            .responseSelectionDocument(controller.scope))
        let window = try showWindow(controller, height: 200)
        defer { window.isHidden = true }
        await render(window)
        controller.input.selectAll(nil)
        let range = try XCTUnwrap(controller.input.selectedTextRange)
        XCTAssertEqual(controller.input.text(in: range), "A  Z\n")
        let leaf = try XCTUnwrap(controller.input.leaves.allObjects.first)
        let glyphs = try XCTUnwrap(leaf.geometry).glyphs
        XCTAssertEqual(glyphs.map { NSMaxRange($0.range) }.max(), 4, "Images must not shift subsequent selectable character offsets")
        let a = try XCTUnwrap(glyphs.first { $0.range.location == 0 })
        let z = try XCTUnwrap(glyphs.first { $0.range.location == 3 })
        XCTAssertEqual(a.rect.minY, z.rect.minY, accuracy: 0.5, "Text on either side shares a baseline")
        XCTAssertGreaterThan(z.rect.minX - a.rect.maxX, 15, "Equation occupies a non-selectable inline gap")
    }
}

private struct LateGrowingResponse: View {
    let onTextTop: (CGFloat) -> Void
    @State private var grown = false

    var body: some View {
        Text("Reply").responseSelectableText("Reply")
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }, action: onTextTop)
            .frame(maxWidth: .infinity, minHeight: grown ? 300 : 100, alignment: .topLeading)
            .task { grown = true }
    }
}

extension ResponseSelectionTests {
    func testRowsAroundAResponseStayClearWhenItGrowsAfterFirstLayout() async throws {
        var headerBottom: CGFloat = 0
        var textTop: CGFloat = 0
        var footerTop: CGFloat = 0
        let controller = UIHostingController(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 40)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerBottom = $0 }
            ResponseTextSelection(identity: "response") {
                LateGrowingResponse { textTop = $0 }
            }
            Color.clear.frame(height: 20)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { footerTop = $0 }
            Spacer(minLength: 0)
        })
        let window = try showWindow(controller, height: 800)
        defer { window.isHidden = true }
        await render(window)
        await render(window)
        await render(window)

        XCTAssertEqual(footerTop - headerBottom, 300, accuracy: 0.5, "The rows around the response make room for its grown height")
        XCTAssertEqual(textTop, headerBottom, accuracy: 0.5, "The response starts below the header")
    }
}

@MainActor
private final class HostedReplyProbe {
    var builds = 0
    var colorScheme: ColorScheme?
    var workspaceRoot: String?
    var openURL: OpenURLAction?
    var glyphHeight: CGFloat { leaf?.geometry?.glyphs.first?.rect.height ?? 0 }
    weak var leaf: ResponseSelectionLeafView?

    func recordBuild() { builds += 1 }
}

private struct HostedReplyProbeView: View {
    let probe: HostedReplyProbe
    let workspaceRoot: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        probe.colorScheme = colorScheme
        probe.workspaceRoot = workspaceRoot
        probe.openURL = openURL
        return Text("Reply").responseSelectableText("Reply")
    }
}

@Observable
private final class HostedReplySurroundings {
    var unrelated = 0
    var workspaceRoot = "/first"
    var colorScheme = ColorScheme.light
    var dynamicTypeSize = DynamicTypeSize.large
    var linkHandler = "first"
    var opened: [String] = []
}

private struct HostedReplyParent: View {
    let surroundings: HostedReplySurroundings
    let probe: HostedReplyProbe

    var body: some View {
        let handler = surroundings.linkHandler
        let workspaceRoot = surroundings.workspaceRoot
        VStack {
            Text(verbatim: "\(surroundings.unrelated)")
            ResponseTextSelection(identity: "Reply", inputs: workspaceRoot) {
                let _ = probe.recordBuild()
                HostedReplyProbeView(probe: probe, workspaceRoot: workspaceRoot)
            }
        }
        .environment(\.colorScheme, surroundings.colorScheme)
        .environment(\.dynamicTypeSize, surroundings.dynamicTypeSize)
        .environment(\.openURL, OpenURLAction { [surroundings] _ in
            surroundings.opened.append(handler)
            return .handled
        })
    }
}

extension ResponseSelectionTests {
    private func showHostedReply() async throws -> (UIWindow, HostedReplySurroundings, HostedReplyProbe) {
        let surroundings = HostedReplySurroundings()
        let probe = HostedReplyProbe()
        let controller = UIHostingController(rootView: HostedReplyParent(surroundings: surroundings, probe: probe))
        let window = try showWindow(controller, height: 400)
        await render(window)
        await render(window)
        func leaf(in view: UIView) -> ResponseSelectionLeafView? {
            (view as? ResponseSelectionLeafView) ?? view.subviews.lazy.compactMap { leaf(in: $0) }.first
        }
        probe.leaf = try XCTUnwrap(leaf(in: controller.view))
        return (window, surroundings, probe)
    }

    func testSettledReplyRebuildsOnlyWhenItsInputsOrEnvironmentChange() async throws {
        let (window, surroundings, probe) = try await showHostedReply()
        defer { window.isHidden = true }
        let builds = probe.builds
        let height = probe.glyphHeight
        XCTAssertGreaterThan(height, 0)

        surroundings.unrelated += 1
        await render(window)
        XCTAssertEqual(probe.builds, builds, "An update the reply does not render from keeps its hosted content")

        surroundings.workspaceRoot = "/second"
        await render(window)
        XCTAssertEqual(probe.workspaceRoot, "/second", "The unchanged reply follows its new workspace")

        surroundings.colorScheme = .dark
        await render(window)
        XCTAssertEqual(probe.colorScheme, .dark, "The reply follows the new appearance")

        surroundings.dynamicTypeSize = .accessibility2
        await render(window)
        await render(window)
        XCTAssertGreaterThan(probe.glyphHeight, height * 1.5, "The reply's text follows the new text size")
    }

    func testSettledReplyLinksReachTheLatestHandler() async throws {
        let (window, surroundings, probe) = try await showHostedReply()
        defer { window.isHidden = true }

        surroundings.linkHandler = "second"
        await render(window)
        try XCTUnwrap(probe.openURL)(URL(string: "https://example.com")!)

        XCTAssertEqual(surroundings.opened, ["second"])
    }
}
