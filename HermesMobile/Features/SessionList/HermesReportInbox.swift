import Foundation

struct HermesSessionOwner: Hashable {
    let profile: String
    let key: String
}

struct HermesReport: Equatable, Identifiable {
    let id: HermesSessionOwner
    let taskName: String
    let preview: String?
    let deliveredAt: Double?
    let isRunning: Bool
    var unread: Bool

    init?(_ item: BotJSON, profile: String) {
        guard let key = item["session_id"].text, !key.isEmpty else { return nil }
        id = HermesSessionOwner(profile: profile, key: key)
        taskName = item["job_name"].text ?? ""
        preview = item["preview"].text.flatMap { $0.isEmpty ? nil : $0 }
        deliveredAt = item["delivered_at"].number.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        isRunning = item["running"].flag == true
        unread = item["unread"].flag == true
    }

    func summary(loaded: SessionSummary?) -> SessionSummary {
        SessionSummary(
            sessionId: id.key, title: taskName, workspace: loaded?.workspace, model: loaded?.model, lastMessageAt: deliveredAt,
            pinned: loaded?.pinned, archived: loaded?.archived, profile: id.profile, sessionSource: "cron",
            parentSessionId: loaded?.parentSessionId,
            hermes: SessionSummary.Hermes(lineageRoot: loaded?.hermes?.lineageRoot ?? id.key, unread: unread, preview: preview)
        )
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [taskName, preview ?? "", id.profile].contains { $0.localizedStandardContains(query) }
    }
}

struct HermesReportList: Equatable {
    var reports: [HermesReport]
    var unreadCount: Int

    init(_ reply: BotJSON, profile: String) throws {
        guard let items = reply["items"].list else { throw BotFailure.unsupported }
        var seen = Set<HermesSessionOwner>()
        reports = items.compactMap { HermesReport($0, profile: profile) }.filter { seen.insert($0.id).inserted }
        unreadCount = max(reply["unread_count"].integer ?? 0, reports.count(where: \.unread))
    }

    mutating func settle(_ owner: HermesSessionOwner, unread: Bool) {
        guard let index = reports.firstIndex(where: { $0.id == owner }), reports[index].unread != unread else { return }
        reports[index].unread = unread
        unreadCount = max(unreadCount + (unread ? 1 : -1), 0)
    }
}

@MainActor @Observable final class HermesReportInbox {
    private(set) var isOffered = false
    private(set) var hasRead = false
    private(set) var reports: [HermesReport] = []
    private(set) var hostUnreadCount = 0
    private(set) var failedProfiles: [String] = []
    @ObservationIgnored var isShowing = false
    @ObservationIgnored private var lists: [String: HermesReportList] = [:]
    @ObservationIgnored private var settledWrites = 0

    func holds(_ owner: HermesSessionOwner) -> Bool {
        lists[owner.profile]?.reports.contains { $0.id == owner } == true
    }

    func hasReports(in profile: String) -> Bool? {
        failedProfiles.contains(profile) ? nil : lists[profile].map { !$0.reports.isEmpty }
    }

    func settle(_ owner: HermesSessionOwner, unread: Bool) {
        settledWrites += 1
        lists[owner.profile]?.settle(owner, unread: unread)
        publish()
    }

    func clear() {
        lists = [:]
        if !failedProfiles.isEmpty { failedProfiles = [] }
        if hasRead { hasRead = false }
        publish()
    }

    func withdraw() {
        clear()
        if isOffered { isOffered = false }
    }

    func read(_ profiles: [String], ask: (String) async throws -> BotJSON) async -> Bool {
        lists = lists.filter { profiles.contains($0.key) }
        var failed: [String] = []
        for profile in profiles {
            do {
                var settled: Int
                var list: HermesReportList
                repeat {
                    settled = settledWrites
                    list = try HermesReportList(try await ask(profile), profile: profile)
                    guard !Task.isCancelled else { return true }
                } while settled != settledWrites
                lists[profile] = list
                if !isOffered { isOffered = true }
                publish()
            } catch {
                guard !Task.isCancelled else { return true }
                if error as? BotFailure == .rejected(-32601) {
                    withdraw()
                    return false
                }
                failed.append(profile)
            }
        }
        if !isOffered { isOffered = true }
        if failedProfiles != failed { failedProfiles = failed }
        if !hasRead { hasRead = true }
        publish()
        return true
    }

    private func publish() {
        let merged = lists.values.flatMap(\.reports).sorted {
            ($0.deliveredAt ?? 0, $0.id.key, $0.id.profile) > ($1.deliveredAt ?? 0, $1.id.key, $1.id.profile)
        }
        if reports != merged { reports = merged }
        let count = lists.values.reduce(0) { $0 + $1.unreadCount }
        if hostUnreadCount != count { hostUnreadCount = count }
    }
}
