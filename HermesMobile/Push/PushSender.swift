import CryptoKit
import Darwin
import Foundation
import Intents
import UserNotifications

enum PushAvatarFile {
    static func directory(bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: "HermesAppGroupIdentifier") as? String,
              !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("NotificationAvatars", isDirectory: true)
    }

    static func serverKey(_ server: String) -> String { digest(server) }

    static func prefix(server: String) -> String { "\(serverKey(server))-" }

    static func prefix(server: String, profile: String) -> String { "\(prefix(server: server))\(digest(profile))-" }

    static func name(server: String, profile: String, revision: Int?, hasAsset: Bool = false) -> String {
        "\(prefix(server: server, profile: profile))\(revision.map(String.init) ?? "u")\(hasAsset ? "-asset" : "").png"
    }

    static func find(server: String, profile: String, in directory: URL) -> URL? {
        let prefix = prefix(server: server, profile: profile)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.first { $0.hasPrefix(prefix) }.map { directory.appendingPathComponent($0) }
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

struct PushSender {
    private let pairing: PushPreviewKeys.Pairing
    private let avatarFile: FileHandle
    let image: Data
    let person: String
    let server: String

    init?(_ opened: OpenedPush, avatars directory: URL?) {
        guard opened.source == "bot", opened.preview.botName?.isEmpty == false, let directory else { return nil }
        let profile = opened.preview.profile.flatMap { $0.isEmpty ? nil : $0 } ?? "default"
        for pairing in opened.pairings {
            let server = pairing.server
            guard let url = PushAvatarFile.find(server: server, profile: profile, in: directory),
                  let file = try? FileHandle(forReadingFrom: url),
                  let image = try? file.readToEnd(), !image.isEmpty else { continue }
            self.pairing = pairing
            avatarFile = file
            self.image = image
            self.person = PushAvatarFile.prefix(server: server, profile: profile)
            self.server = PushAvatarFile.serverKey(server)
            return
        }
        return nil
    }

    func shouldKeepDonation(pairings: [PushPreviewKeys]) -> Bool {
        guard pairings.contains(where: { $0.pairing == pairing }) else { return false }
        var info = stat()
        return fstat(avatarFile.fileDescriptor, &info) == 0 && info.st_nlink > 0
    }

    func intent(for content: UNMutableNotificationContent) -> INSendMessageIntent {
        if !content.subtitle.isEmpty {
            content.body = content.body.isEmpty ? content.subtitle : "\(content.subtitle)\n\(content.body)"
            content.subtitle = ""
        }
        let conversation = content.threadIdentifier.isEmpty
            ? PushPayload(userInfo: content.userInfo).sessionID ?? person
            : content.threadIdentifier
        let handle = INPersonHandle(value: person, type: .unknown)
        let sender = INPerson(personHandle: handle, nameComponents: nil, displayName: content.title,
                              image: INImage(imageData: image), contactIdentifier: nil, customIdentifier: person)
        return INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
                                   speakableGroupName: nil, conversationIdentifier: conversation,
                                   serviceName: nil, sender: sender, attachments: nil)
    }

    func donation(_ intent: INSendMessageIntent) -> INInteraction {
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.groupIdentifier = server
        return interaction
    }
}
