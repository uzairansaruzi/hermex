import AuthenticationServices
import Foundation
import Network

@MainActor struct HermesMCPSignIn {
    enum Outcome: Equatable {
        case signedIn, closed, denied
        case failed(String?)
    }

    let http: HermesConnection
    let server: URL
    let name: String
    let profile: String
    var memory = HermesMCPSignInMemory.shared
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private static let pollLimit = 120
    private static let interruptionLimit = 8
    private static let resendLimit = 8

    private var target: HermesMCPSignInMemory.Target { .init(http.connection, profile: profile, name: name) }

    func run(_ presenter: HermesBrowserSignIn.Presenter) async -> Outcome {
        do { return try await signIn(presenter) } catch is CancellationError { return .closed } catch {
            guard !Task.isCancelled else { return .closed }
            switch error {
            case BotSettingFailure.rejected(5024, let message) where Self.isRefusedAsBusy(message):
                return .failed(String(localized: "Another sign-in is already in progress."))
            case BotSettingFailure.rejected(-32601, _):
                return .failed(String(localized: "Update Hermes to sign in to MCP servers."))
            case _ where Self.isInterruption(error): return .failed(String(localized: "No answer from the host."))
            default: return .failed(error.localizedDescription)
            }
        }
    }

    private func signIn(_ presenter: HermesBrowserSignIn.Presenter) async throws -> Outcome {
        let proposed = HermesLoopbackListener(bounce: Self.bounce, keepsErrors: true)
        defer { proposed.stop() }
        guard let port = try? await proposed.start() else { throw BotFailure.browserSignInFailed }
        let reply = try await start(redirect: "http://127.0.0.1:\(port.rawValue)/callback")
        guard let sessionID = reply["session_id"].text, !sessionID.isEmpty else { throw BotFailure.unsupported }
        var needsCancel = true
        defer { if needsCancel { cancel(sessionID) } }
        try Task.checkCancellation()
        guard let page = reply["auth_url"].text.flatMap(HermesMCPAuthorizePage.init) else { throw BotFailure.browserSignInFailed }

        var listener = proposed
        if let fixed = page.redirectPort, fixed != port {
            listener = HermesLoopbackListener(bounce: Self.bounce, port: fixed, keepsErrors: true)
            guard (try? await listener.start()) != nil else { throw BotFailure.browserSignInFailed }
        }
        defer { listener.stop() }
        listener.expectedState = page.state
        do { try await presenter.present(page.url) } catch where listener.callback == nil {
            if error is CancellationError || (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                throw CancellationError()
            }
            throw BotFailure.browserSignInFailed
        } catch {}
        try Task.checkCancellation()
        guard let callback = listener.callback else { throw BotFailure.browserSignInFailed }

        if callback.error == "access_denied" {
            needsCancel = false
            memory.expectRefusals(target)
            Task {
                _ = try? await http.once(delivery(of: callback, to: sessionID))
                cancel(sessionID)
            }
            return .denied
        }
        let relay = try await deliver(callback, to: sessionID)
        let outcome = try await result(of: sessionID, callback: callback, relay: relay)
        if outcome == .signedIn {
            needsCancel = false
            memory.remember(target)
        }
        return outcome
    }

    private static let bounce = "\(HermesBrowserSignIn.callbackScheme)://done"

    private func start(redirect: String) async throws -> BotJSON {
        while true {
            let call = Task { try await http.once(.mcpOAuthStart(name: name, profile: profile, redirect: redirect)) }
            do {
                return try await withTaskCancellationHandler { try await call.value } onCancel: {
                    Task { @MainActor in memory.expectRefusals(target) }
                }
            } catch BotSettingFailure.rejected(5024, let message)
                where Self.isRefusedAsBusy(message) && memory.expectsRefusal(target) {
                try await sleep(.seconds(1))
            }
        }
    }

    private enum Relay { case accepted, refused(String?), unconfirmed }

    private func deliver(_ callback: HermesLoopbackCallback, to sessionID: String) async throws -> Relay {
        var interruptions = 0
        while true {
            var wasSent = false
            do {
                let reply = try await http.once { client in
                    wasSent = true
                    return try await client.call(delivery(of: callback, to: sessionID))
                }
                return reply["ok"].flag == true ? .accepted : .refused(Self.message(in: reply))
            } catch where Self.isInterruption(error) && !http.isRetired {
                if wasSent { return .unconfirmed }
                interruptions += 1
                if interruptions == Self.interruptionLimit { throw BotFailure.transport }
                try await sleep(.seconds(3))
            }
        }
    }

    private func result(of sessionID: String, callback: HermesLoopbackCallback, relay: Relay) async throws -> Outcome {
        var relay = relay, interruptions = 0, resends = 0
        for _ in 0..<Self.pollLimit {
            let reply: BotJSON
            do {
                reply = try await http.once(.mcpOAuthPoll(name: name, profile: profile, sessionID: sessionID))
                interruptions = 0
            } catch where Self.isInterruption(error) && !http.isRetired {
                interruptions += 1
                if interruptions == Self.interruptionLimit { throw BotFailure.transport }
                try await sleep(.seconds(3))
                continue
            }
            switch (reply["status"].text, relay) {
            case ("approved", _): return .signedIn
            case ("error", _): return .failed(Self.message(in: reply))
            case (_, .refused(let message)): return .failed(message)
            case (_, .unconfirmed) where resends < Self.resendLimit:
                resends += 1
                do {
                    if case .unconfirmed = try await deliver(callback, to: sessionID) { break }
                    relay = .accepted
                } catch is BotSettingFailure {}
            case (_, .accepted), (_, .unconfirmed): break
            }
            try await sleep(.seconds(1))
        }
        throw BotFailure.browserSignInFailed
    }

    private func delivery(of callback: HermesLoopbackCallback, to sessionID: String) -> HermesCall {
        .mcpOAuthCallback(name: name, profile: profile, sessionID: sessionID, callback: callback)
    }

    private func cancel(_ sessionID: String) {
        memory.expectRefusals(target)
        let call = HermesCall.mcpOAuthCancel(name: name, profile: profile, sessionID: sessionID)
        Task {
            for _ in 0..<3 {
                if let reply = try? await http.isRetired ? onOwnConnection(call) : http.once(call) {
                    if reply["status"].text == "approved" { memory.remember(target) }
                    memory.expectRefusals(target)
                    return
                }
                try? await sleep(.seconds(2))
            }
        }
    }

    private func onOwnConnection(_ call: HermesCall) async throws -> BotJSON {
        guard let saved = try BotConnectionStore().load(server: server), saved.id == http.connection.id else {
            throw BotFailure.stale
        }
        let own = HermesConnections.shared.ownConnection(for: saved, server: server)
        defer { HermesConnections.shared.retire(own: own, server: server) }
        return try await own.once(call)
    }

    private static func isRefusedAsBusy(_ message: String) -> Bool { message.contains("already in progress") }

    private static func message(in reply: BotJSON) -> String? {
        reply["error_message"].text.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func isInterruption(_ error: Error) -> Bool {
        switch error {
        case is URLError, BotFailure.transport, BotFailure.stale, BotFailure.rejected(408), BotFailure.rejected(429),
             BotFailure.rejected(500...599): true
        default: false
        }
    }
}

struct HermesMCPAuthorizePage {
    let url: URL
    let state: String
    let redirectPort: NWEndpoint.Port?

    init?(_ text: String) {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty else { return nil }
        self.url = url
        self.state = state
        redirectPort = items.first { $0.name == "redirect_uri" }?.value
            .flatMap { URLComponents(string: $0)?.port }
            .flatMap { UInt16(exactly: $0) }
            .flatMap(NWEndpoint.Port.init(rawValue:))
    }
}

@MainActor final class HermesMCPSignInMemory {
    struct Target: Hashable {
        let connection: UUID
        let address: URL
        let profile: String
        let name: String

        init(_ connection: BotConnection, profile: String, name: String) {
            self.connection = connection.id
            address = connection.address
            self.profile = profile
            self.name = name
        }
    }

    static let shared = HermesMCPSignInMemory()
    static let trust: Duration = .seconds(65 * 60)
    static let refusal: Duration = .seconds(45)

    private var signedInUntil: [Target: ContinuousClock.Instant] = [:]
    private var refusedUntil: [Target: ContinuousClock.Instant] = [:]
    private let now: () -> ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) { self.now = now }

    func remember(_ target: Target) { signedInUntil[target] = now() + Self.trust }

    func forget(_ target: Target) { signedInUntil[target] = nil }

    func remembers(_ target: Target) -> Bool { signedInUntil[target].map { now() < $0 } ?? false }

    func expectRefusals(_ target: Target) { refusedUntil[target] = now() + Self.refusal }

    func expectsRefusal(_ target: Target) -> Bool { refusedUntil[target].map { now() < $0 } ?? false }
}
