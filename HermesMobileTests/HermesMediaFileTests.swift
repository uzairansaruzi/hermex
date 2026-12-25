import XCTest
@testable import HermesMobile

@MainActor final class HermesMediaFileTests: XCTestCase {
    override func tearDown() {
        HermesHostFixture.reset()
        super.tearDown()
    }

    func testTheLaunchSweepRemovesOnlyHermexsOwnLeftovers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let leftovers = ["quick-look-A/clip.mp4", "session-exports/A/chat.json", "transcript-media-A.mp4", "listen-A.wav",
                         "\(UUID().uuidString)/clip.mp4"]
        let kept = ["voice-note-A.m4a", "hermex-composer-stt-A.wav", "\(UUID().uuidString).m4a", "system/unknown.bin"]
        for path in leftovers + kept {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }

        TemporaryFile.sweepLeftovers(in: directory)

        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       Set(kept.map { $0.split(separator: "/").first.map(String.init) ?? $0 }))
    }

    func testAContentRangeMustStartAtTheOffsetAndCoverTheRequest() throws {
        XCTAssertEqual(try HermesByteRange.total(of: "bytes 100-199/36899035", start: 100, length: 100), 36_899_035)
        XCTAssertEqual(try HermesByteRange.total(of: "bytes 36000000-36899034/36899035", start: 36_000_000, length: nil),
                       36_899_035)
        XCTAssertEqual(try HermesByteRange.total(of: "bytes 0-0/1", start: 0, length: 2), 1)

        XCTAssertThrowsError(try HermesByteRange.total(of: "bytes 0-99/36899035", start: 100, length: 100))
        XCTAssertThrowsError(try HermesByteRange.total(of: "bytes 100-149/36899035", start: 100, length: 100))
        XCTAssertThrowsError(try HermesByteRange.total(of: "bytes 100-36899000/36899035", start: 100, length: nil))
        XCTAssertThrowsError(try HermesByteRange.total(of: nil, start: 0, length: 2))
    }

    func testADownloadCancelledBeforeItStartsStillEnds() async throws {
        let session = URLSession(configuration: HermesHostFixture.configuration { _ in .park })
        let download = Task {
            try await HermesFileDownload.file(session: session, request: URLRequest(url: Self.record.address), name: "clip.mp4") { _ in }
        }
        download.cancel()
        do {
            _ = try await download.value
            XCTFail("A cancelled download must not finish")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testClosingThePreviewCancelsTheDownloadOfAVideoTheHostCannotRange() async throws {
        let parked = expectation(description: "download started")
        HermesHostFixture.onPark = { parked.fulfill() }
        let viewModel = Self.viewModel { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            return request.value(forHTTPHeaderField: "Range") == nil ? .park : .body(200, Data("whole".utf8))
        }

        let loading = Task { await viewModel.load() }
        await fulfillment(of: [parked])
        XCTAssertTrue(viewModel.isTransferring)
        viewModel.cleanupTemporaryFiles()
        await loading.value

        XCTAssertFalse(viewModel.isTransferring)
        XCTAssertNil(viewModel.videoAsset)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testPlaybackFailureKeepsTheFallbackFileForExportUnderItsAttachmentName() async throws {
        let viewModel = Self.viewModel(name: "clip.mp4") { request in
            request.url?.path == "/api/fs/download" ? .body(200, Data("whole".utf8)) : nil
        }
        await viewModel.load()
        let played = try XCTUnwrap(viewModel.videoAsset?.url)
        XCTAssertTrue(played.isFileURL)
        XCTAssertEqual(try Data(contentsOf: played), Data("whole".utf8))

        viewModel.playbackFailed(URLError(.cannotDecodeContentData))

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.canExportMedia)
        let exported = try await viewModel.originalVideo().url
        XCTAssertEqual(exported, played)
        XCTAssertEqual(exported.lastPathComponent, "clip.mp4")
        viewModel.cleanupTemporaryFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: played.path))
    }

    func testAnExportedOriginalIsDeletedOnceReleasedEvenIfACopyOfTheDocumentLives() async throws {
        var file: QuickLookTemporaryFile? = try await .write(data: Data("clip".utf8), name: "clip.mp4")
        let url = try XCTUnwrap(file?.url)
        let document = ExportedFileDocument(file: try XCTUnwrap(file))
        let presenterCopy = document
        file = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        document.releaseFile()

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        withExtendedLifetime(presenterCopy) {}
    }

    private static func viewModel(name: String? = nil,
                                  _ script: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> TranscriptMediaPreviewViewModel {
        let http = HermesConnection(connection: record, configuration: HermesHostFixture.configuration(script))
        let path = "/tmp/hermes/recording.mp4"
        return TranscriptMediaPreviewViewModel(server: record.address, files: nil, openMedia: { path in
            let request = try HermesREST.downloadArtifact(path: path, profile: "research", sessionID: "20261211_101500_abc123")
                .request(base: record.address)
            return HermesMediaFile(request: request, fileExtension: "mp4", http: http) {}
        }, reference: .init(rawReference: path), name: name)
    }

    private static let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                              username: "user", password: "secret")
}
