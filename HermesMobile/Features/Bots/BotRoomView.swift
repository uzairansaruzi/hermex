import SwiftUI

@MainActor struct BotRoomConnectionLifecycle: ViewModifier {
    let reader: BotRoomReader
    let revision: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var foreground = false
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) {
                switch scenePhase {
                case .active: foreground = true
                case .background: leave()
                default: break
                }
            }
            .task(id: foreground && reader.canAttach(owner) ? revision : nil) {
                guard foreground, reader.canAttach(owner) else { return }
                await reader.open(owner: owner, preservingLoadedHistory: true)
            }
            .onChange(of: NetworkPathMonitor.shared.changeCount) {
                if foreground && reader.canAttach(owner) { reader.networkPathDidChange() }
            }
            .onAppear { if scenePhase == .active { foreground = true } }
            .onDisappear(perform: leave)
    }

    private func leave() {
        foreground = false
        reader.leave(owner: owner, preservingLoadedHistory: true)
    }
}

@MainActor @Observable final class BotRoomTranscriptState {
    var followLatch = ChatScrollPolicy.FollowLatch()
    var pendingSequence: Int?
    var window = BotRoomTranscriptWindow()
    @ObservationIgnored let scrollReader = TranscriptReader()

    init(sequence: Int?) {
        pendingSequence = sequence
    }
}

@MainActor struct BotRoomView: View {
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    private let reader: BotRoomReader
    @State private var revision = UUID()
    @State private var showingProfile = false
    @State private var visible = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrollPosition = ChatScrollPositionController()
    @State private var isNearBottom: Bool
    private let timeline: BotRoomTranscriptState
    @State private var showRequestID = UUID()
    @State private var dismissedErrors: Set<String> = []
    @State private var find = ChatFind()
    private var followsLatest: Bool { timeline.followLatch.isFollowing }
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let onUpdateSignIn: () -> Void

    init(reader: BotRoomReader, roster: [BotProfile], avatars: [String: UIImage], onUpdateSignIn: @escaping () -> Void = {}) {
        self.reader = reader; self.roster = roster; self.avatars = avatars
        self.onUpdateSignIn = onUpdateSignIn
        timeline = reader.transcript
        _isNearBottom = State(initialValue: reader.transcript.followLatch.isFollowing)
    }

    var body: some View {
        GeometryReader { viewport in
            let short = viewport.size.height < ComposerTextInputHeight.shortViewportHeight
            transcript(width: viewport.size.width)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer(short: short)
                    .frame(maxWidth: .infinity)
                    .background {
                        Color(.appCanvas)
                            .ignoresSafeArea(.container, edges: .bottom)
                            .overlay(alignment: .top) {
                                LinearGradient(colors: [Color(.appCanvas).opacity(0), Color(.appCanvas)],
                                               startPoint: .top, endPoint: .bottom)
                                    .frame(height: 16)
                                    .offset(y: -16)
                            }
                            .allowsHitTesting(false)
                    }
            }
            .environment(\.composerViewportHeight, viewport.size.height)
        }
        .modifier(ChatFindPresentation(find: find, back: find.close))
        .background {
            if find.mode == .messages { BotRoomFindDriver(find: find, reader: reader) { revision = UUID() } }
        }
        .environment(\.chatFind, find)
        .focusedSceneValue(\.findInChat, visible ? find : nil)
        .onChange(of: find.mode, initial: true) {
            guard find.isPresented else { return }
            find.title = reader.room.name
            find.assistant = String(localized: "Bots")
        }
        .onChange(of: AppLock.shared.isLocked) { if AppLock.shared.isLocked { find.close() } }
        .themedPageBackground()
        .task(id: pill?.errorText) {
            guard let text = pill?.errorText else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            dismissedErrors.insert(text)
        }
        .onChange(of: errorTexts) { _, current in dismissedErrors.formIntersection(current) }
        .onChange(of: reader.busy) { _, busy in if busy { dismissedErrors = [] } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingProfile = true } label: {
                    HStack(spacing: 8) {
                        BotRoomAvatars(room: reader.room, roster: roster, avatars: avatars, size: 34, clustered: true)
                        Text(reader.room.name).font(AppFont.headline()).lineLimit(1)
                    }
                    .modifier(BotChatTitlePillFallback())
                }
                .accessibilityLabel(reader.room.name)
                .accessibilityHint("Opens this room’s profile.")
            }
            if !find.isPresented, !reader.events.isEmpty || reader.hasEarlier {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Find in Room", systemImage: "text.magnifyingglass") { find.open() }
                }
            }
        }
        .navigationDestination(isPresented: $showingProfile) {
            BotRoomProfileView(reader: reader, roster: roster, avatars: avatars, onUpdateSignIn: onUpdateSignIn)
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .modifier(BotRoomConnectionLifecycle(reader: reader, revision: revision))
        .onChange(of: reader.feedback) { _, feedback in
            if let feedback { ChatHaptics.botFeedback(feedback.event, isEnabled: isHapticsEnabled) }
        }
        .transcriptLinks()
    }

    private func transcript(width: CGFloat) -> some View {
        let layout = ChatScrollPositionController.Layout(
            contentWidth: ChatReadingWidth.contentWidth(viewportWidth: width, horizontalPadding: 16),
            dynamicTypeSize: dynamicTypeSize
        )
        return ScrollViewReader { proxy in
            let start = timeline.window.start(in: reader.events, keeping: timeline.pendingSequence)
            let hasHiddenEvents = start > 0
            let mediaNamespace = "\(reader.key.server.absoluteString)|bot-room:\(reader.room.id)"
            let showsWelcome = reader.showsWelcome
            ScrollView {
                ZStack {
                    if showsWelcome { Color.clear.containerRelativeFrame(.vertical) }
                    VStack(spacing: 16) {
                        if hasHiddenEvents || reader.hasEarlier {
                            Button("Load earlier", systemImage: "arrow.up") { loadEarlier(proxy: proxy) }
                                .font(AppFont.subheadline(weight: .medium))
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                .disabled(!hasHiddenEvents && (reader.loadingEarlier || reader.link != .live))
                        }
                        if reader.foreignAuthority {
                            Label("Managed by another Hermes", systemImage: "lock")
                                .font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                        }
                        ForEach(reader.events[start...]) { event in
                            BotRoomEventView(
                                event: event,
                                room: reader.room,
                                roster: roster,
                                avatars: avatars,
                                transcriptMediaCacheNamespace: mediaNamespace,
                                reader: reader,
                                offersReply: reader.offersReply(to: event)
                            )
                            .reportsReflowFrame(String(event.seq), to: scrollPosition, layout: layout, isFollowing: followsLatest)
                        }
                        if showsWelcome {
                            BotRoomWelcomeView(room: reader.room, roster: roster, avatars: avatars,
                                               allowsMentions: reader.showsComposer && reader.mayEditDraft,
                                               onMention: reader.focusComposer(mentioning:))
                        }
                        Color.clear.frame(height: 0).id("room-actions")
                        ForEach(Array(reader.status.actions.enumerated()), id: \.offset) { _, action in
                            BotRoomActionCard(reader: reader, action: action)
                        }
                        Color.clear.frame(height: 1).id("room-bottom")
                    }
                    .padding(16)
                    .frame(maxWidth: ChatReadingWidth.maximumWidth(horizontalPadding: 16))
                    .frame(maxWidth: .infinity)
                    .id("room-content")
                    .coordinateSpace(.named(ChatTranscriptView.contentCoordinateSpace))
                    .environment(\.transcriptDisclosures, timeline.scrollReader.disclosures)
                    .background {
                        ChatScrollObserver(
                            isStreamingText: false, scrollPositionController: scrollPosition,
                            onFollowEvent: handleFollowEvent,
                            onMetrics: updateScrollMetrics
                        )
                        .accessibilityHidden(true)
                    }
                }
            }
            .onAppear {
                scrollPosition.resyncToTop = { proxy.scrollTo("room-content", anchor: .top) }
                timeline.scrollReader.appeared(scrollPosition, isFollowing: followsLatest)
            }
            .onDisappear { timeline.scrollReader.disappeared(scrollPosition) }
            .scrollDismissesKeyboard(.interactively)
            .preparesResponseSelectionAtRest()
            .adaptiveSoftScrollEdges()
            .contentShape(Rectangle())
            .onTapGesture(perform: dismissKeyboard)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(ChatScrollPolicy.sizeChangeAnchor(shouldFollowLatestMessage: followsLatest), for: .sizeChanges)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height
            } action: { previous, available in
                guard available < previous, available > 0, followsLatest,
                      timeline.pendingSequence == nil, !reader.events.isEmpty else { return }
                proxy.scrollTo("room-bottom", anchor: .bottom)
            }
            .onChange(of: availableSearchSequence, initial: true) { _, sequence in
                guard let sequence else { return }
                handleFollowEvent(.userScrollBegin)
                timeline.window.reveal(sequence, in: reader.events)
                proxy.scrollTo(sequence, anchor: .center)
                timeline.pendingSequence = nil
            }
            .task(id: find.target) { await revealMatch(proxy: proxy) }
            .onChange(of: reader.events.last?.seq, initial: true) { seedWindow() }
            .onChange(of: reader.link) { seedWindow() }
            .onChange(of: reader.events.last?.seq) {
                if timeline.pendingSequence == nil && followsLatest { proxy.scrollTo("room-bottom", anchor: .bottom) }
            }
            .onChange(of: showRequestID) { proxy.scrollTo("room-actions", anchor: .top) }
            .overlay(alignment: .bottom) {
                if !isNearBottom && !reader.events.isEmpty {
                    ChatScrollToBottomButton(bottomPadding: 12) {
                        scrollPosition.stopMomentum()
                        handleFollowEvent(.reset)
                        proxy.scrollTo("room-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func composer(short: Bool) -> some View {
        VStack(spacing: short ? 4 : 8) {
            if let pill {
                BotComposerPillView(pill: pill, onReconnect: { revision = UUID() }, onUpdateSignIn: onUpdateSignIn,
                    onShowRequest: { dismissKeyboard(); showRequestID = UUID() },
                    onDismissError: { if let text = pill.errorText { dismissedErrors.insert(text) } },
                    onRetrySend: { Task { await reader.send(retry: true) } })
            }
            if reader.showsComposer {
                BotRoomComposerView(
                    reader: reader, roster: roster, avatars: avatars,
                    chipBots: BotRoomMentions.chipReferences(room: reader.room, roster: roster, avatars: avatars)
                )
            }
        }
        .frame(maxWidth: ChatReadingWidth.maximumWidth(horizontalPadding: 16))
    }

    private var availableSearchSequence: Int? {
        timeline.pendingSequence.flatMap { sequence in reader.events.contains { $0.seq == sequence } ? sequence : nil }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func seedWindow() {
        timeline.window.seed(reader.events, live: reader.link == .live, following: followsLatest)
    }

    private func revealMatch(proxy: ScrollViewProxy) async {
        guard let target = find.target, let sequence = Int(target.renderID),
              reader.events.contains(where: { $0.seq == sequence }) else { return }
        handleFollowEvent(.userScrollBegin)
        scrollPosition.stopMomentum()
        timeline.window.reveal(sequence, in: reader.events)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        await Task.yield()
        guard !Task.isCancelled, find.target == target else { return }
        let context = UnitPoint(x: 0.5, y: 0.35)
        withTransaction(transaction) { proxy.scrollTo(sequence, anchor: context) }
        await Task.yield()
        guard !Task.isCancelled, find.target == target else { return }
        let anchor = scrollPosition.searchAnchor(for: target.renderID, highlight: find.highlight, fallback: context)
        if anchor != context {
            withTransaction(transaction) { proxy.scrollTo(sequence, anchor: anchor) }
        }
        guard find.revealedTarget != target else { return }
        find.revealedTarget = target
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(find.resultLabel).post()
        }
    }

    private func loadEarlier(proxy: ScrollViewProxy) {
        handleFollowEvent(.userScrollBegin)
        let firstShown = reader.events.isEmpty ? nil : reader.events[timeline.window.start(in: reader.events)].seq
        Task {
            if !timeline.window.showEarlier(in: reader.events) {
                await reader.loadEarlier()
                guard visible, !Task.isCancelled, timeline.window.showEarlier(in: reader.events) else { return }
            }
            guard let firstShown else { return }
            await Task.yield()
            guard visible, !Task.isCancelled else { return }
            proxy.scrollTo(firstShown, anchor: .top)
        }
    }

    private func handleFollowEvent(_ event: ChatScrollPolicy.FollowEvent) {
        switch event {
        case .userScrollBegin, .reset: scrollPosition.releaseHold()
        default: break
        }
        let next = ChatScrollPolicy.resolveFollow(current: timeline.followLatch, event: event)
        if next != timeline.followLatch { timeline.followLatch = next }
    }

    private func updateScrollMetrics(_ metrics: ChatScrollMetrics) {
        let wasNearBottom = isNearBottom
        isNearBottom = metrics.isNearBottom
        handleFollowEvent(.contentScrolled(
            isAtBottom: ChatScrollPolicy.isAtBottom(distanceFromBottom: metrics.distanceFromBottom),
            isUserScrolling: metrics.isUserInteracting,
            movedAwayFromBottom: metrics.movedAwayFromBottom, wasNearBottom: wasNearBottom))
    }

    private var errorTexts: [String] {
        [reader.commandMessage, reader.errorMessage].compactMap { $0 }
    }

    private var pill: BotComposerPill? {
        BotComposerPill.room(link: reader.link, blocked: reader.status.blocked,
            hasActions: !reader.status.actions.isEmpty, mayRetry: reader.mayResend, needsSignIn: reader.needsSignIn,
            errorText: errorTexts.first { !dismissedErrors.contains($0) })
    }
}

struct BotRoomTranscriptWindow: Equatable {
    static let pageSize = 50
    private var oldestShown: Int?

    func start(in events: [BotRoomEvent], keeping sequence: Int? = nil) -> Int {
        let newestPage = max(0, events.count - Self.pageSize)
        let start = oldestShown.flatMap { oldest in
            Self.contains(oldest, in: events) ? events.firstIndex { $0.seq >= oldest } : nil
        } ?? newestPage
        guard let sequence, let hit = events.firstIndex(where: { $0.seq == sequence }) else { return start }
        return min(start, hit)
    }

    mutating func seed(_ events: [BotRoomEvent], live: Bool, following: Bool = false) {
        guard !events.isEmpty else { oldestShown = nil; return }
        guard live else { return }
        if following || !(oldestShown.map { Self.contains($0, in: events) } ?? false) {
            oldestShown = events[max(0, events.count - Self.pageSize)].seq
        }
    }

    private static func contains(_ sequence: Int, in events: [BotRoomEvent]) -> Bool {
        guard let first = events.first, let last = events.last else { return false }
        return (first.seq...last.seq).contains(sequence)
    }

    mutating func reveal(_ sequence: Int, in events: [BotRoomEvent]) {
        guard !events.isEmpty else { return }
        oldestShown = min(events[start(in: events)].seq, sequence)
    }

    mutating func showEarlier(in events: [BotRoomEvent]) -> Bool {
        let start = start(in: events)
        guard start > 0 else { return false }
        oldestShown = events[max(0, start - Self.pageSize)].seq
        return true
    }
}

extension BotRoomEvent {
    var findSpeaker: ChatMatch.Speaker {
        kind == "message.user" ? .user : .member(payload["member_id"].text ?? actor["id"].text ?? "")
    }
}

private struct BotRoomFindDriver: View {
    let find: ChatFind
    let reader: BotRoomReader
    let reconnect: () -> Void
    @State private var awaitingLink: UUID?
    @State private var resumed: UUID?

    private struct EarlierRequest: Equatable {
        let token: UUID?
        let resumed: UUID?
    }

    private struct Input: Equatable {
        let request: ChatFind.Request?
        let first: Int?
        let last: Int?
        let count: Int
        let members: [BotGroupRoom.Member]
    }

    var body: some View {
        let events = reader.events
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: reader.hasEarlier, initial: true) { _, older in find.liveHasOlder = older }
            .onChange(of: reader.loadingEarlier, initial: true) { _, loading in find.loadingOlder = loading }
            .onChange(of: reader.room.members, initial: true) { find.roomMembers = reader.room.members }
            .task(id: EarlierRequest(token: find.requestedEarlier, resumed: resumed)) {
                guard let token = find.requestedEarlier else { return }
                guard reader.link == .live else {
                    guard !reader.needsSignIn else { return find.finishedLoadingEarlier(false) }
                    awaitingLink = token
                    if reader.link != .connecting { reconnect() }
                    return
                }
                await loadEarlier(token)
            }
            .onChange(of: reader.link) { _, link in
                guard let token = awaitingLink, token == find.requestedEarlier else { return }
                switch link {
                case .live:
                    awaitingLink = nil
                    resumed = UUID()
                case .stopped:
                    awaitingLink = nil
                    find.finishedLoadingEarlier(false)
                case .idle, .connecting:
                    break
                }
            }
            .task(id: Input(request: find.request, first: events.first?.seq, last: events.last?.seq, count: events.count, members: reader.room.members)) {
                guard let request = find.request else { return }
                if !request.immediate {
                    do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                }
                find.run(request, matches: ChatMatch.room(reader.events, in: reader.room, term: request.text))
            }
    }

    private func loadEarlier(_ token: UUID) async {
        let speaker = find.speaker
        let boundary = reader.earlierBoundary
        func foundEarlier() -> Bool {
            ChatMatch.room(reader.events.filter { $0.seq <= boundary }, in: reader.room, term: find.term)
                .contains { speaker == .all || $0.speaker == speaker }
        }
        var loaded = false
        while find.requestedEarlier == token, reader.hasEarlier, reader.link == .live {
            let succeeded = await reader.loadEarlier()
            guard !Task.isCancelled, find.requestedEarlier == token else { return }
            loaded = succeeded
            guard succeeded, !foundEarlier() else { break }
        }
        guard find.requestedEarlier == token else { return }
        find.finishedLoadingEarlier(loaded)
    }
}

private struct BotRoomEventView: View {
    let event: BotRoomEvent
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let transcriptMediaCacheNamespace: String
    let reader: BotRoomReader
    let offersReply: Bool
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @AppStorage(ChatTranscriptDisplaySettings.showsAssistantTurnTimestampsKey)
    private var showsTimestamps = ChatTranscriptDisplaySettings.defaultShowsTimestamps
    @State private var responseReach = ScrollReach.nearby
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if event.kind == "message.user" {
            VStack(alignment: .trailing, spacing: 4) {
                MessageBubbleView(
                    message: ChatMessage(role: "user", content: event.payload["text"].text,
                        timestamp: event.timestamp, messageId: String(event.seq)),
                    transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
                    contextMenuActions: actions,
                    textOnly: true
                )
                if let timeText {
                    ChatMessageMetaRow(isUserMessage: true, timeText: timeText, onCopy: nil)
                }
            }
            .modifier(SwipeToReply(isEnabled: canReply, perform: reply))
            .modifier(ChatFindHighlight(renderID: String(event.seq), speaker: .user))
        } else if event.kind == "message.member" {
            VStack(alignment: .leading, spacing: 6) {
                sender
                ResponseTextSelection(identity: messageText, reach: responseReach,
                                      onReply: canReply ? reply : nil) {
                    MarkdownRenderer(content: messageText)
                        .environment(\.markdownTableEdgeFadeColor, nil)
                }
                .onGeometryChange(for: ScrollReach.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) else { return .visible }
                    return ScrollReach.of(frame: CGRect(origin: .zero, size: geometry.size), viewport: viewport)
                } action: { responseReach = $0 }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SwipeToReply(isEnabled: canReply, perform: reply))
            .modifier(ChatFindHighlight(renderID: String(event.seq), speaker: event.findSpeaker))
        } else {
            Text(event.systemText).font(AppFont.caption()).foregroundStyle(.appSecondary)
                .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        }
    }

    private var messageText: String { event.payload["text"].text ?? "" }

    private var timeText: String? {
        guard showsTimestamps, let timestamp = event.timestamp, timestamp > 0 else { return nil }
        return ChatMessageTimestampFormatter.shortTime(forUnixTimestamp: timestamp)
    }

    private var sender: some View {
        HStack(spacing: 8) {
            BotRoomMemberAvatar(member: event.member(in: room), roster: roster, avatars: avatars, size: 28)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(event.sender(in: room))
                    .font(AppFont.subheadline(weight: .semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let timeText {
                    Text(timeText)
                        .font(AppFont.caption().monospacedDigit())
                        .foregroundStyle(.appSecondary)
                        .fixedSize()
                }
            }
        }
        .contentShape(Rectangle())
        .chatMessageContextMenu(actions)
        .accessibilityElement(children: .combine)
    }

    private var canReply: Bool { offersReply && reader.mayEditDraft }

    private func reply() {
        guard canReply else { return }
        reader.reply(to: event)
        ChatHaptics.addedToPrompt(isEnabled: isHapticsEnabled)
    }

    private var actions: [ChatMessageActionItem] {
        let reply = offersReply ? ChatMessageActionItem(kind: .reply, title: String(localized: "Reply"),
            systemImage: "arrowshape.turn.up.left", isEnabled: canReply, perform: reply) : nil
        return [reply].compactMap { $0 } + BotMessageActions.items(copyText: messageText, isHapticsEnabled: isHapticsEnabled)
    }
}

struct BotRoomAvatars: View {
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let size: CGFloat
    var clustered = false

    var body: some View {
        let members = room.members.prefix(3)
        Group {
            if clustered && members.count > 1 {
                let positions: [Alignment] = members.count == 2
                    ? [.topLeading, .bottomTrailing] : [.top, .bottomLeading, .bottomTrailing]
                ZStack {
                    ForEach(Array(members.enumerated()), id: \.offset) { index, member in
                        BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars,
                                            size: size * (members.count == 2 ? 0.64 : 0.52))
                            .frame(width: size, height: size, alignment: positions[index])
                    }
                }
            } else {
                HStack(spacing: -size * 0.4) {
                    ForEach(members) { member in
                        BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: size)
                    }
                    if members.isEmpty {
                        BotRoomMemberAvatar(member: nil, roster: roster, avatars: avatars, size: size)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct BotRoomMemberAvatar: View {
    let member: BotGroupRoom.Member?
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let size: CGFloat
    var body: some View {
        let profile = roster.first { $0.id == member?.profile }
        if let profile {
            BotAvatarView(profile: profile, avatar: avatars[profile.id], size: size, motion: .still)
        } else if let placeholder = BotProfile(.object(["name": .string("unknown")])) {
            BotAvatarView(profile: placeholder, avatar: nil, size: size, motion: .still)
        }
    }
}

struct BotRoomWelcomeView: View {
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let allowsMentions: Bool
    let onMention: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.composerViewportIsShort) private var viewportIsShort

    var body: some View {
        VStack(spacing: 14) {
            if dynamicTypeSize.isAccessibilitySize {
                ForEach(room.members) { member in
                    memberItem(member).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(Self.rows(of: room.members), id: \.startIndex) { row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(row) { member in
                            memberItem(member).frame(maxWidth: 108)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func memberItem(_ member: BotGroupRoom.Member) -> some View {
        if allowsMentions, let handle = member.handle, !handle.isEmpty {
            Button { onMention(handle) } label: { memberLabel(member, mention: handle) }
                .buttonStyle(.chatTactile(.icon))
                .accessibilityLabel("Mention \(member.name)")
        } else {
            memberLabel(member, mention: nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(member.name)
        }
    }

    private func memberLabel(_ member: BotGroupRoom.Member, mention handle: String?) -> some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        let layout = accessible ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 6))
        return layout {
            BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars,
                                size: accessible ? 44 : viewportIsShort ? 30 : 52)
            Text(verbatim: handle.map { "@" + $0 } ?? member.name)
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appPrimary)
                .multilineTextAlignment(accessible ? .leading : .center)
                .lineLimit(accessible ? nil : 2).truncationMode(.middle)
                .padding(.horizontal, 1)
        }
        .frame(maxWidth: accessible ? nil : .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private static func rows(of members: [BotGroupRoom.Member]) -> [ArraySlice<BotGroupRoom.Member>] {
        guard !members.isEmpty else { return [] }
        let rowCount = (members.count + 2) / 3
        let perRow = (members.count + rowCount - 1) / rowCount
        return stride(from: 0, to: members.count, by: perRow).map { members[$0..<min($0 + perRow, members.count)] }
    }
}

private struct SwipeToReply: ViewModifier {
    let isEnabled: Bool
    let perform: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    private static let threshold: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .leading) {
                if offset > 0 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(offset >= Self.threshold ? AnyShapeStyle(.tint) : AnyShapeStyle(.appSecondary))
                        .frame(width: 32, height: 32)
                        .background(Color(.appFillTertiary), in: Circle())
                        .opacity(min(1, offset / Self.threshold))
                        .offset(x: min(offset, Self.threshold) - 40)
                        .accessibilityHidden(true)
                }
            }
            .gesture(ReplySwipePan(
                isEnabled: isEnabled,
                onMove: { offset = max(0, min($0, Self.threshold * 1.4)) },
                onEnd: { completed in
                    let replies = completed && offset >= Self.threshold
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) { offset = 0 }
                    if replies { perform() }
                }
            ))
            .accessibilityActions {
                if isEnabled { Button("Reply", action: perform) }
            }
    }
}

private struct ReplySwipePan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onMove: (CGFloat) -> Void
    let onEnd: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let root = pan.view else { return false }
            let velocity = pan.velocity(in: root)
            guard velocity.x > 0, velocity.x > abs(velocity.y) * 2 else { return false }
            var view = root.hitTest(pan.location(in: root), with: nil)
            while let current = view, current !== root {
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                if let text = current as? ResponseSelectionInput, text.selectedTextRange?.isEmpty == false { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !isContentPop(other, from: recognizer.view)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            isContentPop(other, from: recognizer.view)
        }

        private func isContentPop(_ other: UIGestureRecognizer, from view: UIView?) -> Bool {
            guard #available(iOS 26, *) else { return false }
            var responder: UIResponder? = view
            while let current = responder {
                if let navigation = current as? UINavigationController,
                   other === navigation.interactiveContentPopGestureRecognizer { return true }
                responder = current.next
            }
            return false
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.isEnabled = isEnabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onMove(recognizer.translation(in: recognizer.view).x)
        case .ended: onEnd(true)
        case .cancelled, .failed: onEnd(false)
        default: break
        }
    }
}
