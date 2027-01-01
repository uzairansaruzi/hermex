import Foundation
import Observation

struct HermesTranscriptHistory: Equatable {
    private(set) var rows: [BotJSON] = []
    private(set) var hasOlder = false
    private var ids: Set<Int> = []
    private var newer = 0
    private(set) var needsRecount = false
    private(set) var isPartial = false
    private(set) var newestCoverage: HermesNewestCoverage?

    var nextOffset: Int { rows.count + newer }
    var nextLimit: Int { HermesREST.transcriptPageSize - (isPartial ? rows.count : 0) }

    func reaches(_ rows: [BotJSON]) -> Bool {
        ids.isEmpty || rows.contains { Self.id($0).map(ids.contains) == true }
    }

    func holds(_ id: Int) -> Bool { ids.contains(id) }

    func limit(adding turn: [Int]) -> Int? {
        guard !rows.isEmpty, !turn.isEmpty, turn.count < HermesREST.transcriptPageSize, !isPartial, !needsRecount,
              rows.allSatisfy({ $0["display_metadata"]["_queued_prompt"] == .null }) else { return nil }
        return turn.count + 1
    }

    func rows(adding turn: [Int], from page: [BotJSON]) -> [BotJSON]? {
        guard let last = rows.last, page.first == last, page.dropFirst().map(Self.id) == turn else { return nil }
        return rows + page.dropFirst()
    }

    func rowsAfterNewest(in page: [BotJSON]) -> [BotJSON]? {
        guard let newest = rows.last.flatMap(Self.id), let index = page.lastIndex(where: { Self.id($0) == newest }) else { return nil }
        return Array(page[(index + 1)...])
    }

    mutating func mergeNewest(_ fresh: [BotJSON], reachedStart: Bool) {
        isPartial = !reachedStart && fresh.count < HermesREST.transcriptPageSize
        var seen = Set<Int>()
        let fresh = fresh.filter { Self.id($0).map { seen.insert($0).inserted } == true }
        let freshIDs = fresh.compactMap(Self.id)
        newestCoverage = reachedStart ? .all : freshIDs.isEmpty ? nil : .from(rowIDs: freshIDs)
        if !reachedStart, let shared = rows.firstIndex(where: { Self.id($0).map(seen.contains) == true }) {
            replace(with: rows[..<shared].filter { Self.id($0).map(seen.contains) == false } + fresh)
        } else {
            replace(with: fresh)
            hasOlder = !reachedStart
        }
        newer = 0
        needsRecount = false
    }

    mutating func countNewer(in fresh: [BotJSON]) -> Bool {
        var seen = Set<Int>()
        let fresh = fresh.filter { Self.id($0).map { seen.insert($0).inserted } == true }
        guard let last = fresh.lastIndex(where: { Self.id($0).map(ids.contains) == true }) else { return false }
        newer = fresh.count - 1 - last
        needsRecount = false
        return true
    }

    @discardableResult
    mutating func prependOlder(_ page: [BotJSON]) -> Bool {
        var seen = ids
        let older = page.prefix { Self.id($0).map(ids.contains) != true }
            .filter { row in Self.id(row).map { seen.insert($0).inserted } == true }
        hasOlder = page.count >= nextLimit
        replace(with: older + rows)
        needsRecount = hasOlder && older.isEmpty
        if isPartial { newestCoverage = hasOlder ? .from(rowIDs: rows.compactMap(Self.id)) : .all }
        isPartial = false
        return !older.isEmpty
    }

    mutating func cut(before id: Int) {
        guard let index = rows.firstIndex(where: { Self.id($0) == id }) else { return }
        replace(with: Array(rows[..<index]))
        needsRecount = true
    }

    private mutating func replace(with rows: [BotJSON]) {
        self.rows = rows
        ids = Set(rows.compactMap(Self.id))
    }

    static func id(_ row: BotJSON) -> Int? { row["id"].integer }

    static func lastPrompt(in rows: [BotJSON]) -> Int? {
        rows.last(where: HermesTranscriptProjection.isPrompt).flatMap(id)
    }
}

@MainActor @Observable final class HermesPromptJump {
    struct Source: Hashable {
        let owner: ObjectIdentifier
        let generation: Int
        let key: String
        let profile: String
    }

    struct Timeline {
        let source: Source
        let prompts: [HermesPrompt]
    }

    struct Page: Identifiable {
        enum Continuation {
            case prompt(HermesPromptWindow.Start)
            case search(EarlierMessage)
        }

        let id = UUID()
        let reader = TranscriptReader()
        let source: Source
        let date: Date?
        var next: Continuation?
        let trailingCalls: HermesTranscriptProjection.Calls
        let messages: [ChatMessage]
        let rows: [TranscriptMessage]
        let reasoning: [String?: [ReasoningGroup]]
        let tools: [String?: [ToolCallGroup]]
        let activityAnchorIDs: Set<String>
        let compression: CompressionReferenceCard?

        @MainActor init(_ raw: [BotJSON], source: Source, next: Continuation? = nil,
                        precedingCalls: HermesTranscriptProjection.Calls = [:]) {
            self.source = source
            date = raw.first.flatMap(HermesPrompt.date)
            self.next = next
            var calls = precedingCalls
            let projection = HermesTranscriptProjection.project(raw, root: source.key, carrying: &calls)
            trailingCalls = calls
            let messages = projection.messages.map(HermesChatTurnCoordinator.displayed)
            self.messages = messages
            let groups = ChatViewModel.reasoningDisplayGroups(messages: messages, archivedGroups: projection.reasoningGroups)
            reasoning = Dictionary(grouping: groups, by: \.anchorMessageID)
            tools = Dictionary(grouping: projection.toolCallGroups, by: \.anchorMessageID)
            activityAnchorIDs = Set(groups.compactMap(\.anchorMessageID)).union(projection.toolCallGroups.compactMap(\.anchorMessageID))
            let rows = ChatViewModel.transcriptMessages(from: messages, renderedActivityAnchorIDs: activityAnchorIDs)
            self.rows = rows
            compression = projection.compaction.map {
                ChatViewModel.hermesCompressionReferenceCard($0, messages: messages, transcriptMessages: rows)
            }
        }
    }

    struct Scroll: Equatable {
        let source: Source
        let rowID: Int
        let revision: Int
    }

    private let engine: HermesConversation
    @ObservationIgnored private weak var chat: ChatViewModel?
    @ObservationIgnored private var revision = 0
    private var opened: Page?
    private(set) var pendingScroll: Scroll?
    private(set) var isAvailable = true

    init(engine: HermesConversation, chat: ChatViewModel) {
        self.engine = engine
        self.chat = chat
    }

    var source: Source? {
        guard chat?.isViewingCachedData == false, engine.isActive, engine.connectionState == .connected,
              let key = engine.storedKey else { return nil }
        return Source(owner: ObjectIdentifier(engine), generation: engine.generation, key: key, profile: engine.target.profile)
    }

    var page: Page? {
        guard let opened, opened.source == source else { return nil }
        return opened
    }

    static func message(for error: Error) -> String {
        switch error {
        case HermesPromptReadError.missing: String(localized: "This prompt is no longer in the chat.")
        case HermesPromptReadError.unavailable: String(localized: "Could Not Load Prompts")
        default: String(localized: "Could Not Load Messages")
        }
    }

    func timeline(for source: Source) async throws -> Timeline {
        var prompts: [HermesPrompt] = []
        var seen = Set<Int>()
        var cursors = Set<Int>()
        var after = 0
        while true {
            guard cursors.insert(after).inserted else { throw BotFailure.unsupported }
            let page = try await read(from: source) {
                try await engine.wire.sessionTimeline(source.key, profile: source.profile, after: after)
            }
            prompts.append(contentsOf: page.entries.filter { seen.insert($0.id).inserted })
            guard let cursor = page.nextCursor else { break }
            after = cursor
        }
        return Timeline(source: source, prompts: prompts.reversed())
    }

    func select(_ prompt: HermesPrompt, in timeline: Timeline) async throws {
        guard !Task.isCancelled, source == timeline.source else { throw CancellationError() }
        cancelNavigation()
        if renderID(for: prompt.id) != nil {
            opened = nil
            chat?.followLatch = .init(isFollowing: false)
            pendingScroll = Scroll(source: timeline.source, rowID: prompt.id, revision: revision)
        } else {
            try await showPage(startingAt: .prompt(prompt.id), source: timeline.source)
        }
    }

    func takeScroll(_ request: Scroll) -> String? {
        guard !Task.isCancelled, pendingScroll == request else { return nil }
        pendingScroll = nil
        guard request.source == source else { return nil }
        return renderID(for: request.rowID)
    }

    private func renderID(for rowID: Int) -> String? {
        chat?.displayedTranscriptMessages.first { $0.message.role == "user" && $0.message.rowID == rowID }?.renderID
    }

    struct EarlierMessage: Equatable {
        let source: Source
        let rowID: Int
        let offset: Int
    }

    func earlierRows(from source: Source, offset: Int) async throws -> [BotJSON] {
        try await read(from: source) {
            guard let rows = try await engine.wire.sessionMessages(source.key, profile: source.profile, offset: offset)
            else { throw HermesPromptReadError.missing }
            return rows
        }
    }

    func select(_ message: EarlierMessage) async throws -> String {
        guard !Task.isCancelled, source == message.source else { throw CancellationError() }
        cancelNavigation()
        guard let page = try await searchPage(at: message) else { throw HermesPromptReadError.missing }
        guard let match = page.rows.first(where: { $0.message.rowID == message.rowID }) else { throw HermesPromptReadError.missing }
        opened = page
        return match.renderID
    }

    func advance(from page: Page) async throws {
        guard self.page?.id == page.id, let next = page.next, !Task.isCancelled else { throw CancellationError() }
        cancelNavigation()
        switch next {
        case .prompt(let start):
            try await showPage(startingAt: start, source: page.source, precedingCalls: page.trailingCalls)
        case .search(let anchor):
            if let next = try await searchPage(at: anchor, following: page) {
                opened = next
            } else {
                opened?.next = nil
            }
        }
    }

    func locate(_ anchor: EarlierMessage) async throws -> (rows: [BotJSON], index: Int, offset: Int)? {
        let size = HermesREST.transcriptPageSize
        let stride = size / 2
        var offset = max(0, anchor.offset - stride)
        var oldest = offset, newest = offset
        var olderDone = false, prefersOlder = true
        var seen = Set<Int>()
        while true {
            let rows = try await earlierRows(from: anchor.source, offset: offset)
            if let index = rows.firstIndex(where: { HermesTranscriptHistory.id($0) == anchor.rowID }) {
                return (rows, index, offset)
            }
            if offset == oldest {
                let first = rows.compactMap(HermesTranscriptHistory.id).first
                olderDone = rows.count < size || first.map { !seen.insert($0).inserted } ?? true
            }
            let canOlder = !olderDone, canNewer = newest > 0
            guard canOlder || canNewer else { return nil }
            if canOlder, prefersOlder || !canNewer {
                oldest += stride
                offset = oldest
            } else {
                newest -= min(stride, newest)
                offset = newest
            }
            prefersOlder.toggle()
        }
    }

    private func searchPage(at anchor: EarlierMessage, following previous: Page? = nil) async throws -> Page? {
        guard var (rows, index, offset) = try await locate(anchor) else { throw HermesPromptReadError.missing }
        while previous != nil, index == rows.count - 1 {
            guard offset > 0 else { return nil }
            offset -= min(HermesREST.transcriptPageSize / 2, offset)
            rows = try await earlierRows(from: anchor.source, offset: offset)
            guard let found = rows.firstIndex(where: { HermesTranscriptHistory.id($0) == anchor.rowID })
            else { throw HermesPromptReadError.missing }
            index = found
        }
        let window = previous == nil ? rows[...] : rows[(index + 1)...]
        let next = offset > 0 ? window.last.flatMap(HermesTranscriptHistory.id).map {
            Page.Continuation.search(EarlierMessage(source: anchor.source, rowID: $0, offset: offset))
        } : nil
        return Page(Array(window), source: anchor.source, next: next, precedingCalls: previous?.trailingCalls ?? [:])
    }

    func cancelNavigation() {
        revision &+= 1
        pendingScroll = nil
    }

    func backToLatest() {
        cancelNavigation()
        guard opened != nil else { return }
        opened = nil
        chat?.followLatch = .init()
    }

    private func showPage(startingAt start: HermesPromptWindow.Start, source: Source,
                          precedingCalls: HermesTranscriptProjection.Calls = [:]) async throws {
        let window = try await read(from: source) {
            try await engine.wire.promptWindow(source.key, profile: source.profile, start: start)
        }
        guard !window.rows.isEmpty else {
            opened?.next = nil
            return
        }
        let page = Page(window.rows, source: source, next: window.next.map(Page.Continuation.prompt),
                        precedingCalls: precedingCalls)
        if case .prompt(let id) = start, page.rows.first?.message.rowID != id { throw HermesPromptReadError.missing }
        opened = page
    }

    private func read<T>(from owner: Source, _ fetch: () async throws -> T) async throws -> T {
        guard !Task.isCancelled, owner == source else { throw CancellationError() }
        let request = revision
        let result: Result<T, Error>
        do { result = .success(try await fetch()) }
        catch { result = .failure(error) }
        guard !Task.isCancelled, owner == source, request == revision else { throw CancellationError() }
        if case .failure(HermesPromptReadError.unavailable) = result { isAvailable = false }
        return try result.get()
    }
}

enum HermesNewestCoverage: Equatable {
    case all
    case from(rowIDs: [Int])
}

enum HermesBranchCount {
    static func count(through rowID: Int, in rows: [BotJSON]) -> Int? {
        var count = 0
        for row in rows {
            let counts = copies(row)
            if counts { count += 1 }
            if HermesTranscriptHistory.id(row) == rowID { return counts ? count : nil }
        }
        return nil
    }

    private static func copies(_ row: BotJSON) -> Bool {
        guard let role = row["role"].text, role == "user" || role == "assistant" else { return false }
        return hasText(row["content"])
    }

    private static func hasText(_ content: BotJSON) -> Bool {
        switch content {
        case .string(let text): return isText(text)
        case .array(let parts):
            return parts.contains { part in
                if let text = part.text ?? part["text"].text { return isText(text) }
                return part["type"].text.map { objectHasText(part, kind: $0) } ?? false
            }
        case .object: return objectHasText(content, kind: content["type"].text)
        case .null: return false
        case .number, .bool: return true
        }
    }

    private static func objectHasText(_ object: BotJSON, kind: String?) -> Bool {
        guard let kind else { return object.fields?["text"].map { isText($0.text) } ?? true }
        return !["text", "input_text", "output_text"].contains(kind) || isText(object["text"].text ?? object["content"].text)
    }

    private static func isText(_ text: String?) -> Bool {
        text?.contains { !$0.isWhitespace } == true
    }
}

struct HermesCompaction: Equatable {
    let referenceText: String
    let anchorMessageID: String?
}

enum HermesTranscriptProjection {
    typealias Calls = [String: (name: String?, args: [String: JSONValue]?)]

    struct Result: Equatable {
        var messages: [ChatMessage] = []
        var toolCallGroups: [ToolCallGroup] = []
        var reasoningGroups: [ReasoningGroup] = []
        var compaction: HermesCompaction?
    }

    static func project(_ rows: [BotJSON], root: String) -> Result {
        var calls = Calls()
        return project(rows, root: root, carrying: &calls)
    }

    static func project(_ rows: [BotJSON], root: String, carrying trailingCalls: inout Calls) -> Result {
        var result = Result()
        var tools: [ToolCall] = []
        var reasoning: [String] = []
        var pendingStart: Int?
        var calls = trailingCalls
        var unanchoredTools = 0
        var unanchoredReasoning = 0

        func flushRound() {
            guard let start = pendingStart else { return }
            var order = result.reasoningGroups.count + result.toolCallGroups.count
            if !reasoning.isEmpty {
                result.reasoningGroups.append(ReasoningGroup(id: "\(root)/row-\(start)/reasoning", anchorMessageID: nil,
                                                             text: reasoning.joined(separator: "\n\n"), activityOrder: order))
                order += 1
            }
            if !tools.isEmpty {
                result.toolCallGroups.append(ToolCallGroup(id: "\(root)/row-\(start)/tools", anchorMessageID: nil,
                                                         toolCalls: tools, activityOrder: order))
            }
            tools = []; reasoning = []; pendingStart = nil
        }

        func flush(anchor: String?) {
            flushRound()
            for index in unanchoredTools..<result.toolCallGroups.count {
                let group = result.toolCallGroups[index]
                result.toolCallGroups[index] = ToolCallGroup(id: group.id, anchorMessageID: anchor,
                                                            toolCalls: group.toolCalls, activityOrder: group.activityOrder)
            }
            for index in unanchoredReasoning..<result.reasoningGroups.count {
                let group = result.reasoningGroups[index]
                result.reasoningGroups[index] = ReasoningGroup(id: group.id, anchorMessageID: anchor,
                                                              text: group.text, activityOrder: group.activityOrder)
            }
            unanchoredTools = result.toolCallGroups.count
            unanchoredReasoning = result.reasoningGroups.count
        }

        for row in rows {
            guard let rowID = HermesTranscriptHistory.id(row), let role = row["role"].text else { continue }
            let kind = row["display_kind"].text
            if row["_compressed_summary"].flag == true {
                result.compaction = HermesCompaction(referenceText: summary(row["content"].text ?? ""),
                                                     anchorMessageID: result.messages.last?.messageId)
                guard row["display_content"].text != nil else { continue }
            }
            guard kind != "hidden" else { continue }
            switch role {
            case "tool":
                pendingStart = pendingStart ?? rowID
                let call = row["tool_call_id"].text.flatMap { calls[$0] }
                tools.append(ToolCall(
                    id: "\(root)/row-\(rowID)", name: call?.name ?? row["tool_name"].text,
                    preview: row["content"].toolResultPreview, args: call?.args, isCompleted: true,
                    startedAt: row["timestamp"].number ?? 0, savedCallID: row["tool_call_id"].text, rowID: rowID
                ))
            case "assistant", "user":
                flushRound()
                trailingCalls.removeAll(keepingCapacity: true)
                if role == "assistant" {
                    for call in row["tool_calls"].list ?? [] {
                        guard let id = call["id"].text ?? call["call_id"].text else { continue }
                        calls[id] = (toolName(call, labels: row["tool_call_labels"][id]), arguments(call["function"]["arguments"]))
                        trailingCalls[id] = calls[id]
                    }
                    let thought = row["display_reasoning"].text ?? row["reasoning"].text ?? row["reasoning_content"].text
                    if let thought, !thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        pendingStart = pendingStart ?? rowID
                        reasoning.append(thought)
                    }
                }
                let text = Self.text(row)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      role == "assistant" || !isHostNotice(text) else { continue }
                let id = "\(root)/row-\(rowID)"
                flush(anchor: id)
                let isDelegationCompletion = kind == HermesDelegationCompletion.displayKind
                let steer = role == "user" ? ChatMessage.strippedSteerText(from: text) : nil
                let skill = role == "user" ? skillInvocation(text) : nil
                result.messages.append(ChatMessage(
                    role: isDelegationCompletion ? "delegation_completion" : role,
                    content: skill ?? (role == "user" && !isDelegationCompletion ? BotMentions.displayText(steer ?? text) : text),
                    timestamp: row["timestamp"].number,
                    messageId: id,
                    displayKind: steer != nil ? ChatMessage.steerDisplayKind : kind ?? (skill == nil ? nil : "skill_invocation"),
                    displayMetadata: row["display_metadata"].argumentDictionary,
                    rowID: rowID,
                    isCompacted: row["active"].integer == 0,
                    replyID: isFinishedReply(row) ? replyID(row, rowID: rowID) : nil
                ))
            default:
                continue
            }
        }
        flush(anchor: nil)
        return result
    }

    private static let unfinishedReasons: Set = [
        "interrupted", "incomplete", "length", "error", "agent_error", "tool_calls", "content_filter"
    ]

    static func replyID(rowID: Int) -> String { "row-\(rowID)" }

    private static func replyID(_ row: BotJSON, rowID: Int) -> String {
        guard let uid = row["message_uid"].text, !uid.isEmpty else { return replyID(rowID: rowID) }
        return uid
    }

    private static func isFinishedReply(_ row: BotJSON) -> Bool {
        row["role"].text == "assistant" && row["display_kind"].text == nil
            && row["tool_calls"].list?.isEmpty != false && row["display_metadata"]["interrupted"].flag != true
            && !unfinishedReasons.contains(
                (row["finish_reason"].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func callIDs(_ rows: [BotJSON], since startedAt: Double) -> Set<String> {
        var ids: Set<String> = []
        for row in rows where row["role"].text == "assistant" && HermesTranscriptHistory.id(row) != nil {
            if let stamp = row["timestamp"].number, stamp < startedAt { continue }
            for call in row["tool_calls"].list ?? [] {
                if let id = call["id"].text ?? call["call_id"].text { ids.insert(id) }
            }
        }
        return ids
    }

    static func finishedCallIDs(_ rows: [BotJSON]) -> Set<String> {
        var finished: Set<String> = []
        for row in rows {
            switch row["role"].text {
            case "assistant":
                for call in row["tool_calls"].list ?? [] {
                    if let id = call["id"].text ?? call["call_id"].text { finished.remove(id) }
                }
            case "tool":
                if let id = row["tool_call_id"].text, !id.isEmpty { finished.insert(id) }
            default:
                continue
            }
        }
        return finished
    }

    static func unansweredCalls(_ rows: [BotJSON], since startedAt: Double?) -> [ToolCall] {
        var open: [ToolCall] = []
        for row in rows where HermesTranscriptHistory.id(row) != nil {
            if let startedAt, let stamp = row["timestamp"].number, stamp < startedAt { continue }
            switch row["role"].text {
            case "user":
                open = []
            case "tool":
                open.removeAll { $0.id == row["tool_call_id"].text }
            case "assistant":
                for call in row["tool_calls"].list ?? [] {
                    guard let id = call["id"].text ?? call["call_id"].text else { continue }
                    open.append(ToolCall(id: id, name: toolName(call, labels: row["tool_call_labels"][id]), preview: nil,
                                         args: arguments(call["function"]["arguments"]),
                                         startedAt: row["timestamp"].number ?? Date().timeIntervalSince1970))
                }
            default:
                continue
            }
        }
        return open
    }

    static func isPrompt(_ row: BotJSON) -> Bool {
        row["role"].text == "user" && row["display_kind"].text != "hidden" && !isHostNotice(text(row))
    }

    private static func isHostNotice(_ text: String) -> Bool {
        text.drop(while: \.isWhitespace).hasPrefix("[System:")
    }

    private static func text(_ row: BotJSON) -> String {
        let body: String
        if let shown = row["display_content"].text {
            body = shown
        } else if let parts = row["content"].list {
            body = parts.compactMap { $0.text ?? $0["text"].text }.joined()
        } else {
            body = row["content"].text ?? ""
        }
        let commentary = (row["display_commentary"].list ?? []).compactMap(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let joined = commentary.joined(separator: "\n\n")
        guard !commentary.isEmpty, joined.trimmingCharacters(in: .whitespacesAndNewlines)
            != body.trimmingCharacters(in: .whitespacesAndNewlines) else { return body }
        return ([joined] + (body.isEmpty ? [] : [body])).joined(separator: "\n\n")
    }

    static func skillInvocation(_ text: String) -> String? {
        guard let head = text.range(of: "[IMPORTANT: The user has invoked the ", options: .anchored) else { return nil }
        let quoted = text[head.upperBound...]
        var name = ""
        if quoted.first == "\"", let close = quoted.dropFirst().firstIndex(of: "\"") {
            name = quoted[quoted.index(after: quoted.startIndex)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func cut(after marker: String, before stop: String, last: Bool = false) -> Substring {
            guard let start = text.range(of: marker, options: last ? .backwards : [])?.upperBound else { return "" }
            let tail = text[start...]
            return tail[..<(tail.range(of: stop)?.lowerBound ?? tail.endIndex)]
        }
        let instruction = text.contains(" skill bundle,")
            ? cut(after: "\nUser instruction: ", before: "\n\n[Loaded as part of the ")
            : text.contains("The full skill content is loaded below.]")
            ? cut(after: "The user has provided the following instruction alongside the skill invocation: ",
                  before: "\n\n[Runtime note:", last: true)
            : ""
        let words = instruction.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let label = name.hasPrefix("/") ? name : "/\(name)"
        if !words.isEmpty { return name.isEmpty ? words : "\(label) \(words)" }
        return name.isEmpty ? nil : label
    }

    private static func toolName(_ call: BotJSON, labels: BotJSON) -> String? {
        let named = (labels.list ?? []).compactMap { $0["text"].text ?? $0["name"].text }.filter { !$0.isEmpty }
        return named.isEmpty ? call["function"]["name"].text : named.joined(separator: ", ")
    }

    private static func arguments(_ value: BotJSON) -> [String: JSONValue]? {
        guard let text = value.text else { return value.argumentDictionary }
        return (try? JSONDecoder().decode(BotJSON.self, from: Data(text.utf8)))?.argumentDictionary
    }

    static func summary(_ content: String) -> String {
        var text = Substring(content)
        if let merged = text.range(of: "[END OF PRIOR CONTEXT — COMPACTION SUMMARY BELOW]") {
            text = text[merged.upperBound...]
        }
        text = text.drop(while: \.isWhitespace)
        if ChatMarkerMessageClassifier.isContextCompactionText(String(text)) {
            text = text.firstIndex(of: "\n").map { text[$0...] } ?? ""
        }
        if let end = text.range(of: "--- END OF CONTEXT SUMMARY") { text = text[..<end.lowerBound] }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CronRunPrompt: Equatable {
    let skills: [String]
    let body: String

    private static let hint = "[IMPORTANT: You are running as a scheduled cron job."
    private static let missingSkills = "[IMPORTANT: The following skill(s) were listed for this job but could not be found and were skipped: "
    private static let instruction = "The user has provided the following instruction alongside the skill invocation: "
    private static let skill = "[IMPORTANT: The user has invoked the \""

    init?(_ message: ChatMessage) {
        guard message.role == "user", let content = message.content else { return nil }
        var rest = content[...]
        var skills: [String] = []
        if rest.hasPrefix(Self.missingSkills) {
            guard let task = rest.range(of: Self.instruction + Self.hint) else { return nil }
            for block in rest[..<task.lowerBound].split(separator: "\n") where block.hasPrefix(Self.skill) {
                skills.append(String(block.dropFirst(Self.skill.count).prefix { $0 != "\"" }))
            }
            rest = rest[task.lowerBound...].dropFirst(Self.instruction.count)
        }
        while rest.hasPrefix("/"), let space = rest.firstIndex(of: " ") {
            skills.append(String(rest[rest.index(after: rest.startIndex)..<space]))
            rest = rest[rest.index(after: space)...]
        }
        guard rest.hasPrefix(Self.hint), let end = Self.end(ofBracketOpening: rest) else { return nil }
        self.skills = skills
        body = rest[end...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func end(ofBracketOpening text: Substring) -> Substring.Index? {
        var depth = 0
        for index in text.indices {
            if text[index] == "[" {
                depth += 1
            } else if text[index] == "]" {
                depth -= 1
                if depth == 0 { return text.index(after: index) }
            }
        }
        return nil
    }
}
