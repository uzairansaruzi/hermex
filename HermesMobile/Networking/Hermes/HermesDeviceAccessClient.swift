import Foundation

enum HermesDeviceAccessPlugin {
    static let name = "hermes-mobile-app-connector"
    static let minimumHostVersion = "0.23.6"

    enum Obstacle: Error, Equatable {
        case hostTooOld
        case pluginOff
        case notMounted
        case failedToLoad
    }

    static func obstacle(status: Int, body: BotJSON, hostVersion: String?) -> Obstacle? {
        guard status == 404 else { return nil }
        if let host = HermesCompatibility.release(hostVersion), let minimum = HermesCompatibility.release(minimumHostVersion),
           host.lexicographicallyPrecedes(minimum) {
            return .hostTooOld
        }
        switch HermexPushPlugin.missingRoute(body) {
        case .pluginOff: return .pluginOff
        case .notMounted: return .notMounted
        case nil: return body["detail"].text == "Not Found" ? .failedToLoad : nil
        }
    }
}

struct DeviceAccessRequest: Equatable, Sendable {
    let id: String
    let operation: String
    let arguments: BotJSON
    let lease: String

    init?(_ row: BotJSON) {
        guard let id = row["id"].text, let operation = row["operation"].text, let lease = row["lease"].text else { return nil }
        self.id = id
        self.operation = operation
        self.arguments = row["arguments"]
        self.lease = lease
    }
}

struct DeviceAccessAnswer: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case succeeded, unavailable, failed }

    let status: Status
    var data: BotJSON?
    var error: String?
    var observedAt = Date()

    static func succeeded(_ data: [String: BotJSON]) -> Self { .init(status: .succeeded, data: .object(data)) }
    static func unavailable(_ reason: String) -> Self { .init(status: .unavailable, error: reason) }
    static func failed(_ reason: String) -> Self { .init(status: .failed, error: reason) }

    var body: BotJSON {
        var fields: [String: BotJSON] = ["status": .string(status.rawValue),
                                         "observed_at": .string(observedAt.formatted(.iso8601))]
        fields["data"] = data
        fields["error"] = error.map(BotJSON.string)
        return .object(fields)
    }
}

@MainActor final class HermesDeviceAccessClient {
    struct Credential: Equatable {
        let deviceID: String
        let token: String
    }

    private let http: HermesConnection

    init(http: HermesConnection) { self.http = http }

    convenience init(saved connection: BotConnection, server: URL) {
        self.init(http: HermesConnections.shared.connection(for: connection, server: server))
    }

    func profiles() async throws -> (names: [String], initial: String) {
        try await HermesEnvironmentClient(http: http).profiles()
    }

    func checkSetup(profile: String) async throws {
        _ = try await send(.deviceAccessSetup(profile: profile))
    }

    func register(_ registration: BotJSON, as credential: Credential, profile: String,
                  validateDispatch: @escaping @MainActor () throws -> Void) async throws {
        _ = try await send(.registerDevice(id: credential.deviceID, profile: profile, registration: registration),
                           validateDispatch: validateDispatch)
    }

    func claim(as credential: Credential, profile: String) async throws -> [DeviceAccessRequest] {
        let reply = try await send(.claimDeviceRequests(deviceID: credential.deviceID, profile: profile, token: credential.token))
        return (reply["requests"].list ?? []).compactMap(DeviceAccessRequest.init)
    }

    func answer(_ request: DeviceAccessRequest, with answer: DeviceAccessAnswer, as credential: Credential, profile: String,
                validateDispatch: @escaping @MainActor () throws -> Void) async throws {
        _ = try await send(.answerDeviceRequest(id: request.id, deviceID: credential.deviceID, profile: profile,
                                                token: credential.token, lease: request.lease, result: answer.body),
                           validateDispatch: validateDispatch)
    }

    private func send(_ rest: HermesREST, validateDispatch: (@MainActor () throws -> Void)? = nil) async throws -> BotJSON {
        let (data, status) = try await http.reply(rest, validateDispatch: validateDispatch)
        let body = (try? JSONDecoder().decode(BotJSON.self, from: data)) ?? .null
        if let obstacle = HermesDeviceAccessPlugin.obstacle(status: status, body: body, hostVersion: http.serverVersion) {
            throw obstacle
        }
        guard (200..<300).contains(status) else { throw BotFailure.rejected(status) }
        return body
    }
}
