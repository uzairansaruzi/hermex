import CryptoKit
import Foundation
import Observation

struct DeviceAccessShare: Codable, Equatable, Sendable {
    var readsCalendars = false
    var addsEvents = false
    var calendarIDs: Set<String> = []

    var sharesCalendar: Bool { (readsCalendars || addsEvents) && !calendarIDs.isEmpty }

    func narrowed(to other: DeviceAccessShare) -> DeviceAccessShare {
        DeviceAccessShare(readsCalendars: readsCalendars && other.readsCalendars, addsEvents: addsEvents && other.addsEvents,
                          calendarIDs: calendarIDs.intersection(other.calendarIDs))
    }

    var grants: [String] {
        guard sharesCalendar else { return [] }
        return (readsCalendars ? ["calendar.read"] : []) + (addsEvents ? ["calendar.write"] : [])
    }
}

@MainActor @Observable final class DeviceAccess {
    static let shared = DeviceAccess(keychain: KeychainStore(), calendar: EventKitCalendar())

    private static let revocationLimit: Duration = .seconds(4)

    private struct Record: Codable {
        struct Entry: Codable {
            var share = DeviceAccessShare()
            var needsSync = false
        }

        struct Addition: Codable {
            var startedAt = Date()
            var answer: DeviceAccessAnswer?
        }

        var deviceID = UUID().uuidString.lowercased()
        var token = SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        var profiles: [String: Entry] = [:]
        var additions: [String: Addition] = [:]
    }

    private(set) var revision = 0
    @ObservationIgnored let calendar: any DeviceCalendar
    @ObservationIgnored private let keychain: any KeychainStoring
    @ObservationIgnored private var changes: [String: Int] = [:]
    @ObservationIgnored private var registrations: [URL: Task<Void, Error>] = [:]

    init(keychain: any KeychainStoring, calendar: any DeviceCalendar) {
        self.keychain = keychain
        self.calendar = calendar
    }

    func share(server: URL, profile: String) -> DeviceAccessShare {
        _ = revision
        return record(server)?.profiles[profile]?.share ?? DeviceAccessShare()
    }

    func needsSync(server: URL, profile: String) -> Bool {
        _ = revision
        return record(server)?.profiles[profile]?.needsSync ?? false
    }

    func sharingProfiles(server: URL) -> [String] {
        _ = revision
        return (record(server)?.profiles ?? [:]).filter(\.value.share.sharesCalendar).keys.sorted()
    }

    func activeProfiles(server: URL) -> [String] {
        _ = revision
        return (record(server)?.profiles ?? [:]).filter { $0.value.share.sharesCalendar || $0.value.needsSync }.keys.sorted()
    }

    func credential(server: URL) -> HermesDeviceAccessClient.Credential? {
        record(server).map { .init(deviceID: $0.deviceID, token: $0.token) }
    }

    func settle(server: URL) async { _ = await registrations[server]?.result }

    func change(to wanted: DeviceAccessShare, server: URL, profile: String, client: HermesDeviceAccessClient) async throws {
        let key = "\(server.absoluteString)|\(profile)"
        let change = changes[key, default: 0] + 1
        changes[key] = change
        var record = try stored(server) ?? Record()
        let old = record.profiles[profile]?.share ?? DeviceAccessShare()
        record.profiles[profile] = .init(share: old.narrowed(to: wanted), needsSync: true)
        try save(record, server: server)
        try await inOrder(on: server) { [self] in
            guard changes[key] == change, var record = self.record(server) else { return }
            record.profiles[profile, default: .init()].needsSync = true
            try save(record, server: server)
            try await register(wanted, server: server, profile: profile, client: client) { self.changes[key] == change }
        }
    }

    func syncIfNeeded(server: URL, profile: String, client: HermesDeviceAccessClient, force: Bool = false) async throws {
        try await inOrder(on: server) { [self] in
            guard force || needsSync(server: server, profile: profile), record(server) != nil else { return }
            let share = share(server: server, profile: profile)
            try await register(share, server: server, profile: profile, client: client) {
                self.share(server: server, profile: profile) == share
            }
        }
    }

    func revokeAll(server: URL) async {
        let profiles = activeProfiles(server: server)
        guard !profiles.isEmpty, let connection = try? BotConnectionStore(keychain: keychain).load(server: server) else { return }
        let http = HermesConnections.shared.ownConnection(for: connection, server: server)
        let client = HermesDeviceAccessClient(http: http)
        let revocations = profiles.map { profile in
            Task { try await change(to: DeviceAccessShare(), server: server, profile: profile, client: client) }
        }
        let (finished, finish) = AsyncStream.makeStream(of: Never.self)
        Task {
            for revocation in revocations { _ = await revocation.result }
            finish.finish()
        }
        let expiry = Task {
            try await Task.sleep(for: Self.revocationLimit)
            finish.finish()
        }
        for await _ in finished {}
        expiry.cancel()
        revocations.forEach { $0.cancel() }
        HermesConnections.shared.retire(own: http, server: server)
    }

    static func removeAll(server: URL, in keychain: any KeychainStoring) throws {
        try keychain.delete(.deviceAccess, scope: server.absoluteString)
    }

    enum Addition: Equatable {
        case new
        case unfinished
        case answered(DeviceAccessAnswer)
    }

    func addition(_ requestID: String, server: URL) -> Addition {
        guard let addition = record(server)?.additions[requestID] else { return .new }
        return addition.answer.map(Addition.answered) ?? .unfinished
    }

    func startAddition(_ requestID: String, server: URL) throws {
        guard var record = try stored(server), record.additions[requestID] == nil else { throw BotFailure.stale }
        let dayAgo = Date().addingTimeInterval(-86_400)
        record.additions = record.additions.filter { $0.value.startedAt > dayAgo }
        record.additions[requestID] = .init()
        try save(record, server: server)
    }

    func finishAddition(_ requestID: String, with answer: DeviceAccessAnswer, server: URL) {
        guard var record = record(server) else { return }
        record.additions[requestID]?.answer = answer
        try? save(record, server: server)
    }

    private func register(_ share: DeviceAccessShare, server: URL, profile: String, client: HermesDeviceAccessClient,
                          isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard let credential = credential(server: server) else { throw BotFailure.stale }
        let ids = share.sharesCalendar ? share.calendarIDs : []
        let calendars = await calendar.calendars().filter { ids.contains($0.id) }
        try await client.register(.object([
            "name": .string("Hermex"),
            "token": .string(credential.token),
            "grants": .array(share.grants.map(BotJSON.string)),
            "features": .array([]),
            "scope": .object([
                "calendar_ids": .array(ids.sorted().map(BotJSON.string)),
                "calendars": .array(calendars.map {
                    .object(["id": .string($0.id), "title": .string($0.title), "writable": .bool($0.isWritable)])
                }),
                "health_metrics": .array([]), "health_write_metrics": .array([]), "contact_fields": .array([])
            ])
        ]), as: credential, profile: profile) { guard isCurrent() else { throw BotFailure.stale } }
        guard isCurrent(), var record = record(server), record.deviceID == credential.deviceID else { return }
        record.profiles[profile] = share == DeviceAccessShare() ? nil : .init(share: share, needsSync: false)
        try save(record, server: server)
    }

    private func inOrder(on server: URL, _ work: @escaping @MainActor () async throws -> Void) async throws {
        let task = Task { [previous = registrations[server]] in
            _ = await previous?.result
            try Task.checkCancellation()
            try await work()
        }
        registrations[server] = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func record(_ server: URL) -> Record? { (try? stored(server)) ?? nil }

    private func stored(_ server: URL) throws -> Record? {
        guard let value = try keychain.load(.deviceAccess, scope: server.absoluteString) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: Data(value.utf8))
    }

    private func save(_ record: Record, server: URL) throws {
        let data = try JSONEncoder().encode(record)
        try keychain.save(String(decoding: data, as: UTF8.self), forKey: .deviceAccess, scope: server.absoluteString)
        revision += 1
    }
}
