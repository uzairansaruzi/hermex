import SwiftUI

extension EnvironmentValues {
    @Entry var chatFind: ChatFind?
    @Entry var sidebarFind: ChatFind?
    @Entry var chatFindMatch: TranscriptHighlight?
}

struct ChatMatch: Identifiable, Equatable {
    enum Speaker: Hashable { case all, user, assistant, member(String) }
    enum Passage: Equatable { case missing, unique(String), ambiguous }

    var id: String { earlier.map { "history:\($0.rowID)" } ?? renderID }
    let renderID: String
    let speaker: Speaker
    let date: Date?
    let excerpt: String
    var isWriting = false
    var prompt: HermesPrompt?
    var earlier: HermesPromptJump.EarlierMessage?
    var rowID: Int?
    var sender: String?

    static func preview(_ text: String, matching term: String) -> String? {
        let bounds: Range<String.Index>
        if term.isEmpty {
            bounds = text.startIndex..<text.startIndex
        } else if let range = text.localizedStandardRange(of: term), !range.isEmpty {
            bounds = range
        } else {
            return nil
        }
        var start = text.index(bounds.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        if start != text.startIndex, let space = text[start..<bounds.lowerBound].prefix(16).firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        let end = text.index(bounds.lowerBound, offsetBy: 160, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = text[start..<end]
        if let line = snippet[..<bounds.lowerBound].lastIndex(where: \.isNewline) {
            snippet = snippet[snippet.index(after: line)...]
        }
        if !term.isEmpty, bounds.upperBound < end, let line = snippet[bounds.upperBound...].firstIndex(where: \.isNewline) {
            snippet = snippet[..<line]
        }
        let plain = ReasoningSummaryFormatter.stripMarkup(snippet)
        let readable = !plain.isEmpty && (term.isEmpty || plain.localizedStandardContains(term)) ? plain : String(snippet)
        let part = readable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !part.isEmpty else { return nil }
        let clipped = snippet.startIndex != text.startIndex && !text[text.index(before: snippet.startIndex)].isNewline
        return (clipped ? "…" : "") + part + (snippet.endIndex == end && end != text.endIndex ? "…" : "")
    }

    private static func message(_ row: TranscriptMessage, term: String, streamingID: String?,
                                hidesAttachmentPaths: Bool, seeking source: SessionSearchExcerpt?) -> (hit: Self, matches: Bool)? {
        let message = row.message
        guard message.role == "user" || message.role == "assistant" || message.role == "local_assistant",
              ChatMarkerMessageClassifier.classify(message) == nil else { return nil }
        var text: String
        if message.isSteerMessage {
            text = message.steerText
        } else if message.role == "assistant" || message.role == "local_assistant" {
            text = message.assistantDisplayText
        } else {
            text = message.content ?? ""
        }
        if hidesAttachmentPaths && message.role == "user" {
            text = MessageAttachment.contentWithoutAttachedFilesMarker(in: text)
        }
        let excerpt = preview(text, matching: term)
        let hasAttachment = message.role == "user" && message.attachments?.isEmpty == false
        let matches = (excerpt != nil || hasAttachment) && source?.matches(message) == true
        guard excerpt != nil || matches else { return nil }
        let hit = ChatMatch(renderID: row.renderID, speaker: message.role == "user" ? .user : .assistant,
                            date: message.timestamp.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil },
                            excerpt: excerpt ?? preview(text, matching: "") ?? String(localized: "File"),
                            isWriting: streamingID != nil && message.messageId == streamingID, rowID: message.rowID)
        return (hit, matches)
    }

    static func room(_ events: [BotRoomEvent], in room: BotGroupRoom, term: String) -> [Self] {
        events.compactMap { event in
            guard event.isMessage, let excerpt = preview(event.payload["text"].text ?? "", matching: term) else { return nil }
            return ChatMatch(renderID: String(event.seq), speaker: event.findSpeaker,
                             date: event.timestamp.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil },
                             excerpt: excerpt, sender: event.findSpeaker == .user ? nil : event.sender(in: room))
        }
    }

    @concurrent static func scan(
        _ rows: [TranscriptMessage], term: String, streamingID: String?, hidesAttachmentPaths: Bool,
        seeking excerpt: SessionSearchExcerpt?, locations: [Int: HermesPromptJump.EarlierMessage]? = nil
    ) async -> (hits: [Self], passage: Passage) {
        var hits: [Self] = []
        var passage = Passage.missing
        for row in rows {
            guard !Task.isCancelled else { return ([], .missing) }
            guard var result = message(row, term: term, streamingID: streamingID,
                                       hidesAttachmentPaths: hidesAttachmentPaths, seeking: excerpt) else { continue }
            if let locations {
                guard let rowID = result.hit.rowID, let location = locations[rowID] else { continue }
                result.hit.earlier = location
            }
            hits.append(result.hit)
            if result.matches {
                passage = passage == .missing ? .unique(result.hit.id) : .ambiguous
            }
        }
        return (hits, passage)
    }
}

@MainActor @Observable final class ChatFind {
    enum Mode { case messages, prompts }

    struct Request: Equatable {
        let id = UUID()
        let text: String
        let immediate: Bool
        let excerpt: SessionSearchExcerpt?
    }

    struct Target: Equatable {
        let id = UUID()
        let renderID: String
        let pageID: UUID?
    }

    nonisolated init() {}

    private(set) var mode: Mode?
    private(set) var focusRequest: UUID?
    private(set) var request: Request?
    private(set) var hits: [ChatMatch] = []
    private(set) var visible: [ChatMatch] = []
    private(set) var selectedID: String?
    private(set) var target: Target?
    private(set) var highlight: TranscriptHighlight?
    private(set) var secondaryHighlight: TranscriptHighlight?
    private(set) var pendingExcerpt: SessionSearchExcerpt?
    @ObservationIgnored var pendingBotMatch: (match: BotChatMatch, returnsToSessions: Bool)?
    @ObservationIgnored private var matchedBotRoot: String?
    private(set) var returnsToSessions = false
    private(set) var hasSearched = false
    private(set) var isReading = false
    private(set) var newMatchID: String?
    private(set) var requestedEarlier: UUID?
    private var cursor: (offset: Int, boundary: Int)?
    private var historyEnded = false
    var hasOlder: Bool { liveHasOlder && !historyEnded }
    var liveHasOlder = false
    private(set) var timeline: HermesPromptJump.Timeline?
    private(set) var pendingSelection: ChatMatch?
    var revealedTarget: Target?
    @ObservationIgnored private var scannedStreamID: String?
    @ObservationIgnored var readerMoved = false
    var transcriptFailed = false
    var loadingOlder = false
    var loadFailed = false
    var failure: String?
    var retry = 0
    var title = ""
    var assistant = "Hermes"
    var roomMembers: [BotGroupRoom.Member]?
    var query = "" {
        didSet {
            guard oldValue != query else { return }
            matchedBotRoot = nil
            pendingExcerpt = nil
            returnsToSessions = false
            search(immediate: false)
        }
    }
    var speaker = ChatMatch.Speaker.all {
        didSet {
            guard speaker != oldValue else { return }
            pendingExcerpt = nil
            pendingSelection = nil
            requestedEarlier = nil
            returnsToSessions = false
            filter()
        }
    }

    var isPresented: Bool { mode != nil }
    var isPromptList: Bool { mode == .prompts }
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var term: String { request?.text ?? trimmedQuery }
    var index: Int { visible.firstIndex { $0.id == selectedID } ?? 0 }
    var resultLabel: String {
        guard hasSearched else { return "" }
        return visible.isEmpty ? String(localized: "No matches") : String(localized: "\(index + 1) of \(visible.count)")
    }

    func open(_ mode: Mode = .messages) {
        if self.mode != mode {
            close()
            self.mode = mode
            search()
        }
        focusRequest = mode == .messages ? UUID() : nil
        isReading = false
    }

    func identifyBotChat(root: String, tip: String?) {
        if let matchedBotRoot, matchedBotRoot != root { close() }
        guard let pending = pendingBotMatch else { return }
        pendingBotMatch = nil
        guard pending.match.conversationID == root || pending.match.conversationID == tip else { return }
        open(pending.match.excerpt, returnsToSessions: pending.returnsToSessions)
        matchedBotRoot = root
    }

    func open(_ excerpt: SessionSearchExcerpt, returnsToSessions: Bool = true) {
        close()
        mode = .messages
        query = excerpt.query
        pendingExcerpt = excerpt
        self.returnsToSessions = returnsToSessions
        search()
    }

    func close() {
        pendingBotMatch = nil
        matchedBotRoot = nil
        guard isPresented else { return }
        mode = nil
        query = ""
        speaker = .all
        focusRequest = nil
        returnsToSessions = false
        pendingExcerpt = nil
        timeline = nil
        liveHasOlder = false
        transcriptFailed = false
        loadingOlder = false
        failure = nil
        search()
    }

    func search(immediate: Bool = true) {
        hits = []
        visible = []
        clearSelection()
        hasSearched = false
        requestedEarlier = nil
        cursor = nil
        historyEnded = false
        loadFailed = false
        let term = pendingExcerpt?.searchTerm ?? trimmedQuery
        secondaryHighlight = term.isEmpty ? nil : TranscriptHighlight(term: term, selected: false)
        request = mode == .messages ? Request(text: term, immediate: immediate, excerpt: pendingExcerpt) : nil
        if isPromptList, let timeline { show(timeline) }
    }

    func refresh() {
        guard let request else { return }
        self.request = Request(text: request.text, immediate: hasSearched || request.immediate, excerpt: request.excerpt)
    }

    func run(_ input: Request, rows: [TranscriptMessage], streamingID: String?,
             hidesAttachmentPaths: Bool, selectsNewest: Bool = true) async {
        guard !Task.isCancelled, input == request else { return }
        scannedStreamID = streamingID
        let result = await ChatMatch.scan(rows, term: input.text, streamingID: streamingID,
                                          hidesAttachmentPaths: hidesAttachmentPaths, seeking: input.excerpt)
        guard !Task.isCancelled, request == input, scannedStreamID == streamingID else { return }
        var matches = result.hits
        if hits.first?.earlier != nil {
            let currentIDs = Set(result.hits.compactMap(\.rowID))
            matches = hits.filter { hit in
                guard let message = hit.earlier else { return false }
                return !currentIDs.contains(message.rowID)
            } + result.hits
        }
        apply(matches, passage: result.passage, selectsNewest: selectsNewest)
    }

    func run(_ input: Request, matches: [ChatMatch]) {
        guard input == request else { return }
        apply(matches, passage: .missing, selectsNewest: false)
    }

    private func apply(_ matches: [ChatMatch], passage: ChatMatch.Passage, selectsNewest: Bool) {
        let previous = visible.last?.id
        hits = matches
        hasSearched = true
        filter()
        if followExcerpt(passage) { return }
        if let newest = visible.last, !term.isEmpty, pendingExcerpt == nil {
            if selectedID == nil, selectsNewest, previous == nil {
                previewNewestIfNeeded()
            } else if let selectedID, let previous, previous != newest.id, selectedID != newest.id,
                      visible.contains(where: { $0.id == previous }) {
                newMatchID = newest.id
            }
        }
    }

    func updateStream(_ row: TranscriptMessage, for input: Request, hidesAttachmentPaths: Bool) async {
        guard hasSearched, input == request, pendingExcerpt == nil, !input.text.isEmpty else { return }
        let result = await ChatMatch.scan([row], term: input.text, streamingID: row.message.messageId,
                                          hidesAttachmentPaths: hidesAttachmentPaths, seeking: nil)
        guard !Task.isCancelled, input == request, let scannedStreamID, scannedStreamID == row.message.messageId else { return }
        let existed = hits.last?.id == row.renderID
        if existed && hits.last == result.hits.first { return }
        if existed { hits.removeLast() }
        else if result.hits.isEmpty { return }
        hits += result.hits
        filter()
        if !existed, visible.last?.id == row.renderID, let selectedID, selectedID != row.renderID {
            newMatchID = row.renderID
        }
    }

    func resetHistory() {
        guard isPromptList || cursor != nil || historyEnded || requestedEarlier != nil else { return }
        requestedEarlier = nil
        cursor = nil
        historyEnded = false
        loadFailed = false
        pendingSelection = nil
        if isPromptList {
            timeline = nil
            hits = []
            visible = []
            hasSearched = false
            if target?.pageID != nil { clearSelection() }
        } else {
            hits.removeAll { $0.earlier != nil }
            filter()
        }
    }

    func show(_ timeline: HermesPromptJump.Timeline) {
        self.timeline = timeline
        let term = term
        hits = timeline.prompts.reversed().compactMap { prompt in
            guard let preview = ChatMatch.preview(prompt.preview, matching: term) else { return nil }
            return ChatMatch(renderID: String(prompt.id), speaker: .user, date: prompt.date, excerpt: preview, prompt: prompt)
        }
        hasSearched = true
        filter()
    }

    struct Day: Identifiable {
        let id: Date?
        var rows: [ChatMatch]
    }

    func days(in calendar: Calendar) -> [Day] {
        var days: [Day] = []
        var indices: [Date?: Int] = [:]
        for match in visible.reversed() {
            let day = match.date.map(calendar.startOfDay(for:))
            if let index = indices[day] {
                days[index].rows.append(match)
            } else {
                indices[day] = days.count
                days.append(Day(id: day, rows: [match]))
            }
        }
        return days
    }

    private func filter() {
        visible = speaker == .all ? hits : hits.filter { $0.speaker == speaker }
        if let selectedID, !visible.contains(where: { $0.id == selectedID }) { clearSelection() }
        if let newMatchID, !visible.contains(where: { $0.id == newMatchID }) { self.newMatchID = nil }
    }

    private func clearSelection() {
        pendingSelection = nil
        selectedID = nil
        newMatchID = nil
        isReading = false
        target = nil
        highlight = nil
        revealedTarget = nil
    }

    func previewNewestIfNeeded() {
        guard selectedID == nil, pendingExcerpt == nil, mode == .messages, !term.isEmpty, let newest = visible.last else { return }
        if newest.earlier == nil { reveal(newest.id, renderID: newest.id) }
    }

    private func followExcerpt(_ passage: ChatMatch.Passage) -> Bool {
        guard pendingExcerpt != nil else { return false }
        switch passage {
        case .missing: return false
        case .unique(let id): select(id)
        case .ambiguous: showResults()
        }
        return true
    }

    func select(_ id: String) {
        guard let row = visible.first(where: { $0.id == id }) else { return }
        focusRequest = nil
        requestedEarlier = nil
        if row.prompt != nil || row.earlier != nil {
            pendingSelection = row
        } else {
            pendingSelection = nil
            pendingExcerpt = nil
            isReading = true
            reveal(row.id, renderID: row.renderID)
        }
    }

    func resolve(_ selection: ChatMatch, with jump: HermesPromptJump) async {
        guard selection == pendingSelection else { return }
        do {
            let renderID: String?
            if let prompt = selection.prompt, let timeline {
                try await jump.select(prompt, in: timeline)
                renderID = jump.pendingScroll.flatMap(jump.takeScroll) ?? jump.page?.rows.first?.renderID
            } else if let message = selection.earlier {
                renderID = try await jump.select(message)
            } else {
                throw HermesPromptReadError.missing
            }
            guard !Task.isCancelled, selection == pendingSelection else { return }
            guard let renderID else { throw HermesPromptReadError.missing }
            pendingSelection = nil
            pendingExcerpt = nil
            isReading = true
            reveal(selection.id, renderID: renderID, pageID: jump.page?.id)
        } catch {
            guard !Task.isCancelled, selection == pendingSelection else { return }
            pendingSelection = nil
            if selection.earlier != nil, error as? HermesPromptReadError == .missing {
                hits.removeAll { $0.id == selection.id }
                filter()
            }
            if !(error is CancellationError) {
                failure = selection.prompt == nil ? String(localized: "Could Not Load Messages") : HermesPromptJump.message(for: error)
            }
        }
    }

    private func reveal(_ id: String, renderID: String, pageID: UUID? = nil) {
        selectedID = id
        readerMoved = false
        if newMatchID == id { newMatchID = nil }
        highlight = TranscriptHighlight(term: term, selected: true)
        target = Target(renderID: renderID, pageID: pageID)
    }

    func searchFocusChanged(_ focused: Bool) {
        guard focused != (focusRequest != nil) else { return }
        focusRequest = focused ? UUID() : nil
    }

    func showOtherResults() {
        returnsToSessions = false
        showResults()
    }

    func showResults() {
        requestedEarlier = nil
        pendingExcerpt = nil
        pendingSelection = nil
        isReading = false
        focusRequest = nil
    }

    func step(_ direction: Int) {
        guard !visible.isEmpty, pendingSelection == nil, pendingExcerpt == nil else { return }
        let start = selectedID == nil ? (direction < 0 ? 0 : -1) : index
        select(visible[(start + direction + visible.count) % visible.count].id)
    }

    func searchEarlier() {
        guard hasOlder, !loadingOlder, requestedEarlier == nil else { return }
        loadFailed = false
        requestedEarlier = UUID()
    }

    func stopEarlierSearch() {
        requestedEarlier = nil
    }

    func finishedLoadingEarlier(_ loaded: Bool) {
        requestedEarlier = nil
        loadFailed = !loaded && hasOlder
        if loaded { refresh() }
    }

    func readEarlier(_ token: UUID, jump: HermesPromptJump, startingAt offset: Int,
                     excluding recent: [TranscriptMessage], hidesAttachmentPaths: Bool) async {
        guard !Task.isCancelled, requestedEarlier == token else { return }
        guard let source = jump.source else { finishedLoadingEarlier(false); return }
        var offset = offset
        var known = Set(recent.compactMap(\.message.rowID))
        known.formUnion(hits.compactMap(\.rowID))
        var boundaries = Set<Int>()
        do {
            if let cursor {
                let boundary = HermesPromptJump.EarlierMessage(source: source, rowID: cursor.boundary, offset: cursor.offset - 1)
                let found = try await jump.locate(boundary)
                guard !Task.isCancelled, requestedEarlier == token else { return }
                if let found { offset = found.offset + found.rows.count - found.index }
            }
            while requestedEarlier == token {
                let rows = try await jump.earlierRows(from: source, offset: offset)
                guard !Task.isCancelled, requestedEarlier == token else { return }
                if rows.count >= HermesREST.transcriptPageSize {
                    guard let first = rows.compactMap(HermesTranscriptHistory.id).first, boundaries.insert(first).inserted
                    else { throw BotFailure.unsupported }
                }
                var locations: [Int: HermesPromptJump.EarlierMessage] = [:]
                for (distance, raw) in rows.reversed().enumerated() {
                    guard let id = HermesTranscriptHistory.id(raw), known.insert(id).inserted else { continue }
                    locations[id] = .init(source: source, rowID: id, offset: offset + distance)
                }
                let page = HermesPromptJump.Page(rows, source: source)
                let result = await ChatMatch.scan(page.rows, term: term, streamingID: nil,
                                                  hidesAttachmentPaths: hidesAttachmentPaths,
                                                  seeking: request?.excerpt, locations: locations)
                guard !Task.isCancelled, requestedEarlier == token, source == jump.source else { return }
                offset += rows.count
                if let boundary = rows.first.flatMap(HermesTranscriptHistory.id) { cursor = (offset, boundary) }
                historyEnded = rows.count < HermesREST.transcriptPageSize
                if !result.hits.isEmpty {
                    hits.insert(contentsOf: result.hits, at: 0)
                    filter()
                }
                if followExcerpt(result.passage) { return }
                if historyEnded || (pendingExcerpt == nil && result.hits.contains { speaker == .all || $0.speaker == speaker }) {
                    break
                }
            }
            if requestedEarlier == token { requestedEarlier = nil }
        } catch {
            guard !Task.isCancelled, requestedEarlier == token else { return }
            finishedLoadingEarlier(false)
        }
    }
}

final class TranscriptHighlight: Equatable {
    let term: String
    let selected: Bool
    @MainActor lazy var markers = NSHashTable<UIView>.weakObjects()

    init(term: String, selected: Bool) {
        self.term = term
        self.selected = selected
    }

    static func == (lhs: TranscriptHighlight, rhs: TranscriptHighlight) -> Bool { lhs === rhs }
}

struct ChatFindHighlight: ViewModifier {
    @Environment(\.chatFind) private var find
    @AccessibilityFocusState private var focused: Bool
    let renderID: String
    let speaker: ChatMatch.Speaker

    func body(content: Content) -> some View {
        let selected = find?.target?.renderID == renderID
        content
            .environment(\.chatFindMatch, match(selected))
            .background {
                if selected && speaker != .user {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.tint.opacity(0.08))
                        .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 3) }
                        .padding(-6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityFocused($focused)
            .onChange(of: UIAccessibility.isVoiceOverRunning ? find?.revealedTarget : nil, initial: true) { _, target in
                if target?.renderID == renderID { focused = true }
            }
    }

    private func match(_ selected: Bool) -> TranscriptHighlight? {
        guard let find, find.target != nil else { return nil }
        if selected { return find.highlight }
        if find.isPromptList || find.speaker != .all && find.speaker != speaker { return nil }
        return find.secondaryHighlight
    }
}

struct ChatFindDriver: View {
    let find: ChatFind
    let model: ChatViewModel
    var ready = true

    @Environment(\.sidebarFind) private var sidebar
    @AppStorage(ChatTranscriptDisplaySettings.hidesAttachmentPathsKey) private var hidesAttachmentPaths = true
    @State private var liveVersion = 0
    @State private var updatingLive = false

    private struct Input: Equatable {
        let request: ChatFind.Request?
        let first: String?
        let last: String?
        let count: Int
        let stream: String?
        let hidesPaths: Bool
        let awaiting: Bool
    }

    var body: some View {
        let rows = model.displayedTranscriptMessages
        let streamingID = model.streamingAssistantMessageID
        let failed = model.messages.isEmpty && model.errorMessage != nil
        let awaitingTranscript = model.messages.isEmpty && (!ready || model.isLoading || failed)
        let input = Input(request: find.request, first: rows.first?.renderID, last: rows.last?.renderID,
                          count: rows.count, stream: streamingID, hidesPaths: hidesAttachmentPaths, awaiting: awaitingTranscript)
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: failed, initial: true) { find.transcriptFailed = failed }
            .onChange(of: model.hasOlderMessages, initial: true) { find.liveHasOlder = model.hasOlderMessages }
            .onChange(of: model.isLoadingOlderMessages, initial: true) { find.loadingOlder = model.isLoadingOlderMessages }
            .task(id: find.requestedEarlier) {
                guard let jump = model.promptJump, let token = find.requestedEarlier else { return }
                await find.readEarlier(token, jump: jump, startingAt: model.earlierHistoryOffset,
                                       excluding: rows, hidesAttachmentPaths: hidesAttachmentPaths)
            }
            .task(id: input) {
                guard !input.awaiting, let request = input.request else { return }
                if !request.immediate {
                    do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                }
                await find.run(request, rows: model.displayedTranscriptMessages,
                               streamingID: model.streamingAssistantMessageID, hidesAttachmentPaths: hidesAttachmentPaths,
                               selectsNewest: sidebar === find)
            }
            .onChange(of: streamingID.flatMap { id in rows.last { $0.message.messageId == id }?.message.content }) {
                if streamingID != nil, !find.term.isEmpty { updatingLive = true }
            }
            .task(id: updatingLive) {
                guard updatingLive else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                updatingLive = false
                liveVersion &+= 1
            }
            .task(id: liveVersion) {
                guard liveVersion > 0, let streamingID, let row = rows.last, let request = input.request else { return }
                if row.message.messageId == streamingID {
                    await find.updateStream(row, for: request, hidesAttachmentPaths: hidesAttachmentPaths)
                } else {
                    find.refresh()
                }
            }
    }
}

struct ChatPromptDriver: View {
    let find: ChatFind
    let jump: HermesPromptJump

    private struct Load: Equatable {
        let source: HermesPromptJump.Source?
        let retry: Int
        let prompts: Bool
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: jump.source) { find.resetHistory() }
            .onChange(of: find.target) {
                if let target = find.target, target.pageID == nil, jump.page != nil { jump.backToLatest() }
            }
            .task(id: find.pendingSelection) {
                guard let selection = find.pendingSelection else { return }
                await find.resolve(selection, with: jump)
            }
            .task(id: Load(source: jump.source, retry: find.retry, prompts: find.isPromptList)) {
                guard find.isPromptList else { return }
                guard let source = jump.source else { find.loadFailed = true; return }
                guard find.timeline?.source != source else { return }
                find.loadFailed = false
                do {
                    let timeline = try await jump.timeline(for: source)
                    guard !Task.isCancelled, find.isPromptList, jump.source == source else { return }
                    find.show(timeline)
                } catch {
                    guard !Task.isCancelled, find.isPromptList, jump.source == source else { return }
                    find.loadFailed = true
                }
            }
    }
}
