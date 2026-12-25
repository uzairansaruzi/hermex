import AVFoundation
import ImageIO
import SwiftUI
import UIKit

typealias TranscriptMediaImageLoader = (TranscriptMediaReference) async throws -> Data?

actor TranscriptImageCache {
    static let shared = TranscriptImageCache(retryDelays: [.milliseconds(500), .seconds(2), .seconds(5)])
    static let webImages = TranscriptImageCache(decode: MarkdownWebImage.decoded)
    static let maximumBytes = 48 * 1024 * 1024

    private let storage: NSCache<NSString, UIImage>
    private let decode: @Sendable (Data) -> UIImage?
    private var inFlight: [String: Flight] = [:]
    private let notificationCenter: NotificationCenter
    private let memoryWarningObserver: NSObjectProtocol
    private let retryDelays: [Duration]

    init(
        notificationCenter: NotificationCenter = .default,
        storage: NSCache<NSString, UIImage> = NSCache(),
        retryDelays: [Duration] = [],
        decode: @escaping @Sendable (Data) -> UIImage? = TranscriptImageCache.thumbnail
    ) {
        self.retryDelays = retryDelays
        self.decode = decode
        storage.totalCostLimit = Self.maximumBytes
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
        let task: Task<UIImage?, Never>
        if let flight = inFlight[flightKey] {
            task = flight.task
        } else {
            let delays = retries ? retryDelays : []
            task = Task.detached(priority: .userInitiated) { [decode] () -> UIImage? in
                guard let data = await Self.load(load, retryDelays: delays), !Task.isCancelled else { return nil }
                return decode(data)
            }
            inFlight[flightKey] = Flight(task: task)
        }
        let waiter = UUID()
        inFlight[flightKey]?.waiters.insert(waiter)
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(flightKey, waiter: waiter, task: task) }
        }
        if inFlight[flightKey]?.task == task { inFlight[flightKey] = nil }

        if let image {
            storage.setObject(image, forKey: key as NSString, cost: Self.decodedByteCount(of: image))
        }
        return image
    }

    private func leave(_ flightKey: String, waiter: UUID, task: Task<UIImage?, Never>) {
        guard inFlight[flightKey]?.task == task else { return }
        inFlight[flightKey]?.waiters.remove(waiter)
        guard inFlight[flightKey]?.waiters.isEmpty == true else { return }
        inFlight[flightKey] = nil
        task.cancel()
    }

    private struct Flight {
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID> = []
    }

    private nonisolated static func load(
        _ load: () async throws -> Data?,
        retryDelays: [Duration]
    ) async -> Data? {
        var delays = retryDelays[...]
        while true {
            do {
                return try await load()
            } catch {
                guard isTransientLoadFailure(error), let delay = delays.popFirst() else { return nil }
                do { try await Task.sleep(for: delay * Double.random(in: 0.75...1.25)) } catch { return nil }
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

struct MarkdownWebImage: View {
    static let maxPixelWidth = ChatReadingWidth.maximum * 2
    static let maxPixelCount = CGFloat(TranscriptImageCache.maximumBytes / 4)

    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: image.size.width)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: url) {
            var loaded: UIImage?
            if let url { loaded = await Self.load(url) }
            if !Task.isCancelled { image = loaded }
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(memoryCapacity: 10 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024)
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["Accept": "image/*"]
        return URLSession(configuration: configuration)
    }()

    static func load(_ url: URL) async -> UIImage? {
        await TranscriptImageCache.webImages.image(forKey: url.absoluteString) {
            let (data, response) = try await session.data(from: url)
            guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else { return nil }
            return data
        }
    }

    nonisolated static func decoded(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let full = UIImage(data: data)?.size, full.width > 0, full.height > 0 else { return nil }
        let shrink = min(1, maxPixelWidth / full.width, (maxPixelCount / (full.width * full.height)).squareRoot())
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(full.width, full.height) * shrink).rounded(.up)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image, scale: CGFloat(image.width) / full.width, orientation: .up)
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
        let url = TemporaryFile.transcriptPoster.newURL(fileExtension: fileExtension)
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
