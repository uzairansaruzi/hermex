import CryptoKit
import Foundation
import Observation

struct BotFeedback: Equatable {
    let kind: AppHaptics.Feedback
    let id: Int

    init(_ kind: AppHaptics.Feedback, after previous: BotFeedback?) {
        self.kind = kind
        id = (previous?.id ?? 0) + 1
    }
}

@MainActor @Observable final class BotRoomReader {
    enum Link: Equatable { case idle, connecting, live, stopped }
    let key: BotRoomKey
    let connection: BotConnection
    @ObservationIgnored var initialSequence: Int? {
        didSet {
            didOpen = false
            transcript = BotRoomTranscriptState(sequence: initialSequence)
        }
    }
    @ObservationIgnored private(set) var transcript: BotRoomTranscriptState
    @ObservationIgnored private let cache: BotHistoryCache
    @ObservationIgnored private(set) var historyRemoval: Task<Void, Never>?
    private(set) var room: BotGroupRoom
    private(set) var events: [BotRoomEvent] = []
    private(set) var status = BotRoomStatus(.null)
    private(set) var link = Link.idle
    private(set) var errorMessage: String?
    private(set) var needsSignIn = false
    private(set) var hasEarlier = false
    private(set) var loadingEarlier = false
    private(set) var foreignAuthority = false
    var draft = "" {
        didSet {
            if let replyMention { self.replyMention = replyMention.following(oldValue, to: draft) }
        }
    }
    @ObservationIgnored private var replyMention: ReplyMention?
    @ObservationIgnored private var pendingShare = ""
    @ObservationIgnored private var visibleEditors: [UUID] = []
    @ObservationIgnored private var editorPosition: ComposerEditorPosition?
    private(set) var reply: Reply?
    private(set) var composerFocusRequest = 0
    private(set) var uncertainSend: Send?
    private(set) var commandMessage: String?
    private(set) var uncertainDisband = false
    private var renaming = false
    private(set) var busy = false
    private(set) var awaitingStop = false
    private(set) var inactiveActions = Set<BotRoomAction.Identity>()
    private(set) var feedback: BotFeedback?
    struct Reply: Equatable {
        let threadID: String?
        let name: String
        let quote: String
    }
    struct ReplyMention: Equatable {
        let text: String
        var offset: Int

        func following(_ old: String, to new: String) -> ReplyMention? {
            let before = Array(old.utf16), after = Array(new.utf16)
            guard offset + text.utf16.count <= before.count,
                  let moved = placement(from: before, to: after, prefixFirst: true),
                  placement(from: before, to: after, prefixFirst: false) == moved else { return nil }
            return ReplyMention(text: text, offset: moved)
        }

        private func placement(from before: [UInt16], to after: [UInt16], prefixFirst: Bool) -> Int? {
            let shortest = min(before.count, after.count)
            func commonPrefix(limit: Int) -> Int {
                var count = 0
                while count < limit, before[count] == after[count] { count += 1 }
                return count
            }
            func commonSuffix(limit: Int) -> Int {
                var count = 0
                while count < limit, before[before.count - 1 - count] == after[after.count - 1 - count] { count += 1 }
                return count
            }
            let head: Int, tail: Int
            if prefixFirst {
                head = commonPrefix(limit: shortest); tail = commonSuffix(limit: shortest - head)
            } else {
                tail = commonSuffix(limit: shortest); head = commonPrefix(limit: shortest - tail)
            }
            if before.count - tail <= offset { return offset + after.count - before.count }
            if head >= offset + text.utf16.count { return offset }
            return nil
        }

        func removed(from draft: String) -> String {
            let utf16 = draft.utf16
            guard let start = utf16.index(utf16.startIndex, offsetBy: offset, limitedBy: utf16.endIndex),
                  let end = utf16.index(start, offsetBy: text.utf16.count, limitedBy: utf16.endIndex),
                  utf16[start..<end].elementsEqual(text.utf16) else { return draft }
            var draft = draft
            draft.removeSubrange(start..<end)
            return draft
        }
    }
    struct SavedDraft {
        var text = ""
        var reply: Reply?
        var replyMention: ReplyMention?
        var pendingShare = ""
        var uncertainSend: Send?
        var editorPosition: ComposerEditorPosition?
        let authority: String?
        let epoch: Int?

        func isCurrent(in room: BotGroupRoom) -> Bool {
            authority == room.authority && epoch == room.epoch
        }

        func kept(in room: BotGroupRoom) -> SavedDraft? {
            guard !room.disbanded else { return nil }
            return isCurrent(in: room) ? self : textOnly(authority: room.authority, epoch: room.epoch)
        }

        func textOnly(authority: String?, epoch: Int?) -> SavedDraft? {
            let text = replyMention?.removed(from: text) ?? text
            guard text.contains(where: { !$0.isWhitespace }) || !pendingShare.isEmpty else { return nil }
            return SavedDraft(text: text, pendingShare: pendingShare, editorPosition: editorPosition,
                              authority: authority, epoch: epoch)
        }
    }
    struct Send: Equatable {
        let text: String
        let eventID: String
        let threadID: String
        let authority: String?
        let epoch: Int?
        init(text: String, threadID: String?, room: BotGroupRoom) {
            self.text = text; eventID = UUID().uuidString
            self.threadID = threadID ?? UUID().uuidString
            authority = room.authority; epoch = room.epoch
        }

        func isCurrent(in room: BotGroupRoom) -> Bool {
            authority == room.authority && epoch == room.epoch
        }
        var serverEventID: String {
            "user:" + SHA256.hash(data: Data(eventID.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
    @ObservationIgnored private var didOpen = false
    @ObservationIgnored private var dropsThreadStateWhenIdle = false
    @ObservationIgnored private var isRetired = false
    private var viewOwner: UUID?
    @ObservationIgnored private var commandID: UUID?
    @ObservationIgnored private var dispatched = false
    @ObservationIgnored private var sending: Send?
    @ObservationIgnored private var stateRevision = 0
    @ObservationIgnored private var log = BotRoomLog()
    @ObservationIgnored private var recentOwner: UUID?
    @ObservationIgnored private var hasRecentLog = false
    @ObservationIgnored private var wire: (any BotTransport)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var capabilities = BotRoomCapabilities(.null)
    @ObservationIgnored private var lastAuthority: BotJSON?
    @ObservationIgnored private let makeWire: @MainActor (BotConnection) -> any BotTransport
    @ObservationIgnored private let onExpired: () -> Void
    @ObservationIgnored private let onChanged: (BotGroupRoom) -> Void
    @ObservationIgnored private let onDisbanded: () -> Void
    @ObservationIgnored private let reconnect: BotReconnectSchedule

    init(key: BotRoomKey, connection: BotConnection, room: BotGroupRoom,
         cache: BotHistoryCache = .shared, initialSequence: Int? = nil, restoring saved: SavedDraft? = nil,
         makeWire: (@MainActor (BotConnection) -> any BotTransport)? = nil,
         onExpired: @escaping () -> Void = {},
         onChanged: @escaping (BotGroupRoom) -> Void = { _ in },
         onDisbanded: @escaping () -> Void = {},
         reconnectDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)],
         isNetworkAvailable: @escaping @MainActor () -> Bool = { NetworkPathMonitor.shared.isSatisfied }) {
        self.key = key; self.connection = connection; self.room = room
        self.cache = cache; self.initialSequence = initialSequence
        transcript = BotRoomTranscriptState(sequence: initialSequence)
        self.onChanged = onChanged; self.onDisbanded = onDisbanded
        self.makeWire = makeWire ?? { BotClient(saved: $0, server: key.server) }; self.onExpired = onExpired
        reconnect = BotReconnectSchedule(delays: reconnectDelays, limit: reconnectDelays.count,
                                         isNetworkAvailable: isNetworkAvailable)
        if let saved = saved?.kept(in: room) {
            draft = saved.text
            reply = saved.reply
            replyMention = saved.replyMention
            pendingShare = saved.pendingShare
            uncertainSend = saved.uncertainSend
            editorPosition = saved.editorPosition
            mergePendingShare()
        }
        if let recent = cache.recent.log(for: .init(key)) {
            log = recent; publishLog()
            hasRecentLog = true
        }
    }

    func homeLayoutWillChange() {
        visibleEditors.removeAll()
    }

    func showEditor(_ id: UUID) -> ComposerEditorPosition? {
        hideEditor(id)
        visibleEditors.append(id)
        guard mayEditDraft, editorPosition?.draft == draft else { return nil }
        return editorPosition
    }

    func hideEditor(_ id: UUID) {
        visibleEditors.removeAll { $0 == id }
    }

    func remember(_ position: ComposerEditorPosition, editor: UUID) {
        guard visibleEditors.last == editor else { return }
        editorPosition = position
    }

    func canAttach(_ owner: UUID) -> Bool {
        !isRetired && (viewOwner == nil || viewOwner == owner)
    }

    func retire() -> SavedDraft? {
        isRetired = true
        viewOwner = nil
        visibleEditors.removeAll()
        close()
        guard !uncertainDisband,
              reply != nil || uncertainSend != nil || draft.contains(where: { !$0.isWhitespace }) else { return nil }
        let saved = SavedDraft(text: draft, reply: reply, replyMention: replyMention, pendingShare: pendingShare,
                               uncertainSend: uncertainSend, editorPosition: editorPosition,
                               authority: room.authority, epoch: room.epoch)
        return foreignAuthority ? saved.textOnly(authority: room.authority, epoch: room.epoch) : saved
    }

    func open(owner: UUID? = nil, preservingLoadedHistory: Bool = false) async {
        guard !isRetired, !Task.isCancelled else { return }
        viewOwner = owner
        suspend()
        if preservingLoadedHistory && !log.events.isEmpty {
            hasRecentLog = true
        } else if let recent = cache.recent.log(for: .init(key)) {
            log = recent; publishLog()
            hasRecentLog = true
        } else {
            log = BotRoomLog(); events = []; hasEarlier = false; hasRecentLog = false
        }
        recentOwner = cache.recent.begin(.init(key))
        if needsSignIn {
            await historyRemoval?.value
            let cached = try? await cache.roomHistory(key)
            guard !isRetired, viewOwner == owner, wire == nil, !Task.isCancelled else { return }
            restore(cached); link = .stopped
            return
        }
        let client = makeWire(connection)
        wire = client; link = .connecting; errorMessage = nil
        client.onDisconnect = { [weak self, weak client] error in
            guard let self, let client, self.wire === client else { return }
            self.fail(error, client)
        }
        do {
            await historyRemoval?.value
            let cached = try? await cache.roomHistory(key)
            try check(client)
            restore(cached)
            try await client.connect()
            try check(client)
            let value = try await client.call(.groupsCapabilities)
            try check(client)
            capabilities = BotRoomCapabilities(value)
            guard capabilities.enabled else { throw BotFailure.unsupported }
            if uncertainDisband, try await reconcileDisband(client) { return }
            let latest = try await readState(client)
            var initial = log
            let target = didOpen ? nil : initialSequence
            if (!hasRecentLog && cached == nil) || latest < initial.cursor {
                initial.begin(latest: latest)
                if let sequence = target, sequence > 0, sequence <= latest {
                    initial.begin(latest: latest - sequence < 199 ? latest : sequence + 199)
                }
            }
            if let sequence = target, sequence > 0, sequence <= initial.earlierBoundary {
                let earlier = try await readPages(client, since: sequence - 1, through: initial.earlierBoundary)
                try check(client)
                for page in earlier { initial.apply(page) }
                initial.loadedEarlier(from: sequence - 1)
            }
            let pages = try await readPages(client, since: initial.cursor)
            try check(client)
            for page in pages { initial.apply(page) }
            log = initial; publishLog()
            if try observeAuthority(pages.last, client) { _ = try await readState(client) }
            try check(client)
            link = .live; didOpen = true; hasRecentLog = true
            reconnect.succeeded()
            saveRecentTranscript()
            pollTask = Task { [weak self, weak client] in
                while let interval = self?.status.interval, !Task.isCancelled {
                    do { try await Task.sleep(for: interval) } catch { return }
                    guard let self, let client, self.wire === client, !Task.isCancelled else { return }
                    await self.poll()
                }
            }
        } catch { fail(error, client) }
    }

    func poll() async {
        guard let client = wire, link == .live else { return }
        do {
            let latest = try await readState(client)
            guard latest > log.cursor else { return }
            let pages = try await readPages(client, since: log.cursor)
            try check(client)
            for page in pages { log.apply(page) }
            publishLog()
            if try observeAuthority(pages.last, client) { _ = try await readState(client) }
        } catch { fail(error, client) }
    }

    @discardableResult func loadEarlier() async -> Bool {
        guard let client = wire, link == .live, hasEarlier, !loadingEarlier, !Task.isCancelled else { return false }
        loadingEarlier = true
        defer { if wire === client { loadingEarlier = false } }
        let boundary = log.earlierBoundary
        let start = BotRoomLog.windowStart(before: boundary)
        do {
            let pages = try await readPages(client, since: start, through: boundary)
            try check(client)
            for page in pages { log.apply(page) }
            log.loadedEarlier(from: start); publishLog()
            return true
        } catch {
            if !Task.isCancelled { fail(error, client) }
            return false
        }
    }

    func leave(owner: UUID, preservingLoadedHistory: Bool = false) {
        guard viewOwner == owner else { return }
        if preservingLoadedHistory { suspend() } else { close() }
        viewOwner = nil
    }

    func networkPathDidChange() { reconnect.networkPathDidChange() }

    var earlierBoundary: Int { log.earlierBoundary }

    func suspend() {
        reconnect.cancel()
        ApprovalSummaries.shared.leave(summaryScope)
        saveRecentTranscript()
        if busy && dispatched {
            if let sending { uncertainSend = sending }
            commandMessage = String(localized: "Outcome unknown. Reconnect to check the room. Commands are never resent automatically.")
        }
        commandID = nil; busy = false; sending = nil; dispatched = false; renaming = false
        if dropsThreadStateWhenIdle { dropThreadState() }
        mergePendingShare()
        let old = wire; wire = nil
        pollTask?.cancel(); pollTask = nil
        old?.onDisconnect = nil; old?.onEvent = nil
        old?.close(); loadingEarlier = false; link = .idle
    }

    func close() {
        suspend(); log = BotRoomLog(); events = []; hasEarlier = false
        hasRecentLog = false
        status = BotRoomStatus(.null); lastAuthority = nil
    }

    var canParticipate: Bool {
        link == .live && !uncertainDisband && !foreignAuthority && capabilities.authority != nil && room.authority == capabilities.authority
    }
    var showsComposer: Bool { !foreignAuthority }
    var showsWelcome: Bool { link == .live && !hasEarlier && !BotRoomEvent.hasConversation(in: events) }
    var showsStop: Bool { status.working || status.stopping > 0 || awaitingStop }
    var mayStop: Bool { allows("groups.stop") && !busy && !awaitingStop && status.stopping == 0 && status.stoppable > 0 }
    var mayEditDraft: Bool { !busy && uncertainSend == nil }
    var maySend: Bool {
        guard allows("groups.send"), mayEditDraft, BotRoomRPC.validText(draft) else { return false }
        guard let replyMention else { return true }
        return replyMention.removed(from: draft).contains { !$0.isWhitespace }
    }
    var mayResend: Bool { allows("groups.send") && !busy && uncertainSend != nil }
    func offersReply(to event: BotRoomEvent) -> Bool {
        allows("groups.send") && uncertainSend == nil && event.isMessage
            && event.payload["text"].text?.contains(where: { !$0.isWhitespace }) == true
            && (event.threadID != nil || replyHandle(for: event) != nil)
    }

    func reply(to event: BotRoomEvent) {
        guard mayEditDraft, offersReply(to: event), let quote = event.replyQuote else { return }
        removeReplyMention()
        reply = Reply(threadID: event.threadID,
                      name: event.kind == "message.user" ? event.actor["display_name"].text ?? String(localized: "You") : event.sender(in: room),
                      quote: quote)
        replyMention = insertMention(replyHandle(for: event))
    }

    func focusComposer(mentioning handle: String?) {
        guard showsComposer, mayEditDraft else { return }
        _ = insertMention(handle)
    }

    private func insertMention(_ handle: String?) -> ReplyMention? {
        composerFocusRequest += 1
        guard let handle, !handle.isEmpty else { return nil }
        let first = draft.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init)
        guard first?.caseInsensitiveCompare("@" + handle) != .orderedSame else { return nil }
        let mention = ReplyMention(text: "@\(handle) ", offset: 0)
        draft = mention.text + draft
        return mention
    }

    private func dropThreadState() {
        guard !busy else { dropsThreadStateWhenIdle = true; return }
        dropsThreadStateWhenIdle = false
        removeReplyMention()
        reply = nil; uncertainSend = nil
        mergePendingShare()
        publishLog()
    }

    @discardableResult private func removeReplyMention() -> NSRange? {
        guard let replyMention else { return nil }
        self.replyMention = nil
        let kept = replyMention.removed(from: draft)
        guard kept != draft else { return nil }
        draft = kept
        return NSRange(location: replyMention.offset, length: replyMention.text.utf16.count)
    }

    private func replyHandle(for event: BotRoomEvent) -> String? {
        guard event.kind == "message.member", let handle = event.member(in: room)?.handle, !handle.isEmpty else { return nil }
        return handle
    }

    func acceptSharedText(_ text: String) {
        guard !isRetired, !text.isEmpty else { return }
        pendingShare += (pendingShare.isEmpty ? "" : "\n\n") + text
        mergePendingShare()
    }

    private func mergePendingShare() {
        guard mayEditDraft, !pendingShare.isEmpty else { return }
        draft += (draft.isEmpty ? "" : "\n\n") + pendingShare
        pendingShare = ""
    }

    @discardableResult func cancelReply() -> NSRange? {
        guard mayEditDraft else { return nil }
        let removed = removeReplyMention()
        reply = nil
        return removed
    }

    private func allows(_ method: String) -> Bool { canParticipate && capabilities.methods.contains(method) }
    func mayAct(_ action: BotRoomAction) -> Bool { !busy && isPendingAndAnswerable(action) }

    private func isPendingAndAnswerable(_ action: BotRoomAction) -> Bool {
        action.isAnswerable && !inactiveActions.contains(action.id) && status.actions.contains(action)
            && allows(action.method)
    }

    var showsRename: Bool { !foreignAuthority && capabilities.methods.contains("groups.rename") }
    var showsDisband: Bool { !foreignAuthority && capabilities.methods.contains("groups.disband") }
    var mayRename: Bool { allows("groups.rename") && !busy }
    var finishingStop: Bool { status.stopping > 0 || awaitingStop }
    var mayDisband: Bool { allows("groups.disband") && !busy && !finishingStop }

    func rename(_ name: String) async {
        guard mayRename, BotRoomRPC.validName(name), name != room.name else { return }
        renaming = true
        await command(.groupsRename(roomID: key.roomID, eventID: UUID().uuidString, name: name), validate: {}, accept: { result in
            guard let updated = BotGroupRoom(result["room"]), updated.id == self.key.roomID,
                  !updated.disbanded else { throw BotFailure.unsupported }
            self.stateRevision += 1
            self.room = updated; self.onChanged(updated)
        })
    }

    func disband() async {
        guard mayDisband else { return }
        let owner = viewOwner
        await command(.groupsDisband(roomID: key.roomID), validate: {
            guard !self.finishingStop else { throw BotFailure.stale }
            self.uncertainDisband = true
        }, accept: { result in
            guard result["tombstone"]["room_id"].text == self.key.roomID,
                  result["tombstone"]["disbanded_at"].number != nil else { throw BotFailure.unsupported }
            self.finishDisband()
        })
        if viewOwner == owner && uncertainDisband && link == .stopped { await open(owner: owner) }
    }

    private func finishDisband() {
        uncertainDisband = false; discardHistory(); close(); onDisbanded()
    }

    private func reconcileDisband(_ client: any BotTransport) async throws -> Bool {
        let rooms = try await BotRoomList.read(client) { try self.check(client) }
        if !rooms.contains(where: { $0.id == key.roomID }) { finishDisband(); return true }
        uncertainDisband = false
        commandMessage = String(localized: "The room is still present. Disband was not confirmed.")
        return false
    }

    func send(retry: Bool = false) async {
        guard retry ? mayResend : maySend else { return }
        let request = retry ? uncertainSend! : Send(text: draft, threadID: reply?.threadID, room: room)
        sending = request
        let send = HermesCall.groupsSend(roomID: key.roomID, eventID: request.eventID, text: request.text, threadID: request.threadID)
        await command(send, validate: {}, accept: { result in
            guard result["accepted"].flag == true, result["client_event_id"].text == request.eventID,
                  result["event"]["room_id"].text == self.key.roomID,
                  result["event"]["kind"].text == "message.user",
                  result["event"]["payload"]["thread_id"].text == request.threadID,
                  result["event"]["payload"]["text"].text != nil,
                  BotRoomEvent(result["event"]) != nil else { throw BotFailure.unsupported }
            self.log.acknowledge(result["event"])
            self.uncertainSend = nil; self.sending = nil
            if self.draft == request.text { self.draft = ""; self.reply = nil }
            self.publishLog()
            self.feedback = BotFeedback(.light, after: self.feedback)
        })
    }

    func stop() async {
        guard mayStop else { return }
        await command(.groupsStop(roomID: key.roomID, cancelID: UUID().uuidString),
                      validate: { guard self.status.stoppable > 0 else { throw BotFailure.stale } }, accept: { result in
            guard result["cancelled"].integer != nil else { throw BotFailure.unsupported }
            self.awaitingStop = true
            self.feedback = BotFeedback(.medium, after: self.feedback)
        })
    }

    private var summaryScope: ApprovalSummaries.Scope {
        .init(server: key.server, connectionID: connection.id, conversation: .room(id: key.roomID, epoch: room.epoch))
    }

    func summaryPresentation(for action: BotRoomAction) -> ApprovalSummaryPresentation? {
        guard isPendingAndAnswerable(action), let client = wire, let approval = action.approval,
              let profile = room.members.first(where: { $0.id == action.id.member })?.profile, !profile.isEmpty,
              let input = ApprovalSummaries.input(description: approval.consequence, command: approval.command,
                                                  cwd: approval.workingDirectory) else { return nil }
        let key = ApprovalSummaries.Key(scope: summaryScope, request: .room(action.id))
        return ApprovalSummaryPresentation(key: key) { [weak self] in
            guard let self else { throw BotFailure.stale }
            let reply = try await client.call(.approvalSummary(input: input, language: ApprovalSummaries.language(), sessionID: nil, profile: profile), validateDispatch: {
                guard self.wire === client, self.summaryScope == key.scope, self.isPendingAndAnswerable(action) else { throw BotFailure.stale }
            })
            guard let text = reply["text"].text else { throw BotFailure.unsupported }
            return text
        }
    }

    func act(_ action: BotRoomAction, choice: BotApprovalRequest.Choice? = nil) async {
        guard mayAct(action), let call = action.call(roomID: key.roomID, choice: choice) else { return }
        let summaryKey = ApprovalSummaries.Key(scope: summaryScope, request: .room(action.id))
        await command(call, validate: {
            guard self.status.actions.contains(action), !self.inactiveActions.contains(action.id) else { throw BotFailure.stale }
            self.inactiveActions.insert(action.id)
        }, accept: { result in
            let acknowledged = action.isRetry ? "retried" : action.isDiscard ? "discarded" : "approved"
            guard result[acknowledged].flag == true else { throw BotFailure.unsupported }
            if action.approval != nil, let choice {
                ApprovalSummaries.shared.remove(summaryKey)
                self.feedback = BotFeedback(choice == .deny ? .warning : .light, after: self.feedback)
            }
        })
    }

    private func command(_ call: HermesCall, validate: @escaping () throws -> Void,
                         accept: (BotJSON) throws -> Void) async {
        guard let client = wire, allows(call.method), !busy else { sending = nil; return }
        let token = UUID(), epoch = room.epoch
        commandID = token; busy = true; dispatched = false; commandMessage = nil
        do {
            let result = try await client.call(call, validateDispatch: { [weak self] in
                guard let self, self.commandID == token, self.wire === client, self.allows(call.method),
                      self.room.epoch == epoch, !Task.isCancelled else { throw BotFailure.stale }
                try validate()
                self.dispatched = true
                self.stateRevision += 1
            })
            guard commandID == token, wire === client else { return }
            try check(client)
            try accept(result)
        } catch {
            guard commandID == token, wire === client else { return }
            if let rejection = error as? BotRoomFailure {
                if case .groupsDisband = call { uncertainDisband = false }
                commandMessage = rejection.localizedDescription
                if rejection.reason == "authority_conflict" { foreignAuthority = true }
                if rejection.expired { discardHistory(); close(); onExpired(); return }
            } else if dispatched {
                if let sending { uncertainSend = sending }
                commandMessage = String(localized: "Outcome unknown. Reconnect to check the room. Commands are never resent automatically.")
            } else { commandMessage = error.localizedDescription }
        }
        guard commandID == token, wire === client else { return }
        commandID = nil; busy = false; dispatched = false; sending = nil; renaming = false
        if dropsThreadStateWhenIdle { dropThreadState() }
        mergePendingShare()
        if uncertainDisband {
            do { if try await reconcileDisband(client) { return } }
            catch { fail(error, client); return }
        }
        await poll()
    }

    private func check(_ client: any BotTransport) throws {
        guard wire === client, !Task.isCancelled else { throw BotFailure.stale }
    }

    private func readState(_ client: any BotTransport) async throws -> Int {
        stateRevision += 1
        let revision = stateRevision
        let value = try await client.call(.groupsState(roomID: key.roomID))
        try check(client)
        guard let updated = BotGroupRoom(value["room"]), updated.id == key.roomID else { throw BotFailure.unsupported }
        guard revision == stateRevision else { return room.latestSeq }
        if updated.disbanded { throw BotRoomFailure(code: 4114, reason: nil) }
        let previousSummaryScope = summaryScope
        let authorityMoved = room.epoch != nil && (room.authority != updated.authority || room.epoch != updated.epoch)
        if !renaming && room != updated { room = updated; onChanged(updated) }
        if authorityMoved || uncertainSend.map({ !$0.isCurrent(in: updated) }) == true { dropThreadState() }
        if previousSummaryScope != summaryScope { ApprovalSummaries.shared.retain([], in: previousSummaryScope) }
        let nextStatus = BotRoomStatus(value["driver_status"])
        let pendingSummaries = nextStatus.actions.filter { $0.approval != nil }.map {
            ApprovalSummaries.Key(scope: summaryScope, request: .room($0.id))
        }
        ApprovalSummaries.shared.retain(Set(pendingSummaries), in: summaryScope)
        if status != nextStatus { status = nextStatus }
        if !busy && nextStatus.stopping == 0 { awaitingStop = false }
        let pendingIDs = Set(nextStatus.actions.map(\.id))
        inactiveActions = inactiveActions.filter { !["retry", "discard"].contains($0.kind) || pendingIDs.contains($0) }
        let foreign = updated.isForeign(to: capabilities.authority)
        if foreignAuthority != foreign { foreignAuthority = foreign }
        return updated.latestSeq
    }

    private func readPages(_ client: any BotTransport, since: Int, through: Int? = nil) async throws -> [BotJSON] {
        var cursor = since
        var pages: [BotJSON] = []
        let receivedAt = Date()
        while true {
            let limit = min(capabilities.pageLimit, through.map { max(1, $0 - cursor) } ?? capabilities.pageLimit)
            let page = try await client.call(.groupsLog(roomID: key.roomID, sinceSeq: cursor, limit: limit))
            try check(client)
            guard page["events"].list != nil, let next = page["cursor"].integer, next >= cursor,
                  let more = page["has_more"].flag else { throw BotFailure.unsupported }
            pages.append(page)
            if !more || through.map({ next >= $0 }) == true { break }
            guard next > cursor else { throw BotFailure.unsupported }
            cursor = next
        }
        let projection = BotJSON.object([
            "events": .array(pages.flatMap { $0["events"].list ?? [] }),
            "cursor": pages.last?["cursor"] ?? .number(Double(since))
        ])
        try? await cache.appendRoom(key: key, room: room, page: projection, since: since, receivedAt: receivedAt)
        try check(client)
        return pages
    }

    private func observeAuthority(_ page: BotJSON?, _ client: any BotTransport) throws -> Bool {
        try check(client)
        guard let authority = page?["authority"], authority != .null else { return false }
        let moved = lastAuthority != nil && lastAuthority != authority
        lastAuthority = authority
        if let owner = authority["gateway_id"].text, let local = capabilities.authority, owner != local {
            foreignAuthority = true
        }
        return moved
    }

    private func restore(_ cached: BotHistoryCache.Snapshot?) {
        guard let cached, !hasRecentLog else { return }
        var restored = BotRoomLog()
        restored.apply(cached.replayPage)
        restored.loadedEarlier(from: cached.earlierBoundary ?? 0)
        log = restored; publishLog()
    }

    private func publishLog() {
        let pendingIDs = Set([uncertainSend, sending].compactMap { $0?.serverEventID })
        let visible = log.events.filter { event in
            event.kind != "message.user" || !pendingIDs.contains(event.eventID ?? "")
        }
        if events != visible { events = visible }
        hasEarlier = log.earlierBoundary > 0
    }

    private func saveRecentTranscript() {
        guard link == .live, !busy, !uncertainDisband, let recentOwner else { return }
        cache.recent.save(log.recentWindow(), for: .init(key), owner: recentOwner)
    }

    private func discardHistory() {
        let cache = cache, key = key
        cache.recent.remove { $0 == .init(key) }
        recentOwner = nil
        historyRemoval = Task { try? await cache.removeRoom(key) }
    }

    private func fail(_ error: Error, _ client: any BotTransport) {
        guard wire === client else { return }
        suspend(); link = .stopped
        errorMessage = error.localizedDescription
        needsSignIn = error as? BotFailure == .rejected(401)
        if let failure = error as? BotRoomFailure, failure.expired { discardHistory(); close(); onExpired() }
        let heals = switch error as? BotFailure {
        case .transport: true
        case .rejected: BotConnectionAdvice.isRetryable(error)
        default: error is URLError
        }
        guard let owner = viewOwner, heals else { return }
        reconnect.schedule { [weak self] in
            guard let self, self.viewOwner == owner, self.link == .stopped else { return }
            await self.open(owner: owner, preservingLoadedHistory: true)
        }
    }
}
