import Intents
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var delivered: UNNotificationContent?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        lock.withLock {
            self.contentHandler = contentHandler
            delivered = request.content
        }
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            deliver(request.content)
            return
        }
        guard let opened = PushPreview.rewrite(content, candidates: PushPreviewKeys.stored()),
              let sender = PushSender(opened, avatars: PushAvatarFile.directory()) else {
            deliver(content)
            return
        }
        lock.withLock { delivered = content }
        guard let communication = content.mutableCopy() as? UNMutableNotificationContent else {
            deliver(content)
            return
        }
        let intent = sender.intent(for: communication)
        let interaction = sender.donation(intent)
        interaction.donate { [weak self] error in
            guard error == nil else {
                self?.deliver(content)
                return
            }
            if sender.shouldKeepDonation(pairings: PushPreviewKeys.stored()),
               let updated = try? communication.updating(from: intent),
               self?.deliver(updated) == true { return }
            INInteraction.delete(with: [interaction.identifier]) { [weak self] _ in self?.deliver(content) }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let delivered = lock.withLock({ delivered }) { deliver(delivered) }
    }

    @discardableResult
    private func deliver(_ content: UNNotificationContent) -> Bool {
        let handler = lock.withLock {
            defer { contentHandler = nil }
            return contentHandler
        }
        guard let handler else { return false }
        handler(content)
        return true
    }
}
