import Foundation

enum HermesDeepLink {
    static var scheme: String {
        Bundle.main.object(forInfoDictionaryKey: "HermesURLScheme") as? String
            ?? "hermes-agent"
    }

    static let sessionHost = "session"

    static let subagentQueryItem = "subagent"

    static let botHost = "bot"

    static let usageHost = "usage"

    static let newChatHost = "new-chat"

    static func url(_ host: String, _ items: KeyValuePairs<String, String?> = [:]) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if !items.isEmpty {
            components.queryItems = items.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        }
        return components.url
    }

    static func items(of url: URL, host: String) -> [String: String]? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    static var newChatURL: URL? { url(newChatHost) }

    static func isNewChatURL(_ url: URL) -> Bool {
        items(of: url, host: newChatHost) != nil
    }

    static let newChatVoiceHost = "new-chat-voice"

    static var newChatVoiceURL: URL? { url(newChatVoiceHost) }

    static func isNewChatVoiceURL(_ url: URL) -> Bool {
        items(of: url, host: newChatVoiceHost) != nil
    }

    static let controlSourceItem = URLQueryItem(name: "source", value: "control")

    static func fromControl(_ url: URL?) -> URL? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []) + [controlSourceItem]
        return components.url
    }

    static func isFromControl(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
            && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(controlSourceItem) == true
    }

    static let newChatInProfileHost = "new-chat-profile"

    static let profileQueryItem = "profile"

    static let serverQueryItem = "server"

    static func newChatInProfileURL(profileName: String, server: URL? = nil) -> URL? {
        let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return url(newChatInProfileHost, [serverQueryItem: server?.absoluteString, profileQueryItem: trimmed])
    }

    static func isNewChatInProfileURL(_ url: URL) -> Bool {
        items(of: url, host: newChatInProfileHost) != nil
    }

    static func isWebuiNewChatInProfileURL(_ url: URL) -> Bool {
        guard let items = items(of: url, host: newChatInProfileHost) else { return false }
        return items[serverQueryItem] == nil
    }

    static func profileName(fromNewChatInProfile url: URL) -> String? {
        normalizedSessionID(items(of: url, host: newChatInProfileHost)?[profileQueryItem])
    }

    static func webuiSessionURL(server: URL, sessionID: String) -> URL? {
        url("webui-push", ["server": server.absoluteString, "id": sessionID])
    }

    static func sessionURL(for destination: HermesSessionDestination) -> URL? {
        guard let key = normalizedSessionID(destination.key) else { return nil }
        return url(sessionHost, [
            "server": destination.server.absoluteString,
            profileQueryItem: destination.profile?.trimmingCharacters(in: .whitespacesAndNewlines),
            "id": key,
            subagentQueryItem: destination.opensParent ? "1" : nil
        ])
    }

    static func sessionURL(sessionID: String) -> URL? {
        guard normalizedSessionID(sessionID) != nil else { return nil }
        return url(sessionHost, ["id": sessionID])
    }

    static func sessionID(from url: URL) -> String? {
        guard let items = items(of: url, host: sessionHost), items["server"] == nil else { return nil }
        return normalizedSessionID(items["id"] ?? items["session_id"] ?? url.pathComponents.first { $0 != "/" })
    }

    static func normalizedSessionID(_ rawValue: String?) -> String? {
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct HermesSessionDestination: Hashable {
    let server: URL
    let profile: String?
    let key: String
    var opensParent = false
    var movedFrom: URL?
}

enum AgentRunTapTarget {
    static let hermesSessionPrefix = "hermes:"

    static func url(attributes: AgentRunActivityAttributes, sessionID: String, activityID: String) -> URL? {
        let destination: URL?
        if let bot = attributes.bot {
            destination = bot.destinationURL
        } else if let link = attributes.destinationURL {
            destination = link
        } else if attributes.sessionID.hasPrefix(hermesSessionPrefix) {
            return nil
        } else if let server = attributes.server {
            destination = HermesDeepLink.webuiSessionURL(server: server, sessionID: sessionID)
        } else {
            destination = HermesDeepLink.sessionURL(sessionID: sessionID)
        }
        guard let destination,
              var components = URLComponents(url: destination, resolvingAgainstBaseURL: false) else { return nil }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "activity" }
        items.append(URLQueryItem(name: "activity", value: activityID))
        components.queryItems = items
        return components.url
    }

    static func activityID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == HermesDeepLink.scheme,
              [HermesDeepLink.sessionHost, HermesDeepLink.botHost, "webui-push"].contains(url.host?.lowercased() ?? "")
        else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "activity" })?.value
        return id?.isEmpty == false ? id : nil
    }
}
