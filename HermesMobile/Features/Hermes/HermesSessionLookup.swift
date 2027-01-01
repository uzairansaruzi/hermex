import Foundation

extension HermesSessionDestination {
    init?(url: URL) {
        guard let items = HermesDeepLink.items(of: url, host: HermesDeepLink.sessionHost),
              let server = items["server"].flatMap(HermesDeepLink.linkServer),
              let key = items["id"]?.nonEmpty
        else { return nil }
        self.init(server: server,
                  profile: items[HermesDeepLink.profileQueryItem]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  key: key, opensParent: items[HermesDeepLink.subagentQueryItem] == "1")
    }
}

enum HermesSessionLinkOutcome: Equatable {
    case ignore
    case webui(WebuiPushDestination)
    case waitForSignIn(HermesSessionDestination)
    case switchServer(ServerAccount, HermesSessionDestination)
    case open(HermesSessionDestination)
}

@MainActor enum HermesSessionLinkRouter {
    static func resolve(_ destination: HermesSessionDestination, state: AuthManager.State,
                        servers: [ServerAccount]) -> HermesSessionLinkOutcome {
        guard let account = servers.first(where: { $0.id == destination.server.absoluteString }) else { return .ignore }
        guard account.kind == .hermes else {
            return .webui(WebuiPushDestination(server: destination.server, sessionID: destination.key))
        }
        guard state.server == destination.server else { return .switchServer(account, destination) }
        if case .loggedIn = state { return .open(destination) }
        return .waitForSignIn(destination)
    }
}

@MainActor enum HermesSessionLookup {
    enum Outcome: Equatable {
        case found(SessionSummary)
        case gone
        case ambiguous
        case room
    }

    static let lineageHopLimit = 8

    static func resolve(_ destination: HermesSessionDestination, on wire: any BotTransport) async throws -> Outcome {
        let key = destination.key
        var hits: [(profile: String, row: BotJSON)] = []
        switch destination.profile {
        case let profile? where !profile.isEmpty:
            if let row = try await exactRow(key, profile: profile, on: wire) { hits.append((profile, row)) }
        case .some:
            guard let profile = try await profiles(on: wire).first(where: \.isDefault)?.name else { throw BotFailure.unsupported }
            if let row = try await exactRow(key, profile: profile, on: wire) { hits.append((profile, row)) }
        case nil:
            let reads = try await profiles(on: wire).map { profile in
                Task { (profile.name, try await exactRow(key, profile: profile.name, on: wire)) }
            }
            try await withTaskCancellationHandler {
                for read in reads {
                    let (profile, row) = try await read.value
                    if let row { hits.append((profile, row)) }
                }
            } onCancel: {
                reads.forEach { $0.cancel() }
            }
        }
        guard var hit = hits.first else { return .gone }
        guard hits.count == 1 else { return .ambiguous }
        if destination.opensParent {
            if let delegator = hit.row.modelConfigText("_delegate_from"), !delegator.isEmpty {
                guard let row = try await exactRow(delegator, profile: hit.profile, on: wire) else { return .gone }
                hit.row = row
            } else if let parent = hit.row["parent_session_id"].text, !parent.isEmpty {
                guard let row = try await exactRow(parent, profile: hit.profile, on: wire),
                      row["end_reason"].text != "compression" else { return .gone }
                hit.row = row
            }
        }
        let row = try await listRow(hit.row, profile: hit.profile, on: wire)
        return row.isRoomSession ? .room : .found(row.summary(in: hit.profile))
    }

    private static func exactRow(_ key: String, profile: String, on wire: any BotTransport) async throws -> BotJSON? {
        guard let row = try await wire.sessionRow(key: key, profile: profile), row["id"].text == key,
              try decoded(row).belongs(to: profile) else { return nil }
        return row
    }

    private static func decoded(_ row: BotJSON) throws -> HermesSessionRow {
        try JSONDecoder().decode(HermesSessionRow.self, from: JSONEncoder().encode(row))
    }

    static func ownRow(_ key: String, profile: String, on wire: any BotTransport) async throws -> HermesSessionRow? {
        try await exactRow(key, profile: profile, on: wire).map(decoded)
    }

    fileprivate static func profiles(on wire: any BotTransport) async throws -> [(name: String, isDefault: Bool)] {
        guard let rows = try await wire.call(.profilesList(includeSessions: false))["profiles"].list else {
            throw BotFailure.unsupported
        }
        return rows.compactMap { row in
            guard let name = row["name"].text, !name.isEmpty else { return nil }
            return (name, row["is_default"].flag == true)
        }
    }

    private static func lineageRoot(of found: BotJSON, profile: String, on wire: any BotTransport) async throws -> BotJSON? {
        var top = found
        var hops = 0
        while let parent = top["parent_session_id"].text, !parent.isEmpty,
              let row = try await exactRow(parent, profile: profile, on: wire),
              row["end_reason"].text == "compression" {
            guard hops < lineageHopLimit else { return nil }
            top = row
            hops += 1
        }
        return top
    }

    private static func listRow(_ found: BotJSON, profile: String, on wire: any BotTransport) async throws -> HermesSessionRow {
        let own = try decoded(found)
        guard let top = try await lineageRoot(of: found, profile: profile, on: wire), top != found else { return own }
        let root = try decoded(top)
        return HermesSessionRow(
            id: own.id, title: own.title ?? root.title, preview: own.preview, lastActive: own.lastActive,
            startedAt: root.startedAt ?? own.startedAt, pinned: own.pinned, archived: own.archived, unread: own.unread,
            hidden: root.hidden ?? own.hidden, model: own.model, cwd: own.cwd, messageCount: own.messageCount,
            profile: own.profile, parentSessionID: own.parentSessionID, lineageRootID: root.id
        )
    }
}

@MainActor final class HermesRuntimeOwners {
    private struct Lookup: Hashable { let wire: ObjectIdentifier; let key: String; let profile: String; let runtimes: Set<String> }

    private static let concurrentLookups = 4
    var profiles: Set<String> = []
    private var ruledOutProfiles: [String: Set<String>] = [:]
    private var provedProfiles: [String: String] = [:]
    private var lookups: [Lookup: Task<Bool, Never>] = [:]
    private var busySlots = 0
    private var slotQueue: [CheckedContinuation<Void, Never>] = []

    func update(listing items: [BotJSON]) {
        let live = Set(items.compactMap { $0["id"].text })
        ruledOutProfiles = ruledOutProfiles.filter { live.contains($0.key) }
        provedProfiles = provedProfiles.filter { live.contains($0.key) }
    }

    func keepingProved(_ items: [BotJSON], owners: [String: HermesSessionOwner]) -> [BotJSON] {
        items.filter { item in
            guard let wait = Self.wait(item, owners: owners) else { return true }
            guard let runtime = wait.runtime, isProved(runtime, of: wait.owner) else { return false }
            provedProfiles[runtime] = wait.owner.profile
            return true
        }
    }

    func unproven(_ items: [BotJSON], owners: [String: HermesSessionOwner]) -> [HermesSessionOwner: [String]] {
        let waits = items.compactMap { Self.wait($0, owners: owners) }.filter { wait in
            !isProved(wait.runtime, of: wait.owner) && !belongsElsewhere(wait.runtime, than: wait.owner)
        }
        return Dictionary(grouping: waits, by: \.owner).mapValues { $0.compactMap(\.runtime) }
    }

    func prove(_ waits: [HermesSessionOwner: [String]], on wire: any BotTransport,
               whenChecked: @escaping @MainActor (HermesSessionOwner) async -> Void) async {
        guard !profiles.isEmpty else { return }
        for (lookup, task) in lookups where lookup.wire != ObjectIdentifier(wire) { task.cancel() }
        await withTaskGroup(of: Void.self) { group in
            for (owner, runtimes) in waits {
                group.addTask { @MainActor in
                    await self.ruleOutOthers(than: owner, for: runtimes, on: wire)
                    await whenChecked(owner)
                }
            }
        }
    }

    private func isProved(_ runtime: String?, of owner: HermesSessionOwner) -> Bool {
        guard let runtime, !profiles.isEmpty, !belongsElsewhere(runtime, than: owner) else { return false }
        return unchecked(runtime, of: owner).isEmpty
    }

    private func belongsElsewhere(_ runtime: String?, than owner: HermesSessionOwner) -> Bool {
        guard let runtime else { return false }
        let ruledOut = ruledOutProfiles[runtime] ?? []
        if let proved = provedProfiles[runtime], proved != owner.profile, !profiles.contains(proved), !ruledOut.contains(proved) { return true }
        return ruledOut.contains(owner.profile)
    }

    private func unchecked(_ runtime: String, of owner: HermesSessionOwner) -> Set<String> {
        profiles.subtracting([owner.profile]).subtracting(ruledOutProfiles[runtime] ?? [])
    }

    private func ruleOutOthers(than owner: HermesSessionOwner, for runtimes: [String], on wire: any BotTransport) async {
        for profile in Set(runtimes.flatMap { unchecked($0, of: owner) }).sorted() {
            guard !Task.isCancelled else { return }
            let lookup = Lookup(wire: ObjectIdentifier(wire), key: owner.key, profile: profile, runtimes: Set(runtimes))
            guard await isAbsent(lookup, on: wire) else { return }
            if runtimes.contains(where: { provedProfiles[$0] == profile }), await !Self.isListed(profile, on: wire) { return }
            for runtime in runtimes { ruledOutProfiles[runtime, default: []].insert(profile) }
        }
        for runtime in runtimes where isProved(runtime, of: owner) { provedProfiles[runtime] = owner.profile }
    }

    private func isAbsent(_ lookup: Lookup, on wire: any BotTransport) async -> Bool {
        let task = lookups[lookup] ?? Task {
            await takeSlot()
            defer { freeSlot() }
            return (try? await Self.isAbsent(lookup.key, from: lookup.profile, on: wire)) == true
        }
        lookups[lookup] = task
        defer { lookups[lookup] = nil }
        return await task.value
    }

    private func takeSlot() async {
        guard busySlots >= Self.concurrentLookups else { return busySlots += 1 }
        await withCheckedContinuation { slotQueue.append($0) }
    }

    private func freeSlot() {
        if slotQueue.isEmpty { busySlots -= 1 } else { slotQueue.removeFirst().resume() }
    }

    private static func wait(_ item: BotJSON, owners: [String: HermesSessionOwner]) -> (owner: HermesSessionOwner, runtime: String?)? {
        guard BotLiveStatus(wire: item["status"].text) == .waiting,
              let owner = item["session_key"].text.flatMap({ owners[$0] }) else { return nil }
        return (owner, item["id"].text?.nonEmpty)
    }

    private static func isListed(_ profile: String, on wire: any BotTransport) async -> Bool {
        (try? await HermesSessionLookup.profiles(on: wire).contains { $0.name == profile }) == true
    }

    private static func isAbsent(_ key: String, from profile: String, on wire: any BotTransport) async throws -> Bool {
        guard let row = try await wire.sessionRowProvingAbsence(key: key, profile: profile) else { return true }
        guard let id = row["id"].text, row["profile"].text == profile else { return false }
        return id != key && id.hasPrefix(key)
    }
}
