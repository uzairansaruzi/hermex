import Foundation
import SwiftUI

struct HermesSessionReference: Hashable {
    struct Match: Equatable {
        let range: NSRange
        let reference: HermesSessionReference
    }

    let profile: String?
    let key: String

    static let marker = "@session:"
    private static let urlScheme = "hermex-session"
    private static let bareCharacters = "A-Za-z0-9._:@%+/=-"
    private static let token = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_/=&?%#+@-])(?<!\\]\\()@session:"
            + "(?:`([^`\\n]+)`|\"([^\"\\n]+)\"|'([^'\\n]+)'|([\(bareCharacters)]*[A-Za-z0-9_%+=-])(?![A-Za-z0-9_%+=/-]))"
    )

    private static let markdownLink = try! NSRegularExpression(
        pattern: "\\[(?:[^\\[\\]\\n]|\\[[^\\[\\]\\n]*\\])*\\](?:\\([^)\\n]*\\)|\\[[^\\]\\n]*\\])"
    )

    init(profile: String?, key: String) {
        self.profile = profile
        self.key = key
    }

    private init?(value: String) {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty }), let key = parts.last else { return nil }
        self.init(profile: parts.count == 2 ? parts[0] : nil, key: key)
    }

    init?(url: URL) {
        guard url.scheme == Self.urlScheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let key = items.first(where: { $0.name == "id" })?.value, !key.isEmpty else { return nil }
        self.init(profile: items.first { $0.name == "profile" }?.value, key: key)
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.urlScheme
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "id", value: key)]
            + (profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? [])
        return components.url
    }

    var source: String {
        let value = [profile, key].compactMap { $0 }.joined(separator: "/")
        let bare = "^[\(Self.bareCharacters)]*[A-Za-z0-9_%+=-]$"
        return Self.marker + (value.range(of: bare, options: .regularExpression) == nil ? "`\(value)`" : value)
    }

    static func matches(in text: String) -> [Match] {
        guard text.contains(marker) else { return [] }
        let string = text as NSString
        return token.matches(in: text, range: NSRange(location: 0, length: string.length)).compactMap { match in
            guard let value = (1...4).map(match.range(at:)).first(where: { $0.location != NSNotFound }),
                  let reference = HermesSessionReference(value: string.substring(with: value)) else { return nil }
            return Match(range: match.range, reference: reference)
        }
    }

    static func proseMatches(in text: String) -> [Match] {
        let matches = matches(in: text)
        guard !matches.isEmpty else { return [] }
        var literal = markdownLink.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
        var offset = 0
        for line in MarkdownCodeScanner.lines(in: text) {
            let length = line.text.utf16.count
            if line.isFenced {
                literal.append(NSRange(location: offset, length: length))
            } else {
                literal += MarkdownCodeScanner.inlineCodeRanges(in: line.text).map {
                    let range = NSRange($0, in: line.text)
                    return NSRange(location: offset + range.location, length: range.length)
                }
            }
            offset += length
        }
        return matches.filter { match in !literal.contains { NSLocationInRange(match.range.location, $0) } }
    }

    static func references(in draft: String, isComplete: Bool) -> [HermesSessionReference] {
        let length = draft.utf16.count
        return proseMatches(in: draft).filter { isComplete || $0.range.upperBound < length }.map(\.reference)
    }
}

struct HermesSessionCard: Equatable, Identifiable {
    let key: String
    let lineageRoot: String
    var title: String
    var workspace: String?
    let lastActive: Date?
    private var showsKey = false

    var id: String { lineageRoot }

    init?(_ session: SessionSummary) {
        guard let key = session.sessionId, !key.isEmpty else { return nil }
        self.key = key
        lineageRoot = session.hermes?.lineageRoot ?? key
        title = session.title ?? session.hermes?.preview ?? String(localized: "Untitled Session")
        workspace = session.workspace.flatMap { $0.isEmpty ? nil : $0.lastPathComponentFallback }
        lastActive = session.lastMessageAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var activity: String? {
        lastActive.map {
            Calendar.current.isDateInToday($0)
                ? $0.formatted(date: .omitted, time: .shortened)
                : Self.dayFormatter.string(from: $0)
        }
    }

    private var details: [String?] { [workspace, activity] + (showsKey ? [key] : []) }

    var subtitle: String { details.compactMap { $0 }.joined(separator: " · ") }

    var spokenLabel: String {
        ([title, String(localized: "Session")] + details).compactMap { $0 }.joined(separator: ", ")
    }

    private func namesakes(among cards: some Collection<HermesSessionCard>) -> [HermesSessionCard] {
        cards.filter {
            $0.lineageRoot != lineageRoot && $0.title.compare(title, options: .caseInsensitive) == .orderedSame
        }
    }

    func distinguished(among cards: some Collection<HermesSessionCard>) -> HermesSessionCard {
        var card = self
        card.showsKey = namesakes(among: cards).contains { $0.workspace == workspace && $0.activity == activity }
        return card
    }

    func label(among cards: some Collection<HermesSessionCard>) -> String {
        let namesakes = namesakes(among: cards)
        guard !namesakes.isEmpty else { return title }
        let distinction: String
        if let workspace, !namesakes.contains(where: { $0.workspace == workspace }) {
            distinction = workspace
        } else if let activity, !namesakes.contains(where: { $0.activity == activity }) {
            distinction = activity
        } else {
            distinction = key
        }
        return "\(title) · \(distinction)"
    }
}

struct HermesSessionReferenceCatalog: Equatable {
    struct Entry: Equatable {
        let label: String
        let spokenLabel: String
        let isAvailable: Bool

        static func unavailable(_ key: String) -> Entry {
            let label = String(localized: "Unavailable Session \(String(key.prefix(8)))")
            return Entry(label: label, spokenLabel: label, isAvailable: false)
        }
    }

    let profile: String
    var entries: [String: Entry] = [:]

    func entry(for reference: HermesSessionReference) -> Entry? {
        guard (reference.profile ?? profile) == profile else { return .unavailable(reference.key) }
        return entries[reference.key]
    }
}

@MainActor
@Observable
final class HermesSessionReferences {
    private(set) var catalog: HermesSessionReferenceCatalog
    private var found: (query: String, cards: [HermesSessionCard]) = ("", [])

    @ObservationIgnored private let server: URL
    @ObservationIgnored private let wire: any BotTransport
    @ObservationIgnored private let searchDelay: Duration
    @ObservationIgnored private let currentKeys: @MainActor () -> Set<String>
    @ObservationIgnored private let didChange: @MainActor () -> Void
    @ObservationIgnored private var cards: [String: HermesSessionCard] = [:]
    @ObservationIgnored private var resolved: [String: Resolution] = [:]
    @ObservationIgnored private var recents: [HermesSessionRow]?
    @ObservationIgnored private var recentsLoad: Task<(rows: [HermesSessionRow], asked: Int)?, Never>?
    @ObservationIgnored private var withdrawals: [String: Int] = [:]
    @ObservationIgnored private var confirmations: [String: Int] = [:]
    @ObservationIgnored private var clock = 0
    @ObservationIgnored private var connectedAt = 0
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var unread: Set<String> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var connectionEpoch: Int?

    private var profile: String { catalog.profile }

    private static let recentLimit = 50
    private static let matchLimit = 5

    private enum Resolution {
        case card(lineageRoot: String)
        case unavailable
    }

    init(server: URL, profile: String, wire: any BotTransport, searchDelay: Duration = .milliseconds(200),
         currentKeys: @escaping @MainActor () -> Set<String> = { [] },
         didChange: @escaping @MainActor () -> Void = {}) {
        self.server = server
        self.wire = wire
        self.searchDelay = searchDelay
        self.currentKeys = currentKeys
        self.didChange = didChange
        catalog = HermesSessionReferenceCatalog(profile: profile)
    }

    deinit {
        worker?.cancel()
        recentsLoad?.cancel()
    }

    @discardableResult
    func resolve(_ references: [HermesSessionReference], connectionEpoch: Int? = nil) -> Task<Void, Never>? {
        var refreshes = false
        if let connectionEpoch, connectionEpoch != self.connectionEpoch {
            if self.connectionEpoch != nil {
                refreshes = recents != nil || !resolved.isEmpty
                clock += 1
                connectedAt = clock
            }
            self.connectionEpoch = connectionEpoch
            pending += unread.subtracting(pending)
            unread = []
        }
        for reference in references where (reference.profile ?? profile) == profile {
            guard resolved[reference.key] == nil, !pending.contains(reference.key) else { continue }
            pending.append(reference.key)
        }
        guard refreshes || !pending.isEmpty, worker == nil else { return worker }
        worker = Task { [weak self] in
            await self?.loadRecents(reloading: refreshes)
            self?.resolveKnown()
            while !Task.isCancelled, let key = self?.pending.first {
                await self?.resolvePending(key)
                self?.resolveKnown()
            }
            self?.worker = nil
        }
        return worker
    }

    func matches(for query: String) -> [HermesSessionCard] {
        found.query == query ? found.cards : []
    }

    func search(_ query: String) async {
        searchGeneration &+= 1
        let search = searchGeneration
        guard !query.contains("/") else {
            found = (query, [])
            return
        }
        found = (query, offered(query, from: recents ?? []))
        await loadRecents(reloading: query.isEmpty)
        guard !Task.isCancelled, search == searchGeneration else { return }
        found = (query, offered(query, from: recents ?? []))

        guard !query.isEmpty, (try? await Task.sleep(for: searchDelay)) != nil else { return }
        let asked = clock
        guard let results = try? await wire.searchSessions(query: query, profile: profile),
              !Task.isCancelled, search == searchGeneration else { return }
        let archived = results.map(\.row).filter { $0.archived == true && $0.belongs(to: profile) }
        if !archived.isEmpty { withdraw(Set(archived.flatMap { [$0.id, $0.identity] })) }
        let visible = await visibleRows(in: results, matching: query)
        guard !Task.isCancelled, search == searchGeneration else { return }
        found = (query, offered(query, from: (recents ?? []) + upToDate(visible, asked: asked)))
        publish()
    }

    func reference(to card: HermesSessionCard) -> HermesSessionReference {
        learn(card)
        resolved[card.key] = .card(lineageRoot: card.lineageRoot)
        publish()
        return HermesSessionReference(profile: profile, key: card.key)
    }

    func lookUp(_ reference: HermesSessionReference) async throws -> SessionSummary? {
        guard (reference.profile ?? profile) == profile else { return nil }
        let destination = HermesSessionDestination(server: server, profile: profile, key: reference.key)
        let session: SessionSummary?
        let asked = clock
        do {
            if case .found(let row) = try await HermesSessionLookup.resolve(destination, on: wire) { session = row } else { session = nil }
        } catch BotFailure.rejected(let status) where [400, 404, 410, 422].contains(status) {
            session = nil
        }
        try Task.checkCancellation()
        guard let card = session.flatMap(HermesSessionCard.init) else {
            resolved[reference.key] = .unavailable
            withdraw([reference.key])
            publish()
            return nil
        }
        if case .unavailable = resolved[reference.key], withdrawals[reference.key, default: 0] > asked { return session }
        learn(card)
        clock += 1
        confirmations[card.key] = clock
        resolved[reference.key] = .card(lineageRoot: card.lineageRoot)
        if session?.archived == true, withdrawals[reference.key, default: 0] <= asked { withdraw([card.key, card.lineageRoot]) }
        if let index = recents?.firstIndex(where: { $0.id == card.key }) { recents?[index].title = card.title }
        found.cards = found.cards.map {
            var shown = $0
            if shown.key == card.key { shown.title = card.title }
            return shown.distinguished(among: cards.values)
        }
        publish()
        return session
    }

    private func withdraw(_ keys: Set<String>) {
        clock += 1
        for key in keys { withdrawals[key] = clock }
        recents?.removeAll { !keys.isDisjoint(with: [$0.id, $0.identity]) }
        found.cards.removeAll { !keys.isDisjoint(with: [$0.key, $0.lineageRoot]) }
    }

    private func upToDate(_ rows: [HermesSessionRow], asked: Int) -> [HermesSessionRow] {
        rows.compactMap { row in
            guard max(withdrawals[row.id, default: 0], withdrawals[row.identity, default: 0]) <= asked else { return nil }
            var row = row
            if confirmations[row.id, default: 0] > asked, let card = cards.values.first(where: { $0.key == row.id }) {
                row.title = card.title
            }
            return row
        }
    }

    private func loadRecents(reloading: Bool) async {
        guard reloading || recents == nil else { return }
        let load = recentsLoad ?? Task { [wire, profile, clock] in
            guard let page = try? await wire.sessionPage(profile: profile, offset: 0, limit: Self.recentLimit,
                                                         archived: false, scheduled: false) else { return nil }
            return (page.rows, clock)
        }
        recentsLoad = load
        let page = await load.value
        guard recentsLoad == load else { return }
        recentsLoad = nil
        guard let page else { return }
        let rows = upToDate(page.rows.filter { $0.belongs(to: profile) }, asked: page.asked)
        recents = rows
        for card in rows.compactMap({ HermesSessionCard($0.summary(in: profile)) }) {
            learn(card)
            confirmations[card.key] = max(confirmations[card.key, default: 0], page.asked)
        }
        publish()
    }

    private func resolvePending(_ key: String) async {
        let epoch = connectionEpoch
        _ = try? await lookUp(HermesSessionReference(profile: profile, key: key))
        guard resolved[key] != nil || epoch == connectionEpoch else { return }
        pending.removeAll { $0 == key }
        if resolved[key] == nil { unread.insert(key) }
    }

    private func resolveKnown() {
        let unresolved = pending.filter { key in
            guard resolved[key] == nil else { return false }
            guard let card = cards.values.first(where: { $0.key == key || $0.lineageRoot == key }),
                  let confirmed = confirmations[card.key], confirmed >= connectedAt else { return true }
            resolved[key] = .card(lineageRoot: card.lineageRoot)
            return false
        }
        guard unresolved.count < pending.count else { return }
        pending = unresolved
        publish()
    }

    private func learn(_ card: HermesSessionCard) {
        var card = card
        card.workspace = card.workspace ?? cards[card.lineageRoot]?.workspace
        cards[card.lineageRoot] = card
    }

    private func publish() {
        var updated = HermesSessionReferenceCatalog(profile: profile)
        for (key, resolution) in resolved {
            if case .card(let root) = resolution, let card = cards[root] {
                updated.entries[key] = .init(label: card.label(among: cards.values), spokenLabel: card.distinguished(among: cards.values).spokenLabel,
                                             isAvailable: true)
            } else {
                updated.entries[key] = .unavailable(key)
            }
        }
        guard updated != catalog else { return }
        catalog = updated
        didChange()
    }

    private func card(for row: HermesSessionRow, matching query: String) -> HermesSessionCard? {
        guard row.archived != true, row.hidden != true, !row.isRoomSession, row.botChatRoot == nil,
              let card = HermesSessionCard(row.summary(in: profile)),
              query.isEmpty || card.title.localizedStandardContains(query) || card.key.hasPrefix(query),
              HermesREST.isSegment(card.key) else { return nil }
        return card
    }

    private func visibleRows(in results: [HermesSessionSearchResult], matching query: String) async -> [HermesSessionRow] {
        let listed = Set((recents ?? []).map(\.identity))
        let matches = results.filter {
            $0.row.belongs(to: profile) && !listed.contains($0.row.identity) && card(for: $0.row, matching: query) != nil
        }
        var visible: [HermesSessionRow] = []
        var reads = 0
        for match in matches where visible.count < Self.matchLimit {
            var row = match.row
            if match.role != nil {
                guard !Task.isCancelled, reads < Self.matchLimit else { continue }
                reads += 1
                guard let own = try? await HermesSessionLookup.ownRow(row.id, profile: profile, on: wire),
                      own.hidden != true, own.archived != true else { continue }
                row.cwd = own.cwd
            }
            visible.append(row)
        }
        return visible
    }

    private func offered(_ query: String, from rows: [HermesSessionRow]) -> [HermesSessionCard] {
        let currentKeys = currentKeys()
        var seen = Set<String>()
        var offered: [HermesSessionCard] = []
        for row in rows {
            guard var card = card(for: row, matching: query), currentKeys.isDisjoint(with: [row.id, row.identity]),
                  seen.insert(card.lineageRoot).inserted else { continue }
            card.workspace = card.workspace ?? cards[card.lineageRoot]?.workspace
            learn(card)
            offered.append(card)
            if offered.count == (query.isEmpty ? 1 : Self.matchLimit) { break }
        }
        return offered.map { $0.distinguished(among: cards.values) }
    }
}

extension EnvironmentValues {
    @Entry var sessionReferences: HermesSessionReferenceCatalog?
}
