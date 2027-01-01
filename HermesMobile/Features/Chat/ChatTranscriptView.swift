import SwiftUI
import UIKit

enum ChatReadingWidth {
    static let maximum: CGFloat = 768

    static func contentWidth(viewportWidth: CGFloat, horizontalPadding: CGFloat) -> CGFloat {
        min(max(0, viewportWidth - 2 * horizontalPadding), maximum)
    }

    static func maximumWidth(horizontalPadding: CGFloat) -> CGFloat {
        maximum + 2 * horizontalPadding
    }
}

struct ChatTranscriptLoadFailure: View {
    let message: String
    var hostReason: String?
    var retry: (() async -> Void)?
    var onServeEveryProfile: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label("Could Not Load Messages", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            if let retry {
                Button("Try Again") {
                    Task { await retry() }
                }
            }
            if let onServeEveryProfile {
                Button("Fix on This Phone", action: onServeEveryProfile)
                    .buttonStyle(.appProminent)
            }
            if let hostReason {
                HostReasonDisclosure(text: hostReason)
            }
        }
    }
}

struct ChatTranscriptView: View {
    @Environment(\.chatFind) private var find
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrollPositionController = ChatScrollPositionController()
    @State private var recoveryChip = DelayedStatusDriver<ActiveStreamRecoveryState>()
    @AppStorage(CodeDisplaySettings.wrapsLinesKey) private var wrapsCode = false

    let isLoading: Bool
    let loadFailure: ChatTranscriptLoadFailure?
    let messages: [ChatMessage]
    let displayedTranscriptMessages: [TranscriptMessage]
    let compressionReferenceCard: CompressionReferenceCard?
    let reasoningGroupsByAnchorID: [String?: [ReasoningGroup]]
    let completedToolCallGroupsForAnchor: (String?) -> [ToolCallGroup]
    var liveActivitySegments: [LiveActivitySegment] = []
    var activitiesByAnchorID: [String?: [TranscriptActivity]] = [:]
    let liveReasoningText: String
    let reasoningAnchorMessageID: String?
    let liveToolCalls: [ToolCall]
    let isReplayingLiveToolCalls: Bool
    let toolCallAnchorMessageID: String?
    let streamingAssistantMessageID: String?
    let liveTokensPerSecond: Double?
    let activeStreamRecoveryState: ActiveStreamRecoveryState
    let clarificationPromptID: String?
    let runStatus: ChatActiveRunStatusPresentation?
    let showsThinkingAndToolCards: Bool
    let workingRowStartedAt: Date?
    var activityProgress: TranscriptActivityProgress?
    let isCompacting: Bool
    let requestWithdrawal: BotRequestWithdrawal?
    var followUpOffers: ChatFollowUpOffers?
    let showsScrollToBottomButton: Bool
    let shouldFollowLatestMessage: Bool
    let isDisclosureSettling: Bool
    let isScrolledNearBottom: Bool
    let activeStreamID: String?
    let streamingScrollTrigger: () -> Int
    let transcriptRelayoutScrollToken: Int
    let completedResponseRenderID: String?
    let bottomAnchorID: String
    let transcriptSpacing: CGFloat
    let transcriptBottomInsetHeight: CGFloat
    let scrollToBottomButtonBottomPadding: CGFloat
    let localAttachmentPreviews: [String: [String: Data]]
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasOlderMessages: Bool
    let isLoadingOlderMessages: Bool
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let loadAttachmentImage: (String) async -> Data?
    let attachmentAudio: AttachmentAudioSource?
    let loadTranscriptMediaImage: TranscriptMediaImageLoader
    let loadTranscriptMediaData: (TranscriptMediaReference) async -> Data?
    let transcriptMediaCacheNamespace: String
    let actionContext: (ChatMessage, Int) -> MessageActionContext?
    let shouldRenderMessageRow: (ChatMessage) -> Bool
    let onLoadMessages: () async -> Void
    let onLoadOlderMessages: () async -> Bool
    let onUpdateScrollMetrics: (ChatScrollMetrics) -> Void
    let onFollowEvent: (ChatScrollPolicy.FollowEvent) -> Void
    let onDisclosureToggle: () -> Void
    let turnFolds: TranscriptTurnFolds
    let terminalReplyRenderIDs: Set<String>
    let expandedTurnKeys: Set<String>
    let onToggleTurnFold: (String) -> Void
    let onDismissKeyboard: () -> Void
    let onScrollToBottom: (ScrollViewProxy) -> Void
    let onScrollToLatestContent: (ScrollViewProxy) -> Void
    let onPreviewAttachment: (MessageAttachmentPreview, [MessageAttachmentPreview]) -> Void
    let onPreviewTranscriptMedia: (TranscriptMediaReference, [TranscriptMediaReference]) -> Void
    let onAskHermex: (String) -> Void
    let onToggleListening: (MessageActionContext) -> Void
    let onRegenerate: (MessageActionContext) -> Void
    let onEdit: (MessageActionContext) -> Void
    let onFork: (MessageActionContext) -> Void
    let onCopy: (MessageActionContext) -> Void
    var newChatItem: (MessageActionContext) -> ChatMessageActionItem? = { _ in nil }
    var inlineCommitContext: ChatInlineCommitContext? = nil
    var onInlineCommit: () -> Void = {}
    var turnChangesSummary: TurnFileChangeSummary? = nil
    var onOpenTurnDiff: () -> Void = {}
    var onOpenTurnFileDiff: (GitFile) -> Void = { _ in }
    var forkOrigin: ForkOrigin? = nil
    var onOpenForkParent: () -> Void = {}
    var settledPlan: HermesPlan? = nil
    var settledPlanAfterRenderID: String? = nil
    var turnOutcome: HermesTurnOutcomeRow? = nil
    var screenCard: BotScreenCard? = nil
    var queuedPrompts: [ChatMessage] = []
    var lostTurn: ChatLostTurn? = nil
    var onDiscardLostTurn: () -> Void = {}
    var queuePause: ChatQueuePause? = nil
    var onResumeQueue: () -> Void = {}
    var isCronRun = false
    var onCopyQueuedPrompt: (String) -> Void = { _ in }
    var queuedPromptActions: [String: [HermesQueuedPrompt.Action]] = [:]
    var onQueuedPromptAction: (String, HermesQueuedPrompt.Action) -> Void = { _, _ in }
    var waitingSend: ChatMessage? = nil
    var onCancelWaitingSend: () -> Void = {}
    let reader: TranscriptReader
    var promptJump: HermesPromptJump? = nil
    var promptPage: HermesPromptPageContext? = nil

    var delegatedWork: HermesDelegatedWork? = nil
    var onOpenDelegatedWork: () -> Void = {}
    var workerCheckoutCount = 0
    var turnHeadings: [String: TranscriptTurnSpeaker] = [:]
    var outputNavigation: ChatOutputNavigation? = nil
    var agentName = ""

    enum Placeholder: Equatable {
        case loading
        case loadFailed(String)
        case startPrompt

        init?(isLoading: Bool, errorMessage: String?, isEmpty: Bool, showsTurnOutcome: Bool,
              showsQueuedPrompt: Bool, showsDelegatedWork: Bool = false, showsFind: Bool = false) {
            guard isEmpty else { return nil }
            if isLoading {
                self = .loading
            } else if let errorMessage {
                self = .loadFailed(errorMessage)
            } else if showsTurnOutcome || showsQueuedPrompt || showsDelegatedWork || showsFind {
                return nil
            } else {
                self = .startPrompt
            }
        }
    }

    private var awaitingTranscript: Bool {
        messages.isEmpty && (isLoading || loadFailure != nil)
    }

    var body: some View {
        transcript
            .padding(.bottom, awaitingTranscript ? transcriptBottomInsetHeight : 0)
    }

    @ViewBuilder
    private var transcript: some View {
        switch Placeholder(isLoading: isLoading, errorMessage: loadFailure?.message, isEmpty: messages.isEmpty,
                           showsTurnOutcome: turnOutcome != nil,
                           showsQueuedPrompt: !queuedPrompts.isEmpty || lostTurn != nil || queuePause != nil || waitingSend != nil,
                           showsDelegatedWork: (delegatedWork?.activeCount ?? 0) > 0 || workerCheckoutCount > 0, showsFind: find?.isPresented == true) {
        case .loading?:
            ChatTranscriptLoadingSkeletonView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loadFailed?:
            loadFailure
        case .startPrompt? where promptPage == nil:
            Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                onDismissKeyboard()
            }
            .overlay(alignment: .top) {
                if let forkOrigin {
                    ForkOriginRowView(origin: forkOrigin, onOpen: onOpenForkParent)
                        .frame(maxWidth: ChatReadingWidth.maximum)
                        .padding(.horizontal, transcriptHorizontalPadding)
                        .padding(.top, 16)
                }
            }
        case .startPrompt?, nil:
            transcriptScrollView
        }
    }

    private static let workingRowHeight: CGFloat = 28

    private var standaloneTimer: Date? {
        activityProgress == nil ? workingRowStartedAt : nil
    }

    private var jumpProgress: TranscriptActivityProgress? {
        find?.newMatchID == nil ? activityProgress : nil
    }

    private var jumpStatus: ChatActiveRunStatusPresentation? {
        jumpProgress == nil ? runStatus : nil
    }

    private var workingRowSpace: CGFloat {
        min(transcriptBottomInsetHeight, Self.workingRowHeight + transcriptSpacing)
    }

    private static func isEditingText(at point: CGPoint) -> Bool {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        return windows.contains { window in
            guard let touched = window.hitTest(point, with: nil) else { return false }
            return sequence(first: touched, next: \.superview).contains { view in
                guard let field = view as? UITextView else { return false }
                return field.isEditable && field.isFirstResponder
            }
        }
    }

    private var transcriptScrollView: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                let viewportWidth = max(0, viewport.size.width)
                let contentWidth = transcriptContentWidth(for: viewportWidth)

                ZStack(alignment: .bottom) {
                    scrollingRows(proxy: proxy, viewportWidth: viewportWidth, contentWidth: contentWidth)
                    .scrollDismissesKeyboard(.interactively)
                    .preparesResponseSelectionAtRest()
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        Color(.appCanvas)
                            .ignoresSafeArea(.container, edges: .bottom)
                            .frame(height: transcriptBottomInsetHeight - workingRowSpace)
                            .overlay(alignment: .top) {
                                LinearGradient(colors: [Color(.appCanvas).opacity(0), Color(.appCanvas)],
                                               startPoint: .top, endPoint: .bottom)
                                    .frame(height: 22)
                                    .offset(y: -22)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .adaptiveSoftScrollEdges()
                    .onAppear(perform: attachOutputPage)
                    .onDisappear(perform: detachOutputPage)
                    .task(id: pageSelection) { await revealPageOutput(proxy: proxy) }
                    .simultaneousGesture(
                        SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                            guard !Self.isEditingText(at: tap.location) else { return }
                            onDismissKeyboard()
                        }
                    )

                    VStack(spacing: 8) {
                        if let jumpStatus {
                            ChatActiveRunStatusView(presentation: jumpStatus)
                                .padding(.horizontal)
                                .allowsHitTesting(false)
                                .transition(.identity)
                        }
                        HStack(spacing: 0) {
                            if let find, let id = find.newMatchID {
                                Button("New match", systemImage: "arrow.down") { find.select(id) }
                                    .font(AppFont.subheadline(weight: .semibold))
                                    .buttonStyle(.appProminent)
                                    .controlSize(.large)
                                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                                    .buttonBorderShape(.capsule)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            if showsScrollToBottomButton {
                                ChatScrollToBottomButton(
                                    bottomPadding: 0,
                                    progress: jumpProgress,
                                    onTap: {
                                        releasingHold {
                                            scrollPositionController.stopMomentum()
                                            onScrollToBottom(proxy)
                                        }
                                    }
                                )
                                .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                            }
                        }
                        .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsScrollToBottomButton)
                    }
                    .padding(.bottom, scrollToBottomButtonBottomPadding)
                }
                .task(id: find?.target.map {
                    MatchPosition(target: $0, width: contentWidth, type: dynamicTypeSize, wrapsCode: wrapsCode)
                }) {
                    await revealMatch(proxy: proxy)
                }
                .task(id: find?.requestedEarlier) {
                    guard promptJump == nil, promptPage == nil, let find, let request = find.requestedEarlier else { return }
                    let loaded = await loadOlderMessagesPreservingPosition(proxy: proxy)
                    guard !Task.isCancelled, find.requestedEarlier == request else { return }
                    find.finishedLoadingEarlier(loaded)
                }
                .background(Color(.appCanvas))
                .background {
                    StreamingFollowTrigger(trigger: streamingScrollTrigger) {
                        if isFollowingLatestContent {
                            releasingHold { onScrollToLatestContent(proxy) }
                        }
                    }
                }
                .task(id: completedResponseRenderID) {
                    guard let renderID = completedResponseRenderID else { return }
                    reader.window.willScroll()
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    find?.close()
                    releasingHold { proxy.scrollTo(renderID, anchor: .top) }
                }
                .onChange(of: messages.count) {
                    if isFollowingLatestContent {
                        releasingHold { onScrollToLatestContent(proxy) }
                    } else if find?.target != nil, !scrollPositionController.isPreservingPosition {
                        pinReader(proxy: proxy)
                    }
                }
                .onChange(of: transcriptRelayoutScrollToken) {
                    followLiveEndChange(proxy: proxy)
                }
                .onChange(of: queuedPrompts.map(\.content) + [lostTurn.map { _ in "lost" }, queuePause.map { _ in "paused" }, waitingSend?.content]) {
                    followLiveEndChange(proxy: proxy)
                }
                .onChange(of: [delegatedWork?.activeCount ?? 0, workerCheckoutCount]) {
                    followLiveEndChange(proxy: proxy)
                }
                .onChange(of: clarificationPromptID) {
                    guard clarificationPromptID != nil, isFollowingLatestContent else { return }
                    releasingHold { onScrollToBottom(proxy) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    if isScrolledNearBottom, find?.isPresented != true {
                        onScrollToLatestContent(proxy)
                    }
                }
                .onAppear {
                    scrollPositionController.resyncToTop = { [transcriptContentID] in
                        proxy.scrollTo(transcriptContentID, anchor: .top)
                    }
                    reader.appeared(
                        scrollPositionController, isFollowing: shouldFollowLatestMessage
                            || promptJump?.pendingScroll != nil || completedResponseRenderID != nil
                    )
                }
                .onDisappear { reader.disappeared(scrollPositionController) }
            }
        }
    }

    private func followLiveEndChange(proxy: ScrollViewProxy) {
        guard isFollowingLatestContent else {
            pinReader(proxy: proxy)
            return
        }
        releasingHold { onScrollToLatestContent(proxy) }
    }

    private var isFollowingLatestContent: Bool {
        shouldFollowLatestMessage && !isDisclosureSettling
    }

    private let transcriptContentID = "chat-transcript-content"

    static let contentCoordinateSpace = "chat-transcript-content-space"
    private static let planRowID = "hermes-plan"
    private static let compressionCardFrameID = "compression-reference-card"

    private struct MatchPosition: Equatable {
        let target: ChatFind.Target
        let width: CGFloat
        let type: DynamicTypeSize
        let wrapsCode: Bool
    }

    private func revealMatch(proxy: ScrollViewProxy) async {
        guard let find, let target = find.target, target.pageID == promptPage?.page.id, !find.readerMoved else { return }
        onFollowEvent(.userScrollBegin)
        scrollPositionController.cancelPreservation()
        scrollPositionController.stopMomentum()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let key = turnFolds.collapsedTurn(hiding: target.renderID, expanded: expandedTurnKeys) { onToggleTurnFold(key) }
            reader.window.reveal(target.renderID)
        }
        await Task.yield()
        guard !Task.isCancelled, find.target == target, !find.readerMoved else { return }
        let context = UnitPoint(x: 0.5, y: 0.35)
        withTransaction(transaction) { proxy.scrollTo(target.renderID, anchor: context) }
        await Task.yield()
        guard !Task.isCancelled, find.target == target, !find.readerMoved else { return }
        let anchor = scrollPositionController.searchAnchor(for: target.renderID, highlight: find.highlight, fallback: context)
        if anchor != context {
            withTransaction(transaction) { proxy.scrollTo(target.renderID, anchor: anchor) }
        }
        guard find.revealedTarget != target else { return }
        find.revealedTarget = target
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(find.resultLabel).post()
        }
    }

    private func pinReader(proxy: ScrollViewProxy) {
        scrollPositionController.holdPosition { [transcriptContentID] in
            proxy.scrollTo(transcriptContentID, anchor: .top)
        }
    }

    private func releasingHold(_ scroll: () -> Void) {
        scrollPositionController.releaseHold()
        scroll()
    }

    @ViewBuilder
    private func scrollingRows(proxy: ScrollViewProxy, viewportWidth: CGFloat, contentWidth: CGFloat) -> some View {
        let scroll = ScrollView {
            transcriptScrollContent(proxy: proxy, viewportWidth: viewportWidth, contentWidth: contentWidth)
        }
        .defaultScrollAnchor(promptPage == nil ? ChatScrollPolicy.initialTranscriptAnchor : .top, for: .initialOffset)
        .defaultScrollAnchor(
            ChatScrollPolicy.sizeChangeAnchor(
                shouldFollowLatestMessage: shouldFollowLatestMessage,
                isDisclosureSettling: isDisclosureSettling
            ),
            for: .sizeChanges
        )
        .frame(width: viewportWidth)
        .onScrollGeometryChange(for: TranscriptWindow.Headroom.self, of: TranscriptWindow.Headroom.init) { _, headroom in
            reader.window.headroom = headroom
        }
        .onScrollPhaseChange { _, phase in reader.window.phase = phase }
        .background {
            EarlierRows(window: reader.window, controller: scrollPositionController, isFollowing: isFollowingLatestContent,
                        oldest: displayedTranscriptMessages.first?.renderID) {
                scrollPositionController.stopMomentum()
                pinReader(proxy: proxy)
            }
        }
        if promptPage != nil {
            scroll
        } else {
            scroll.refreshable {
                if hasOlderMessages {
                    await loadOlderMessagesPreservingPosition(proxy: proxy)
                } else {
                    await onLoadMessages()
                }
            }
        }
    }

    private func transcriptScrollContent(
        proxy: ScrollViewProxy,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> some View {
        let now = Date()
        let layout = ChatScrollPositionController.Layout(contentWidth: contentWidth, dynamicTypeSize: dynamicTypeSize)
        let isFollowing = isFollowingLatestContent
        let handlers = TranscriptRowActions.Handlers(
            onToggleTurnFold: { turnKey in
                pinReader(proxy: proxy)
                onToggleTurnFold(turnKey)
            },
            loadAttachmentImage: loadAttachmentImage,
            attachmentAudio: attachmentAudio,
            loadTranscriptMediaImage: loadTranscriptMediaImage,
            loadTranscriptMediaData: loadTranscriptMediaData,
            transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
            actionContext: actionContext,
            shouldRenderMessageRow: shouldRenderMessageRow,
            onPreviewAttachment: onPreviewAttachment,
            onPreviewTranscriptMedia: onPreviewTranscriptMedia,
            onAskHermex: onAskHermex,
            onToggleListening: onToggleListening,
            onRegenerate: onRegenerate,
            onEdit: onEdit,
            onFork: onFork,
            onCopy: onCopy,
            newChatItem: newChatItem
        )

        return VStack(spacing: transcriptSpacing) {
            TranscriptRows(
                messages: displayedTranscriptMessages, window: promptPage == nil ? reader.window : nil,
                top: topOfChat(proxy: proxy, layout: layout, isFollowing: isFollowing), handlers: handlers
            ) { transcriptMessage in
                let isReasoningAnchor = reasoningAnchorMessageID == transcriptMessage.anchorID
                let isToolCallAnchor = toolCallAnchorMessageID == transcriptMessage.anchorID
                let isStreamingRow = streamingAssistantMessageID != nil
                    && transcriptMessage.message.messageId == streamingAssistantMessageID
                let foldState = turnFolds.rowState(
                    for: transcriptMessage.renderID,
                    expandedTurnKeys: expandedTurnKeys
                )

                return TranscriptRowContent(
                    reduceMotion: reduceMotion,
                    transcriptMessage: transcriptMessage,
                    transcriptSpacing: transcriptSpacing,
                    showsThinkingAndToolCards: showsThinkingAndToolCards,
                    foldState: foldState,
                    isTerminalReply: terminalReplyRenderIDs.contains(transcriptMessage.renderID),
                    reasoningGroups: reasoningGroupsByAnchorID[transcriptMessage.anchorID] ?? [],
                    toolCallGroups: completedToolCallGroupsForAnchor(transcriptMessage.anchorID),
                    liveReasoningText: isReasoningAnchor ? liveReasoningText : "",
                    reasoningAnchorMessageID: isReasoningAnchor ? reasoningAnchorMessageID : nil,
                    liveReasoningStreamID: liveActivitySegments.last?.kind == .reasoning && isReasoningAnchor
                        ? activeStreamID : nil,
                    liveToolCalls: isToolCallAnchor ? liveToolCalls : [],
                    isReplayingLiveToolCalls: isToolCallAnchor && isReplayingLiveToolCalls,
                    activityProgress: isToolCallAnchor || isReasoningAnchor ? activityProgress : nil,
                    toolCallAnchorMessageID: isToolCallAnchor ? toolCallAnchorMessageID : nil,
                    streamingAssistantMessageID: isStreamingRow ? streamingAssistantMessageID : nil,
                    liveTokensPerSecond: isStreamingRow ? liveTokensPerSecond : nil,
                    localAttachmentPreviews: localAttachmentPreviews[transcriptMessage.message.id],
                    listeningMessageID: listeningMessageID,
                    isViewingCachedData: isViewingCachedData,
                    hasActiveStream: activeStreamID != nil,
                    isRegeneratingMessage: isRegeneratingMessage,
                    isEditingMessage: isEditingMessage,
                    isForkingMessage: isForkingMessage,
                    isCronRun: isCronRun,
                    liveActivitySegments: isReasoningAnchor || isToolCallAnchor
                        ? liveActivitySegments.filter {
                            $0.belongs(to: transcriptMessage.anchorID,
                                       reasoningAnchorMessageID: reasoningAnchorMessageID,
                                       toolCallAnchorMessageID: toolCallAnchorMessageID)
                        }
                        : [],
                    archivedActivity: activitiesByAnchorID[transcriptMessage.anchorID] ?? [],
                    turnHeading: turnHeadings[transcriptMessage.renderID].map(turnHeadingLabel)
                )
            } render: { row in
                let transcriptMessage = row.content.transcriptMessage
                if row.content.isVisible(handlers) {
                    ChatTranscriptMessageBlock(row: row)
                        .reportsReflowFrame(transcriptMessage.renderID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                        .transition(row.content.foldState == nil ? rowEntryTransition(for: transcriptMessage.message, now: now) : .opacity)
                        .id(transcriptMessage.renderID)
                }

                if let compressionReferenceCard,
                   compressionReferenceCard.afterRenderID == transcriptMessage.renderID {
                    compressionReferenceCardView(compressionReferenceCard)
                        .reportsReflowFrame(Self.compressionCardFrameID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                }

                if let settledPlan, settledPlanAfterRenderID == transcriptMessage.renderID {
                    HermesPlanRowView(plan: settledPlan)
                        .reportsReflowFrame(Self.planRowID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                        .id(Self.planRowID)
                }
            }

            transcriptLooseBlocks
            if let promptPage, promptPage.page.next != nil {
                Button(action: promptPage.advance) {
                    HStack {
                        if promptPage.advancing { Text("Loading…") } else { Text("Continue") }
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .disabled(promptPage.advancing)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            liveResponseBlocks
            if let delegatedWork, delegatedWork.activeCount > 0 {
                HermesDelegatedWorkInlineView(work: delegatedWork, onOpen: onOpenDelegatedWork)
                    .equatable()
            } else if workerCheckoutCount > 0 {
                HermesWorkerCheckoutsRow(count: workerCheckoutCount, onOpen: onOpenDelegatedWork)
            }
            screenCard
            workingRow
            turnOutcome
            if let requestWithdrawal {
                BotRequestWithdrawalNote(withdrawal: requestWithdrawal,
                                         onAskAgain: followUpOffers.flatMap { offers in
                                             offers.asksAgain ? { offers.model.askForNewApproval() } : nil
                                         })
                    .disabled(followUpOffers?.isPaused == true)
            }
            turnChangesCard
            inlineCommitButton
            if let lostTurn {
                ChatLostTurnRow(turn: lostTurn, onDiscard: onDiscardLostTurn)
                    .reportsReflowFrame(ChatLostTurn.rowID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                    .id(ChatLostTurn.rowID)
            }
            if let queuePause {
                ChatQueuePauseRow(pause: queuePause, onResume: onResumeQueue)
                    .reportsReflowFrame(ChatQueuePause.rowID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                    .id(ChatQueuePause.rowID)
            }
            ForEach(queuedPrompts) { queuedPrompt in
                ChatQueuedPromptRow(message: queuedPrompt, actions: queuedPromptActions[queuedPrompt.id] ?? [],
                                    onCopy: onCopyQueuedPrompt) { onQueuedPromptAction(queuedPrompt.id, $0) }
                    .reportsReflowFrame(queuedPrompt.id, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                    .id(queuedPrompt.id)
            }
            if let waitingSend {
                ChatWaitingSendRow(message: waitingSend, onCancel: onCancelWaitingSend)
                    .reportsReflowFrame(waitingSend.id, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
                    .id(waitingSend.id)
            }

            Color.clear
                .frame(height: 1)
                .padding(.top, standaloneTimer == nil ? workingRowSpace : 0)
                .id(bottomAnchorID)
                .allowsHitTesting(false)
        }
        .padding(.top, 16)
        .frame(width: contentWidth, alignment: .leading)
        .padding(.horizontal, transcriptHorizontalPadding)
        .frame(width: viewportWidth, alignment: .center)
        .clipped()
        .chatDisclosureToggled {
            pinReader(proxy: proxy)
            onDisclosureToggle()
        }
        .task(id: activeStreamRecoveryState) {
            let state = activeStreamRecoveryState
            await recoveryChip.run(
                target: state == .idle ? nil : state,
                immediately: state == .waitingForNetwork,
                animation: ChatMotion.quickState(reduceMotion: reduceMotion)
            )
        }
        .id(transcriptContentID)
        .environment(\.revealedToolRenderID, pageSelection?.toolRenderID ?? completedResponseRenderID)
        .environment(\.transcriptDisclosures, reader.disclosures)
        .environment(\.followUpOffers, followUpOffers)
        .coordinateSpace(.named(Self.contentCoordinateSpace))
        .background {
            ChatScrollObserver(
                isStreamingText: activeStreamID != nil && activityProgress == nil,
                scrollPositionController: scrollPositionController,
                onFollowEvent: { event in
                    if case .userScrollBegin = event { find?.readerMoved = true }
                    onFollowEvent(event)
                }
            ) { metrics in
                onUpdateScrollMetrics(metrics)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func topOfChat(proxy: ScrollViewProxy, layout: ChatScrollPositionController.Layout, isFollowing: Bool) -> some View {
        if let forkOrigin {
            ForkOriginRowView(origin: forkOrigin, onOpen: onOpenForkParent)
        }

        olderMessagesButton(proxy: proxy)

        if let compressionReferenceCard, compressionReferenceCard.afterRenderID == nil {
            compressionReferenceCardView(compressionReferenceCard)
                .reportsReflowFrame(Self.compressionCardFrameID, to: scrollPositionController, layout: layout, isFollowing: isFollowing)
        }
    }

    private func turnHeadingLabel(_ speaker: TranscriptTurnSpeaker) -> String {
        switch speaker {
        case .user: String(localized: "You")
        case .agent: agentName
        }
    }

    private func rowEntryTransition(for message: ChatMessage, now: Date) -> AnyTransition {
        guard ChatTranscriptRowFreshness.isFresh(timestamp: message.timestamp, now: now) else {
            return .identity
        }

        return ChatMotion.freshRowTransition(isUserRow: message.role == "user", reduceMotion: reduceMotion)
    }

    private func compressionReferenceCardView(_ card: CompressionReferenceCard) -> some View {
        MarkerMessageCardView(kind: .compressionReference, content: card.referenceText)
    }

    private var pageSelection: ChatOutputs.Item? {
        guard promptPage != nil, let item = outputNavigation?.selection,
              item.pageID == ObjectIdentifier(scrollPositionController) else { return nil }
        return item
    }

    private func attachOutputPage() {
        guard promptPage != nil, let outputNavigation else { return }
        var groups = completedToolCallGroupsForAnchor(nil)
        for row in displayedTranscriptMessages {
            groups += completedToolCallGroupsForAnchor(row.anchorID)
        }
        outputNavigation.page = .init(id: ObjectIdentifier(scrollPositionController),
                                      rows: displayedTranscriptMessages, toolGroups: groups)
    }

    private func detachOutputPage() {
        guard let outputNavigation, outputNavigation.page?.id == ObjectIdentifier(scrollPositionController) else { return }
        outputNavigation.page = nil
        outputNavigation.selection = nil
    }

    private func revealPageOutput(proxy: ScrollViewProxy) async {
        guard let item = pageSelection, let target = item.destination(
            in: displayedTranscriptMessages, showsCards: showsThinkingAndToolCards, headings: turnHeadings,
            terminalReplies: terminalReplyRenderIDs, folds: turnFolds, expanded: expandedTurnKeys, bottom: bottomAnchorID
        ) else { return }
        if let turn = target.expand { onToggleTurnFold(turn) }
        await Task.yield()
        guard !Task.isCancelled, pageSelection == item else { return }
        scrollPositionController.stopMomentum()
        releasingHold { proxy.scrollTo(target.renderID, anchor: .top) }
    }

    private var transcriptHorizontalPadding: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 20 : 16
    }

    private func transcriptContentWidth(for viewportWidth: CGFloat) -> CGFloat {
        ChatReadingWidth.contentWidth(viewportWidth: viewportWidth, horizontalPadding: transcriptHorizontalPadding)
    }

    @ViewBuilder
    private func olderMessagesButton(proxy: ScrollViewProxy) -> some View {
        if hasOlderMessages {
            LoadOlderMessagesButton(isLoading: isLoadingOlderMessages) {
                Task { await loadOlderMessagesPreservingPosition(proxy: proxy) }
            }
        }
    }

    @discardableResult
    private func loadOlderMessagesPreservingPosition(proxy: ScrollViewProxy) async -> Bool {
        let renderID = displayedTranscriptMessages.first?.renderID
        return await scrollPositionController.loadOlderMessagesPreservingPosition(onLoadOlderMessages) {
            guard let renderID else { return }
            proxy.scrollTo(renderID, anchor: .top)
        }
    }

    @ViewBuilder
    private var transcriptLooseBlocks: some View {
        if showsThinkingAndToolCards {
            TranscriptActivityCards(activities: activitiesByAnchorID[nil]
                ?? TranscriptActivity.ordered(reasoning: reasoningGroupsByAnchorID[nil] ?? [],
                                              tools: completedToolCallGroupsForAnchor(nil)))
        }
    }

    @ViewBuilder
    private var liveResponseBlocks: some View {
        if showsThinkingAndToolCards {
            LiveTranscriptActivityCards(
                segments: liveActivitySegments.filter {
                    !hasDisplayedTranscriptMessage(anchorID: $0.kind == .reasoning ? reasoningAnchorMessageID : toolCallAnchorMessageID)
                },
                reasoning: liveReasoningText,
                tools: liveToolCalls,
                streamID: activeStreamID,
                isLive: activeStreamID != nil,
                isReplaying: isReplayingLiveToolCalls,
                progress: activityProgress
            )
        }

        DelayedStatusView(driver: recoveryChip) { state in
            StreamRecoveryStatusView(state: state)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(jumpStatus != nil)
                .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder
    private var workingRow: some View {
        if let standaloneTimer {
            ChatWorkingRowView(startedAt: standaloneTimer, isCompacting: isCompacting)
                .frame(maxWidth: .infinity, minHeight: Self.workingRowHeight, alignment: .leading)
                .accessibilityHidden(jumpStatus != nil)
        }
    }

    @ViewBuilder
    private var turnChangesCard: some View {
        if let summary = turnChangesSummary {
            GitTurnChangesCard(
                summary: summary,
                onOpenAll: onOpenTurnDiff,
                onOpenFile: onOpenTurnFileDiff
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var inlineCommitButton: some View {
        if let context = inlineCommitContext {
            GitInlineCommitButton(
                runningPhase: context.runningPhase,
                isDisabled: context.isDisabled,
                action: onInlineCommit
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func hasDisplayedTranscriptMessage(anchorID: String?) -> Bool {
        guard let anchorID else { return false }

        return displayedTranscriptMessages.contains { $0.anchorID == anchorID }
    }

}

struct HermesPromptPageContext {
    let page: HermesPromptJump.Page
    let structure: TranscriptStructureMemo.Structure
    let expanded: Set<String>
    let toggle: (String) -> Void
    let advancing: Bool
    let advance: () -> Void
}

private struct ChatHistoryHeader: View {
    let date: Date?
    let back: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if let date {
                Text(date, format: .dateTime.month().day().hour().minute())
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: back) {
                HStack {
                    Text("Back to Latest")
                    Image(systemName: "arrow.down").accessibilityHidden(true)
                }
                .frame(minHeight: 44)
            }
        }
        .font(AppFont.subheadline(weight: .semibold))
        .frame(maxWidth: ChatReadingWidth.maximum, alignment: .trailing)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color(.appCanvas))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct HermesPromptPageView<Transcript: View>: View {
    @Environment(\.chatFind) private var find
    let jump: HermesPromptJump
    let page: HermesPromptJump.Page
    let showsCards: Bool
    let foldsTurns: Bool
    let transcript: (HermesPromptPageContext) -> Transcript

    @State private var expanded: Set<String> = []
    @State private var advancing = false
    @State private var alert: String?
    @State private var memo = TranscriptStructureMemo()

    var body: some View {
        VStack(spacing: 0) {
            ChatHistoryHeader(date: page.date) {
                find?.close()
                jump.backToLatest()
            }
            transcript(HermesPromptPageContext(
                page: page, structure: structure, expanded: expanded,
                toggle: { key in if !expanded.insert(key).inserted { expanded.remove(key) } },
                advancing: advancing, advance: { advancing = true }
            ))
        }
        .background(Color(.appCanvas))
        .task(id: advancing) { if advancing { await advance() } }
        .alert(Text(verbatim: alert ?? ""), isPresented: Binding(isPresenting: $alert)) {}
    }

    private func advance() async {
        do {
            try await jump.advance(from: page)
        } catch {
            guard !Task.isCancelled, jump.page?.id == page.id else { return }
            advancing = false
            guard !(error is CancellationError) else { return }
            if case .search = page.next {
                alert = String(localized: "Could Not Load Messages")
            } else {
                alert = HermesPromptJump.message(for: error)
            }
        }
    }

    private var structure: TranscriptStructureMemo.Structure {
        let inputs = TranscriptStructureMemo.Inputs(
            structureRevision: 0, activityAnchorIDs: showsCards ? page.activityAnchorIDs : [], foldsSettledTurns: foldsTurns,
            isStreamActive: false, streamingAssistantMessageID: nil, latestRunOutcome: nil
        )
        return memo.structure(for: inputs) {
            inputs.derive(rows: page.rows, messages: page.messages, offset: nil) { page.tools[$0] ?? [] }
        }
    }
}

struct StreamingFollowTrigger: View {
    let trigger: () -> Int
    let onFire: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: trigger()) { onFire() }
    }
}

@MainActor
private final class TranscriptRowActions {
    struct Handlers {
        let onToggleTurnFold: (String) -> Void
        let loadAttachmentImage: (String) async -> Data?
        let attachmentAudio: AttachmentAudioSource?
        let loadTranscriptMediaImage: TranscriptMediaImageLoader
        let loadTranscriptMediaData: (TranscriptMediaReference) async -> Data?
        let transcriptMediaCacheNamespace: String
        let actionContext: (ChatMessage, Int) -> MessageActionContext?
        let shouldRenderMessageRow: (ChatMessage) -> Bool
        let onPreviewAttachment: (MessageAttachmentPreview, [MessageAttachmentPreview]) -> Void
        let onPreviewTranscriptMedia: (TranscriptMediaReference, [TranscriptMediaReference]) -> Void
        let onAskHermex: (String) -> Void
        let onToggleListening: (MessageActionContext) -> Void
        let onRegenerate: (MessageActionContext) -> Void
        let onEdit: (MessageActionContext) -> Void
        let onFork: (MessageActionContext) -> Void
        let onCopy: (MessageActionContext) -> Void
        let newChatItem: (MessageActionContext) -> ChatMessageActionItem?
    }

    var handlers: Handlers

    init(_ handlers: Handlers) {
        self.handlers = handlers
    }

    var attachmentAudio: AttachmentAudioSource? {
        handlers.attachmentAudio.map { source in
            AttachmentAudioSource(load: { [self] in await handlers.attachmentAudio?.load($0) },
                                  isHost: source.isHost, loadKey: source.loadKey)
        }
    }
}

private struct EarlierRows: View {
    private struct Need: Equatable {
        let isPresent: Bool
        let isFollowing: Bool
        let oldest: String?
    }

    let window: TranscriptWindow
    let controller: ChatScrollPositionController
    let isFollowing: Bool
    let oldest: String?
    let holdTop: () -> Void

    var body: some View {
        Color.clear
            .task(id: Need(isPresent: window.needsRows, isFollowing: isFollowing, oldest: oldest)) {
                while window.needsRows, window.hidesRows, !Task.isCancelled {
                    if window.canStep() { step() }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
    }

    private func step() {
        let isAnimating = controller.isScrollAnimating || window.phase == .animating
        if isAnimating, controller.isAtTop {
            holdTop()
            withTransaction(\.disablesAnimations, true) { window.add(.max) }
        } else if !isAnimating, controller.allowsRowsAbove {
            if !isFollowing { controller.holdReadingRow() }
            withTransaction(\.disablesAnimations, true) { window.add() }
        }
    }
}

private struct TranscriptRows<Top: View, Content: View>: View {
    let messages: [TranscriptMessage]
    let window: TranscriptWindow?
    let top: Top
    let handlers: TranscriptRowActions.Handlers
    let content: (TranscriptMessage) -> TranscriptRowContent
    @ViewBuilder let render: (TranscriptRowStore.Row) -> Content
    @State private var store = TranscriptRowStore()

    var body: some View {
        let start = window?.start(in: messages) { content($0).isVisible(handlers) } ?? 0
        if start == 0 { top }
        ForEach(store.update(messages[start...], handlers: handlers, content: content), content: render)
    }
}

@MainActor
private final class TranscriptRowStore {
    final class Row: Identifiable {
        let content: TranscriptRowContent
        let actions: TranscriptRowActions

        var id: String { content.transcriptMessage.renderID }

        init(content: TranscriptRowContent, actions: TranscriptRowActions) {
            self.content = content
            self.actions = actions
        }
    }

    private var rows: [Row] = []

    func update(
        _ messages: ArraySlice<TranscriptMessage>,
        handlers: TranscriptRowActions.Handlers,
        content: (TranscriptMessage) -> TranscriptRowContent
    ) -> [Row] {
        let actions: TranscriptRowActions
        if let current = rows.first?.actions,
           current.handlers.transcriptMediaCacheNamespace == handlers.transcriptMediaCacheNamespace,
           current.handlers.attachmentAudio == handlers.attachmentAudio {
            current.handlers = handlers
            actions = current
        } else {
            actions = TranscriptRowActions(handlers)
        }

        let added = rows.first.flatMap { first in messages.firstIndex { $0.renderID == first.id } }.map { $0 - messages.startIndex } ?? 0
        rows = messages.enumerated().map { index, message in
            let value = content(message)
            if rows.indices.contains(index - added) {
                let previous = rows[index - added]
                RenderProbe.hit(.transcriptMessageBlockCompared)
                if previous.actions === actions, previous.content == value { return previous }
                RenderProbe.hit(.transcriptMessageBlockUnequal)
            }
            return Row(content: value, actions: actions)
        }
        return rows
    }
}

struct ChatTranscriptMessageBlock: View {
    fileprivate let row: TranscriptRowStore.Row

    var body: some View {
        let _ = RenderProbe.hit(.transcriptMessageBlock, renderID: row.id)
        row.content.view(actions: row.actions)
    }

    static func foldedQuestionLines(
        in toolCallGroups: [ToolCallGroup],
        foldState: TranscriptTurnFoldRowState?,
        showsThinkingAndToolCards: Bool
    ) -> [ClarifyResult.Line] {
        guard showsThinkingAndToolCards, foldState?.hidesActivity == true else { return [] }
        return ClarifyResult.lines(in: toolCallGroups)
    }
}

struct LiveTranscriptLayout {
    struct Run: Identifiable {
        let id: String
        let preface: Substring
        var segments: [LiveActivitySegment]
    }

    var runs: [Run] = []
    let reply: Substring

    init?(text: String, segments: [LiveActivitySegment]) {
        guard let last = segments.last, last.assistantUTF8Offset > 0 else { return nil }
        var start = text.startIndex
        for segment in segments {
            guard let end = text.utf8.index(text.startIndex, offsetBy: segment.assistantUTF8Offset, limitedBy: text.endIndex),
                  end >= start, end.samePosition(in: text.unicodeScalars) != nil else { return nil }
            if end == start, let index = runs.indices.last {
                runs[index].segments.append(segment)
            } else {
                runs.append(Run(id: segment.id, preface: text[start..<end], segments: [segment]))
                start = end
            }
        }
        reply = text[start...]
    }
}

private struct TranscriptRowContent: Equatable {
    let reduceMotion: Bool
    let transcriptMessage: TranscriptMessage
    let transcriptSpacing: CGFloat
    let showsThinkingAndToolCards: Bool
    let foldState: TranscriptTurnFoldRowState?
    let isTerminalReply: Bool
    let reasoningGroups: [ReasoningGroup]
    let toolCallGroups: [ToolCallGroup]
    let liveReasoningText: String
    let reasoningAnchorMessageID: String?
    let liveReasoningStreamID: String?
    let liveToolCalls: [ToolCall]
    let isReplayingLiveToolCalls: Bool
    let activityProgress: TranscriptActivityProgress?
    let toolCallAnchorMessageID: String?
    let streamingAssistantMessageID: String?
    let liveTokensPerSecond: Double?
    let localAttachmentPreviews: [String: Data]?
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasActiveStream: Bool
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let isCronRun: Bool
    let liveActivitySegments: [LiveActivitySegment]
    let archivedActivity: [TranscriptActivity]
    let turnHeading: String?

    @MainActor
    func view(actions: TranscriptRowActions) -> some View {
        let showsBubble = self.showsBubble(actions.handlers)
        let foldedQuestions = self.foldedQuestions
        let layout = showsBubble && showsActivity && showsThinkingAndToolCards && hasActiveStream && !liveToolCalls.isEmpty
            ? LiveTranscriptLayout(text: transcriptMessage.message.content ?? "", segments: liveActivitySegments) : nil
        return VStack(alignment: .leading, spacing: transcriptSpacing) {
            if let fold = foldState?.fold {
                TranscriptTurnFoldRowView(
                    fold: fold,
                    isExpanded: foldState?.isExpanded == true,
                    onToggle: { actions.handlers.onToggleTurnFold(fold.turnKey) }
                )
            }

            if showsActivity {
                Group {
                    if showsThinkingAndToolCards {
                        TranscriptActivityCards(
                            activities: archivedActivity.isEmpty
                                ? TranscriptActivity.ordered(reasoning: reasoningGroups, tools: toolCallGroups) : archivedActivity,
                            turnExpanded: foldState?.isExpanded == true
                        )
                        if let layout {
                            ForEach(layout.runs) { run in
                                if !run.preface.allSatisfy(\.isWhitespace) {
                                    messageRow(actions: actions, text: run.preface, isPreface: true)
                                }
                                liveCards(run.segments)
                            }
                        } else {
                            liveCards(liveActivitySegments)
                        }
                    }
                }
                .transition(foldTransition)
            } else if !foldedQuestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(foldedQuestions) { line in
                        ClarifyAnswerLineView(line: line)
                    }
                }
                .transition(foldTransition)
            }

            if let layout {
                if !layout.reply.allSatisfy(\.isWhitespace) {
                    messageRow(actions: actions, text: layout.reply)
                        .id(layout.runs.last?.id)
                }
            } else if showsBubble {
                messageRow(actions: actions)
                    .transition(foldTransition)
            }
        }
        .overlay(alignment: .top) {
            if let turnHeading {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(turnHeading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilitySortPriority(1)
            }
        }
        .accessibilityElement(children: .contain)
        .modifier(ChatFindHighlight(renderID: transcriptMessage.renderID,
                                   speaker: transcriptMessage.message.role == "user" ? .user : .assistant))
    }

    @MainActor
    func isVisible(_ handlers: TranscriptRowActions.Handlers) -> Bool {
        foldState?.fold != nil || showsActivity && rendersActivity || showsBubble(handlers) || !foldedQuestions.isEmpty
    }

    private func showsBubble(_ handlers: TranscriptRowActions.Handlers) -> Bool {
        foldState?.hidesBubble != true && handlers.shouldRenderMessageRow(transcriptMessage.message)
    }

    @MainActor
    private var foldedQuestions: [ClarifyResult.Line] {
        ChatTranscriptMessageBlock.foldedQuestionLines(
            in: toolCallGroups + (liveToolCalls.isEmpty ? [] : [ToolCallGroup.live(anchorMessageID: toolCallAnchorMessageID,
                                                                                 toolCalls: liveToolCalls)]),
            foldState: foldState,
            showsThinkingAndToolCards: showsThinkingAndToolCards
        )
    }

    private var foldTransition: AnyTransition {
        foldState == nil ? .identity : ChatMotion.disclosureTransition(reduceMotion: reduceMotion)
    }

    private var showsActivity: Bool {
        foldState?.hidesActivity != true
    }

    private var rendersActivity: Bool {
        let hasArchivedActivity = showsThinkingAndToolCards
            && (!toolCallGroups.isEmpty
                || !reasoningGroups.isEmpty)
        return hasArchivedActivity || showsThinkingAndToolCards && !liveActivitySegments.isEmpty
    }

    @MainActor
    private func liveCards(_ segments: [LiveActivitySegment]) -> some View {
        LiveTranscriptActivityCards(segments: segments, reasoning: liveReasoningText,
                                    tools: liveToolCalls, streamID: hasActiveStream ? liveReasoningStreamID : nil,
                                    isLive: hasActiveStream && toolCallAnchorMessageID != nil,
                                    isReplaying: isReplayingLiveToolCalls, progress: activityProgress)
    }

    @MainActor
    private func messageRow(actions: TranscriptRowActions, text: Substring? = nil, isPreface: Bool = false) -> some View {
        let original = transcriptMessage.message
        let message = text.map {
            ChatMessage(role: original.role, content: String($0), timestamp: original.timestamp, messageId: original.messageId)
        } ?? original
        return ChatTranscriptMessageRow(
            message: message,
            renderID: transcriptMessage.renderID,
            visibleIndex: transcriptMessage.loadedIndex,
            actionContext: isPreface ? nil : actions.handlers.actionContext(transcriptMessage.message, transcriptMessage.loadedIndex),
            isTerminalReply: isTerminalReply && !isPreface,
            localAttachmentPreviews: localAttachmentPreviews,
            listeningMessageID: listeningMessageID,
            isViewingCachedData: isViewingCachedData,
            hasActiveStream: hasActiveStream,
            isStreaming: ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
                hasActiveStream: hasActiveStream,
                messageRole: transcriptMessage.message.role,
                messageID: transcriptMessage.message.messageId,
                streamingAssistantMessageID: streamingAssistantMessageID
            ),
            liveTokensPerSecond: isPreface ? nil : liveTokensPerSecond,
            isRegeneratingMessage: isRegeneratingMessage,
            isEditingMessage: isEditingMessage,
            isForkingMessage: isForkingMessage,
            actions: actions,
            isCronRun: isCronRun
        )
    }
}

private struct TranscriptActivityCards: View {
    let activities: [TranscriptActivity]
    var liveReasoningID: String?
    var streamID: String?
    var isLive = false
    var isReplaying = false
    var progress: TranscriptActivityProgress?
    var turnExpanded = false

    var body: some View {
        let visible = activities.filter { activity in
            guard case .reasoning(let group) = activity else { return true }
            return group.text.contains { !$0.isWhitespace }
        }
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { activity in
                    if activity.id != visible.first?.id {
                        Divider().padding(.leading, 39).padding(.trailing, 10)
                    }
                    switch activity {
                    case .reasoning(let group):
                        ReasoningBlockView(text: group.text, groupID: group.id,
                                           liveStreamID: group.id == liveReasoningID ? streamID : nil,
                                           startedAt: group.id == progress?.id ? progress?.startedAt : nil)
                    case .tools(let group):
                        ToolActivityGroupView(group: group, isLive: isLive, isReplaying: isReplaying,
                                              progress: progress, turnExpanded: turnExpanded)
                    }
                }
            }
            .padding(4)
            .background(Color(.appText).opacity(0.045), in: .rect(cornerRadius: 17))
            .overlay {
                RoundedRectangle(cornerRadius: 17).strokeBorder(Color(.appText).opacity(0.07), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct LiveTranscriptActivityCards: View {
    let segments: [LiveActivitySegment]
    let reasoning: String
    let tools: [ToolCall]
    let streamID: String?
    var isLive = false
    let isReplaying: Bool
    var progress: TranscriptActivityProgress?

    var liveReasoningID: String? {
        guard let latest = segments.last, latest.kind == .reasoning, !latest.precedesReply, streamID != nil else { return nil }
        return latest.id
    }

    var body: some View {
        TranscriptActivityCards(
            activities: segments.enumerated().map { index, segment in
                segment.activity(reasoning: reasoning, tools: tools, anchor: nil, order: index)
            },
            liveReasoningID: liveReasoningID,
            streamID: streamID, isLive: isLive, isReplaying: isReplaying, progress: progress
        )
    }
}

private struct ChatQueuedPromptRow: View {
    let message: ChatMessage
    let actions: [HermesQueuedPrompt.Action]
    let onCopy: (String) -> Void
    let onAction: (HermesQueuedPrompt.Action) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubbleView(message: message, transcriptMediaCacheNamespace: "", isQueued: true)
                .accessibilityElement(children: .combine)
                .accessibilityValue(Text("Queued"))
            ChatMessageMetaRow(isUserMessage: true, timeText: String(localized: "Queued"),
                               onCopy: { onCopy(message.content ?? "") }) {
                if !actions.isEmpty {
                    Menu {
                        ForEach(actions, id: \.self) { action in
                            switch action {
                            case .edit: Button("Edit", systemImage: "pencil") { onAction(.edit) }
                            case .steerNow:
                                Button("Steer Now", systemImage: "arrow.triangle.turn.up.right.circle") { onAction(.steerNow) }
                            case .delete: Button("Delete", systemImage: "trash", role: .destructive) { onAction(.delete) }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                            .chatMinimumHitTarget(in: Rectangle())
                    }
                    .foregroundStyle(.appSecondary)
                    .accessibilityLabel("Queued prompt actions")
                }
            }
        }
    }
}

struct ChatLostTurn: Equatable {
    static let rowID = "hermes-lost-turn"
    let prompt: ChatMessage?
}

private struct ChatLostTurnRow: View {
    let turn: ChatLostTurn
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let prompt = turn.prompt {
                MessageBubbleView(message: prompt, transcriptMediaCacheNamespace: "")
                    .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                Text("Lost during restart")
                    .font(AppFont.caption(weight: .medium))
                    .foregroundStyle(.orange)
                Button("Discard", action: onDiscard)
                    .font(AppFont.caption(weight: .semibold))
                    .chatMinimumHitTarget(horizontalPadding: 12, verticalPadding: 14, in: Rectangle())
                    .accessibilityLabel(Text("Discard lost reply"))
            }
            .padding(.horizontal, 2)
            Text("Hermes restarted before this reply finished. Messages queued after it wait until you discard it.")
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, 2)
        }
    }
}

struct ChatQueuePause: Equatable {
    static let rowID = "hermes-queue-pause"
    let isResuming: Bool
}

private struct ChatQueuePauseRow: View {
    let pause: ChatQueuePause
    let onResume: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Paused")
                .font(AppFont.caption(weight: .medium))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
            Button(action: onResume) {
                if pause.isResuming { Text("Resuming…") } else { Text("Resume") }
            }
                .font(AppFont.caption(weight: .semibold))
                .disabled(pause.isResuming)
                .chatMinimumHitTarget(horizontalPadding: 12, verticalPadding: 14, in: Rectangle())
                .accessibilityLabel(Text("Resume queued messages"))
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ChatWaitingSendRow: View {
    let message: ChatMessage
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubbleView(message: message, transcriptMediaCacheNamespace: "", isQueued: true)
                .accessibilityElement(children: .combine)
                .accessibilityValue(Text("Waiting for connection"))
            HStack(spacing: 10) {
                Text("Waiting for connection")
                    .font(AppFont.caption(weight: .medium))
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
                Button("Cancel", action: onCancel)
                    .font(AppFont.caption(weight: .semibold))
                    .chatMinimumHitTarget(horizontalPadding: 12, verticalPadding: 14, in: Rectangle())
                    .accessibilityLabel(Text("Cancel waiting message"))
            }
            .padding(.horizontal, 2)
        }
    }
}

private struct ChatTranscriptMessageRow: View {
    @Environment(\.composerTakesQuotes) private var composerTakesQuotes
    @AppStorage(ChatTranscriptDisplaySettings.showsAssistantTurnTimestampsKey) private var showsTimestamps = ChatTranscriptDisplaySettings.defaultShowsTimestamps

    let message: ChatMessage
    let renderID: String
    let visibleIndex: Int
    let actionContext: MessageActionContext?
    let isTerminalReply: Bool
    let localAttachmentPreviews: [String: Data]?
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasActiveStream: Bool
    let isStreaming: Bool
    let liveTokensPerSecond: Double?
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let actions: TranscriptRowActions
    let isCronRun: Bool

    var body: some View {
        if let markerKind = ChatMarkerMessageClassifier.classify(message) {
            MarkerMessageCardView(kind: markerKind, content: message.content)
        } else if let completion = HermesDelegationCompletion(message) {
            HermesDelegationCompletionCard(completion: completion)
        } else if isCronRun, let prompt = CronRunPrompt(message) {
            VStack(alignment: .trailing, spacing: metaRowSpacing) {
                CronRunPromptCard(prompt: prompt, onCopy: copyAction)
                if let metaTimeText {
                    ChatMessageMetaRow(isUserMessage: true, timeText: metaTimeText, onCopy: nil)
                }
            }
        } else {
            VStack(alignment: isUserMessage ? .trailing : .leading, spacing: metaRowSpacing) {
                bubble
                    .padding(.vertical, usesPromptMenu ? 4 : 0)

                if showsMetaRow {
                    ChatMessageMetaRow(
                        isUserMessage: isUserMessage,
                        timeText: metaTimeText,
                        onCopy: copyAction,
                        actionMenu: isUserMessage ? nil : actionMenu
                    ) {
                        if isTerminalReply, !isViewingCachedData, !isCronRun, let actionContext {
                            Button {
                                actions.handlers.onAskHermex(actionContext.copyText)
                            } label: {
                                Label("Quote Reply", systemImage: "arrowshape.turn.up.backward")
                                    .labelStyle(.iconOnly)
                                    .font(.system(size: 15, weight: .medium))
                                    .frame(width: 32, height: 32)
                                    .chatMinimumHitTarget(horizontalPadding: 6, verticalPadding: 6, in: Rectangle())
                            }
                            .buttonStyle(.chatTactile(.icon))
                            .foregroundStyle(.appSecondary)
                            .disabled(!composerTakesQuotes)
                        }
                    }
                }
            }
        }
    }

    private var isUserMessage: Bool {
        message.role == "user"
    }

    private var copyAction: (() -> Void)? {
        actionContext.map { context in
            { [actions] in actions.handlers.onCopy(context) }
        }
    }

    private var metaRowSpacing: CGFloat {
        isUserMessage ? 2 : 4
    }

    private var usesPromptMenu: Bool {
        isUserMessage && actionContext != nil && message.attachments?.isEmpty != false
    }

    private var showsMetaRow: Bool {
        !isStreaming && !usesPromptMenu && TranscriptMessageMetaPolicy.showsRow(
            hasActions: actionContext != nil, hasTimestamp: metaTimeText != nil
        )
    }

    private var metaTimeText: String? {
        guard !message.isSteerMessage else { return nil }
        guard showsTimestamps, isUserMessage || (isTerminalReply && !isStreaming) else { return nil }
        return ChatMessageTimestampFormatter.shortTime(forUnixTimestamp: message.timestamp)
    }

    private var bubble: some View {
        MessageBubbleView(
            message: message,
            loadAttachmentImage: { [actions] in await actions.handlers.loadAttachmentImage($0) },
            attachmentAudio: actions.attachmentAudio,
            loadTranscriptMediaImage: { [actions] in try await actions.handlers.loadTranscriptMediaImage($0) },
            loadTranscriptMediaData: { [actions] in await actions.handlers.loadTranscriptMediaData($0) },
            transcriptMediaCacheNamespace: actions.handlers.transcriptMediaCacheNamespace,
            localAttachmentPreviews: localAttachmentPreviews,
            onPreviewAttachment: { [actions] in actions.handlers.onPreviewAttachment($0, $1) },
            onPreviewTranscriptMedia: { [actions] in actions.handlers.onPreviewTranscriptMedia($0, $1) },
            isStreaming: isStreaming,
            liveTokensPerSecond: liveTokensPerSecond,
            onAskHermex: { [actions] in actions.handlers.onAskHermex($0) },
            contextMenuActions: isUserMessage && !message.isSteerMessage ? (actionMenu?.items ?? []) : [],
            contextMenuTime: usesPromptMenu ? metaTimeText : nil,
            renderID: renderID
        )
    }

    private var actionMenu: ChatMessageActionMenu? {
        guard let actionContext else { return nil }
        return ChatMessageActionMenu(
            context: actionContext,
            listeningMessageID: listeningMessageID,
            isViewingCachedData: isViewingCachedData,
            hasActiveStream: hasActiveStream,
            isRegeneratingMessage: isRegeneratingMessage,
            isEditingMessage: isEditingMessage,
            isForkingMessage: isForkingMessage,
            onToggleListening: { [actions] in actions.handlers.onToggleListening($0) },
            onRegenerate: { [actions] in actions.handlers.onRegenerate($0) },
            onEdit: { [actions] in actions.handlers.onEdit($0) },
            onFork: { [actions] in actions.handlers.onFork($0) },
            onCopy: { [actions] in actions.handlers.onCopy($0) },
            newChatItem: { [actions, isTerminalReply] in isTerminalReply ? actions.handlers.newChatItem($0) : nil }
        )
    }
}

struct ChatScrollToBottomButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    let bottomPadding: CGFloat
    var progress: TranscriptActivityProgress?
    let onTap: () -> Void

    private var scrollLabel: String {
        let label = String(localized: "Scroll to latest message")
        guard dynamicTypeSize.isAccessibilitySize, let progress else { return label }
        return "\(label), \(progress.title)"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityLabel(scrollLabel)
                if let progress {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Text(progress.title)
                            .font(AppFont.footnote(weight: .semibold))
                            .lineLimit(2)
                        Text(verbatim: "·")
                            .accessibilityHidden(true)
                    }
                    TranscriptElapsed(startedAt: progress.startedAt)
                        .foregroundStyle(.appSecondary)
                }
            }
            .padding(.horizontal, progress == nil ? 0 : 14)
            .padding(.vertical, progress == nil ? 0 : 8)
            .frame(minWidth: 36, minHeight: 36)
            .foregroundStyle(.appPrimary)
            .adaptiveGlass(
                isInteractive: true,
                fallbackMaterial: .regularMaterial,
                in: Capsule()
            )
            .chatMinimumHitTarget(in: Capsule())
        }
        .buttonStyle(.chatTactile(
            .icon,
            shadow: ChatTactileButtonStyle.Shadow(
                color: .black,
                opacity: colorScheme == .dark ? 0.32 : 0.16,
                radius: 8,
                y: 4,
                pressedOpacity: colorScheme == .dark ? 0.18 : 0.08,
                pressedRadius: 3,
                pressedY: 2
            )
        ))
        .padding(.horizontal, 12)
        .padding(.bottom, bottomPadding)
        .accessibilityElement(children: .combine)
    }
}

struct LoadOlderMessagesButton: View {
    let isLoading: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.up")
                        .font(AppFont.caption(weight: .semibold))
                        .accessibilityHidden(true)
                }

                Text(isLoading ? String(localized: "Loading older messages") : String(localized: "Load older messages"))
                    .font(AppFont.caption(weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
            .foregroundStyle(.appPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.appMaterial(.regularMaterial), in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color(.appSeparator).opacity(0.32), lineWidth: 0.5)
            )
        }
        .buttonStyle(.chatTactile(.capsule))
        .disabled(isLoading)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(isLoading ? String(localized: "Loading older messages") : String(localized: "Load older messages"))
    }
}

enum ChatTranscriptRowFreshness {
    static let window: TimeInterval = 3

    static func isFresh(timestamp: Double?, now: Date) -> Bool {
        guard let timestamp, timestamp.isFinite else { return false }
        return abs(now.timeIntervalSince1970 - timestamp) < window
    }
}

extension View {
    func reportsReflowFrame(
        _ id: String,
        to controller: ChatScrollPositionController,
        layout: ChatScrollPositionController.Layout,
        isFollowing: Bool
    ) -> some View {
        onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named(ChatTranscriptView.contentCoordinateSpace))
        } action: { frame in
            controller.rowFrameChanged(id: id, frame: frame, layout: layout, isFollowing: isFollowing)
        }
        .onDisappear { controller.forgetRow(id: id) }
    }
}
