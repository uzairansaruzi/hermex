import AVFoundation
import UIKit

typealias TranscriptMediaImageLoader = (TranscriptMediaReference) async throws -> Data?

actor TranscriptImageCache {
    static let shared = TranscriptImageCache(retryDelays: TranscriptImageCache.defaultRetryDelays)

    static let defaultRetryDelays: [Duration] = [.milliseconds(500), .seconds(2), .seconds(5)]

    private let storage: NSCache<NSString, UIImage>
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let notificationCenter: NotificationCenter
    private let memoryWarningObserver: NSObjectProtocol
    private let retryDelays: [Duration]
    private let jitter: @Sendable (Duration) -> Duration

    init(
        notificationCenter: NotificationCenter = .default,
        storage: NSCache<NSString, UIImage> = NSCache(),
        retryDelays: [Duration] = [],
        jitter: @escaping @Sendable (Duration) -> Duration = TranscriptImageCache.jittered
    ) {
        self.retryDelays = retryDelays
        self.jitter = jitter
        storage.totalCostLimit = 48 * 1024 * 1024
        storage.countLimit = 150
        self.storage = storage
        nonisolated(unsafe) let observedStorage = storage
        self.notificationCenter = notificationCenter
        memoryWarningObserver = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            observedStorage.removeAllObjects()
        }
    }

    deinit {
        notificationCenter.removeObserver(memoryWarningObserver)
    }

    func image(
        forKey key: String,
        generation: Int? = nil,
        retries: Bool = true,
        load: @escaping () async throws -> Data?
    ) async -> UIImage? {
        if let cached = storage.object(forKey: key as NSString) {
            return cached
        }
        let flightKey = generation.map { "\(key)|generation:\($0)" } ?? key
        if let task = inFlight[flightKey] {
            return await task.value
        }

        let delays = retries ? retryDelays : []
        let jitter = jitter
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = await Self.load(load, retryDelays: delays, jitter: jitter) else { return nil }
            return Self.thumbnail(from: data)
        }
        inFlight[flightKey] = task
        let image = await task.value
        inFlight[flightKey] = nil

        if let image {
            storage.setObject(image, forKey: key as NSString, cost: Self.decodedByteCount(of: image))
        }
        return image
    }

    private nonisolated static func load(
        _ load: () async throws -> Data?,
        retryDelays: [Duration],
        jitter: (Duration) -> Duration
    ) async -> Data? {
        var delays = retryDelays[...]
        while true {
            do {
                return try await load()
            } catch {
                guard isTransientLoadFailure(error), let delay = delays.popFirst() else { return nil }
                do { try await Task.sleep(for: jitter(delay)) } catch { return nil }
            }
        }
    }

    nonisolated static func isTransientLoadFailure(_ error: Error) -> Bool {
        switch error {
        case is CancellationError:
            return false
        case APIError.http(let statusCode, _):
            return (500..<600).contains(statusCode)
        case APIError.network(let underlying):
            return isTransientLoadFailure(underlying)
        case let urlError as URLError:
            return ChatStreamCoordinator.isTransientReconnectFailure(urlError)
        case is BotFailure:
            return BotConnectionAdvice.isRetryable(error)
        default:
            return false
        }
    }

    nonisolated static func jittered(_ delay: Duration) -> Duration {
        delay * Double.random(in: 0.75...1.25)
    }

    nonisolated static func thumbnail(from data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let maxPixelSize = CGFloat(ImagePreviewDownsampler.attachmentMaxPixelSize)
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longEdge = max(pixelWidth, pixelHeight)
        guard longEdge > maxPixelSize else {
            return image.preparingForDisplay() ?? image
        }

        let factor = maxPixelSize / longEdge
        let size = CGSize(
            width: max(1, (pixelWidth * factor).rounded()),
            height: max(1, (pixelHeight * factor).rounded())
        )
        return image.preparingThumbnail(of: size)
    }

    private nonisolated static func decodedByteCount(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    }
}

enum TranscriptVideoPoster {
    static let frameTime = CMTime(value: 1, timescale: 2)
    static let maximumPixelSize = CGSize(
        width: ImagePreviewDownsampler.attachmentMaxPixelSize,
        height: ImagePreviewDownsampler.attachmentMaxPixelSize
    )
    static let maximumDownloadBytes = BotArtifactBuffer.maximumBytes

    static func cacheKey(forMediaKey mediaKey: String) -> String {
        "poster|\(mediaKey)"
    }

    static func posterData(fromVideoData data: Data, fileExtension: String) async -> Data? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcript-poster-\(UUID().uuidString).\(fileExtension)")
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: url) }
        return await posterData(fromVideoFileAt: url)
    }

    static func posterData(fromVideoFileAt url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumPixelSize
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if let frame = try? await generator.image(at: frameTime) {
            return UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.8)
        }
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        if let frame = try? await generator.image(at: .zero) {
            return UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.8)
        }
        return nil
    }
}
