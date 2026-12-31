import CryptoKit
import Foundation
import UserNotifications

struct HistoryReadStart: Equatable {
    let date: Date
    let instant: ContinuousClock.Instant

    static var now: Self { Self(date: Date(), instant: .now) }

    var clockWentBackSince: Bool {
        let elapsed = (ContinuousClock.now - instant) / .seconds(1)
        return Date().timeIntervalSince(date) < elapsed - 1
    }
}

struct PushReadMark: Equatable {
    let server: URL
    let profile: String
    let sessionID: String
    let through: HistoryReadStart
}

struct DeliveredPushAlert {
    let identifier: String
    let deliveredAt: Date
    let userInfo: [AnyHashable: Any]
}

struct PushAlertMatch {
    enum Evidence {
        case repliesRead(through: Date)
        case callsFinished(Set<String>, by: Date, stillOpen: Set<String>)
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
              let sealed = payload.sealed,
              let sealedProfile = PushPreview.open(sealed: sealed, keys: keys)?.profile else { return false }
        return (sealedProfile.isEmpty ? "default" : sealedProfile) == profile
    }

    private func isSettled(_ alert: DeliveredPushAlert, kind: String) -> Bool {
        switch evidence {
        case .repliesRead(let through):
            return kind == "reply" && alert.deliveredAt < through
        case .callsFinished(let calls, let finishedBy, let stillOpen):
            guard Self.requestKinds.contains(kind), !stillOpen.contains(kind), alert.deliveredAt < finishedBy,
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
    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool)
}

extension UNUserNotificationCenter: DeliveredPushAlertStore {
    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool) {
        getDeliveredNotifications { [weak self] notifications in
            for notification in notifications {
                let alert = DeliveredPushAlert(identifier: notification.request.identifier, deliveredAt: notification.date,
                                               userInfo: notification.request.content.userInfo)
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

    func clearReplies(_ mark: PushReadMark) {
        clear(server: mark.server, profile: mark.profile, sessionID: mark.sessionID, .repliesRead(through: mark.through.date), since: mark.through)
    }

    func clearRequests(server: URL, profile: String, sessionID: String, finished calls: Set<String>, by read: HistoryReadStart,
                       stillOpen: Set<String>) {
        guard !calls.isEmpty, !PushAlertMatch.requestKinds.isSubset(of: stillOpen) else { return }
        clear(server: server, profile: profile, sessionID: sessionID, .callsFinished(calls, by: read.date, stillOpen: stillOpen),
              since: read)
    }

    private func clear(server: URL, profile: String, sessionID: String, _ evidence: PushAlertMatch.Evidence,
                       since read: HistoryReadStart) {
        guard !read.clockWentBackSince, let pairing = pairing(server) else { return }
        let keys = PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
        let match = PushAlertMatch(keys: keys, profile: profile, sessionID: sessionID, evidence: evidence)
        store.removeDelivered(where: match.covers)
    }
}
