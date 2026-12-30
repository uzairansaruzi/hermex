import Foundation

struct MessagingAccessPerson: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let profile: String
        let platform: String
        let user: String
    }

    let id: ID
    let name: String?
    let date: Date?
    var requestID: String?
    var platformName: String

    var displayName: String { name ?? id.user }

    init?(_ row: BotJSON, profile: String, date: Date?) {
        guard let platform = row["platform"].text, !platform.isEmpty,
              let user = row["user_id"].text, !user.isEmpty else { return nil }
        id = ID(profile: profile, platform: platform, user: user)
        let name = (row["user_name"].text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.name = name.isEmpty || name == user ? nil : name
        self.date = date
        requestID = row["request_id"].text.flatMap { $0.isEmpty ? nil : $0 }
        platformName = platform
    }
}

struct MessagingAccessList: Equatable, Sendable {
    let waiting: [MessagingAccessPerson]
    let approved: [MessagingAccessPerson]

    var isEmpty: Bool { waiting.isEmpty && approved.isEmpty }

    init(_ body: BotJSON, profile: String, platformNames: [String: String], now: Date = .now) {
        func named(_ person: MessagingAccessPerson) -> MessagingAccessPerson {
            var person = person
            person.platformName = platformNames[person.id.platform] ?? person.id.platform
            return person
        }
        let approved = (body["approved"].list ?? []).compactMap { row in
            MessagingAccessPerson(row, profile: profile, date: row["approved_at"].number.map(Date.init(timeIntervalSince1970:)))
        }
        let approvedIDs = Set(approved.map(\.id))
        let requests = (body["pending"].list ?? []).compactMap { row in
            MessagingAccessPerson(row, profile: profile, date: row["age_minutes"].number.map { now.addingTimeInterval(-max($0, 0) * 60) })
        }.filter { $0.requestID != nil && !approvedIDs.contains($0.id) }
        let newest = Dictionary(requests.map { ($0.id, $0) }) { first, second in
            (second.date ?? .distantPast) > (first.date ?? .distantPast) ? second : first
        }
        waiting = newest.values.map(named).sorted { ($0.date ?? .distantPast, $0.id.user) < ($1.date ?? .distantPast, $1.id.user) }
        self.approved = approved.map(named).sorted { ($0.date ?? .distantPast, $0.id.user) > ($1.date ?? .distantPast, $1.id.user) }
    }
}

enum MessagingAccessFailure: Error, Equatable {
    case hostTooOld
    case alreadyGone
    case noAnswer
}

@MainActor struct HermesMessagingAccessClient {
    let http: HermesConnection

    func list(profile: String, platformNames: [String: String]) async throws -> MessagingAccessList {
        MessagingAccessList(try Self.answer(try await http.reply(.messagingAccess(profile: profile))), profile: profile,
                            platformNames: platformNames)
    }

    func platformNames(profile: String) async -> [String: String] {
        let rows = (try? await http.json(.messagingPlatforms(profile: profile)))?["platforms"].list ?? []
        return Dictionary(rows.compactMap { row in
            guard let id = row["id"].text, let name = row["name"].text, !name.isEmpty else { return nil }
            return (id, name)
        }) { first, _ in first }
    }

    func approve(_ person: MessagingAccessPerson) async throws {
        try await write(.approveMessagingAccess(platform: person.id.platform, requestID: person.requestID ?? "", profile: person.id.profile),
                        goneDetail: "Pairing request or code not found or expired for platform '\(person.id.platform)'.")
    }

    func revoke(_ person: MessagingAccessPerson) async throws {
        try await write(.revokeMessagingAccess(platform: person.id.platform, userID: person.id.user, profile: person.id.profile),
                        goneDetail: "User \(person.id.user) not found in approved list for \(person.id.platform).")
    }

    private func write(_ rest: HermesREST, goneDetail: String) async throws {
        do {
            let reply = try await http.reply(rest)
            if reply.status == 404, let body = try? JSONDecoder().decode(BotJSON.self, from: reply.body),
               body["detail"].text == goneDetail {
                throw MessagingAccessFailure.alreadyGone
            }
            guard try Self.answer(reply)["ok"] == .bool(true) else { throw MessagingAccessFailure.noAnswer }
        } catch BotFailure.transport, BotFailure.rejected(502...504), BotFailure.rejected(520...530) {
            throw MessagingAccessFailure.noAnswer
        } catch let error as URLError where error.code != .cancelled {
            throw MessagingAccessFailure.noAnswer
        }
    }

    private static func answer(_ reply: (body: Data, status: Int)) throws -> BotJSON {
        let body = try? JSONDecoder().decode(BotJSON.self, from: reply.body)
        if reply.status == 405 || reply.status == 404 && body?.isMissingRoute == true { throw MessagingAccessFailure.hostTooOld }
        _ = try HermesConnection.accepted(reply)
        guard let body, body.fields != nil else { throw BotFailure.transport }
        return body
    }
}
