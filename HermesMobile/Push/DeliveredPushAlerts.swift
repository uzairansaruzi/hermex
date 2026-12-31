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
    let identifier: String
    let deliveredAt: Date
    let userInfo: [AnyHashable: Any]
}

struct PushAlertMatch {
    enum Evidence {
        case repliesRead(through: HistoryReadStart)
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
              let sealed = payload.sealed,
              let sealedProfile = PushPreview.open(sealed: sealed, keys: keys)?.profile else { return false }
        return (sealedProfile.isEmpty ? "default" : sealedProfile) == profile
    }

    private func isSettled(_ alert: DeliveredPushAlert, kind: String) -> Bool {
        switch evidence {
        case .repliesRead(let through):
            return kind == "reply" && through.isAfter(alert.deliveredAt)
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
    func holdsDelivered(where matches: @escaping (DeliveredPushAlert) -> Bool) async -> Bool
    func removeDelivered(where isCovered: @escaping (DeliveredPushAlert) -> Bool)
}

private extension DeliveredPushAlert {
    init(_ notification: UNNotification) {
        self.init(identifier: notification.request.identifier, deliveredAt: notification.date,
                  userInfo: notification.request.content.userInfo)
    }
}

extension UNUserNotificationCenter: DeliveredPushAlertStore {
    func holdsDelivered(where matches: @escaping (DeliveredPushAlert) -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            getDeliveredNotifications { notifications in
                continuation.resume(returning: notifications.contains { matches(DeliveredPushAlert($0)) })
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

    func holdsReply(server: URL, profile: String, sessionID: String, unreadSince read: HistoryReadStart?) async -> Bool {
        guard let match = match(server: server, profile: profile, sessionID: sessionID, evidence: { .repliesRead(through: .now) })
        else { return false }
        return await store.holdsDelivered { match.covers($0) && read?.isAfter($0.deliveredAt) != true }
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
        guard let pairing = pairing(server) else { return nil }
        let keys = PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
        return PushAlertMatch(keys: keys, profile: profile, sessionID: sessionID, evidence: evidence())
    }
}
