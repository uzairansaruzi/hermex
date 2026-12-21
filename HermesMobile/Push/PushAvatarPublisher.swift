import Intents
import SwiftUI

@MainActor final class PushAvatarPublisher {
    static let shared = PushAvatarPublisher(directory: PushAvatarFile.directory()) { server in
        (try? KeychainPushPairingStore()?.pairing(for: server)) != nil
    }

    private let publishedPhotos = NSMapTable<NSString, UIImage>.strongToWeakObjects()
    private let directory: URL?
    private let isPaired: @MainActor (URL) -> Bool
    private let forgetDonations: (String) -> Void

    init(directory: URL?, forgetDonations: @escaping (String) -> Void = { INInteraction.delete(with: $0) },
         isPaired: @escaping @MainActor (URL) -> Bool) {
        self.directory = directory
        self.isPaired = isPaired
        self.forgetDonations = forgetDonations
    }

    func publish(_ profiles: [BotProfile], server: URL, photos: [String: UIImage]) {
        guard let directory else { return }
        let scope = server.absoluteString
        let files = FileManager.default
        let existing = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        var keep: Set<String> = []
        if isPaired(server) {
            try? files.createDirectory(at: directory, withIntermediateDirectories: true)
            for profile in profiles {
                let name = PushAvatarFile.name(server: scope, profile: profile.id, revision: profile.lookRevision)
                let photo = photos[profile.id]
                let hasFile = existing.contains(name)
                if profile.isPhoto && photo == nil {
                    if hasFile { keep.insert(name) }
                    continue
                }
                let unchanged = photo.map { publishedPhotos.object(forKey: name as NSString) === $0 } ?? (profile.lookRevision != nil)
                if hasFile && unchanged {
                    keep.insert(name)
                    continue
                }
                guard let data = Self.render(profile, photo: photo),
                      (try? data.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
                if let photo { publishedPhotos.setObject(photo, forKey: name as NSString) }
                keep.insert(name)
            }
        }
        let prefix = PushAvatarFile.prefix(server: scope)
        for name in existing where name.hasPrefix(prefix) && !keep.contains(name) {
            try? files.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    func forget(server: URL, profile: String) {
        remove(prefix: PushAvatarFile.prefix(server: server.absoluteString, profile: profile))
    }

    func remove(server: URL) {
        remove(prefix: PushAvatarFile.prefix(server: server.absoluteString))
        forgetDonations(PushAvatarFile.serverKey(server.absoluteString))
    }

    private func remove(prefix: String) {
        guard let directory else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func render(_ profile: BotProfile, photo: UIImage?) -> Data? {
        let size: CGFloat = 60
        let renderer = ImageRenderer(content: Group {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                BotAvatarMarkView(name: profile.id, appearance: BotProfileAppearance(profile: profile), size: size * 0.72)
                    .frame(width: size, height: size)
                    .background(Color(white: 0.16))
            }
        }
        .environment(\.colorScheme, .dark))
        renderer.scale = 3
        return renderer.uiImage?.pngData()
    }
}
