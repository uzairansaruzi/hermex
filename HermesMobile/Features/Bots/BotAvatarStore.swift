import ImageIO
import UniformTypeIdentifiers
import UIKit

@MainActor final class BotAvatarStore {
    static let shared = BotAvatarStore()

    nonisolated static let maxPixelSize = 192
    nonisolated static let maxPayloadBytes = 3_000_000

    private struct Key: Hashable { let connectionID: UUID; let profile: String }
    private final class Entry {
        let revision: Int?
        var asset: Asset?
        init(revision: Int?, asset: Asset? = nil) {
            self.revision = revision
            self.asset = asset
        }
    }
    private var entries: [Key: Entry] = [:]

    init() {}

    func images(connectionID: UUID) -> [String: UIImage] {
        var result: [String: UIImage] = [:]
        for (key, entry) in entries where key.connectionID == connectionID { result[key.profile] = entry.asset?.image }
        return result
    }

    func images(connectionID: UUID, current profiles: [BotProfile]) -> [String: UIImage] {
        var result: [String: UIImage] = [:]
        for profile in profiles {
            guard let entry = entries[Key(connectionID: connectionID, profile: profile.id)],
                  entry.revision == profile.lookRevision else { continue }
            result[profile.id] = entry.asset?.image
        }
        return result
    }

    func removeAll(connectionID: UUID) {
        entries = entries.filter { $0.key.connectionID != connectionID }
    }

    func setImage(_ image: UIImage?, connectionID: UUID, profile: String, revision: Int?) {
        let key = Key(connectionID: connectionID, profile: profile)
        entries[key] = image.map { Entry(revision: revision, asset: .image($0)) }
    }

    @discardableResult
    func refresh(_ profiles: [BotProfile], connectionID: UUID, using transport: any BotTransport,
                 validateDispatch: (() throws -> Void)? = nil, onUpdate: () -> Void) async -> Bool {
        var roster: [Key: Entry] = [:]
        for profile in profiles where profile.hasAvatar {
            let key = Key(connectionID: connectionID, profile: profile.id)
            if let entry = entries[key], entry.revision == profile.lookRevision,
               entry.revision != nil || entry.asset == nil {
                roster[key] = entry
            } else {
                roster[key] = Entry(revision: profile.lookRevision)
            }
        }
        entries = roster
        onUpdate()
        var complete = true
        for profile in profiles where profile.hasAvatar {
            let key = Key(connectionID: connectionID, profile: profile.id)
            guard let entry = roster[key], entries[key] === entry, entry.asset == nil else { continue }
            let reply: BotJSON
            do {
                reply = try await transport.call(.profilesGetAsset(name: profile.id), validateDispatch: validateDispatch)
            } catch BotFailure.rejected(-32601) {
                break
            } catch {
                guard !Task.isCancelled else { return false }
                complete = false
                continue
            }
            guard !Task.isCancelled else { return false }
            let photo = profile.isPhoto
            let asset = await Task.detached(priority: .utility) { Self.asset(reply, photo: photo) }.value
            guard !Task.isCancelled else { return false }
            if entries[key] === entry, entry.asset == nil { entry.asset = asset }
            onUpdate()
        }
        return complete && roster.allSatisfy { key, requested in
            guard let current = entries[key] else { return false }
            return current === requested || (current.revision == requested.revision && current.asset != nil)
        }
    }

    nonisolated static func thumbnail(_ image: UIImage) -> UIImage? {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        guard longest > CGFloat(maxPixelSize) else { return image }
        let scale = CGFloat(maxPixelSize) / longest
        let size = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    enum Asset {
        case image(UIImage), faceCopy
        var image: UIImage? { if case .image(let image) = self { image } else { nil } }
    }

    nonisolated static func decode(_ reply: BotJSON, photo: Bool) -> UIImage? { asset(reply, photo: photo)?.image }

    nonisolated static func asset(_ reply: BotJSON, photo: Bool) -> Asset? {
        guard reply["found"].flag == true, let text = reply["data"].text, text.utf8.count <= maxPayloadBytes,
              text.hasPrefix("data:image/"), let comma = text.firstIndex(of: ","),
              text[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(text[text.index(after: comma)...])),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if !photo, isDesktopFaceCopy(source) { return .faceCopy }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return .image(thumbnail.width == thumbnail.height ? UIImage(cgImage: thumbnail) : roundedSquare(thumbnail))
    }

    private nonisolated static func roundedSquare(_ image: CGImage) -> UIImage {
        let side = CGFloat(min(image.width, image.height))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.24).addClip()
            UIImage(cgImage: image).draw(at: CGPoint(x: (side - CGFloat(image.width)) / 2, y: (side - CGFloat(image.height)) / 2))
        }
    }

    private nonisolated static func isDesktopFaceCopy(_ source: CGImageSource) -> Bool {
        guard CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return properties[kCGImagePropertyPixelWidth] as? Int == 160 && properties[kCGImagePropertyPixelHeight] as? Int == 160
    }
}
