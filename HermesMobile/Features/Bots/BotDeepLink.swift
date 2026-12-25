import Foundation

struct BotChatMatch: Hashable {
    let conversationID: String
    let excerpt: SessionSearchExcerpt
}

struct BotDestination: Equatable, Hashable {
    let server: URL
    let connectionID: UUID
    let profile: String
    var conversation: String?
    var opensScreen = false
    var searchMatch: BotChatMatch?
}

extension HermesDeepLink {
    private static let connectionQueryItem = "connection"
    private static let conversationQueryItem = "conversation"
    private static let screenQueryItem = "screen"

    static func botURL(for destination: BotDestination) -> URL? {
        let profile = destination.profile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.isEmpty else { return nil }

        return url(botHost, [
            serverQueryItem: destination.server.absoluteString,
            connectionQueryItem: destination.connectionID.uuidString,
            profileQueryItem: profile,
            conversationQueryItem: trimmed(destination.conversation),
            screenQueryItem: destination.opensScreen ? "1" : nil
        ])
    }

    static func botDestination(from url: URL) -> BotDestination? {
        guard let items = items(of: url, host: botHost),
              let rawServer = trimmed(items[serverQueryItem]),
              let server = linkServer(rawServer),
              let connectionID = trimmed(items[connectionQueryItem]).flatMap(UUID.init(uuidString:)),
              let profile = trimmed(items[profileQueryItem])
        else {
            return nil
        }

        return BotDestination(
            server: server,
            connectionID: connectionID,
            profile: profile,
            conversation: trimmed(items[conversationQueryItem]),
            opensScreen: trimmed(items[screenQueryItem]) == "1"
        )
    }

    static func linkServer(_ raw: String) -> URL? {
        guard let address = try? BotConnection.address(raw) else { return nil }
        return address.path.isEmpty ? try? AuthManager.normalizedServerURL(from: raw) : address
    }

    private static func trimmed(_ rawValue: String?) -> String? {
        let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
}

enum BotDeepLinkOutcome: Equatable {
    case ignore
    case waitForSignIn(BotDestination)
    case switchServer(ServerAccount, BotDestination)
    case open(BotDestination)
}

@MainActor enum BotDeepLinkRouter {
    static func resolve(
        _ destination: BotDestination,
        state: AuthManager.State,
        servers: [ServerAccount],
        isBotModeEnabled: Bool,
        botConnectionID: @MainActor (URL) -> UUID? = savedConnectionID
    ) -> BotDeepLinkOutcome {
        guard let account = servers.first(where: { $0.id == destination.server.absoluteString }) else {
            return .ignore
        }
        guard isBotModeEnabled || account.kind == .hermes else { return .ignore }
        guard botConnectionID(destination.server) == destination.connectionID else { return .ignore }

        switch state {
        case .loggedIn(let active) where active == destination.server:
            return .open(destination)
        case .loggedIn:
            return .switchServer(account, destination)
        case .loggedOut, .unconfigured:
            return .waitForSignIn(destination)
        }
    }

    static func savedConnectionID(for server: URL) -> UUID? {
        (try? BotConnectionStore().load(server: server))?.id
    }

    static func inboxCanAnswer(link: BotInbox.Link, hasConnection: Bool, hasSettled: Bool) -> Bool {
        link == .live || (hasSettled && !hasConnection)
    }

    static func profile(
        for destination: BotDestination,
        connection: BotConnection?,
        profiles: [BotProfile]
    ) -> BotProfile? {
        guard let connection, connection.id == destination.connectionID else { return nil }
        return profiles.first { $0.id == destination.profile }
    }
}

struct BotInboxSelection {
    var profile: BotProfile? {
        didSet {
            if profile != nil { room = nil }
            conversation = nil
            pick = UUID()
            chatContinuity = ChatContinuity()
        }
    }
    var room: BotRoomKey? {
        didSet { if room != nil { profile = nil; conversation = nil }; roomDraft = ""; pick = UUID() }
    }
    private(set) var roomDraft = ""
    var conversation: String? {
        didSet { chatContinuity = ChatContinuity() }
    }
    private(set) var chatContinuity = ChatContinuity()
    private(set) var pick = UUID()

    mutating func open(room key: BotRoomKey, draft: String) {
        room = key
        roomDraft = draft
    }

    mutating func clearRoomDraft() {
        roomDraft = ""
    }

    @MainActor mutating func open(
        _ destination: BotDestination, connection: BotConnection?, profiles: [BotProfile], returnsToSessions: Bool = true
    ) {
        profile = BotDeepLinkRouter.profile(for: destination, connection: connection, profiles: profiles)
        room = nil
        conversation = profile == nil ? nil : destination.conversation
        if profile != nil, let match = destination.searchMatch {
            chatContinuity.find.pendingBotMatch = (match, returnsToSessions)
        }
    }

    func chat(server: URL, connection: BotConnection) -> HermesSessionChat? {
        profile.map {
            HermesSessionChat(server: server, connection: connection, target: .canonicalChat(profile: $0.id),
                              linkedRoot: conversation, bot: $0)
        }
    }
}
