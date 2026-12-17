import SwiftUI
import XCTest
@testable import HermesMobile

@MainActor
final class ImageGalleryTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    func testTappingAReplyImageOpensTheRepliesImagesInOrderAtTheTappedOne() {
        let before = TranscriptMediaReference(rawReference: "/tmp/shots/before.png")
        let after = TranscriptMediaReference(rawReference: "/tmp/shots/after.png")
        let report = TranscriptMediaReference(rawReference: "/tmp/shots/report.pdf")
        let chart = TranscriptMediaReference(rawReference: "https://example.test/chart.jpg")

        let gallery = ImageLightboxGallery(
            tapped: after,
            in: [before, after, report, TranscriptMediaReference(rawReference: after.rawReference, altText: "again"), chart]
        )

        XCTAssertEqual(gallery.items.map(\.id), [before.id, after.id, chart.id])
        XCTAssertEqual(gallery.items.firstIndex { $0.id == gallery.startID }, 1)
    }

    func testOnlyTheSelectedPageAndItsNeighboursMayLoad() {
        let admitted = (0..<10).filter { ImageLightboxAdmission.admits(index: $0, selectedIndex: 4) }

        XCTAssertEqual(admitted, [3, 4, 5])
    }

    func testThePagerOpensAtTheTappedImage() async throws {
        let probe = PageProbe()
        let scrollView = try await hostPager(startingAt: 2, of: 4, probe: probe)

        XCTAssertEqual(scrollView.contentOffset.x, scrollView.bounds.width * 2, accuracy: 1)
    }

    func testResizingKeepsTheCurrentImageAfterPaging() async throws {
        let probe = PageProbe()
        let pager = try await hostPager(startingAt: 0, of: 4, probe: probe)
        try XCTUnwrap(probe.pages["page-0"]?.onStep)(1)
        await settle()
        XCTAssertEqual(pager.contentOffset.x, pager.bounds.width, accuracy: 1)

        let window = try XCTUnwrap(window)
        let phoneWidth = pager.bounds.width
        window.frame.size.width = phoneWidth * 2
        await settle()

        XCTAssertGreaterThan(pager.bounds.width, phoneWidth)
        XCTAssertEqual(pager.contentOffset.x, pager.bounds.width, accuracy: 1)
    }

    func testGalleryPagesKeepTheScreensSafeArea() async throws {
        let probe = PageProbe()
        _ = try await hostPager(startingAt: 0, of: 2, probe: probe)
        let screen = try XCTUnwrap(window?.rootViewController?.view.safeAreaInsets)
        let safeArea = try XCTUnwrap(probe.safeAreas["page-0"])

        XCTAssertGreaterThan(screen.top, 0)
        XCTAssertEqual(safeArea.top, screen.top, accuracy: 1)
        XCTAssertEqual(safeArea.bottom, screen.bottom, accuracy: 1)
        XCTAssertEqual(safeArea.trailing + safeArea.leading, screen.left + screen.right, accuracy: 1)
    }

    func testZoomingALoadedImageKeepsTheZoomAndStopsPaging() async throws {
        let session = SessionSummary(title: "Screenshots")
        let server = try XCTUnwrap(URL(string: "https://example.test"))
        let items = (0..<2).map {
            ChatAttachmentPreviewItem(
                message: MessageAttachment(name: "shot-\($0).png", isImage: true),
                localData: Self.photo
            )
        }
        let gallery = ImageLightboxGallery(tapped: items[0], siblings: items, isImage: \.inferredIsImage)
        var pages: [ChatAttachmentPreviewItem.ID: ImageLightboxPage] = [:]
        let pager = try await host(ImageLightboxPager(gallery: gallery) { item, page in
            let _ = (pages[item.id] = page)
            ChatAttachmentImageLightbox(session: session, server: server, item: item, page: page, onAPIError: { _ in })
        })

        let first = try XCTUnwrap(visibleZoomableImage())
        try await zoom(first, to: 2)
        XCTAssertEqual(try XCTUnwrap(visibleZoomableImage()).zoomScale, 2, accuracy: 0.01)
        XCTAssertFalse(pager.isScrollEnabled)

        try XCTUnwrap(pages[items[0].id]?.onStep)(1)
        await settle()
        try await zoom(XCTUnwrap(visibleZoomableImage()), to: 2)
        try XCTUnwrap(pages[items[1].id]?.onStep)(-1)
        await settle()
        XCTAssertEqual(try XCTUnwrap(visibleZoomableImage()).zoomScale, 2, accuracy: 0.01)
        XCTAssertFalse(pager.isScrollEnabled)

        try await zoom(first, to: 1)
        XCTAssertTrue(pager.isScrollEnabled)
    }

    func testResizingKeepsTheZoomedAreaInView() async throws {
        let photo = try XCTUnwrap(UIImage(data: Self.photo))
        let scroll = try await host(ZoomableImageView(
            image: photo, reduceMotion: true, onSingleTap: {}, onZoomChange: { _ in }, onDismiss: {}
        ))
        let image = try XCTUnwrap(scroll as? ZoomableScrollView)
        try await zoom(image, to: 2.5)
        image.contentOffset.x = image.contentSize.width * 0.68 - image.bounds.width / 2
        await settle()
        let focus = image.bounds.midX / image.contentSize.width

        let window = try XCTUnwrap(window)
        window.frame.size = CGSize(width: 780, height: 600)
        await settle()

        XCTAssertEqual(image.zoomScale, 2.5, accuracy: 0.01)
        XCTAssertEqual(image.bounds.midX / image.contentSize.width, focus, accuracy: 0.01)
    }

    func testAPageLeftWhileLoadingLoadsAgainWhenTheUserComesBack() async throws {
        let files = HeldFirstMedia(heldName: "shot-0.png", image: Self.photo)
        let server = try XCTUnwrap(URL(string: "https://example.test"))
        let references = (0..<3).map { TranscriptMediaReference(rawReference: "/tmp/shots/shot-\($0).png") }
        let probe = PageProbe()
        _ = try await host(ImageLightboxPager(gallery: ImageLightboxGallery(tapped: references[0], in: references)) { item, page in
            let _ = (probe.pages[item.id] = page)
            TranscriptMediaImageLightbox(server: server, files: files, item: item, page: page, onAPIError: { _ in })
        })
        await fulfillment(of: [files.firstDownloadHeld], timeout: 5)

        for (from, step) in [(0, 1), (1, 1), (2, -1), (1, -1)] {
            try XCTUnwrap(probe.pages[references[from].id]?.onStep)(step)
            await settle()
        }

        await fulfillment(of: [files.downloadedAgain], timeout: 5)
        await files.finishFirstDownload()
    }

    private struct Page: Identifiable {
        let id: String
    }

    private func hostPager(startingAt start: Int, of count: Int, probe: PageProbe) async throws -> UIScrollView {
        let pages = (0..<count).map { Page(id: "page-\($0)") }
        let gallery = ImageLightboxGallery(tapped: pages[start], siblings: pages, isImage: { _ in true })
        return try await host(ImageLightboxPager(gallery: gallery) { page, context in
            let _ = (probe.pages[page.id] = context)
            GeometryReader { proxy in
                let _ = (probe.safeAreas[page.id] = proxy.safeAreaInsets)
                Color.clear
            }
        })
    }

    private func host(_ root: some View) async throws -> UIScrollView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let controller = UIHostingController(rootView: root.transaction { $0.disablesAnimations = true })
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 64)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        await settle()

        return try XCTUnwrap(Self.scrollViews(in: window).first)
    }

    private func zoom(_ image: ZoomableScrollView, to scale: CGFloat) async throws {
        image.setZoomScale(scale, animated: false)
        image.delegate?.scrollViewDidEndZooming?(image, with: nil, atScale: scale)
        await settle()
    }

    private func visibleZoomableImage() -> ZoomableScrollView? {
        guard let window else { return nil }
        return Self.scrollViews(in: window)
            .compactMap { $0 as? ZoomableScrollView }
            .first { abs($0.convert($0.bounds, to: nil).minX) < 1 }
    }

    private func settle() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            window?.layoutIfNeeded()
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        let own = (view as? UIScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    private static let photo = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
    }
}

@MainActor
private final class PageProbe {
    var pages: [String: ImageLightboxPage] = [:]
    var safeAreas: [String: EdgeInsets] = [:]
}

private actor HeldFirstMedia: WorkspaceFileClient {
    nonisolated let scope = "held-first-media"
    nonisolated let opensTopLevelFolders = false
    nonisolated let firstDownloadHeld = XCTestExpectation(description: "the first download is held")
    nonisolated let downloadedAgain = XCTestExpectation(description: "the held image is fetched again")
    private let heldName: String
    private let image: Data
    private var heldDownloads = 0
    private var held: CheckedContinuation<Void, Never>?

    init(heldName: String, image: Data) {
        self.heldName = heldName
        self.image = image
    }

    func mediaData(path: String) async throws -> Data {
        guard path.hasSuffix(heldName) else { return image }
        heldDownloads += 1
        if heldDownloads == 1 {
            await withCheckedContinuation {
                held = $0
                firstDownloadHeld.fulfill()
            }
        } else if heldDownloads == 2 {
            downloadedAgain.fulfill()
        }
        return image
    }

    func finishFirstDownload() {
        held?.resume()
        held = nil
    }

    func directoryList(path: String) async throws -> DirectoryListResponse { throw URLError(.unsupportedURL) }
    func file(path: String) async throws -> FileResponse { throw URLError(.unsupportedURL) }
    func rawFileData(path: String) async throws -> Data { throw URLError(.unsupportedURL) }
    func rawFilePreviewData(path: String) async throws -> Data { throw URLError(.unsupportedURL) }
    func imagePreviewData(path: String) async throws -> Data { throw URLError(.unsupportedURL) }
    func mediaExportData(path: String) async throws -> Data { throw URLError(.unsupportedURL) }
}
