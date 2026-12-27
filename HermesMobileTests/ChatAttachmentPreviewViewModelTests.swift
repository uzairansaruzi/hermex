import XCTest
import UIKit
@testable import HermesMobile

@MainActor
final class ChatAttachmentPreviewViewModelTests: APIClientTestCase {
    func testPDFAttachmentOpensInQuickLook() async throws {
        let pdf = Data("%PDF-fixture".utf8)
        var requestedPaths: [String] = []
        let client = makeClient { request in
            requestedPaths.append(request.url?.path ?? "nil")
            return (try Self.response(for: request), pdf)
        }
        let viewModel = try makeViewModel(name: "report.pdf", size: pdf.count, client: client)

        await viewModel.load()

        guard case let .quickLook(file) = viewModel.preview else {
            return XCTFail("A PDF attachment opens in Quick Look, got \(String(describing: viewModel.preview))")
        }
        XCTAssertEqual(file.url.lastPathComponent, "report.pdf")
        XCTAssertEqual(try Data(contentsOf: file.url), pdf)
        XCTAssertEqual(requestedPaths, ["/api/file/raw"])
    }

    func testAudioAttachmentKeepsTheInlinePlayer() async throws {
        let audio = Data("m4a-fixture".utf8)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/file/raw")
            return (try Self.response(for: request), audio)
        }
        let viewModel = try makeViewModel(name: "memo.m4a", client: client)

        await viewModel.load()

        guard case let .audio(data) = viewModel.preview else {
            return XCTFail("An m4a attachment keeps the inline player, got \(String(describing: viewModel.preview))")
        }
        XCTAssertEqual(data, audio)
    }

    func testTransportStreamDecodedAsTextByTheServerShowsNoPreview() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/file")
            return apiTestJSONResponse(#"{"content": "G@\u0011\u0010\u0000B\ufffd%"}"#, for: request)
        }
        let viewModel = try makeViewModel(name: "clip.ts", client: client)

        await viewModel.load()

        guard case .unavailable = viewModel.preview else {
            return XCTFail("A binary .ts shows No Preview, got \(String(describing: viewModel.preview))")
        }
    }

    func testZipAttachmentStaysUnavailableWithoutARequest() async throws {
        let client = makeClient { request in
            XCTFail("A zip must not download: \(request.url?.path ?? "")")
            return apiTestJSONResponse("{}", for: request, status: 500)
        }
        let viewModel = try makeViewModel(name: "build.zip", client: client)

        await viewModel.load()

        guard case .unavailable = viewModel.preview else {
            return XCTFail("A zip keeps No Preview, got \(String(describing: viewModel.preview))")
        }
    }

    func testAttachmentOverTheCapSkipsTheDownload() async throws {
        let client = makeClient { request in
            XCTFail("A known size over the cap must not download: \(request.url?.path ?? "")")
            return apiTestJSONResponse("{}", for: request, status: 500)
        }
        let viewModel = try makeViewModel(name: "deck.pptx", size: BotArtifactBuffer.maximumBytes + 1, client: client)

        await viewModel.load()

        guard case .unavailable = viewModel.preview else {
            return XCTFail("Expected the too-large state, got \(String(describing: viewModel.preview))")
        }
    }

    func testStagedFileWithoutAServerPathPreviewsItsDraftCopy() async throws {
        let copies = BotAttachmentCopies()
        let notes = Data("first line\nsecond line\n".utf8)
        let draftFileName = await copies.save(data: notes, suggestedFilename: "notes.txt")
        let client = makeClient { request in
            XCTFail("A staged file must preview without a request: \(request.url?.path ?? "")")
            return apiTestJSONResponse("{}", for: request, status: 500)
        }
        let viewModel = try ChatAttachmentPreviewViewModel(
            session: makeFilePreviewSession(),
            server: XCTUnwrap(URL(string: "https://example.test")),
            item: ChatAttachmentPreviewItem(pending: PendingAttachment(
                name: "notes.txt", path: "", mime: "text/plain", size: notes.count, isImage: false,
                draftFileName: draftFileName
            )),
            apiClient: client,
            draftAttachmentStore: copies
        )

        await viewModel.load()

        guard case let .text(file) = viewModel.preview else {
            return XCTFail("A staged text file shows its draft copy, got \(String(describing: viewModel.preview))")
        }
        XCTAssertEqual(file.content, "first line\nsecond line\n")
    }

    func testStagedPhotoPreviewsTheSavedImageInsteadOfItsThumbnail() async throws {
        let copies = BotAttachmentCopies()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let original = CGSize(width: 3_072, height: 256)
        let small = CGSize(width: 96, height: 8)
        let image = UIGraphicsImageRenderer(size: original, format: format).pngData { _ in }
        let thumbnail = UIGraphicsImageRenderer(size: small, format: format).pngData { _ in }
        let copy = await copies.save(data: image, suggestedFilename: "coast.png")
        let model = try ChatAttachmentPreviewViewModel(
            session: makeFilePreviewSession(),
            server: XCTUnwrap(URL(string: "https://example.test")),
            item: ChatAttachmentPreviewItem(pending: PendingAttachment(
                name: "coast.png", path: "", mime: "image/png", size: image.count, isImage: true,
                thumbnailData: thumbnail, draftFileName: copy
            )),
            draftAttachmentStore: copies
        )

        await model.load()

        guard case let .image(file) = model.preview else { return XCTFail("Expected an image preview") }
        XCTAssertEqual(file.originalByteCount, image.count)
        let width = try XCTUnwrap(model.previewImage).size.width
        XCTAssertGreaterThan(width, small.width)
        XCTAssertLessThan(width, original.width)
    }

    private func makeViewModel(name: String, size: Int? = nil, client: APIClient) throws -> ChatAttachmentPreviewViewModel {
        try ChatAttachmentPreviewViewModel(
            session: makeFilePreviewSession(),
            server: XCTUnwrap(URL(string: "https://example.test")),
            item: ChatAttachmentPreviewItem(
                message: MessageAttachment(name: name, path: "/tmp/workspace/\(name)", size: size, isImage: false),
                localData: nil
            ),
            apiClient: client
        )
    }

    private static func response(for request: URLRequest) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: [:]))
    }
}
