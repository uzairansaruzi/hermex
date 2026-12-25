import Foundation

enum APIError: LocalizedError {
    case invalidServerURL
    case network(underlying: Error)
    case http(statusCode: Int, body: String?)
    case decoding(underlying: Error)
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return String(localized: "Enter a valid server URL, for example https://hermes.yourdomain.com or http://<server-tailscale-ip>:8787.")
        case .network(let underlying):
            return Self.networkMessage(for: underlying)
        case .http(let statusCode, let body):
            if let stale = Self.agentRuntimeStale(statusCode: statusCode, body: body) {
                return stale.message
            }
            if Self.isVanishedSession(statusCode: statusCode, body: body) {
                return String(localized: "That session no longer exists on the server. Reopen another session or create a new one.")
            }

            switch statusCode {
            case -1:
                return String(localized: "The server response could not be read. Check that the URL points to your configured server.")
            case 400:
                if let message = Self.displayableServerMessage(from: body) {
                    return String(localized: "The server rejected the request: \(message)")
                }
                return String(localized: "The server rejected the request.")
            case 403:
                if let message = Self.displayableServerMessage(from: body) {
                    return String(localized: "The server refused the request: \(message)")
                }
                return String(localized: "The server refused the request. Check the server permissions and try again.")
            case 404:
                return String(localized: "The server endpoint was not found. Check that the URL points to your configured server.")
            case 408:
                return String(localized: "The server did not respond in time. Check that the server is running and the connection is available.")
            case 429:
                return String(localized: "The server is receiving too many requests. Wait a moment, then try again.")
            case 500:
                return String(localized: "The Hermes server hit an internal error. Check the server logs, then try again.")
            case 502, 503, 504, 520...530:
                return String(localized: "Could not connect to the server. Check that it is running and your network connection is available.")
            default:
                if let message = Self.displayableServerMessage(from: body) {
                    return String(localized: "Server returned HTTP \(statusCode): \(message)")
                }
                return String(localized: "Server returned HTTP \(statusCode).")
            }
        case .decoding:
            return String(localized: "The server response could not be read.")
        case .unauthorized:
            return String(localized: "The password was rejected. Check the server password and try again.")
        }
    }

    var privacySafeLogCategory: String {
        switch self {
        case .invalidServerURL:
            return "invalidServerURL"
        case .network(let underlying):
            if let urlError = underlying as? URLError {
                return "network.url.\(urlError.code.rawValue)"
            }
            return "network.other"
        case .http(let statusCode, _):
            return "http.\(statusCode)"
        case .decoding:
            return "decoding"
        case .unauthorized:
            return "unauthorized"
        }
    }

    var serverCode: String? {
        guard case .http(_, let body) = self else { return nil }
        return Self.serverErrorPayload(from: body)?.code
    }

    var serverMessage: String? {
        guard case .http(_, let body) = self else { return nil }
        return Self.serverErrorMessage(from: body)
    }

    var activeStreamID: String? {
        guard case .http(let statusCode, let body) = self, statusCode == 409 else { return nil }
        return Self.serverErrorPayload(from: body)?.activeStreamId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    struct SessionRotation: Equatable {
        let continuationSessionID: String

        init?(continuationSessionID id: String) {
            guard !id.isEmpty,
                  id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  id.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#")) == nil else { return nil }
            continuationSessionID = id
        }
    }

    var sessionRotation: SessionRotation? {
        guard case .http(let status, let body) = self, status == 409,
              let payload = Self.serverErrorPayload(from: body), payload.code == "session_rotated",
              let id = payload.continuationSessionID else { return nil }
        return SessionRotation(continuationSessionID: id)
    }

    var indicatesMissingStream: Bool {
        guard case .http(let statusCode, let body) = self, statusCode == 404 else { return false }
        return Self.serverErrorMessage(from: body)?.localizedCaseInsensitiveContains("stream not found") == true
    }

    var agentRuntimeStale: AgentRuntimeStale? {
        guard case .http(let statusCode, let body) = self else { return nil }
        return Self.agentRuntimeStale(statusCode: statusCode, body: body)
    }

    var indicatesExpiredPendingPrompt: Bool {
        guard case .http(let statusCode, let body) = self, statusCode == 409 else { return false }
        return Self.serverErrorPayload(from: body)?.stale == true
    }

    static func privacySafeLogCategory(for error: Error) -> String {
        if let apiError = error as? APIError {
            return apiError.privacySafeLogCategory
        }

        if let urlError = error as? URLError {
            return "network.url.\(urlError.code.rawValue)"
        }

        if error is CancellationError {
            return "cancelled"
        }

        return "other"
    }
}

extension Error {
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if case .network(let wrapped)? = self as? APIError { return (wrapped as? URLError)?.code == .cancelled }
        return (self as? URLError)?.code == .cancelled
    }
}

private extension APIError {
    struct ErrorPayload: Decodable {
        let error: String?
        let message: String?
        let detail: String?
        let code: String?
        let type: String?
        let stale: Bool?
        let activeStreamId: String?
        let agentUpdateState: String?
        let continuationSessionID: String?

        enum CodingKeys: String, CodingKey {
            case error, message, detail, code, type, stale
            case activeStreamId = "active_stream_id"
            case agentUpdateState = "agent_update_state"
            case continuationSessionID = "continuation_session_id"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? { try? fields.decode(String.self, forKey: key) }
            error = text(.error)
            message = text(.message)
            detail = text(.detail)
            code = text(.code)
            type = text(.type)
            stale = try? fields.decode(Bool.self, forKey: .stale)
            activeStreamId = text(.activeStreamId)
            agentUpdateState = text(.agentUpdateState)
            continuationSessionID = text(.continuationSessionID)
        }
    }

    static func agentRuntimeStale(statusCode: Int, body: String?) -> AgentRuntimeStale? {
        guard statusCode == 409,
              let payload = serverErrorPayload(from: body), payload.type == "agent_runtime_stale" else { return nil }
        return AgentRuntimeStale(agentUpdateState: payload.agentUpdateState)
    }

    static func networkMessage(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return String(localized: "Could not reach the server. Check the URL and network connection.")
        }

        switch urlError.code {
        case .timedOut:
            return String(localized: "The server did not respond in time. Check that the server is running and the connection is available.")
        case .cannotFindHost, .dnsLookupFailed:
            return String(localized: "Could not find that server. Check the URL and Cloudflare DNS hostname.")
        case .cannotConnectToHost, .networkConnectionLost:
            return String(localized: "Could not connect to the server. Check that it is running and your network connection is available.")
        case .notConnectedToInternet, .dataNotAllowed:
            return String(localized: "This device is offline. Connect to the internet, then try again.")
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            return String(localized: "The HTTPS connection failed. Check the server URL and certificate.")
        case .appTransportSecurityRequiresSecureConnection:
            return String(localized: "iOS blocked this insecure HTTP connection. Use HTTPS, a local network address, or a Tailscale name or IP.")
        case .cancelled:
            return String(localized: "The request was cancelled.")
        default:
            return String(localized: "Could not reach the server. Check the URL, network connection, and tunnel status.")
        }
    }

    static func isVanishedSession(statusCode: Int, body: String?) -> Bool {
        guard statusCode == 404 else { return false }
        return serverErrorMessage(from: body)?.localizedCaseInsensitiveContains("Session not found") == true
    }

    static let displayedServerMessageLimit = 200

    static func displayableServerMessage(from body: String?) -> String? {
        guard let message = serverErrorMessage(from: body) else { return nil }
        guard message.count > displayedServerMessageLimit else { return message }
        return String(message.prefix(displayedServerMessageLimit)) + "…"
    }

    static func serverErrorMessage(from body: String?) -> String? {
        guard let payload = serverErrorPayload(from: body) else { return nil }
        let message = payload.error ?? payload.message ?? payload.detail
        return message?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func serverErrorPayload(from body: String?) -> ErrorPayload? {
        guard let body, let data = body.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ErrorPayload.self, from: data)
    }
}

enum AgentRuntimeStale: Equatable {
    case updated
    case updating
    case incomplete

    init(agentUpdateState: String?) {
        switch agentUpdateState {
        case "active": self = .updating
        case "incomplete": self = .incomplete
        default: self = .updated
        }
    }

    var message: String {
        switch self {
        case .updated:
            return String(localized: "Hermes was updated on your server. Restart Hermes WebUI there, then try again.")
        case .updating:
            return String(localized: "Hermes is still updating on your server. Wait for it to finish, restart Hermes WebUI, then try again.")
        case .incomplete:
            return String(localized: "A Hermes update on your server didn't finish. Check it, restart Hermes WebUI, then try again.")
        }
    }

    var fixPrompt: String? {
        guard self != .updating else { return nil }
        return String(localized: """
        My Hermes WebUI is refusing chats with "Hermes Agent was updated while Hermes WebUI was running." Please do only this:
        1. Check that no Hermes update is still running and the last one finished without errors. If it didn't, stop and tell me.
        2. Restart the Hermes WebUI server the same way it was started (systemd, launchd, ctl.sh, Docker, or whatever runs it). Don't update, reinstall, or reconfigure anything.
        3. Confirm it's back: its `/health` endpoint should return 200.

        If it doesn't come back up, show me the last lines of its error log and suggest a fix, but don't change config, environment variables, or Hermes source until I say so.
        """)
    }
}

#if DEBUG
extension APIError {
    @MainActor static func takeLaunchArgumentStaleRuntimeFailure() -> APIError? {
        guard !didTakeLaunchArgumentStaleRuntimeFailure,
              ProcessInfo.processInfo.arguments.contains("--stale-runtime-send") else { return nil }
        didTakeLaunchArgumentStaleRuntimeFailure = true
        return .http(
            statusCode: 409,
            body: #"{"error": "Hermes Agent was updated while Hermes WebUI was running. Restart Hermes WebUI manually before retrying this action.", "type": "agent_runtime_stale", "retryable": true, "restart_scheduled": false}"#
        )
    }

    @MainActor private static var didTakeLaunchArgumentStaleRuntimeFailure = false
}
#endif

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
