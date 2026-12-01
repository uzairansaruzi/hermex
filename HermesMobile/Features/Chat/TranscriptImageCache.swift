import AVFoundation
import UIKit

actor TranscriptImageCache {
    static let shared = TranscriptImageCache()

    private let storage: NSCache<NSString, UIImage>
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let notificationCenter: NotificationCenter
    private let memoryWarningObserver: NSObjectProtocol
    private var waiters: [String: (task: Task<UIImage?, Never>, ids: Set<UUID>)] = [:]

    init(
        notificationCenter: NotificationCenter = .default,
        storage: NSCache<NSString, UIImage> = NSCache()
    ) {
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

    func image(forKey key: String, generation: Int? = nil, load: @escaping () async -> Data?) async -> UIImage? {
        if let cached = storage.object(forKey: key as NSString) {
            return cached
        }
        let flightKey = generation.map { "\(key)|generation:\($0)" } ?? key
        if let task = inFlight[flightKey] {
            return await wait(for: task, flightKey: flightKey)
        }

        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = await load(), !Task.isCancelled else { return nil }
            return Self.thumbnail(from: data)
        }
        inFlight[flightKey] = task
        let image = await wait(for: task, flightKey: flightKey)
        if inFlight[flightKey] == task { inFlight[flightKey] = nil }

        if let image {
            storage.setObject(image, forKey: key as NSString, cost: Self.decodedByteCount(of: image))
        }
        return image
    }

    private func wait(for task: Task<UIImage?, Never>, flightKey: String) async -> UIImage? {
        let waiter = UUID()
        if waiters[flightKey]?.task != task { waiters[flightKey] = (task, []) }
        waiters[flightKey]?.ids.insert(waiter)
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(flightKey, waiter: waiter, task: task) }
        }
        if waiters[flightKey]?.task == task {
            waiters[flightKey]?.ids.remove(waiter)
            if waiters[flightKey]?.ids.isEmpty == true { waiters[flightKey] = nil }
        }
        return image
    }

    private func leave(_ flightKey: String, waiter: UUID, task: Task<UIImage?, Never>) {
        guard waiters[flightKey]?.task == task else { return }
        waiters[flightKey]?.ids.remove(waiter)
        guard waiters[flightKey]?.ids.isEmpty == true else { return }
        waiters[flightKey] = nil
        if inFlight[flightKey] == task { inFlight[flightKey] = nil }
        task.cancel()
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
