import Foundation
import Observation

struct HermesTeammateDelivery: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case queued, pickedUp, working, inProgress
        case waitingOnYou(_ kind: String?)
        case failed(_ reason: String?, _ detail: String?)

        init(_ row: BotJSON) {
            switch row["state"].text {
            case "queued": self = .queued
            case "claimed": self = .pickedUp
            case "working": self = .working
            case "waiting_on_you": self = .waitingOnYou(row["waiting_on"].text)
            case "failed": self = .failed(row["reason"].text, row["error"].text)
            default: self = .inProgress
            }
        }
    }

    let id: String
    let target: String
    let handle: String?
    let state: State
    let since: Date?
    let preview: String?

    init?(_ row: BotJSON) {
        guard let id = row["delivery_id"].text?.nonEmpty, let target = row["target"].text?.nonEmpty else { return nil }
        self.id = id
        self.target = target
        handle = row["target_handle"].text?.nonEmpty
        state = State(row)
        since = row["since"].number.map(Date.init(timeIntervalSince1970:))
        preview = row["preview"].text?.nonEmpty
    }

    var needsYou: Bool {
        if case .waitingOnYou = state { return true }
        return false
    }

    var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    var isOngoing: Bool { !needsYou && !hasFailed }
}

@MainActor struct TeammateDismissals {
    let connectionID: UUID
    let profile: String
    var defaults: UserDefaults = .standard

    private var key: String { "hermesTeammateDismissals.\(connectionID.uuidString).\(profile)" }

    func load() -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    func save(_ ids: Set<String>) {
        if ids.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(ids.sorted(), forKey: key) }
    }
}

@MainActor @Observable final class HermesTeammateWaits {
    private static let refreshInterval = Duration.seconds(5)
    private static let maximumEmptyRetries = 3
    private static let promptRosterReads = 4
    private static let slowRosterInterval = 12

    private var rows: [HermesTeammateDelivery] = []
    private var dismissed: Set<String>
    private var failedReads = 0
    private(set) var unopenedTaps = 0
    @ObservationIgnored private var startedReads = 0
    @ObservationIgnored private var installedRead = 0
    private var completedLookups: Set<String> = []
    @ObservationIgnored private var unresolvedReads = 0
    @ObservationIgnored private var unresolvedTargets: Set<String> = []
    @ObservationIgnored private let engine: HermesConversation
    @ObservationIgnored private let settings: HermesChatSettings
    @ObservationIgnored private let dismissals: TeammateDismissals

    init(engine: HermesConversation, settings: HermesChatSettings, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.settings = settings
        dismissals = TeammateDismissals(connectionID: engine.connection.id, profile: engine.target.profile, defaults: defaults)
        dismissed = dismissals.load()
    }

    var needingYou: [HermesTeammateDelivery] { rows.filter(\.needsYou) }
    var failed: [HermesTeammateDelivery] { rows.filter { $0.hasFailed && !dismissed.contains($0.id) } }
    var ongoing: [HermesTeammateDelivery] { rows.filter(\.isOngoing) }
    var isEmpty: Bool { needingYou.isEmpty && failed.isEmpty && ongoing.isEmpty }

    var isStale: Bool {
        failedReads > 0 || (engine.connectionState == .disconnected && !engine.isReconnecting)
    }

    var generation: Int? { engine.connectionState == .connected ? engine.generation : nil }

    func teammate(for delivery: HermesTeammateDelivery) -> BotProfile? {
        guard delivery.target != engine.target.profile else { return nil }
        let matches = settings.bots.filter { $0.id == delivery.target }
        return matches.count == 1 ? matches.first : nil
    }

    func isMissing(_ delivery: HermesTeammateDelivery) -> Bool {
        settings.hasReadRoster && teammate(for: delivery) == nil && !unknownTargets.contains(delivery.target)
    }

    func watch(whileTurnRuns isTurnRunning: Bool) async {
        unresolvedReads = 0
        await refresh()
        while !Task.isCancelled, isSupported,
              isTurnRunning || rows.contains(where: { !$0.hasFailed }) || retriesFailedRead || awaitsRoster {
            do { try await Task.sleep(for: Self.refreshInterval) } catch { return }
            await refresh()
        }
    }

    private var retriesFailedRead: Bool {
        failedReads > 0 && (!isEmpty || failedReads <= Self.maximumEmptyRetries)
    }

    private var awaitsRoster: Bool {
        !unknownTargets.isEmpty && unresolvedReads < Self.promptRosterReads
    }

    func refresh() async {
        if await readDeliveries() { await lookUpNewTeammates() }
    }

    func teammateToOpen(for delivery: HermesTeammateDelivery) async -> BotProfile? {
        let attempt = generation
        let wasRead = await readDeliveries()
        guard !Task.isCancelled, generation == attempt else { return nil }
        if wasRead, !dismissed.contains(delivery.id),
           let current = rows.first(where: { $0.id == delivery.id }), current.target == delivery.target,
           let teammate = teammate(for: current) {
            return teammate
        }
        unopenedTaps += 1
        return nil
    }

    private func readDeliveries() async -> Bool {
        guard isSupported, let attempt = generation else { return false }
        startedReads += 1
        let read = startedReads
        let sender = engine.target.profile
        do {
            let reply = try await engine.request(.botDeliveryList(profile: sender), attempt: attempt)
            guard let listed = reply["deliveries"].list, reply["sender"].text.map({ $0 == sender }) ?? true else {
                throw BotFailure.unsupported
            }
            if read > installedRead {
                installedRead = read
                install(listed.compactMap(HermesTeammateDelivery.init))
            }
            return true
        } catch {
            guard !Task.isCancelled, engine.generation == attempt, read > installedRead else { return false }
            if error as? BotFailure == .rejected(-32601) {
                rows = []
                failedReads = 0
            } else {
                failedReads += 1
            }
            return false
        }
    }

    func dismiss(_ delivery: HermesTeammateDelivery) {
        guard delivery.hasFailed else { return }
        dismissed.insert(delivery.id)
        dismissals.save(dismissed)
    }

    private var isSupported: Bool { !engine.wire.unavailableMethods.contains("bot_delivery.list") }

    private func install(_ next: [HermesTeammateDelivery]) {
        if next != rows { rows = next }
        if failedReads > 0 { failedReads = 0 }
        let stillListed = completedLookups.intersection(next.map(\.target))
        if stillListed != completedLookups { completedLookups = stillListed }
        let listed = dismissed.intersection(next.map(\.id))
        if listed != dismissed {
            dismissed = listed
            dismissals.save(listed)
        }
    }

    private var unknownTargets: Set<String> {
        Set((needingYou + failed + ongoing).map(\.target))
            .subtracting(settings.bots.map(\.id)).subtracting(completedLookups)
    }

    private func lookUpNewTeammates() async {
        let unknown = unknownTargets
        if !unknown.isSubset(of: unresolvedTargets) { unresolvedReads = 0 }
        unresolvedTargets = unknown
        guard !unknown.isEmpty else { return }
        unresolvedReads += 1
        let chatMayStillBeReadingRoster = !settings.hasReadRoster && unresolvedReads == 1
        let isDue = unresolvedReads <= Self.promptRosterReads || unresolvedReads.isMultiple(of: Self.slowRosterInterval)
        guard isDue, !chatMayStillBeReadingRoster else { return }
        guard await settings.refreshProfiles(), !Task.isCancelled else { return }
        completedLookups.formUnion(unknown.intersection(rows.map(\.target)))
    }
}
