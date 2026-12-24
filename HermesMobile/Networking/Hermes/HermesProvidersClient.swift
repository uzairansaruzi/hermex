import Foundation

struct HermesProviderAccount: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let signsInWithCode: Bool
    private let command: String?
    let page: URL?
    let isSignedIn: Bool
    let source: String?
    let sourceLabel: String?
    let tokenPreview: String?
    let refreshedAt: Date?
    let canDisconnect: Bool
    let disconnectHint: String?
    let disconnectCommand: String?

    init?(_ row: BotJSON) {
        guard let id = row["id"].text, !id.isEmpty else { return nil }
        let status = row["status"]
        self.id = id
        name = Self.filled(row["name"]) ?? id
        signsInWithCode = row["flow"].text == "device_code"
        command = Self.filled(row["cli_command"])
        page = Self.filled(row["docs_url"]).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        isSignedIn = status["logged_in"].flag == true
        source = Self.filled(status["source"])
        sourceLabel = Self.filled(status["source_label"])
        tokenPreview = Self.filled(status["token_preview"])
        refreshedAt = providerQuotaDate(status["last_refresh"].text)
        canDisconnect = row["disconnectable"].flag == true
        disconnectHint = Self.filled(row["disconnect_hint"])
        disconnectCommand = Self.filled(row["disconnect_command"])
    }

    var readsHostKey: Bool { source == "env_var" }

    func command(on profile: String) -> String? {
        guard let command, command.hasPrefix("hermes "), !command.hasPrefix("hermes -") else { return command }
        return "hermes -p \(profile) " + command.dropFirst("hermes ".count)
    }

    func isSameCredential(as key: HermesEnvKey) -> Bool {
        readsHostKey && key.isSet && sourceLabel?.split(separator: " ").first.map(String.init) == key.name
    }

    private static func filled(_ value: BotJSON) -> String? {
        value.text.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct HermesProviderSignIn: Equatable, Sendable {
    enum Progress: Equatable, Sendable {
        case pending
        case approved(newDefaultModel: String?)
        case failed(String?)
    }

    let session: String
    let code: String
    let page: URL
    let expiresAt: Date
    let pollInterval: Duration
}

struct HermesProviderRefusal: LocalizedError, Equatable {
    let detail: String
    var status: Int?
    var errorDescription: String? { detail }
}

@MainActor final class HermesProvidersClient {
    let environment: HermesEnvironmentClient
    private let http: HermesConnection

    convenience init(saved connection: BotConnection, server: URL) {
        self.init(http: HermesConnections.shared.connection(for: connection, server: server))
    }

    init(http: HermesConnection) {
        self.http = http
        environment = HermesEnvironmentClient(http: http)
    }

    func accounts(profile: String) async throws -> [HermesProviderAccount] {
        (try await send(.providerAccounts(profile: profile))["providers"].list ?? []).compactMap(HermesProviderAccount.init)
    }

    func startSignIn(_ provider: String, profile: String) async throws -> HermesProviderSignIn {
        let reply = try await send(.startProviderSignIn(provider: provider, profile: profile), deadline: .provisioning)
        guard let session = reply["session_id"].text, let code = reply["user_code"].text, !code.isEmpty,
              let page = reply["verification_url"].text.flatMap(URL.init(string:)), page.scheme == "https"
        else { throw BotFailure.unsupported }
        return HermesProviderSignIn(session: session, code: code, page: page,
                                    expiresAt: Date(timeIntervalSinceNow: reply["expires_in"].number ?? 900),
                                    pollInterval: .seconds(max(1, reply["poll_interval"].number ?? 5)))
    }

    func progress(of signIn: HermesProviderSignIn, provider: String, profile: String) async throws -> HermesProviderSignIn.Progress {
        let reply = try await send(.pollProviderSignIn(provider: provider, session: signIn.session, profile: profile))
        switch reply["status"].text {
        case "pending": return .pending
        case "approved": return .approved(newDefaultModel: reply["model"].text)
        default: return .failed(reply["error_message"].text)
        }
    }

    func cancel(_ signIn: HermesProviderSignIn, profile: String) async throws {
        _ = try await send(.cancelProviderSignIn(session: signIn.session, profile: profile))
    }

    func disconnect(_ provider: String, profile: String) async throws {
        _ = try await send(.disconnectProvider(provider: provider, profile: profile), deadline: .provisioning)
    }

    func customEndpoints(profile: String) async throws -> [HermesCustomEndpoint] {
        (try await send(.customEndpoints(profile: profile))["endpoints"].list ?? []).compactMap(HermesCustomEndpoint.init)
    }

    func save(_ draft: HermesCustomEndpointDraft, profile: String) async throws {
        _ = try await send(.saveCustomEndpoint(draft.body, profile: profile), deadline: .provisioning)
    }

    func removeCustomEndpoint(_ id: String, profile: String) async throws {
        _ = try await send(.removeCustomEndpoint(id: id, profile: profile))
    }

    func check(address: String, model: String, key: String?, apiMode: String?) async throws -> HermesCustomEndpointCheck {
        var body: [String: BotJSON] = ["name": .string(""), "base_url": .string(address), "model": .string(model)]
        if let key { body["api_key"] = .string(key) }
        if let apiMode { body["api_mode"] = .string(apiMode) }
        let reply = try await send(.checkCustomEndpoint(body), deadline: .provisioning)
        return HermesCustomEndpointCheck(models: (reply["models"].list ?? []).compactMap(\.text), details: reply["model_details"],
                                         resolvedAddress: reply["resolved_base_url"].text,
                                         problem: reply["ok"].flag == true ? nil : reply["message"].text ?? "")
    }

    private func send(_ rest: HermesREST, deadline: HermesConnection.Deadline = .standard) async throws -> BotJSON {
        let reply: (body: Data, status: Int)
        do { reply = try await http.reply(rest, deadline: deadline) } catch let error as URLError { throw APIError.network(underlying: error) }
        if !(200..<300).contains(reply.status),
           let detail = (try? JSONDecoder().decode(BotJSON.self, from: reply.body))?["detail"].text, !detail.isEmpty {
            throw HermesProviderRefusal(detail: detail, status: reply.status)
        }
        let body = try HermesCronClient.accepted(reply)
        do { return try JSONDecoder().decode(BotJSON.self, from: body) } catch { throw APIError.decoding(underlying: error) }
    }
}
