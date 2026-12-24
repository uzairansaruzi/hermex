import CryptoKit
import Foundation
import Observation

@MainActor @Observable final class DeviceAccess {
    static let shared = DeviceAccess(keychain: KeychainStore(), sources: DeviceSources())

    private static let revocationLimit: Duration = .seconds(4)

    private struct Record: Codable {
        struct Entry: Codable {
            var share = DeviceAccessShare()
            var needsSync = false
        }

        struct Write: Codable {
            var startedAt = Date()
            var answer: DeviceAccessAnswer?
        }

        var deviceID = UUID().uuidString.lowercased()
        var token = SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        var profiles: [String: Entry] = [:]
        var writes: [String: Write] = [:]

        enum CodingKeys: String, CodingKey {
            case deviceID, token, profiles
            case writes = "additions"
        }
    }

    private(set) var revision = 0
    @ObservationIgnored let sources: DeviceSources
    @ObservationIgnored private let keychain: any KeychainStoring
    @ObservationIgnored private var changes: [String: Int] = [:]
    @ObservationIgnored private var registrations: [URL: Task<Void, Error>] = [:]

    init(keychain: any KeychainStoring, sources: DeviceSources) {
        self.keychain = keychain
        self.sources = sources
    }

    func share(server: URL, profile: String) -> DeviceAccessShare {
        _ = revision
        return record(server)?.profiles[profile]?.share ?? DeviceAccessShare()
    }

    struct Standing: Equatable {
        let share: DeviceAccessShare
        let change: Int
    }

    func standing(server: URL, profile: String) -> Standing {
        Standing(share: share(server: server, profile: profile), change: changes[Self.key(server, profile), default: 0])
    }

    func needsSync(server: URL, profile: String) -> Bool {
        _ = revision
        return record(server)?.profiles[profile]?.needsSync ?? false
    }

    func sharingProfiles(server: URL) -> [String] {
        _ = revision
        return (record(server)?.profiles ?? [:]).filter(\.value.share.sharesAnything).keys.sorted()
    }

    func activeProfiles(server: URL) -> [String] {
        _ = revision
        return (record(server)?.profiles ?? [:]).filter { $0.value.share.sharesAnything || $0.value.needsSync }.keys.sorted()
    }

    func credential(server: URL) -> HermesDeviceAccessClient.Credential? {
        record(server).map { .init(deviceID: $0.deviceID, token: $0.token) }
    }

    func settle(server: URL) async { _ = await registrations[server]?.result }

    func change(to wanted: DeviceAccessShare, server: URL, profile: String, client: HermesDeviceAccessClient) async throws {
        let key = Self.key(server, profile)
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

    enum Write: Equatable {
        case new
        case unfinished
        case answered(DeviceAccessAnswer)
    }

    func write(_ requestID: String, server: URL) -> Write {
        guard let write = record(server)?.writes[requestID] else { return .new }
        return write.answer.map(Write.answered) ?? .unfinished
    }

    func startWrite(_ requestID: String, server: URL) throws {
        guard var record = try stored(server), record.writes[requestID] == nil else { throw BotFailure.stale }
        let dayAgo = Date().addingTimeInterval(-86_400)
        record.writes = record.writes.filter { $0.value.startedAt > dayAgo }
        record.writes[requestID] = .init()
        try save(record, server: server)
    }

    func finishWrite(_ requestID: String, with answer: DeviceAccessAnswer, server: URL) {
        guard var record = record(server) else { return }
        record.writes[requestID]?.answer = answer
        try? save(record, server: server)
    }

    private func register(_ share: DeviceAccessShare, server: URL, profile: String, client: HermesDeviceAccessClient,
                          isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard let credential = credential(server: server) else { throw BotFailure.stale }
        let ids = share.sharesCalendar ? share.calendarIDs : []
        let calendars = await sources.calendar.calendars().filter { ids.contains($0.id) }
        try await client.register(.object([
            "name": .string("Hermex"),
            "token": .string(credential.token),
            "grants": .array(share.grants.map(BotJSON.string)),
            "features": .array([.string("reminders.query"), .string("reminders.update")]),
            "scope": .object([
                "calendar_ids": .array(ids.sorted().map(BotJSON.string)),
                "calendars": .array(calendars.map {
                    .object(["id": .string($0.id), "title": .string($0.title), "writable": .bool($0.isWritable)])
                }),
                "health_metrics": .array(share.healthMetrics.map(\.rawValue).sorted().map(BotJSON.string)),
                "health_write_metrics": .array(share.loggedHealthMetrics.map(\.rawValue).sorted().map(BotJSON.string)),
                "contact_fields": .array(share.contactFields.map(\.rawValue).sorted().map(BotJSON.string))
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

    private static func key(_ server: URL, _ profile: String) -> String { "\(server.absoluteString)|\(profile)" }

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
