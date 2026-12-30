import Foundation
import Observation

@MainActor
@Observable
final class MessagingAccessModel {
    enum State: Equatable {
        case loading
        case loaded(MessagingAccessList)
        case failed(String)
        case unsupported
    }

    enum Action: Equatable {
        case approve
        case revoke
    }

    enum Notice: Equatable {
        case refused(String)
        case unconfirmed(String)

        var text: String {
            switch self {
            case .refused(let text), .unconfirmed(let text): text
            }
        }
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var writes: [MessagingAccessPerson.ID: Action] = [:]
    private(set) var notice: Notice?

    private let client: HermesMessagingAccessClient
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var requiredReads = 0
    @ObservationIgnored private var changedDuringRequiredRead = false
    @ObservationIgnored private var answeredWrites: Set<MessagingAccessPerson.ID> = []
    @ObservationIgnored private var platformNames: [String: [String: String]] = [:]

    init(client: HermesMessagingAccessClient) { self.client = client }

    func load() async {
        await requireRead { await loadProfilesAndRead() }
    }

    private func loadProfilesAndRead() async {
        if case .failed = state { state = .loading }
        readSerial += 1
        let serial = readSerial
        do {
            let listed = try await client.http.profileNames()
            guard serial == readSerial else { return }
            profiles = listed.names
            if profile.map(listed.names.contains) != true { show(listed.initial) }
        } catch {
            if serial == readSerial, !Task.isCancelled { state = .failed(error.localizedDescription) }
            return
        }
        await read()
    }

    func refresh() async {
        guard requiredReads == 0 else {
            changedDuringRequiredRead = true
            return
        }
        guard profile != nil else { return await Task { await load() }.value }
        await read(keepingRows: true)
    }

    func select(_ name: String) async {
        guard name != profile else { return }
        show(name)
        await requireRead { await read() }
    }

    func perform(_ action: Action, on person: MessagingAccessPerson) async {
        guard writes[person.id] == nil else { return }
        writes[person.id] = action
        notice = nil
        var outcome: Notice?
        do {
            switch action {
            case .approve: try await client.approve(person)
            case .revoke: try await client.revoke(person)
            }
        } catch MessagingAccessFailure.hostTooOld {
            writes[person.id] = nil
            guard profile == person.id.profile else { return }
            readSerial += 1
            state = .unsupported
            return
        } catch {
            outcome = Self.notice(for: error, action, person)
        }
        guard profile == person.id.profile else {
            writes[person.id] = nil
            return
        }
        answeredWrites.insert(person.id)
        if let outcome { notice = outcome }
        await requireRead { await read() }
    }

    private func requireRead(_ read: () async -> Void) async {
        requiredReads += 1
        await read()
        requiredReads -= 1
        guard requiredReads == 0, changedDuringRequiredRead else { return }
        changedDuringRequiredRead = false
        await self.read(keepingRows: true)
    }

    private static func notice(for error: Error, _ action: Action, _ person: MessagingAccessPerson) -> Notice? {
        let name = person.displayName
        switch (error, action) {
        case (is CancellationError, _), (URLError.cancelled, _), (BotFailure.stale, _):
            return nil
        case (MessagingAccessFailure.alreadyGone, .approve):
            return .refused(String(localized: "The request from \(name) expired. They need to message again."))
        case (MessagingAccessFailure.alreadyGone, .revoke):
            return .refused(String(localized: "Approval for \(name) was already removed."))
        case (MessagingAccessFailure.noAnswer, .approve):
            return .unconfirmed(String(localized: "No answer from the host. Couldn't confirm whether \(name) was approved."))
        case (MessagingAccessFailure.noAnswer, .revoke):
            return .unconfirmed(String(localized: "No answer from the host. Couldn't confirm whether access for \(name) was revoked."))
        default:
            return .refused(error.localizedDescription)
        }
    }

    private func show(_ name: String) {
        profile = name
        state = .loading
        notice = nil
    }

    private func read(keepingRows: Bool = false) async {
        guard let profile else { return }
        readSerial += 1
        let serial = readSerial
        let settling = answeredWrites
        do {
            var names = platformNames[profile] ?? [:]
            if names.isEmpty { names = await client.platformNames(profile: profile) }
            let list = try await client.list(profile: profile, platformNames: names)
            guard serial == readSerial else { return }
            platformNames[profile] = names
            state = .loaded(list)
        } catch {
            guard serial == readSerial, !Task.isCancelled else { return }
            if error as? MessagingAccessFailure == .hostTooOld {
                state = .unsupported
            } else if case .loaded = state, keepingRows, settling.isEmpty {
                return
            } else {
                state = .failed(error.localizedDescription)
            }
        }
        for id in settling { writes[id] = nil }
        answeredWrites.subtract(settling)
    }
}
