import Foundation
import Observation

@MainActor
protocol APIKeyStore: AnyObject {
    func save(_ name: String, value: String, profile: String) async throws
    func remove(_ name: String, profile: String) async throws
}

@MainActor
@Observable
final class HermesProvidersModel: APIKeyStore {
    struct Listing: Equatable {
        var accounts: [HermesProviderAccount] = []
        var keys: [HermesEnvKey] = []
        var endpoints: [HermesCustomEndpoint] = []

        var connected: Listing {
            let keys = keys.filter(\.isSet)
            return Listing(accounts: accounts.filter { account in
                account.isSignedIn && !keys.contains { account.isSameCredential(as: $0) }
            }, keys: keys, endpoints: endpoints)
        }

        var isEmpty: Bool { accounts.isEmpty && keys.isEmpty && endpoints.isEmpty }

        func available(matching query: String) -> Listing {
            let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return Listing(accounts: accounts.filter { !$0.isSignedIn }, keys: keys.filter { !$0.isSet && ($0.isPrimary || !$0.isAdvanced) })
            }
            return Listing(accounts: accounts.filter { $0.name.localizedStandardContains(query) }, keys: keys.filter { key in
                [key.name, key.title, key.description ?? ""].contains { $0.localizedStandardContains(query) }
            })
        }
    }

    enum State: Equatable {
        case loading
        case loaded(Listing)
        case failed(String)
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?

    let client: HermesProvidersClient
    @ObservationIgnored private var readSerial = 0

    init(client: HermesProvidersClient, profile: String? = nil) {
        self.client = client
        self.profile = profile
    }

    var listing: Listing? {
        if case .loaded(let listing) = state { return listing }
        return nil
    }

    func account(_ id: String) -> HermesProviderAccount? { listing?.accounts.first { $0.id == id } }

    func load() async {
        if case .failed = state { state = .loading }
        readSerial += 1
        let serial = readSerial
        do {
            let listed = try await client.environment.profiles()
            guard serial == readSerial else { return }
            profiles = listed.names
            if profile.map(listed.names.contains) != true {
                profile = listed.initial
                state = .loading
            }
        } catch {
            if serial == readSerial, !Task.isCancelled { state = .failed(error.localizedDescription) }
            return
        }
        await loadListing()
    }

    func select(_ name: String) async {
        guard name != profile else { return }
        profile = name
        state = .loading
        await loadListing()
    }

    func save(_ name: String, value: String, profile: String) async throws {
        if let key = listing?.keys.first(where: { $0.name == name }), key.isSecret, !usesOwnAddress(key),
           let refusal = try? await client.environment.refusal(of: value, for: name) {
            throw HermesProviderRefusal(detail: refusal.isEmpty ? String(localized: "The provider rejected this key.") : refusal)
        }
        try Task.checkCancellation()
        try await client.environment.set(name, value: value, profile: profile)
        await loadListing()
    }

    func remove(_ name: String, profile: String) async throws {
        try await client.environment.remove(name, profile: profile)
        await loadListing()
    }

    func disconnect(_ account: HermesProviderAccount, profile: String) async throws {
        try await client.disconnect(account.id, profile: profile)
        await loadListing()
    }

    func save(_ draft: HermesCustomEndpointDraft, profile: String) async throws {
        var draft = draft
        let endpoints = try await client.customEndpoints(profile: profile)
        let current = endpoints.first { $0.id == draft.id }
        if current?.isDefault == true { draft.makesDefault = true }
        if current?.name != draft.name {
            let others = endpoints.filter { $0.id != draft.id }.flatMap { [$0.id, HermesCustomEndpoint.slug($0.id), $0.name] }
            let providers = (listing?.accounts.map(\.id) ?? []) + (listing?.keys.compactMap(\.provider) ?? [])
            let taken = Set((others + providers).map { $0.lowercased() })
            draft.id = draft.id ?? HermesCustomEndpoint.free(HermesCustomEndpoint.slug(draft.name), separator: "-", taken: taken)
            draft.name = HermesCustomEndpoint.free(draft.name, separator: " ", taken: taken)
        }
        try await client.save(draft, profile: profile)
        await loadListing()
    }

    func remove(_ endpoint: HermesCustomEndpoint, profile: String) async throws {
        try await client.removeCustomEndpoint(endpoint.id, profile: profile)
        await loadListing()
    }

    private func usesOwnAddress(_ key: HermesEnvKey) -> Bool {
        guard let provider = key.provider else { return false }
        return listing?.keys.contains { $0.isSet && $0.provider == provider && $0.name.hasSuffix("_BASE_URL") } == true
    }

    private func loadListing() async {
        guard let profile else { return }
        readSerial += 1
        let serial = readSerial
        do {
            async let accounts = client.accounts(profile: profile)
            async let keys = client.environment.keys(profile: profile)
            async let endpoints = client.customEndpoints(profile: profile)
            let listing = try await Listing(accounts: accounts, keys: keys.filter(\.isForProvider).sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
            }, endpoints: endpoints)
            if serial == readSerial { state = .loaded(listing) }
        } catch {
            if serial == readSerial, !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}

@MainActor
@Observable
final class ProviderSignInModel {
    enum Phase: Equatable {
        case starting
        case waiting(HermesProviderSignIn)
        case failed(String)
    }

    struct Approval: Equatable {
        let provider: String
        let newDefaultModel: String?
    }

    let account: HermesProviderAccount
    private(set) var phase = Phase.starting

    private let profile: String
    private let client: HermesProvidersClient
    private let pause: @MainActor (Duration) async throws -> Void

    init(account: HermesProviderAccount, profile: String, client: HermesProvidersClient,
         pause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.account = account
        self.profile = profile
        self.client = client
        self.pause = pause
    }

    func run() async -> Approval? {
        phase = .starting
        let signIn: HermesProviderSignIn
        do {
            let start = Task { [client, account, profile] in try await client.startSignIn(account.id, profile: profile) }
            signIn = try await start.value
        } catch {
            if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            return nil
        }
        guard !Task.isCancelled else {
            cancelOnHost(signIn)
            return nil
        }
        phase = .waiting(signIn)
        do {
            switch try await outcome(of: signIn) {
            case .approved(let model): return Approval(provider: account.name, newDefaultModel: model)
            case .failed(let reason): phase = .failed(reason ?? String(localized: "The sign-in didn't finish."))
            case .pending:
                cancelOnHost(signIn)
                phase = .failed(String(localized: "The code expired."))
            }
        } catch {
            cancelOnHost(signIn)
            if !Task.isCancelled { phase = .failed(error.localizedDescription) }
        }
        return nil
    }

    private func outcome(of signIn: HermesProviderSignIn) async throws -> HermesProviderSignIn.Progress {
        while true {
            let asked = ContinuousClock.now
            do {
                let progress = try await client.progress(of: signIn, provider: account.id, profile: profile)
                try Task.checkCancellation()
                if progress != .pending { return progress }
            } catch where Self.isPassing(error) && !Task.isCancelled {}
            if Date.now >= signIn.expiresAt { return .pending }
            if asked.duration(to: .now) < signIn.pollInterval { try await pause(signIn.pollInterval) }
        }
    }

    private func cancelOnHost(_ signIn: HermesProviderSignIn) {
        Task { [client, profile] in try? await client.cancel(signIn, profile: profile) }
    }

    private static func isOutage(_ status: Int) -> Bool { (502...504).contains(status) || (520...530).contains(status) }

    private static func isPassing(_ error: Error) -> Bool {
        switch error {
        case APIError.network, BotFailure.transport: true
        case BotFailure.rejected(let status): isOutage(status)
        case let refusal as HermesProviderRefusal: refusal.status.map(isOutage) ?? false
        default: false
        }
    }
}
