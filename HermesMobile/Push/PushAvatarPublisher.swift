import Intents
import SwiftUI

@MainActor final class PushAvatarPublisher {
    static let shared = PushAvatarPublisher(directory: PushAvatarFile.directory()) { server in
        guard let generation = try? KeychainPushPairingStore()?.pairing(for: server)?.notificationGeneration else { return nil }
        return .init(server: server.absoluteString, generation: generation)
    }

    private struct Rendered {
        weak var photo: UIImage?
        let drawnRevision: Int?
    }

    private let inboxes = NSMapTable<NSURL, BotInbox>.strongToWeakObjects()
    private var rendered: [String: Rendered] = [:]
    private let directory: URL?
    private let pairing: @MainActor (URL) -> PushPreviewKeys.Pairing?
    private let forgetDonations: (String) -> Void

    init(directory: URL?, forgetDonations: @escaping (String) -> Void = { INInteraction.delete(with: $0) },
         pairing: @escaping @MainActor (URL) -> PushPreviewKeys.Pairing?) {
        self.directory = directory
        self.pairing = pairing
        self.forgetDonations = forgetDonations
    }

    func publish(_ inbox: BotInbox) {
        inboxes.setObject(inbox, forKey: inbox.server as NSURL)
        publish(inbox.profiles, server: inbox.server, photos: inbox.notificationPhotos)
    }

    func republish(server: URL) {
        guard let inbox = inboxes.object(forKey: server as NSURL), inbox.hasCurrentConnection else { return }
        publish(inbox)
    }

    func chatLoaded(_ profiles: [BotProfile], server: URL, connectionID: UUID) {
        guard let inbox = inboxes.object(forKey: server as NSURL), inbox.connection?.id == connectionID else { return }
        inbox.refreshChangedPhotos(from: profiles)
    }

    func publish(_ profiles: [BotProfile], server: URL, photos: [String: UIImage]) {
        guard let directory else { return }
        let scope = server.absoluteString
        let files = FileManager.default
        let existing = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        var keep: Set<String> = []
        if let pairing = pairing(server) {
            try? files.createDirectory(at: directory, withIntermediateDirectories: true)
            for profile in profiles {
                let name = PushAvatarFile.name(server: scope, profile: profile.id, generation: pairing.generation)
                let photo = profile.hasAvatar ? photos[profile.id] : nil
                if profile.isPhoto && photo == nil { continue }
                keep.insert(name)
                let unchanged = photo.map { rendered[name]?.photo === $0 }
                    ?? (profile.lookRevision != nil && rendered[name]?.drawnRevision == profile.lookRevision)
                if unchanged && existing.contains(name) { continue }
                guard let data = Self.render(profile, photo: photo),
                      (try? data.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
                rendered[name] = Rendered(photo: photo, drawnRevision: photo == nil ? profile.lookRevision : nil)
            }
        }
        let prefix = PushAvatarFile.prefix(server: scope)
        rendered = rendered.filter { !$0.key.hasPrefix(prefix) || keep.contains($0.key) }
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
        rendered = rendered.filter { !$0.key.hasPrefix(prefix) }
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
