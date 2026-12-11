import XCTest
@testable import HermesMobile

@MainActor final class HermesMediaFileTests: XCTestCase {
    func testAByteWindowServesTheRangeOrSkipsToItWhenTheHostSendsTheWholeFile() throws {
        let ranged = try HermesByteWindow(status: 206, contentRange: "bytes 100-199/36899035",
                                          contentLength: 100, requestedStart: 100)
        XCTAssertEqual(ranged.skip, 0)
        XCTAssertEqual(ranged.total, 36_899_035)
        XCTAssertTrue(ranged.isRanged)

        let whole = try HermesByteWindow(status: 200, contentRange: nil, contentLength: 36_899_035, requestedStart: 100)
        XCTAssertEqual(whole.skip, 100)
        XCTAssertEqual(whole.total, 36_899_035)
        XCTAssertFalse(whole.isRanged)

        XCTAssertThrowsError(try HermesByteWindow(status: 206, contentRange: "bytes 0-99/36899035",
                                                  contentLength: 100, requestedStart: 100))
        XCTAssertThrowsError(try HermesByteWindow(status: 200, contentRange: nil, contentLength: -1, requestedStart: 0))
    }

    func testClosingThePreviewCancelsAnExportStillDownloading() async throws {
        defer { HermesHostFixture.reset() }
        let parked = expectation(description: "download started")
        HermesHostFixture.onPark = { parked.fulfill() }
        let files = HermesWorkspaceFileClientTests.client { request in
            request.url?.path == "/api/fs/download" ? .park : nil
        }
        let viewModel = TranscriptMediaPreviewViewModel(server: files.context.server, files: files,
                                                        reference: .init(rawReference: "/tmp/hermes/clip.mp4"))
        await viewModel.load()

        let export = Task { try await viewModel.originalVideoFile() }
        await fulfillment(of: [parked])
        XCTAssertNotNil(viewModel.transferProgress)
        viewModel.cleanupTemporaryFiles()

        do {
            _ = try await export.value
            XCTFail("A closed preview must not finish its export")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertNil(viewModel.transferProgress)
    }
}
