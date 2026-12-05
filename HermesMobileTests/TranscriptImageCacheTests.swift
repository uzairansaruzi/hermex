import AVFoundation
import SwiftUI
import UIKit
import XCTest
@testable import HermesMobile

final class TranscriptImageCacheTests: XCTestCase {
    func testConcurrentRequestsForOneKeyCallTheLoaderOnce() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let recorder = LoadRecorder()
        let firstLoadStarted = expectation(description: "first load started")
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let data = Self.pngData(width: 64, height: 64)
        let load: () async -> Data? = {
            if await recorder.recordCall() == 1 {
                firstLoadStarted.fulfill()
                for await _ in gate {}
            }
            return data
        }

        let first = Task { await cache.image(forKey: "row", load: load) }
        await fulfillment(of: [firstLoadStarted])
        let second = Task { await cache.image(forKey: "row", load: load) }
        openGate.finish()
        let firstImage = await first.value
        let secondImage = await second.value

        let callCount = await recorder.callCount
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(firstImage?.cgImage?.width, 64)
        XCTAssertTrue(firstImage === secondImage, "both rows share the one decoded image")
    }

    func testMemoryWarningEmptiesTheCacheSoTheNextRequestLoadsAgain() async {
        let center = NotificationCenter()
        let cache = TranscriptImageCache(notificationCenter: center)
        let recorder = LoadRecorder()
        let data = Self.pngData(width: 64, height: 64)
        let load: () async -> Data? = {
            _ = await recorder.recordCall()
            return data
        }

        _ = await cache.image(forKey: "row", load: load)
        _ = await cache.image(forKey: "row", load: load)
        let callsBeforeWarning = await recorder.callCount
        XCTAssertEqual(callsBeforeWarning, 1, "a cached image is served without loading")

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let reloaded = await cache.image(forKey: "row", load: load)

        let callsAfterWarning = await recorder.callCount
        XCTAssertEqual(callsAfterWarning, 2)
        XCTAssertEqual(reloaded?.cgImage?.width, 64)
    }

    func testOversizedImageIsStoredAspectFitWithin512Pixels() async throws {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let data = Self.pngData(width: 2_048, height: 1_024)

        let image = await cache.image(forKey: "row") { data }
        let stored = try XCTUnwrap(image)

        let cgImage = try XCTUnwrap(stored.cgImage)
        XCTAssertEqual(cgImage.width, 512)
        XCTAssertEqual(cgImage.height, 256)
    }

    func testSmallImagesInUnusualFormatsStillShow() throws {
        let gray16 = try Self.encodedData(
            width: 64, height: 48, bitsPerComponent: 16,
            colorSpace: CGColorSpaceCreateDeviceGray(), type: "public.png"
        )
        let cmyk = try Self.encodedData(
            width: 64, height: 48, bitsPerComponent: 8,
            colorSpace: CGColorSpaceCreateDeviceCMYK(), type: "public.jpeg"
        )

        for (name, data) in [("16-bit gray PNG", gray16), ("CMYK JPEG", cmyk)] {
            let image = try XCTUnwrap(TranscriptImageCache.thumbnail(from: data), name)
            XCTAssertEqual(image.size.width * image.scale, 64, name)
            XCTAssertEqual(image.size.height * image.scale, 48, name)
        }
    }

    func testARunningLoadWhoseLastCallerWasCancelledIsCancelled() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let started = expectation(description: "load started")
        let wasCancelled = expectation(description: "the running load saw its cancellation")
        let (never, keepOpen) = AsyncStream<Void>.makeStream()
        let flungPast = Task {
            await cache.image(forKey: "flung-past") {
                started.fulfill()
                for await _ in never {}
                if Task.isCancelled { wasCancelled.fulfill() }
                return nil
            }
        }
        await fulfillment(of: [started])
        flungPast.cancel()
        await fulfillment(of: [wasCancelled])
        let image = await flungPast.value
        XCTAssertNil(image)
        keepOpen.finish()
    }

    func testAKeyAskedAgainAfterItsCancelledLoadStartsAFreshLoad() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let started = expectation(description: "first load started")
        let (never, keepOpen) = AsyncStream<Void>.makeStream()
        let first = Task {
            await cache.image(forKey: "poster") {
                started.fulfill()
                for await _ in never {}
                return nil
            }
        }
        await fulfillment(of: [started])
        first.cancel()
        _ = await first.value
        let again = await cache.image(forKey: "poster") { Self.pngData(width: 8, height: 8) }
        XCTAssertNotNil(again, "scrolling back loads the poster again")
        keepOpen.finish()
    }

    @MainActor
    func testALoadAnotherCallerStillWaitsForKeepsRunningWhenOneCallerIsCancelled() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let png = Self.pngData(width: 8, height: 8)
        let started = expectation(description: "load started")
        let (gate, open) = AsyncStream<Void>.makeStream()
        let onScreen = Task {
            await cache.image(forKey: "clip") {
                started.fulfill()
                for await _ in gate {}
                return Task.isCancelled ? nil : png
            }
        }
        await fulfillment(of: [started])
        let flungPast = Task { await cache.image(forKey: "clip") { nil } }
        await Task { await cache.image(forKey: "flung-past-joined") { nil } }.value
        flungPast.cancel()
        await Task { await cache.image(forKey: "flung-past-left") { nil } }.value
        open.finish()
        let image = await onScreen.value
        XCTAssertNotNil(image, "the copy still on screen keeps its load")
    }

    func testALoadThatDropsTheConnectionIsTriedAgainAfterEachRetryDelayBeforeGivingUp() async {
        let cache = Self.retryingCache()
        let recorder = LoadRecorder()
        let image = await cache.image(forKey: "dropped") {
            _ = await recorder.recordCall()
            throw APIError.network(underlying: URLError(.networkConnectionLost))
        }
        let calls = await recorder.callCount
        XCTAssertEqual(calls, 3)
        XCTAssertNil(image)
    }

    func testABusyServerThatAnswersOnARetryShowsThePicture() async {
        let cache = Self.retryingCache()
        let recorder = LoadRecorder()
        let data = Self.pngData(width: 8, height: 8)
        let image = await cache.image(forKey: "row") {
            if await recorder.recordCall() < 2 { throw APIError.http(statusCode: 503, body: nil) }
            return data
        }
        let calls = await recorder.callCount
        XCTAssertEqual(calls, 2)
        XCTAssertNotNil(image)
    }

    func testAFinalRefusalIsNotTriedAgain() async {
        let cache = Self.retryingCache()
        let recorder = LoadRecorder()
        let image = await cache.image(forKey: "gone") {
            _ = await recorder.recordCall()
            throw APIError.http(statusCode: 404, body: nil)
        }
        let calls = await recorder.callCount
        XCTAssertEqual(calls, 1)
        XCTAssertNil(image)
    }

    func testALoadThatReturnsNothingIsNotTriedAgain() async {
        let cache = Self.retryingCache()
        let recorder = LoadRecorder()
        let image = await cache.image(forKey: "empty") {
            _ = await recorder.recordCall()
            return nil
        }
        let calls = await recorder.callCount
        XCTAssertEqual(calls, 1)
        XCTAssertNil(image)
    }

    func testALoadWithoutRetriesAsksOnce() async {
        let cache = Self.retryingCache()
        let recorder = LoadRecorder()
        let image = await cache.image(forKey: "poster", retries: false) {
            _ = await recorder.recordCall()
            throw APIError.http(statusCode: 503, body: nil)
        }
        let calls = await recorder.callCount
        XCTAssertEqual(calls, 1)
        XCTAssertNil(image)
    }

    func testOnlyNetworkFailuresAndServerErrorsCountAsTransient() {
        XCTAssertTrue(TranscriptImageCache.isTransientLoadFailure(APIError.network(underlying: URLError(.networkConnectionLost))))
        XCTAssertTrue(TranscriptImageCache.isTransientLoadFailure(URLError(.timedOut)))
        XCTAssertTrue(TranscriptImageCache.isTransientLoadFailure(APIError.http(statusCode: 500, body: nil)))
        XCTAssertTrue(TranscriptImageCache.isTransientLoadFailure(APIError.http(statusCode: 503, body: nil)))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(APIError.unauthorized))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(APIError.http(statusCode: 401, body: nil)))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(APIError.http(statusCode: 403, body: nil)))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(APIError.http(statusCode: 404, body: nil)))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(URLError(.badURL)))
        XCTAssertFalse(TranscriptImageCache.isTransientLoadFailure(CancellationError()))
    }

    private static func retryingCache() -> TranscriptImageCache {
        TranscriptImageCache(
            notificationCenter: NotificationCenter(), retryDelays: [.milliseconds(1), .milliseconds(1)]
        )
    }

    func testANewGenerationDoesNotJoinAnEarlierGenerationsLoad() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let recorder = LoadRecorder()
        let staleLoadStarted = expectation(description: "stale load started")
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let data = Self.pngData(width: 64, height: 64)
        let staleLoad: () async -> Data? = {
            _ = await recorder.recordCall()
            staleLoadStarted.fulfill()
            for await _ in gate {}
            return nil
        }
        let freshLoad: () async -> Data? = {
            _ = await recorder.recordCall()
            return data
        }

        let stale = Task { await cache.image(forKey: "row", generation: nil, load: staleLoad) }
        await fulfillment(of: [staleLoadStarted])
        let fresh = await cache.image(forKey: "row", generation: 1, load: freshLoad)
        openGate.finish()
        let staleImage = await stale.value

        let callCount = await recorder.callCount
        XCTAssertEqual(callCount, 2, "the attached generation makes its own request")
        XCTAssertEqual(fresh?.cgImage?.width, 64)
        XCTAssertNil(staleImage)
    }

    func testOneGenerationStillSharesItsInFlightLoad() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let recorder = LoadRecorder()
        let firstLoadStarted = expectation(description: "first load started")
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let data = Self.pngData(width: 64, height: 64)
        let load: () async -> Data? = {
            if await recorder.recordCall() == 1 {
                firstLoadStarted.fulfill()
                for await _ in gate {}
            }
            return data
        }

        let first = Task { await cache.image(forKey: "row", generation: 2, load: load) }
        await fulfillment(of: [firstLoadStarted])
        let second = Task { await cache.image(forKey: "row", generation: 2, load: load) }
        openGate.finish()
        _ = await first.value
        _ = await second.value

        let callCount = await recorder.callCount
        XCTAssertEqual(callCount, 1)
    }

    func testBytesThatAreNotAnImageReturnNilAndAreNotCached() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let recorder = LoadRecorder()
        let load: () async -> Data? = {
            _ = await recorder.recordCall()
            return Data("not an image".utf8)
        }

        let first = await cache.image(forKey: "row", load: load)
        let second = await cache.image(forKey: "row", load: load)

        XCTAssertNil(first)
        XCTAssertNil(second)
        let callCount = await recorder.callCount
        XCTAssertEqual(callCount, 2, "a failed load is retried, not cached")
    }

    private static func pngData(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private static func encodedData(
        width: Int, height: Int, bitsPerComponent: Int, colorSpace: CGColorSpace, type: String
    ) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        let components = [CGFloat](repeating: 0.5, count: colorSpace.numberOfComponents) + [1]
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: components)))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private actor LoadRecorder {
    private(set) var callCount = 0

    func recordCall() -> Int {
        callCount += 1
        return callCount
    }
}

final class TranscriptVideoPosterTests: XCTestCase {
    func testPosterExtractsHalfSecondFrameRatherThanSnappingToBlackStartKeyframe() async throws {
        let video = try await Self.videoData(frames: 30) { index in
            index < 15 ? (0, 0, 0) : (255, 0, 0)
        }

        let poster = await TranscriptVideoPoster.posterData(fromVideoData: video, fileExtension: "mp4")

        let image = try XCTUnwrap(poster.flatMap(UIImage.init(data:)), "the card gets a frame of the clip")
        XCTAssertEqual(image.cgImage?.width, 128)
        XCTAssertEqual(image.cgImage?.height, 72)
        let (r, g, b) = try XCTUnwrap(Self.centerPixel(of: image))
        XCTAssertGreaterThan(r, 180, "the frame shows the 0.5 s red picture instead of the 0.0 s black keyframe")
        XCTAssertLessThan(g, 80)
        XCTAssertLessThan(b, 80)
    }

    func testClipShorterThanTheFrameTimeStillGetsAPoster() async throws {
        let video = try await Self.videoData(frames: 3) { _ in (0, 0, 255) }

        let poster = await TranscriptVideoPoster.posterData(fromVideoData: video, fileExtension: "mp4")

        let image = try XCTUnwrap(poster.flatMap(UIImage.init(data:)))
        let (r, g, b) = try XCTUnwrap(Self.centerPixel(of: image))
        XCTAssertLessThan(r, 80)
        XCTAssertLessThan(g, 80)
        XCTAssertGreaterThan(b, 180)
    }

    func testBytesThatAreNotAVideoGetNoPosterSoTheCardKeepsItsPlayIcon() async {
        let poster = await TranscriptVideoPoster.posterData(fromVideoData: Data("not a video".utf8), fileExtension: "mp4")

        XCTAssertNil(poster)
    }

    func testPosterAndMediaOfOneReferenceDoNotShareACacheEntry() async {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let mediaKey = "media|4|chat|clip.mp4"
        let photo = Self.solidImageData(width: 8, height: 8)
        let frame = Self.solidImageData(width: 16, height: 9)

        _ = await cache.image(forKey: mediaKey) { photo }
        let poster = await cache.image(forKey: TranscriptVideoPoster.cacheKey(forMediaKey: mediaKey)) { frame }

        XCTAssertEqual(poster?.cgImage?.width, 16)
    }

    @MainActor
    func testReplacingVideoAtSameSegmentSlotLoadsTheReplacementPoster() async throws {
        let namespace = "https://example.test|poster-reuse-\(UUID().uuidString)"
        let firstRef = TranscriptMediaReference(rawReference: "/tmp/clip-a-\(UUID().uuidString).mp4")
        let secondRef = TranscriptMediaReference(rawReference: "/tmp/clip-b-\(UUID().uuidString).mp4")
        let firstLoaded = expectation(description: "first poster loaded")
        let secondStarted = expectation(description: "second poster load started")
        let (secondGate, releaseSecond) = AsyncStream<Void>.makeStream()
        let firstPosterBytes = Self.solidImageData(width: 32, height: 18, color: UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        let secondPosterBytes = Self.solidImageData(width: 32, height: 18, color: UIColor(red: 0, green: 0, blue: 1, alpha: 1))
        let hostState = VideoPosterSlotState(reference: firstRef)
        let controller = UIHostingController(rootView: VideoPosterSlotHostView(
            state: hostState,
            cacheNamespace: namespace,
            loadMediaImage: { reference in
                if reference == firstRef {
                    firstLoaded.fulfill()
                    return firstPosterBytes
                }
                if reference == secondRef {
                    secondStarted.fulfill()
                    for await _ in secondGate {}
                    return secondPosterBytes
                }
                return nil
            }
        ))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            releaseSecond.finish()
            window.isHidden = true
            window.rootViewController = nil
        }

        _ = await Self.flushLayout(in: window)
        await fulfillment(of: [firstLoaded], timeout: 5)
        let firstPosterKey = TranscriptVideoPoster.cacheKey(
            forMediaKey: TranscriptMediaImageCacheKey(namespace: namespace, reference: firstRef).cacheKey
        )
        let cachedFirst = await TranscriptImageCache.shared.image(forKey: firstPosterKey) { nil }
        XCTAssertNotNil(cachedFirst)
        let firstSnapshot = await waitForSnapshot(in: window, description: "first poster rendered") {
            Self.containsPixel(in: $0) { r, g, b in r > 180 && g < 80 && b < 80 }
        }
        XCTAssertTrue(Self.containsPixel(in: firstSnapshot) { r, g, b in r > 180 && g < 80 && b < 80 })
        XCTAssertFalse(Self.containsPixel(in: firstSnapshot) { r, g, b in b > 180 && r < 80 && g < 80 })

        hostState.reference = secondRef
        _ = await Self.flushLayout(in: window)
        await fulfillment(of: [secondStarted], timeout: 5)
        let pendingSnapshot = await waitForSnapshot(in: window, description: "first poster cleared") {
            !Self.containsPixel(in: $0) { r, g, b in r > 180 && g < 80 && b < 80 }
        }
        XCTAssertFalse(Self.containsPixel(in: pendingSnapshot) { r, g, b in r > 180 && g < 80 && b < 80 })

        releaseSecond.finish()
        let secondPosterKey = TranscriptVideoPoster.cacheKey(
            forMediaKey: TranscriptMediaImageCacheKey(namespace: namespace, reference: secondRef).cacheKey
        )
        let cachedSecond = await TranscriptImageCache.shared.image(forKey: secondPosterKey) { nil }
        XCTAssertNotNil(cachedSecond)
        let secondSnapshot = await waitForSnapshot(in: window, description: "replacement poster rendered") {
            Self.containsPixel(in: $0) { r, g, b in b > 180 && r < 80 && g < 80 }
        }
        XCTAssertTrue(Self.containsPixel(in: secondSnapshot) { r, g, b in b > 180 && r < 80 && g < 80 })
        XCTAssertFalse(Self.containsPixel(in: secondSnapshot) { r, g, b in r > 180 && g < 80 && b < 80 })
    }

    func testResolvedRemoteVideoPosterScopesCacheToSessionNamespace() async throws {
        let cache = TranscriptImageCache(notificationCenter: NotificationCenter())
        let sharedURL = "https://cdn.example.test/media/\(UUID().uuidString)"
        let reference = TranscriptMediaReference(rawReference: sharedURL)
        let namespaceA = "https://server-a.test|session-1"
        let namespaceB = "https://server-b.test|session-2"
        let redVideo = try await Self.videoData(frames: 3) { _ in (255, 0, 0) }
        let blueVideo = try await Self.videoData(frames: 3) { _ in (0, 0, 255) }

        let posterA = await TranscriptMediaRemoteVideoPoster.loadPoster(
            from: redVideo,
            reference: reference,
            cacheNamespace: namespaceA,
            generation: nil,
            cache: cache
        )
        let posterB = await TranscriptMediaRemoteVideoPoster.loadPoster(
            from: blueVideo,
            reference: reference,
            cacheNamespace: namespaceB,
            generation: nil,
            cache: cache
        )

        let pixelA = try XCTUnwrap(posterA.flatMap(Self.centerPixel(of:)))
        let pixelB = try XCTUnwrap(posterB.flatMap(Self.centerPixel(of:)))
        XCTAssertGreaterThan(pixelA.0, 180)
        XCTAssertLessThan(pixelA.2, 80)
        XCTAssertLessThan(pixelB.0, 80)
        XCTAssertGreaterThan(pixelB.2, 180)
    }

    @MainActor
    private func waitForSnapshot(
        in window: UIWindow,
        description: String,
        until matches: @escaping @MainActor (UIImage) -> Bool
    ) async -> UIImage {
        var latest = Self.snapshot(of: window)
        if matches(latest) { return latest }
        let landed = expectation(description: description)
        @MainActor func check(_ remaining: Int) {
            latest = Self.snapshot(of: window)
            if matches(latest) || remaining == 0 {
                landed.fulfill()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                MainActor.assumeIsolated { check(remaining - 1) }
            }
        }
        check(250)
        await fulfillment(of: [landed], timeout: 10)
        return latest
    }

    @MainActor
    private static func snapshot(of window: UIWindow) -> UIImage {
        window.layoutIfNeeded()
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    @MainActor
    private static func flushLayout(in window: UIWindow) async -> UIImage {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        return snapshot(of: window)
    }

    static func videoData(frames: Int, rgbAtIndex: @escaping @Sendable (Int) -> (UInt8, UInt8, UInt8)) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("poster-test-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 128,
            AVVideoHeightKey: 72,
            AVVideoCompressionPropertiesKey: [
                AVVideoMaxKeyFrameIntervalKey: 60
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 128,
            kCVPixelBufferHeightKey as String: 72,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let feed = FrameFeed(frames: frames)
        let appended = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "poster-test-writer")) {
                while input.isReadyForMoreMediaData, let index = feed.nextIndex() {
                    let buffer = solidPixelBuffer(pool: adaptor.pixelBufferPool, rgb: rgbAtIndex(index))
                    let time = CMTime(value: CMTimeValue(index), timescale: 30)
                    feed.record(buffer.map { adaptor.append($0, withPresentationTime: time) } ?? false)
                }
                if feed.claimFinish() {
                    input.markAsFinished()
                    continuation.resume(returning: feed.allAppended)
                }
            }
        }
        XCTAssertTrue(appended, "every frame of the fixture clip was written")
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return try Data(contentsOf: url)
    }

    private static func solidPixelBuffer(pool: CVPixelBufferPool?, rgb: (UInt8, UInt8, UInt8)) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for row in 0..<CVPixelBufferGetHeight(buffer) {
            for column in 0..<CVPixelBufferGetWidth(buffer) {
                let pixel = base + row * bytesPerRow + column * 4
                pixel[0] = rgb.2
                pixel[1] = rgb.1
                pixel[2] = rgb.0
                pixel[3] = 255
            }
        }
        return buffer
    }

    private static func centerPixel(of image: UIImage) -> (Int, Int, Int)? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(
            cgImage,
            in: CGRect(x: -CGFloat(cgImage.width / 2), y: -CGFloat(cgImage.height / 2),
                       width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        )
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func containsPixel(
        in image: UIImage,
        matching predicate: (Int, Int, Int) -> Bool
    ) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            if predicate(Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])) {
                return true
            }
        }
        return false
    }

    private static func solidImageData(width: Int, height: Int, color: UIColor = .green) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}

private final class FrameFeed: @unchecked Sendable {
    private let lock = NSLock()
    private let frames: Int
    private var written = 0
    private var finished = false
    private var failed = false

    init(frames: Int) {
        self.frames = frames
    }

    var allAppended: Bool {
        lock.withLock { !failed }
    }

    func nextIndex() -> Int? {
        lock.withLock {
            guard written < frames else { return nil }
            written += 1
            return written - 1
        }
    }

    func record(_ appended: Bool) {
        lock.withLock { if !appended { failed = true } }
    }

    func claimFinish() -> Bool {
        lock.withLock {
            guard written == frames, !finished else { return false }
            finished = true
            return true
        }
    }
}

@MainActor @Observable
private final class VideoPosterSlotState {
    var reference: TranscriptMediaReference

    init(reference: TranscriptMediaReference) {
        self.reference = reference
    }
}

private struct VideoPosterSlotHostView: View {
    let state: VideoPosterSlotState
    let cacheNamespace: String
    let loadMediaImage: (TranscriptMediaReference) async -> Data?

    var body: some View {
        ScrollView {
            TranscriptMediaContentView(
                segments: [.media(state.reference)],
                cacheNamespace: cacheNamespace,
                loadMediaImage: loadMediaImage,
                loadMediaData: nil,
                onPreviewMedia: nil
            )
        }
    }
}
