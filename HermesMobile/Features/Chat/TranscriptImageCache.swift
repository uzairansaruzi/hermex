import AVFoundation
import UIKit

actor TranscriptImageCache {
    static let shared = TranscriptImageCache()

    private let storage: NSCache<NSString, UIImage>
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let notificationCenter: NotificationCenter
    private let memoryWarningObserver: NSObjectProtocol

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

    func image(forKey key: String, load: @escaping () async -> Data?) async -> UIImage? {
        if let cached = storage.object(forKey: key as NSString) {
            return cached
        }
        if let task = inFlight[key] {
            return await task.value
        }

        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = await load() else { return nil }
            return Self.thumbnail(from: data)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil

        if let image {
            storage.setObject(image, forKey: key as NSString, cost: Self.decodedByteCount(of: image))
        }
        return image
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

/// A still frame for a transcript video's card, so the card shows the clip instead of a bare play icon.
enum TranscriptVideoPoster {
    /// How far into the clip the frame is taken; the very first frame of a generated clip is often black.
    static let frameTime = CMTime(value: 1, timescale: 2)
    static let maximumPixelSize = CGSize(width: 640, height: 640)

    /// The `TranscriptImageCache` key of a video's poster, kept apart from the key of the media itself.
    static func cacheKey(forMediaKey mediaKey: String) -> String {
        "poster|\(mediaKey)"
    }

    /// JPEG bytes of one frame of the clip, or nil when the bytes are not a video AVFoundation can read.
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
        // A clip shorter than `frameTime` still gets a poster from its first frame.
        for time in [frameTime, .zero] {
            if let frame = try? await generator.image(at: time) {
                return UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.8)
            }
        }
        return nil
    }
}
