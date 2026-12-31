import SwiftUI
import UserNotifications

@MainActor enum PushNotificationRouter {
    static func link(
        userInfo: [AnyHashable: Any], pairings: [URL: PushPairing], servers: [ServerAccount], activeServer: URL? = nil,
        botConnectionID: @MainActor (URL) -> UUID? = BotDeepLinkRouter.savedConnectionID
    ) -> URL? {
        if let destination = webuiDestination(userInfo: userInfo, pairings: pairings, servers: servers,
                                              activeServer: activeServer) {
            return destination.url
        }
        if let moved = movedWebuiLink(userInfo: userInfo, pairings: pairings, servers: servers) {
            return moved
        }
        let payload = PushPayload(userInfo: userInfo)
        let kinds = Dictionary(servers.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        for server in self.servers(pairedWith: payload, in: pairings, activeServer: activeServer) {
            switch kinds[server.absoluteString] {
            case .hermes:
                if let destination = hermesDestination(userInfo: userInfo, server: server) {
                    return HermesDeepLink.sessionURL(for: destination)
                }
            case .webui:
                if let destination = botDestination(userInfo: userInfo, server: server, botConnectionID: botConnectionID) {
                    return HermesDeepLink.botURL(for: destination)
                }
            case nil:
                continue
            }
        }
        return nil
    }

    static func webuiDestination(
        userInfo: [AnyHashable: Any], pairings: [URL: PushPairing], servers: [ServerAccount], activeServer: URL? = nil
    ) -> WebuiPushDestination? {
        let payload = PushPayload(userInfo: userInfo)
        let webuiServers = Set(servers.filter { $0.kind == .webui }.map(\.id))
        guard payload.source == "webui",
              let id = payload.sessionID?.nonEmpty,
              let server = self.servers(pairedWith: payload, in: pairings, activeServer: activeServer)
                .first(where: { webuiServers.contains($0.absoluteString) })
        else { return nil }
        return WebuiPushDestination(server: server, sessionID: id, opensOnSource: true)
    }

    private static func movedWebuiLink(userInfo: [AnyHashable: Any], pairings: [URL: PushPairing],
                                       servers: [ServerAccount]) -> URL? {
        let payload = PushPayload(userInfo: userInfo)
        let holders = Set(servers.filter { $0.kind == .hermes && !$0.movedWebuiServers.isEmpty }.map(\.id))
        guard payload.source == "webui", let key = payload.sessionID?.nonEmpty else { return nil }
        let paired = self.servers(pairedWith: payload, in: pairings, activeServer: nil)
            .filter { holders.contains($0.absoluteString) }
        guard paired.count == 1, let server = paired.first else { return nil }
        return HermesDeepLink.sessionURL(for: HermesSessionDestination(server: server, profile: nil, key: key))
    }

    static func localAlertLink(userInfo: [AnyHashable: Any], servers: [ServerAccount]) -> URL? {
        let configured = servers.compactMap { URL(string: $0.id) }
        let removed = servers.flatMap(\.movedWebuiServers).compactMap { URL(string: $0.sourceServerID) }
            .filter { !configured.contains($0) }
        guard let link = ResponseCompletionNotificationRequest.destination(userInfo: userInfo, servers: configured + removed)
        else { return nil }
        guard let webui = WebuiPushDestination(url: link) else { return link }
        return WebuiPushDestination(server: webui.server, sessionID: webui.sessionID, opensOnSource: true).url
    }

    private static func hermesDestination(userInfo: [AnyHashable: Any], server: URL) -> HermesSessionDestination? {
        let payload = PushPayload(userInfo: userInfo)
        guard payload.source != "webui", let key = payload.sessionID?.nonEmpty else { return nil }
        return HermesSessionDestination(server: server, profile: payload.profile, key: key,
                                        opensParent: userInfo["is_subagent"] as? Bool == true)
    }

    private static func servers(pairedWith payload: PushPayload, in pairings: [URL: PushPairing],
                                activeServer: URL?) -> [URL] {
        guard let installHash = payload.installHash else { return [] }
        return pairings
            .filter { _, pairing in
                let keys = PushPreviewKeys(installKey: pairing.installKey, previewKey: pairing.previewKey)
                guard keys.installHash == installHash else { return false }
                guard payload.source != "webui", let sealed = payload.sealed else { return true }
                guard let preview = PushPreview.open(sealed: sealed, keys: keys) else { return false }
                return payload.profile == nil || payload.profile == preview.profile
            }
            .keys
            .sorted { ($0 == activeServer ? 0 : 1, $0.absoluteString) < ($1 == activeServer ? 0 : 1, $1.absoluteString) }
    }

    private static func botDestination(
        userInfo: [AnyHashable: Any],
        server: URL,
        botConnectionID: @MainActor (URL) -> UUID?
    ) -> BotDestination? {
        let payload = PushPayload(userInfo: userInfo)
        guard payload.source == "bot",
              let profile = payload.profile, !profile.isEmpty,
              let connectionID = botConnectionID(server)
        else { return nil }
        return BotDestination(server: server, connectionID: connectionID, profile: profile)
    }
}

struct WebuiPushDestination: Hashable {
    let server: URL
    let sessionID: String
    let opensOnSource: Bool

    static let onSourceQueryItem = "onSource"

    var url: URL? {
        HermesDeepLink.url("webui-push", [
            "server": server.absoluteString, "id": sessionID, Self.onSourceQueryItem: opensOnSource ? "1" : nil
        ])
    }

    init(server: URL, sessionID: String, opensOnSource: Bool = false) {
        self.server = server
        self.sessionID = sessionID
        self.opensOnSource = opensOnSource
    }

    init?(url: URL) {
        guard let items = HermesDeepLink.items(of: url, host: "webui-push"),
              let rawServer = items["server"],
              let server = try? AuthManager.normalizedServerURL(from: rawServer),
              let id = items["id"]?.nonEmpty else { return nil }
        self.init(server: server, sessionID: id,
                  opensOnSource: items[Self.onSourceQueryItem] == "1" || AgentRunTapTarget.activityID(from: url) != nil)
    }

    enum Route: Equatable {
        case ignore, waitForSignIn, open
        case switchServer(ServerAccount)
    }

    @MainActor func route(state: AuthManager.State, servers: [ServerAccount]) -> Route {
        guard let account = servers.first(where: { $0.id == server.absoluteString }) else { return .ignore }
        guard state.server == server else { return .switchServer(account) }
        if case .loggedIn = state { return .open }
        return .waitForSignIn
    }
}

@MainActor @Observable final class PushPresence {
    static let shared = PushPresence(appLock: .shared)

    private let appLock: AppLock

    init(appLock: AppLock) {
        self.appLock = appLock
    }

    struct Viewer: Hashable {
        let server: URL
        let sessionID: String
    }

    static let attentionKinds: Set<String> = ["approval", "clarify", "input", "turn_error"]

    private var entries: [(owner: UUID, viewer: Viewer?)] = []
    private var shown: (owner: UUID, viewer: Viewer?)? { appLock.isLocked ? nil : entries.last }
    var viewer: Viewer? { shown?.viewer }

    func isShowing(_ owner: UUID) -> Bool { shown?.owner == owner }

    func enter(_ viewer: Viewer?, owner: UUID) {
        if let index = entries.firstIndex(where: { $0.owner == owner }) { entries[index].viewer = viewer }
        else { entries.append((owner, viewer)) }
    }

    func leave(owner: UUID) { entries.removeAll { $0.owner == owner } }

    static func presentation(
        userInfo: [AnyHashable: Any], viewer: Viewer?, pairings: [URL: PushPairing]
    ) -> UNNotificationPresentationOptions {
        let payload = PushPayload(userInfo: userInfo)
        guard let hash = payload.installHash else { return [] }
        let servers = pairings.filter {
            PushPreviewKeys(installKey: $0.value.installKey, previewKey: $0.value.previewKey).installHash == hash
        }
        guard !servers.isEmpty else { return [] }
        if let viewer, viewer.sessionID == payload.sessionID,
           servers[viewer.server]?.effectivePreferences.presenceSuppression == true,
           !attentionKinds.contains(payload.kind ?? "") {
            return []
        }
        return [.banner, .list, .sound]
    }
}

extension View {
    func coversPushPresence() -> some View { modifier(PushPresenceCover()) }

    func pushPresence(_ viewer: PushPresence.Viewer?, read: PushReadMark?, showsNewestReply: Bool,
                      alertForShownReply: @escaping () async -> ShownReplyAlert?) -> some View {
        modifier(PushPresenceModifier(viewer: viewer, read: read, showsNewestReply: showsNewestReply,
                                      alertForShownReply: alertForShownReply))
    }
}

private struct PushPresenceCover: ViewModifier {
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { PushPresence.shared.enter(nil, owner: owner) }
            .onDisappear { PushPresence.shared.leave(owner: owner) }
    }
}

private struct PushPresenceModifier: ViewModifier {
    let viewer: PushPresence.Viewer?
    let read: PushReadMark?
    let showsNewestReply: Bool
    let alertForShownReply: () async -> ShownReplyAlert?
    @Environment(\.scenePhase) private var scenePhase
    @State private var owner = UUID()
    @State private var isVisible = false
    @State private var backgroundings = 0
    @State private var checkedBackgroundings = 0
    @State private var cover = ChatCover()

    private var isSeen: Bool { scenePhase == .active && PushPresence.shared.isShowing(owner) }
    private var seen: PushReadMark? { isSeen ? read : nil }
    private var returnToCheck: Int? { isSeen && showsNewestReply ? backgroundings : nil }

    func body(content: Content) -> some View {
        content
            .background { ChatCoverProbe(cover: cover).accessibilityHidden(true) }
            .onAppear {
                isVisible = true
                PushPresence.shared.enter(viewer, owner: owner)
            }
            .onDisappear {
                isVisible = false
                PushPresence.shared.leave(owner: owner)
            }
            .onChange(of: viewer) {
                if isVisible { PushPresence.shared.enter(viewer, owner: owner) }
            }
            .onChange(of: seen) {
                if let seen { DeliveredPushAlerts.shared.clearReplies(seen) }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background { backgroundings += 1 }
            }
            .task(id: returnToCheck) {
                guard let returnToCheck, returnToCheck != checkedBackgroundings, !cover.isCovered else { return }
                checkedBackgroundings = returnToCheck
                guard let alert = await alertForShownReply(), !Task.isCancelled, !cover.isCovered,
                      PushPresence.shared.isShowing(owner)
                else { return }
                DeliveredPushAlerts.shared.clear(alert)
            }
    }
}
