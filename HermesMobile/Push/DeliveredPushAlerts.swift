import CryptoKit
import Foundation
import UserNotifications

struct HistoryReadStart: Equatable {
    let date: Date
    let instant: ContinuousClock.Instant

    static var now: Self { Self(date: Date(), instant: .now) }

    func isAfter(_ delivery: Date) -> Bool {
        let elapsed = (ContinuousClock.now - instant) / .seconds(1)
        return delivery < min(date, Date().addingTimeInterval(-elapsed))
    }
}

struct PushReadMark: Equatable {
    let server: URL
    let profile: String
    let sessionID: String
    let through: HistoryReadStart
}

struct DeliveredPushAlert {
    struct ID: Equatable, Sendable {
        let identifier: String
        let deliveredAt: Date
        let eventID: String?
    }

    let identifier: String
    let deliveredAt: Date
    let userInfo: [AnyHashable: Any]

    var id: ID { ID(identifier: identifier, deliveredAt: deliveredAt, eventID: userInfo["event_id"] as? String) }
}

struct ShownReplyAlert {
    let server: URL
    let keys: PushPreviewKeys
    let alert: DeliveredPushAlert.ID
}

struct ShownReply: Equatable {
    let prompt: String
    let text: String

    func isPreviewed(by preview: PushPreview) -> Bool {
        guard let subtitle = preview.subtitle, let body = preview.body else { return false }
        return Self.isPreview(subtitle, clippedTo: 120, of: prompt) && Self.isPreview(body, clippedTo: 400, of: text)
    }

    private static func isPreview(_ preview: String, clippedTo limit: Int, of markdown: String) -> Bool {
        let isClipped = preview.unicodeScalars.count == limit && preview.hasSuffix("…")
        let words = String(markdown.unicodeScalars.prefix(8000))
            .replacing(/(?m)^[ \t]*(?:`{3,}|~{3,})[^`\n]*$/, with: "")
            .replacing(/!?\[([^\]]*)\]\((?:[^()]|\([^()]*\))*\)/) { $0.1 }
            .unicodeScalars.filter { !$0.properties.isWhitespace }
        var expected = (isClipped ? preview.dropLast() : preview[...]).unicodeScalars
            .filter { !$0.properties.isWhitespace }[...]
        guard !expected.isEmpty else { return false }
        for scalar in words {
            if scalar == expected.first {
                expected.removeFirst()
            } else if expected.isEmpty, isClipped {
                return true
            } else if !"*_~`#>+-".unicodeScalars.contains(scalar) {
                return false
            }
        }
        return expected.isEmpty
    }
}

struct PushAlertMatch {
    enum Evidence {
        case repliesRead(through: HistoryReadStart)
        case replyShown(ShownReply, unreadSince: HistoryReadStart?)
        case callsFinished(Set<String>, by: HistoryReadStart, stillOpen: Set<String>)
    }

    static let requestKinds: Set<String> = ["approval", "clarify"]

    let keys: PushPreviewKeys
    let profile: String
    let sessionID: String
    let evidence: Evidence

    func covers(_ alert: DeliveredPushAlert) -> Bool {
        let payload = PushPayload(userInfo: alert.userInfo)
        guard payload.sessionID == sessionID, payload.source != "webui", let kind = payload.kind,
              payload.installHash == keys.installHash, isSettled(alert, kind: kind),
              let sealed = payload.sealed, let preview = PushPreview.open(sealed: sealed, keys: keys),
              let sealedProfile = preview.profile else { return false }
        if case .replyShown(let reply, _) = evidence, !reply.isPreviewed(by: preview) { return false }
        return (sealedProfile.isEmpty ? "default" : sealedProfile) == profile
    }

    private func isSettled(_ alert: DeliveredPushAlert, kind: String) -> Bool {
        switch evidence {
        case .repliesRead(let through):
            return kind == "reply" && through.isAfter(alert.deliveredAt)
        case .replyShown(_, let read):
            return kind == "reply" && read?.isAfter(alert.deliveredAt) != true
        case .callsFinished(let calls, let finishedBy, let stillOpen):
            guard Self.requestKinds.contains(kind), !stillOpen.contains(kind), finishedBy.isAfter(alert.deliveredAt),
                  let eventID = alert.userInfo["event_id"] as? String else { return false }
            return calls.contains { eventID == keys.eventID(kind: kind, sessionID: sessionID, reference: $0) }
        }
    }
}

extension PushPreviewKeys {
    func eventID(kind: String, sessionID: String, reference: String) -> String {
        let key = SymmetricKey(data: SHA256.hash(data: Data("hermex-ids-v1:\(installKey)".utf8)))
        let code = HMAC<SHA256>.authenticationCode(for: Data("event:\(kind):\(sessionID):\(reference)".utf8), using: key)
        return code.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

protocol DeliveredPushAlertStore {
    func delivered(where matches: @escaping (DeliveredPushAlert) -> Bool) async -> [DeliveredPushAlert.ID]
    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool)
}

private extension DeliveredPushAlert {
    init(_ notification: UNNotification) {
        self.init(identifier: notification.request.identifier, deliveredAt: notification.date,
                  userInfo: notification.request.content.userInfo)
    }
}

extension UNUserNotificationCenter: DeliveredPushAlertStore {
    func delivered(where matches: @escaping (DeliveredPushAlert) -> Bool) async -> [DeliveredPushAlert.ID] {
        await withCheckedContinuation { continuation in
            getDeliveredNotifications { notifications in
                continuation.resume(returning: notifications.map(DeliveredPushAlert.init).filter(matches).map(\.id))
            }
        }
    }

    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool) {
        getDeliveredNotifications { [weak self] notifications in
            for alert in notifications.map(DeliveredPushAlert.init) {
                if isCovered(alert) { self?.removeDeliveredNotifications(withIdentifiers: [alert.identifier]) }
            }
        }
    }
}

@MainActor final class DeliveredPushAlerts {
    static let shared = DeliveredPushAlerts(store: UNUserNotificationCenter.current()) {
        PushRegistrar.shared?.pairing(for: $0)
    }

    private let store: any DeliveredPushAlertStore
    private let pairing: (URL) -> PushPairing?

    init(store: any DeliveredPushAlertStore, pairing: @escaping (URL) -> PushPairing?) {
        self.store = store
        self.pairing = pairing
    }

    func isPaired(with server: URL) -> Bool { pairing(server) != nil }

    func alert(for reply: ShownReply, server: URL, profile: String, sessionID: String,
               unreadSince read: HistoryReadStart?) async -> ShownReplyAlert? {
        guard let match = match(server: server, profile: profile, sessionID: sessionID,
                                evidence: { .replyShown(reply, unreadSince: read) }) else { return nil }
        let matches = await store.delivered(where: match.covers)
        guard let alert = matches.first, matches.count == 1 else { return nil }
        return ShownReplyAlert(server: server, keys: match.keys, alert: alert)
    }

    func clear(_ shown: ShownReplyAlert) {
        guard keys(for: shown.server) == shown.keys else { return }
        store.removeDelivered { $0.id == shown.alert }
    }

    func clearReplies(_ mark: PushReadMark) {
        clear(server: mark.server, profile: mark.profile, sessionID: mark.sessionID) { .repliesRead(through: mark.through) }
    }

    func clearRequests(server: URL, profile: String, sessionID: String, finished calls: @autoclosure () -> Set<String>,
                       by read: HistoryReadStart, stillOpen: Set<String>) {
        guard !PushAlertMatch.requestKinds.isSubset(of: stillOpen) else { return }
        clear(server: server, profile: profile, sessionID: sessionID) {
            .callsFinished(calls(), by: read, stillOpen: stillOpen)
        }
    }

    private func clear(server: URL, profile: String, sessionID: String, evidence: () -> PushAlertMatch.Evidence) {
        guard let match = match(server: server, profile: profile, sessionID: sessionID, evidence: evidence) else { return }
        store.removeDelivered(where: match.covers)
    }

    private func match(server: URL, profile: String, sessionID: String, evidence: () -> PushAlertMatch.Evidence) -> PushAlertMatch? {
        guard let keys = keys(for: server) else { return nil }
        return PushAlertMatch(keys: keys, profile: profile, sessionID: sessionID, evidence: evidence())
    }

    private func keys(for server: URL) -> PushPreviewKeys? {
        pairing(server).map { PushPreviewKeys(installKey: $0.installKey, previewKey: $0.previewKey) }
    }
}
