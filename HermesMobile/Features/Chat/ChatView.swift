import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers

private enum GitChatAlert: Identifiable {
    case confirmRemote(GitRemoteAction)
    case confirmCreatePullRequest(branch: String)
    case dirtyCheckout(GitCheckoutTarget)
    case error(String)

    var id: String {
        switch self {
        case .confirmRemote(let action): "remote:\(action.rawValue)"
        case .confirmCreatePullRequest(let branch): "create-pr:\(branch)"
        case .dirtyCheckout(let target): "checkout:\(target.id)"
        case .error(let message): "error:\(message)"
        }
    }
}

private extension ActionToast {
    static func gitProgress(_ title: String, systemImage: String, branch: String?) -> ActionToast {
        ActionToast(message: title, systemImage: systemImage, accessibilityLabel: title, tone: .busy, edge: .top,
                    detailLines: [branch].compactMap { $0 }.filter { !$0.isEmpty })
    }

    static func gitResult(_ title: String, succeeded: Bool, branch: String?, detailLines: [String]) -> ActionToast {
        ActionToast(message: title,
                    systemImage: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    accessibilityLabel: title, tone: succeeded ? .success : .failure, edge: .top,
                    detailLines: [branch].compactMap { $0 }.filter { !$0.isEmpty } + detailLines)
    }
}

private enum ActiveGitSheet: Identifiable {
    case changes
    case commit
    case branches

    var id: Self { self }
}

private struct TurnReviewKey: Hashable {
    let git: GitWorkspaceAvailabilityViewModel
    let base: GitTurnBase?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.git === rhs.git && lhs.base == rhs.base }
    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(git))
        hasher.combine(base)
    }
}

private enum TurnDiffPresentation: Identifiable {
    case turnFiles([GitFile], initial: GitFile?, scope: GitReviewScope)

    init?(_ summary: TurnFileChangeSummary?, initial: GitFile? = nil) {
        guard let summary, !summary.diffFiles.isEmpty else { return nil }
        self = .turnFiles(summary.diffFiles, initial: initial, scope: summary.scope ?? .uncommitted)
    }

    var id: String {
        switch self {
        case .turnFiles(let files, let initial, let scope):
            return "turn:\(scope):" + files.map(\.id).joined(separator: "|") + ":" + (initial?.id ?? "")
        }
    }
}

struct NavigationAppearanceCompletionObserver: UIViewControllerRepresentable {
    let action: @MainActor () -> Void

    func makeUIViewController(context: Context) -> NavigationAppearanceObserverViewController {
        NavigationAppearanceObserverViewController(action: action)
    }

    func updateUIViewController(
        _ uiViewController: NavigationAppearanceObserverViewController,
        context: Context
    ) {
        uiViewController.action = action
    }
}

@MainActor
final class NavigationAppearanceObserverViewController: UIViewController {
    var action: @MainActor () -> Void

    private var isAwaitingTransitionCompletion = false
    private var didReportAppearance = false

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        guard !didReportAppearance, let coordinator = transitionCoordinator else { return }
        isAwaitingTransitionCompletion = true
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            guard let self else { return }
            isAwaitingTransitionCompletion = false
            guard !context.isCancelled else { return }
            reportAppearanceIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !isAwaitingTransitionCompletion else { return }
        reportAppearanceIfNeeded()
    }

    private func reportAppearanceIfNeeded() {
        guard !didReportAppearance else { return }
        didReportAppearance = true
        action()
    }
}

private struct ListenPlaybackBar: View {
    let viewModel: ChatViewModel
    let commitsSettledScrub: Bool
    @Environment(\.scenePhase) private var scenePhase

    private var phase: ListenPlaybackPhase { viewModel.listenPlaybackPhase }
    private var duration: TimeInterval { viewModel.listenPlaybackDuration }
    private var speed: ListenPlaybackSpeed { viewModel.listenPlaybackSpeed }

    private var followsPlayer: Bool {
        phase == .playing && scenePhase != .background
    }

    private var isReady: Bool {
        phase == .playing || phase == .paused
    }

    private var isPlaying: Bool {
        phase == .playing
    }

    private var boundedDisplayTime: TimeInterval {
        min(max(0, viewModel.listenPlaybackDisplayTime), max(duration, 0))
    }

    private var sliderUpperBound: TimeInterval {
        max(duration, 0.01)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if phase == .live {
                    Button(action: viewModel.stopListening) {
                        Label("Stop Listening", systemImage: "speaker.slash")
                            .font(AppFont.subheadline().weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                } else {
                    playPauseButton

                    VStack(alignment: .leading, spacing: 4) {
                        scrubber
                        timeRow
                    }
                    .frame(maxWidth: .infinity)

                    speedMenu
                    stopButton
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, phase == .live ? 2 : 9)

            Divider()
        }
        .background(.appMaterial(.regularMaterial))
        .accessibilityElement(children: .contain)
        .task(id: followsPlayer) {
            while followsPlayer {
                viewModel.updateListenPlaybackProgressFromPlayer()
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            }
        }
        .task(id: viewModel.listenPlaybackScrubTime) {
            guard commitsSettledScrub, viewModel.listenPlaybackScrubTime != nil else { return }
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil, !Task.isCancelled else { return }
            viewModel.setListenPlaybackScrubbing(false)
        }
    }

    @ViewBuilder
    private var playPauseButton: some View {
        if phase == .loading {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.accentColor)
            }
            .frame(width: 34, height: 34)
            .accessibilityLabel(String(localized: "Preparing audio"))
        } else {
            Button(action: viewModel.toggleListenPlaybackPlayPause) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.chatTactile(.icon))
            .disabled(!isReady)
            .accessibilityLabel(isPlaying ? String(localized: "Pause audio") : String(localized: "Play audio"))
        }
    }

    private var scrubber: some View {
        Slider(
            value: Binding(
                get: { boundedDisplayTime },
                set: { viewModel.scrubListenPlayback(to: $0) }
            ),
            in: 0...sliderUpperBound,
            onEditingChanged: { viewModel.setListenPlaybackScrubbing($0) }
        )
        .tint(Color.accentColor)
        .disabled(!isReady || duration <= 0)
        .accessibilityLabel(String(localized: "Playback position"))
    }

    private var timeRow: some View {
        HStack(spacing: 8) {
            Text(AudioDurationFormatter.string(from: boundedDisplayTime))
            Text("/")
            Text(AudioDurationFormatter.string(from: duration))
            Spacer(minLength: 0)
        }
        .font(AppFont.caption2().monospacedDigit())
        .foregroundStyle(.appSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(AudioDurationFormatter.string(from: boundedDisplayTime)) of \(AudioDurationFormatter.string(from: duration))"))
    }

    private var speedMenu: some View {
        Menu {
            ForEach(ListenPlaybackSpeed.allCases) { option in
                Button {
                    viewModel.setListenPlaybackSpeed(option)
                } label: {
                    HStack {
                        Text(option.title)
                        if option == speed {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text(speed.title)
                .font(AppFont.caption().weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 36, minHeight: 30)
                .padding(.horizontal, 6)
                .background(Color(.appSurface), in: Capsule())
        }
        .disabled(!isReady)
        .accessibilityLabel(String(localized: "Playback speed"))
        .accessibilityValue(speed.title)
    }

    private var stopButton: some View {
        Button(action: viewModel.stopListening) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.appSecondary)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.chatTactile(.icon))
        .accessibilityLabel(String(localized: "Stop audio"))
    }
}

struct ChatView: View {
    private let bottomAnchorID = "chat-bottom-anchor"
    private let transcriptSpacing: CGFloat = 10
    private let composerAccessoryVerticalSpacing: CGFloat = 8
    private let composerMaximumWidth = ChatReadingWidth.maximumWidth(horizontalPadding: 16)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hermesUpdateSignIn) private var updateHermesSignIn
    @Environment(\.openBotScreen) private var openBotScreen
    @Environment(\.openNotificationSettings) private var openNotificationSettings
    @AppStorage(AppHaptics.streamingPulseIsEnabledKey) private var isStreamingPulseEnabled = false
    @AppStorage(SessionChatPreferences.dismissKeyboardKey) private var dismissKeyboardAfterSend = false
    @AppStorage(SessionChatPreferences.completionPositionKey) private var completionPosition = SessionChatPreferences.CompletionPosition.latest
    @AppStorage(StreamingSendBehavior.storageKey) private var streamingSendBehavior = StreamingSendBehavior.steer
    @AppStorage(ResponseCompletionNotifications.isEnabledKey) private var isResponseCompletionNotificationsEnabled = false
    @AppStorage(AgentRunLiveActivityPrivacy.showsResponseExcerptsKey) private var showsLiveActivityResponseExcerpts = false
    @AppStorage(HermesReplySpeech.enabledKey) private var readRepliesAloud = false
    @AppStorage(ChatTranscriptDisplaySettings.thinkingAndToolCardsKey) private var thinkingAndToolCards = ThinkingAndToolCards.collapsed
    @AppStorage(ChatTranscriptDisplaySettings.foldsSettledTurnsKey) private var foldsSettledTurns = true
    @AppStorage(ChatTranscriptDisplaySettings.rtlChatLayoutEnabledKey) private var rtlChatLayoutEnabled = ChatTranscriptDisplaySettings.isRightToLeftLanguage()
    @AppStorage(SectionVisibilitySettings.chatFilesKey) private var showsFilesButton = true
    @AppStorage(SectionVisibilitySettings.chatGitKey) private var showsGitControls = true

    let session: SessionSummary
    let server: URL
    let loadsInitialMessages: Bool
    let autoStartsVoiceInput: Bool
    let draftStore: ChatDraftStore
    let draftAttachmentStore: any ChatDraftAttachmentStoring
    let restoresDraftSettings: Bool
    let onConversationStarted: () -> Void
    let isHermesSession: Bool
    let hermesParentKey: String?
    let hermesRowWorkspace: String?
    private let hermesPreview: String?
    let isCronRun: Bool
    let onReplaceHermesSession: ((HermesSessionChat) -> Void)?
    private let waitingShortcut: WaitingShortcutText?
    private let hermesSessionChatID: String?
    let onOpenHermesSessions: ((HermesSessionListEntry) -> Void)?
    private var onReturnToSessionSearch: (() -> Void)?

    @State private var draftMessage = ""
    @State private var firstPrompts: [HermesAgentPrompt] = []
    @State private var reconnectAttempt: Task<Void, Never>?
    @State private var draftQuotes: [ComposerQuote] = []
    @State private var composerHidesStop = false
    @State private var isReconcilingAttachmentDraft = false
    @State private var draftRevision = 0
    @State private var isScrolledNearBottom = true
    @State private var completionScrollPolicy = ChatCompletionScrollPolicy()
    @State private var completedResponseRenderID: String?
    @State private var hydratedCompletionStreamID: String?
    @State private var watchedRunIDs: Set<String> = []
    @State private var composerFocusRevision = 0
    @State private var followScrollGeneration = 0
    @State private var isDisclosureSettling = false
    @State private var disclosureSettleGeneration = 0
    @State private var transcriptStructureMemo = TranscriptStructureMemo()
    @State private var cacheFirstSnapUntil: Date?
    @State private var pushedSession: SessionSummary?
    @State private var pushedHermesSession: HermesSessionChat?
    @State private var pushedHermesSessionList: HermesSessionListEntry?
    @State private var forkOrigin: ForkOrigin?
    @State private var isOpeningForkParent = false
    @State private var sessionReferenceOpen: Task<Void, Never>?
    @State private var editContext: MessageActionContext?
    @State private var editDraft = ""
    @State private var showEditSheet = false
    @State private var editingQueuedPrompt: HermesQueuedPrompt?
    @State private var queuedPromptDraft = ""
    @State private var showEditDiscardConfirmation = false
    @State private var regenerateContext: MessageActionContext?
    @State private var showRegenerateDiscardConfirmation = false
    @State private var attachmentPreviewItem: ChatAttachmentPreviewItem?
    @State private var stagedPasteItem: StagedPasteItem?
    @State private var transcriptMediaPreviewItem: TranscriptMediaPreviewItem?
    @State private var transcriptImageGallery: ImageLightboxGallery<TranscriptMediaPreviewItem>?
    @State private var attachmentImageGallery: ImageLightboxGallery<ChatAttachmentPreviewItem>?
    @State private var hermesFilePreviewItem: HermesFilePreviewItem?
    @State private var showsChatFiles = false
    @State private var outputNavigation = ChatOutputNavigation()
    @State private var openedFileReference: FileReference?
    @State private var pendingProfileSelection: ProfileSummary?
    @State private var showProfileNewSessionConfirmation = false
    @State private var pendingClearConfirmation: PendingClearConfirmation?
    @State private var goalDraft = ""
    @State private var showsGoalSheet = false
    @State private var showsGoalDetails = false
    @State private var servingProfile: String?
    @State private var activeGitSheet: ActiveGitSheet?
    @State private var pendingBranchCheckout: GitCheckoutTarget?
    @State private var turnDiffPresentation: TurnDiffPresentation?
    @State private var reviewProgress = ReviewProgressStore()
    @State private var viewModel: ChatViewModel
    @State private var continuity: ChatContinuity
    @State private var viewID = UUID()
    @State private var gitAvailabilityViewModel: GitWorkspaceAvailabilityViewModel
    @State private var gitAlert: GitChatAlert?
    @State private var composerHeight = ChatView.restingComposerHeight
    private static let restingComposerHeightKey = "chat.restingComposerHeight"
    @MainActor private static var restingComposerHeight: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: restingComposerHeightKey)
        return saved > 0 ? saved : 52
    }()

    private func rememberRestingComposerHeight(_ height: CGFloat, isResting: Bool) {
        guard isResting, viewModel.followUp == nil, draftMessage.isEmpty, viewModel.pendingAttachments.isEmpty, !showsNewChatControls,
              height != ChatView.restingComposerHeight else { return }
        ChatView.restingComposerHeight = height
        UserDefaults.standard.set(Double(height), forKey: ChatView.restingComposerHeightKey)
    }

    @State private var clarificationBarHeight: CGFloat = 0
    @State private var btwInsetHeight: CGFloat = 0
    @State private var showsBtwFullScreen = false
    @State private var planStripHeight: CGFloat = 30
    @State private var teammateStripHeight: CGFloat = 52
    @State private var updateSignInPillHeight: CGFloat = 36
    @State private var textOrigin: ImportedTextOrigin?
    @State private var textBeforeHiddenRemoval: (text: String, origin: ImportedTextOrigin)?
    @State private var shortcutNoticeHeight: CGFloat = 0
    @State private var showsDelegatedWork = false
    @State private var showsProcesses = false
    @State private var showsBotProfileEditor = false
    @State private var showsChatSettings = false
    @Environment(\.sidebarFind) private var sidebarFind
    private var chatFind: ChatFind { continuity.find }
    private var findHidesTranscript: Bool { chatFind.isPresented && sidebarFind !== chatFind && !chatFind.isReading }
    private var browsingPrompts: Bool { chatFind.isPromptList && findHidesTranscript }
    @State private var pinnedNoticeStackHeight: CGFloat = 0
    @State private var hostNoticeHeight: CGFloat = 0
    @State private var composerIsFocused = false
    @State private var didHydrateDraft = false
    @State private var hasRequestedSkillsForTranscriptChips = false
    @State private var isRestoringDraftAttachments = false
    @State private var draftAttachmentsAwaitingRestore: [ChatDraftAttachment] = []
    @State private var draftAttachmentsPendingRetry: [ChatDraftAttachment] = []
    @State private var lastSyncedDraftAttachments: [ChatDraftAttachment] = []
    @State private var restoredDraftSettings: ChatDraftSettings?
    @State private var didApplyRestoredDraftSettings = false
    @State private var didCompleteInitialAppearance = false
    @State private var isInitialComposerContentReady = false
    @State private var shouldRestoreComposerFocusAfterPreview = false
    @State private var lastHandledRunEndTrigger = 0
    @State private var pendingNotificationOffer: NotificationOffer.Offer?
    @State private var isOnScreen = false
    @State private var replyChatOpening: Task<Void, Never>?
    @State private var forkOpening: UUID?
    @State private var responseCompletionBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    @State private var activeStreamStatusRefreshTask: Task<Void, Never>?
    @State private var appearanceTask: Task<Void, Never>?
    @State private var initialAttachments: [SharedAttachmentImport]
    @State private var didUploadInitialAttachments = false
    @State private var showsStopConfirmation = false
    private let shareNotice: SharedSkipsNotice?
    @State private var toastState = ActionToastState()

    init(
        session: SessionSummary,
        server: URL,
        initialDraft: String = "",
        initialQuotes: [ComposerQuote] = [],
        initialAttachments: [SharedAttachmentImport] = [],
        shareNotice: SharedSkipsNotice? = nil,
        loadsInitialMessages: Bool = true,
        autoStartsVoiceInput: Bool = false,
        draftStore: ChatDraftStore? = nil,
        draftAttachmentStore: (any ChatDraftAttachmentStoring)? = nil,
        restoresDraftSettings: Bool = false,
        onConversationStarted: @escaping () -> Void = {},
        hermesSession: HermesSessionChat? = nil,
        onReplaceHermesSession: ((HermesSessionChat) -> Void)? = nil,
        onOpenHermesSessions: ((HermesSessionListEntry) -> Void)? = nil,
        onHermesDraftKeyChange: ((ChatDraftKey) -> Void)? = nil,
        onHermesOpened: (() -> Void)? = nil,
        waitingShortcut: WaitingShortcutText? = nil,
        continuity: ChatContinuity? = nil
    ) {
        self.session = session
        self.server = server
        self.loadsInitialMessages = loadsInitialMessages
        self.autoStartsVoiceInput = autoStartsVoiceInput
        self.draftStore = draftStore ?? .shared
        let resolvedDraftAttachmentStore = draftAttachmentStore ?? ChatDraftAttachmentStore.shared
        self.draftAttachmentStore = resolvedDraftAttachmentStore
        self.restoresDraftSettings = restoresDraftSettings
        self.onConversationStarted = onConversationStarted
        isHermesSession = hermesSession != nil
        hermesSessionChatID = hermesSession?.id.uuidString
        hermesParentKey = hermesSession?.parentKey
        hermesRowWorkspace = hermesSession?.workspace
        let preview = hermesSession?.preview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        hermesPreview = preview.isEmpty ? nil : preview
        isCronRun = hermesSession?.isCronRun == true
        self.onReplaceHermesSession = onReplaceHermesSession
        self.onOpenHermesSessions = onOpenHermesSessions
        self.waitingShortcut = waitingShortcut
        _draftMessage = State(initialValue: initialDraft)
        _draftQuotes = State(initialValue: initialQuotes)
        _initialAttachments = State(initialValue: initialAttachments)
        self.shareNotice = shareNotice
        let continuity = continuity ?? ChatContinuity()
        _continuity = State(initialValue: continuity)
        let model = continuity.model ?? ChatViewModel(
            session: session,
            server: server,
            showsLiveActivityResponseExcerpts: UserDefaults.standard.bool(
                forKey: AgentRunLiveActivityPrivacy.showsResponseExcerptsKey
            ),
            draftAttachmentStore: resolvedDraftAttachmentStore,
            draftStore: self.draftStore,
            backend: hermesSession.map { .hermes(HermesChatTurnCoordinator($0)) } ?? .webui
        )
        model.hermesBotChatRoot = hermesSession?.botChatRoot
        model.hermesLineageRoot = hermesSession?.lineageRoot
        model.onHermesDraftKeyChange = onHermesDraftKeyChange
        if continuity.model == nil { model.onHermesOpened = onHermesOpened }
        _viewModel = State(initialValue: model)
        _isScrolledNearBottom = State(initialValue: model.followLatch.isFollowing)
        _gitAvailabilityViewModel = State(initialValue: GitWorkspaceAvailabilityViewModel(
            session: session,
            server: server
        ))
    }

    init(hermesSession: HermesSessionChat, onReplace: ((HermesSessionChat) -> Void)? = nil,
         onOpenSessions: ((HermesSessionListEntry) -> Void)? = nil,
         onDraftKeyChange: ((ChatDraftKey) -> Void)? = nil, onOpened: (() -> Void)? = nil, waitingShortcut: WaitingShortcutText? = nil,
         onReturnToSessionSearch: (() -> Void)? = nil, continuity: ChatContinuity? = nil) {
        self.init(
            session: SessionSummary(title: hermesSession.title, model: hermesSession.model,
                                    profile: hermesSession.target.profile),
            server: hermesSession.server,
            shareNotice: hermesSession.shareNotice,
            autoStartsVoiceInput: hermesSession.autoStartsVoiceInput,
            hermesSession: hermesSession,
            onReplaceHermesSession: onReplace,
            onOpenHermesSessions: onOpenSessions,
            onHermesDraftKeyChange: onDraftKeyChange,
            onHermesOpened: onOpened,
            waitingShortcut: waitingShortcut,
            continuity: continuity
        )
        self.onReturnToSessionSearch = onReturnToSessionSearch
    }

    private var attachmentSendInProgress: Bool {
        isReconcilingAttachmentDraft || viewModel.stagedFilesAreSending
    }

    private var composerText: Binding<String> {
        guard let followUp = viewModel.followUp else { return $draftMessage }
        return Binding(
            get: { viewModel.followUp?.id == followUp.id ? viewModel.followUp?.text ?? "" : "" },
            set: { viewModel.editFollowUp(followUp.id, text: $0) }
        )
    }

    private var composerFollowUp: ComposerFollowUp? {
        guard let followUp = viewModel.followUp else { return nil }
        return ComposerFollowUp(
            id: followUp.id,
            title: followUp.title,
            isSending: followUp.isSending,
            waitsForResponse: viewModel.followUpWaitsForResponse,
            onCancel: { endFollowUp(followUp.id) }
        )
    }

    private var followUpOffers: ChatFollowUpOffers? {
        guard isHermesSession, viewModel.followUp == nil, !session.isSessionReadOnly else { return nil }
        return ChatFollowUpOffers(questions: viewModel.openMissedQuestions, asksAgain: viewModel.offersNewApproval,
                                  isPaused: composerHidesStop, model: viewModel)
    }

    private func followUpBegan() {
        dismissKeyboard()
        viewModel.clearComposerErrors(keepingAttachmentFailure: true)
        viewModel.clearSteerFailure()
        AppHaptics.play(.selection)
    }

    private func endFollowUp(_ id: UUID) {
        guard viewModel.followUp?.id == id else { return }
        viewModel.clearComposerErrors(keepingAttachmentFailure: true)
        viewModel.clearSteerFailure()
        viewModel.endFollowUp(id)
    }

    private func sendFollowUp(_ id: UUID) async {
        prepareTranscriptForExplicitSend()
        guard await viewModel.sendFollowUp(id) else { return }
        AppHaptics.play(.light)
        if dismissKeyboardAfterSend, isOnScreen { composerIsFocused = false }
        onConversationStarted()
        offerNotificationsIfNeeded()
    }

    private var messageComposer: some View {
        let followUp = composerFollowUp
        return MessageComposerView(
            followUp: followUp,
            draftMessage: composerText,
            quotes: followUp == nil ? persistedQuotesBinding : .constant([]),
            isFocused: Binding(
                get: { composerIsFocused },
                set: { value in
                    if composerIsFocused != value { composerFocusRevision += 1 }
                    composerIsFocused = value
                }
            ),
            isSending: viewModel.isStartingChat || viewModel.isSendingVoiceNote || attachmentSendInProgress
                || viewModel.isUndoingExchange || viewModel.hermesRequests?.answeringRequestID != nil
                || viewModel.isCachedCopyProvisional || followUp?.isSending == true,
            isCompressingSession: viewModel.isCompressingSession,
            isWaitingForStream: viewModel.activeStreamID != nil,
            isCancellingStream: viewModel.isCancellingStream,
            access: ChatComposerAccess(session: session, isViewingCachedData: viewModel.composerIsOffline,
                                       offersWaitingSend: followUp == nil && viewModel.offersWaitingSend,
                                       hasWaitingSend: viewModel.waitingSend != nil),
            errorMessage: viewModel.sendErrorMessage,
            errorFixPrompt: viewModel.sendErrorRuntimeStale?.fixPrompt,
            onFixError: viewModel.errorUnserved == nil ? nil : { servingProfile = viewModel.errorUnserved?.profile },
            configurationErrorMessage: viewModel.composerConfigurationErrorMessage
                ?? viewModel.hermesSettings?.controls.errorMessage,
            contextWindowSnapshot: viewModel.contextWindowSnapshot,
            promptCacheWarmUntil: viewModel.promptCacheWarmUntil,
            loadContextBreakdown: isHermesSession ? { await viewModel.loadContextBreakdown() } : nil,
            gitViewModel: gitAvailabilityViewModel,
            modelGroups: viewModel.composerModelGroups,
            selectedModelID: viewModel.selectedModelID,
            selectedModelProviderID: viewModel.selectedModelProviderID,
            selectedModelTitle: viewModel.selectedModelTitle,
            workspaceRoots: viewModel.workspaceRoots,
            selectedWorkspacePath: viewModel.selectedWorkspacePath,
            workspaceSuggestions: viewModel.workspaceSuggestions,
            workspaceManagementServer: isHermesSession ? nil : server,
            personalitySuggestions: viewModel.personalitySuggestions,
            skillSuggestions: viewModel.composerSkillSuggestions,
            hasLoadedSkillSuggestions: isHermesSession || viewModel.hasLoadedSkillSlashSuggestions,
            agentCommands: viewModel.composerAgentCommands,
            profileOptions: viewModel.composerProfileOptions,
            isSingleProfileMode: viewModel.composerIsSingleProfileMode,
            selectedProfileName: viewModel.selectedProfileName,
            selectedProfileTitle: viewModel.selectedProfileTitle,
            selectedReasoningEffort: viewModel.composerReasoningEffort,
            supportedReasoningEfforts: viewModel.composerSupportedReasoningEfforts,
            supportsReasoningEffort: viewModel.supportsReasoningEffort,
            showsReasoningControl: viewModel.showsReasoningEffortControl,
            isUpdatingConfiguration: viewModel.isUpdatingComposerConfiguration
                || viewModel.hermesSettings?.controls.isApplying == true || viewModel.pendingHermesFolder != nil,
            pendingAttachments: followUp == nil ? viewModel.pendingAttachments : [],
            attachmentTransfer: viewModel.attachmentTransfer,
            sendingAttachmentIDs: viewModel.sendingAttachmentIDs,
            isUploadingAttachment: viewModel.isUploadingAttachment || isRestoringDraftAttachments,
            isSendingVoiceNote: viewModel.isSendingVoiceNote,
            autoStartsVoiceInput: autoStartsVoiceInput,
            apiClient: viewModel.client,
            sessionID: session.sessionId,
            server: server,
            searchFilePaths: viewModel.offersFilePathSearch ? { await viewModel.searchFilePaths($0) } : nil,
            chipFilePaths: viewModel.fileChipPaths,
            botMentions: viewModel.hermesBotChat?.mentions,
            mentionAvatars: viewModel.hermesBotChat?.settings.avatars ?? [:],
            sessionReferences: viewModel.sessionReferences,
            onOpenSessionReference: openSessionReference,
            offersGitReferences: viewModel.offersGitReferences,
            checkGitReferences: viewModel.canCheckGitReferences ? { await viewModel.checkGitReferences() } : nil,
            filePathSearch: viewModel.filePathSearch,
            uploadAttachmentErrorMessage: viewModel.uploadAttachmentErrorMessage,
            steerFailure: followUp != nil ? nil : viewModel.steerFailureMessage.map { message in
                ComposerRetryableStatus(message: message) {
                    Task { await sendDraftMessage(behavior: .steer, followUpID: nil) }
                }
            },
            streamingSendBehavior: streamingSendBehavior,
            onSend: { behavior in
                Task { await sendDraftMessage(behavior: behavior, followUpID: followUp?.id) }
            },
            onSendVoiceNote: { data, filename in
                Task { await sendVoiceNote(audioData: data, filename: filename) }
            },
            onCancel: {
                guard !viewModel.mayBeSecondTapOnFollowUp else { return }
                Task { await cancelStream() }
            },
            onSelectModel: { option in
                Task {
                    let didSelect = await viewModel.selectComposerModel(option)
                    if didSelect {
                        AppHaptics.play(.selection)
                    }
                }
            },
            onModelPickerOpen: {
                await viewModel.refreshModelCatalogForPickerOpen()
            },
            onSelectReasoningEffort: { effort in
                await viewModel.selectReasoningEffort(effort)
            },
            onLoadWorkspaceSuggestions: { prefix in
                await viewModel.loadWorkspaceSuggestions(prefix: prefix)
            },
            onWorkspaceRegistryChanged: {
                await viewModel.refreshWorkspaceRoots()
            },
            onLoadPersonalitySuggestions: {
                await viewModel.loadPersonalitySuggestions()
            },
            onLoadSkillSuggestions: {
                await viewModel.loadSkillSlashSuggestions()
            },
            onSelectWorkspace: { path in
                let didSelect = await viewModel.selectWorkspacePath(path)
                if didSelect {
                    AppHaptics.play(.selection)
                }
            },
            onSelectProfile: { profile in
                handleProfileSelection(profile)
            },
            onHeightChange: { height, isResting in
                composerHeight = height
                rememberRestingComposerHeight(height, isResting: isResting)
            },
            onPhotoMediaSelected: { viewModel.uploadPhotos($0) },
            onFileURLsSelected: { urls in
                Task { await handleSelectedFileURLs(urls) }
            },
            onAttach: { route in
                Task { await attach(route) }
            },
            onRemoveAttachment: { id in
                if let file = viewModel.removePendingAttachment(id: id)?.draftFileName {
                    syncDraftAttachments()
                    Task { await viewModel.deleteDraftAttachmentCopy(named: file, attachmentID: id) }
                }
            },
            onPreviewAttachment: { attachment in
                if ComposerLargePaste.isStagedPaste(attachment) {
                    return presentPreviewRestoringComposerFocusIfNeeded {
                        stagedPasteItem = StagedPasteItem(
                            attachment: attachment,
                            isSending: viewModel.isStagedPasteLocked(attachment.id) || isRestoringDraftAttachments
                        )
                    }
                }
                let pending = viewModel.pendingAttachments
                guard let index = pending.firstIndex(where: { $0.id == attachment.id }) else {
                    return presentAttachmentPreview([ChatAttachmentPreviewItem(pending: attachment)], at: 0)
                }
                presentAttachmentPreview(pending.map(ChatAttachmentPreviewItem.init(pending:)), at: index)
            },
            onDismissUploadAttachmentError: {
                viewModel.setUploadAttachmentError(nil)
            },
            onDismissError: viewModel.errorUnserved != nil || viewModel.sendErrorRuntimeStale != nil
                ? nil : { viewModel.clearComposerErrors() },
            onSelectFileReference: { path in
                viewModel.recordFileChipReference(path)
            },
            onFileReferenceCandidatesChange: { draft in
                await viewModel.loadFileChipReferences(draft: draft)
            },
            onDraftEdit: { text in
                viewModel.clearComposerErrors(keepingAttachmentFailure: true)
                if followUp == nil { persistDraftEdit(text) } else { viewModel.clearSteerFailure() }
            },
            recallLastSentText: { viewModel.lastSentText },
            onPasteLargeText: isHermesSession && followUp == nil ? { text in
                viewModel.stagePastedText(text)
            } : nil,
            onOpenFileReference: { path in
                openedFileReference = FileReference(path: path, line: nil, column: nil)
            },
            onOpenGitBranches: { activeGitSheet = .branches },
            onSelectGitBranch: { target in
                Task { await performGitCheckout(target) }
            },
            onRefreshGitBranches: {
                Task { await gitAvailabilityViewModel.loadBranches() }
            },
            showsSessionControls: !isHermesSession,
            slashScope: viewModel.hermesSlashCommands?.scope ?? .webui,
            hostSlashCompletion: viewModel.hermesSlashCommands?.completion,
            onCompleteHostSlashArgument: { text in
                await viewModel.hermesSlashCommands?.complete(text)
            },
            showsModelAndProfileControls: isHermesSession,
            onFindInChat: openFind,
            configurationNotice: viewModel.composerConfigurationNotice,
            sentReasoningEffort: viewModel.composerSentReasoningEffort,
            fastMode: viewModel.composerFastMode,
            mayChangeFastMode: viewModel.composerMayChangeFastMode,
            onSelectFastMode: { enabled in
                Task {
                    if await viewModel.selectFastMode(enabled) {
                        AppHaptics.play(.selection)
                    }
                }
            },
            isChatSettingsPresented: $showsChatSettings,
            promptJump: viewModel.promptJump,
            modelSelector: viewModel.modelSelector,
            modelConfirmationControls: viewModel.hermesSettings?.controls,
            approvals: viewModel.composerApprovals,
            onSetYolo: { enabled in
                Task { await viewModel.setSessionApprovalBypass(enabled) }
            },
            onSelectApprovalMode: { mode in
                Task { await viewModel.selectApprovalMode(mode) }
            },
            showsNewChatControls: showsNewChatControls,
            canShowStartMark: isEmptyChatReady,
            firstPrompts: isEmptyChatReady ? firstPrompts : [],
            uploadsAttachmentsOnSend: isHermesSession,
            onCancelAttachmentUpload: viewModel.isSendingAttachments ? { viewModel.cancelAttachmentUpload() } : nil,
            hermesTranscriber: viewModel.hermesTranscriber,
            hermesLiveTranscriber: viewModel.hermesLiveTranscriber,
            editorPosition: didHydrateDraft ? continuity.editorPosition(for: viewID) : nil
        )
        .onChange(of: viewModel.followUp?.id) { _, id in
            if id != nil { followUpBegan() }
        }
        .onChange(of: composerHidesStop ? nil : viewModel.deliveredFollowUpID) { _, id in
            if let id { endFollowUp(id) }
        }
        .environment(\.layoutDirection, chatLayoutDirection)
        .background(
            NavigationAppearanceCompletionObserver(action: handleInitialAppearanceCompletion)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }

    private func presentTranscriptMediaPreview(
        _ reference: TranscriptMediaReference,
        in replyMedia: [TranscriptMediaReference]
    ) {
        presentPreviewRestoringComposerFocusIfNeeded {
            if isHermesSession, reference.isHermesDocumentCandidate || reference.isHTMLReportCandidate {
                hermesFilePreviewItem = HermesFilePreviewItem(reference: reference)
                return
            }
            if reference.opensInImageLightbox {
                transcriptImageGallery = ImageLightboxGallery(tapped: reference, in: replyMedia)
            } else {
                transcriptMediaPreviewItem = TranscriptMediaPreviewItem(reference: reference)
            }
        }
    }

    private func presentSentAttachmentPreview(
        _ tapped: MessageAttachmentPreview,
        among siblings: [MessageAttachmentPreview]
    ) {
        let attachment = tapped.attachment
        guard isHermesSession, let path = attachment.path, !path.isEmpty else {
            let pageable = siblings.filter { !isHermesSession || $0.attachment.path?.isEmpty != false }
            guard let index = pageable.firstIndex(where: { $0.attachment == attachment }) else {
                let item = ChatAttachmentPreviewItem(message: attachment, localData: tapped.localData)
                return presentAttachmentPreview([item], at: 0)
            }
            let items = pageable.map { ChatAttachmentPreviewItem(message: $0.attachment, localData: $0.localData) }
            return presentAttachmentPreview(items, at: index)
        }
        let reference = TranscriptMediaReference(rawReference: path)
        presentPreviewRestoringComposerFocusIfNeeded {
            if reference.isVideoCandidate, case .localPath = reference.source {
                transcriptMediaPreviewItem = TranscriptMediaPreviewItem(reference: reference, name: attachment.name)
            } else {
                hermesFilePreviewItem = HermesFilePreviewItem(reference: reference, name: attachment.name,
                                                              isSentAttachment: true)
            }
        }
    }

    private func presentAttachmentPreview(_ items: [ChatAttachmentPreviewItem], at index: Int) {
        let item = items[index]
        presentPreviewRestoringComposerFocusIfNeeded {
            if item.inferredIsImage {
                attachmentImageGallery = ImageLightboxGallery(tapped: item, siblings: items, isImage: \.inferredIsImage)
            } else {
                attachmentPreviewItem = item
            }
        }
    }

    private func transcriptImageLightbox(
        for gallery: ImageLightboxGallery<TranscriptMediaPreviewItem>
    ) -> some View {
        ImageLightboxPager(gallery: gallery) { item, page in
            TranscriptMediaImageLightbox(
                server: server,
                files: transcriptMediaFiles,
                item: item,
                page: page
            )
        }
        .preserveNavigationOnResize()
    }

    private func transcriptMediaPreviewView(for item: TranscriptMediaPreviewItem) -> some View {
        TranscriptMediaPreviewView(
            server: server,
            files: transcriptMediaFiles,
            openMedia: isHermesSession ? viewModel.hermesMediaFile(path:) : nil,
            item: item
        )
    }

    private func hermesFilePreviewData(for item: HermesFilePreviewItem) async throws -> Data {
        if item.isSentAttachment { return try await viewModel.hermesAttachmentData(path: item.reference.rawReference) }
        switch item.reference.source {
        case let .localPath(path):
            return try await viewModel.hermesAttachmentData(path: path)
        case let .remoteURL(url):
            do {
                return try await BotArtifactDownload.data(session: APIClient.sharedPublicMediaSession,
                                                          request: URLRequest(url: url))
            } catch is BotFailure { throw BotArtifactFailure.unavailable }
        }
    }

    private var mayOpenHermesSession: Bool {
        isOnScreen && pushedHermesSession == nil && pushedHermesSessionList == nil
    }

    private func cancelSessionOpening() {
        replyChatOpening?.cancel()
        replyChatOpening = nil
        sessionReferenceOpen?.cancel()
        sessionReferenceOpen = nil
        forkOpening = nil
    }

    private func openSessionReference(_ reference: HermesSessionReference) {
        cancelSessionOpening()
        sessionReferenceOpen = Task {
            let destination = await viewModel.destination(of: reference)
            guard !Task.isCancelled, mayOpenHermesSession else { return }
            sessionReferenceOpen = nil
            switch destination {
            case .session(let chat): pushedHermesSession = chat
            case .bot(let bot): AppIntentRouter.shared.requestDeepLink(HermesDeepLink.botURL(for: bot))
            case .failed(let message): viewModel.messageActionErrorMessage = message
            case nil: break
            }
        }
    }

    private func handleTranscriptLink(_ url: URL) -> OpenURLAction.Result? {
        if let reference = HermesSessionReference(url: url) {
            openSessionReference(reference)
            return .handled
        }
        switch viewModel.transcriptFileLink(url, listedFolder: session.workspace) {
        case let .workspace(reference):
            openedFileReference = reference
        case let .report(report):
            presentTranscriptMediaPreview(report, in: [report])
        case nil:
            return nil
        }
        return .handled
    }

    private func fileReferenceSheet(for reference: FileReference) -> some View {
        NavigationStack {
            FilePreviewView(
                files: workspaceFiles,
                entry: WorkspaceEntry(name: reference.name, path: reference.path),
                initialLine: reference.line,
                onAddToPrompt: reviewCommentHook,
                onMentionFile: fileMentionHook,
                onReturnToChat: { openedFileReference = nil }
            )
            .id(reference)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { openedFileReference = nil }
                }
            }
        }
    }

    private var transcriptMediaSessionID: String? {
        session.sessionId?.nonEmpty
    }

    private var workspaceFiles: (any WorkspaceFileClient)? {
        guard isHermesSession else { return WebUIWorkspaceFileClient(session: session, server: server) }
        return viewModel.hermesReferenceFiles
    }

    private var transcriptMediaFiles: (any WorkspaceFileClient)? {
        if isHermesSession { return viewModel.hermesWorkspaceFiles }
        return transcriptMediaSessionID.map { WebUIWorkspaceFileClient(sessionID: $0, workspace: session.workspace, server: server) }
    }

    private var toolCallImageContext: ToolCallImageContext? {
        guard isHermesSession else { return nil }
        return ToolCallImageContext(
            cacheNamespace: transcriptMediaCacheNamespace,
            loadImage: { [viewModel, expectedNamespace = viewModel.hermesAttachmentCacheNamespace] reference in
                try await viewModel.transcriptMediaThumbnail(for: reference, expectedHermesNamespace: expectedNamespace)
            },
            preview: { presentTranscriptMediaPreview($0, in: [$0]) }
        )
    }

    private var transcriptMediaCacheNamespace: String {
        viewModel.hermesAttachmentCacheNamespace
            ?? "\(server.absoluteString)|\(transcriptMediaSessionID ?? "local:\(session.id)")"
    }

    private func webuiApprovalInset(_ prompt: ApprovalPromptState, maximumExpandedHeight: CGFloat) -> some View {
        let content = prompt.requestContent
        return requestInset(
            id: prompt.id, summary: content.barSummary, kind: .approval(pendingCount: content.pendingCount),
            maximumExpandedHeight: maximumExpandedHeight
        ) {
            ApprovalRequestCard(
                content: content,
                isResponding: viewModel.isRespondingToApproval,
                errorMessage: viewModel.approvalErrorMessage,
                onChoice: { choice in
                    Task {
                        let didRespond = await viewModel.respondToApproval(choice)
                        if didRespond {
                            AppHaptics.play(choice == .deny ? .warning : .light)
                        }
                    }
                },
                onSkipAll: {
                    Task {
                        let didSkip = await viewModel.skipApprovalsForCurrentSession()
                        if didSkip {
                            AppHaptics.play(.warning)
                        }
                    }
                }
            )
        }
    }

    private func hermesApprovalInset(
        _ approval: BotApprovalRequest,
        requests: HermesChatRequests,
        maximumExpandedHeight: CGFloat
    ) -> some View {
        let content = approval.requestContent(pendingCount: requests.approvalCount, schedule: requests.scheduleSelection)
        let onChoice: (ApprovalChoice) -> Void = { choice in
            guard requests.onScreen == .approval(approval), let action = requests.prepareAnswer(),
                  let answer = BotApprovalRequest.Choice(rawValue: choice.rawValue) else { return }
            Task {
                if await requests.respond(action, choice: answer) {
                    AppHaptics.play(choice == .deny ? .warning : .light)
                }
            }
        }
        let onSkipAll = {
            guard let action = requests.prepareAnswer(), action.requestID == approval.requestID else { return }
            Task {
                if await requests.skipApprovals(action) {
                    AppHaptics.play(.warning)
                }
            }
        }
        return requestInset(
            id: approval.requestID, summary: content.barSummary, kind: .approval(pendingCount: content.pendingCount),
            maximumExpandedHeight: maximumExpandedHeight
        ) {
            ApprovalRequestCard(
                content: content,
                deadline: requests.deadline(for: approval.requestID),
                isResponding: !requests.mayAnswer,
                errorMessage: requests.errorMessage,
                onChoice: onChoice,
                onSkipAll: onSkipAll,
                summary: requests.summaryPresentation(for: approval, workingDirectory: viewModel.hermesWorkspace?.cwd),
                onToggleJob: { requests.toggleScheduledJob($0, of: approval) },
                pinsReviewActions: true
            )
        } footer: {
            if let selection = content.schedule {
                ApprovalScheduleFooter(content: content, selection: selection, isResponding: !requests.mayAnswer,
                                       errorMessage: requests.errorMessage, onChoice: onChoice)
            } else if content.review != nil {
                ApprovalReviewFooter(content: content, isResponding: !requests.mayAnswer, errorMessage: requests.errorMessage,
                                     onChoice: onChoice, onSkipAll: onSkipAll)
            }
        }
    }

    private var chatScaffold: some View {
        GeometryReader { viewport in
            let clarificationMaximumHeight = max(
                0,
                viewport.size.height - composerHeight - 16
            )

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    if viewModel.composerIsOffline || viewModel.isHermesReconnecting {
                        OfflineBanner(cached: viewModel.showsOfflineCache, isReconnecting: reconnectAttempt != nil,
                                      reconnect: viewModel.hermesNeedsSignIn ? nil : reconnectNow)
                    }

                    listenPlaybackBar

                    if let offer = pendingNotificationOffer {
                        NotificationOfferRow(offer: offer, turnOn: { acceptNotificationOffer(offer) },
                                             dismiss: { setNotificationOffer(nil) })
                            .frame(maxWidth: composerMaximumWidth)
                    }

                    messageContent
                        .environment(\.layoutDirection, chatLayoutDirection)
                }
                .animation(ChatMotion.quickState(reduceMotion: reduceMotion),
                           value: viewModel.showsListenPlaybackBar && viewModel.listenPlaybackPhase != .live)

                composerAccessoryStack

                clarificationInset(maximumExpandedHeight: clarificationMaximumHeight)
                    .environment(\.composerOffersStop, composerOffersStop)

                messageComposer
                    .onPreferenceChange(ComposerHidesResponseStop.self) { composerHidesStop = $0 }
                    .frame(maxWidth: composerMaximumWidth, maxHeight: viewport.size.height, alignment: .bottom)
                    .environment(\.composerViewportHeight, viewport.size.height)

                ActionToastView(state: toastState)
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 24)
                    .padding(.bottom, composerHeight + 8)
                    .zIndex(9)
            }
            .frame(width: viewport.size.width, height: viewport.size.height, alignment: .bottom)
        }
        .overlay(alignment: .top) {
            ActionToastView(state: toastState, edge: .top)
                .padding(.horizontal, 16)
                .padding(.top, 10)
        }
        .modifier(ChatFindLayer(
            find: chatFind,
            model: viewModel,
            ready: isInitialComposerContentReady || !loadsInitialMessages,
            loadFailure: showsLoadFailureInFind ? transcriptLoadFailure : nil,
            returnToSessionSearch: onReturnToSessionSearch
        ))
        .themedPageBackground()
        .navigationTitle(viewModel.hermesBotChat?.botProfile?.name ?? displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: viewModel.hermesBotChat == nil ? nil : .title)
        .modifier(ChatNavigationBackground())
        .accessibilityIdentifier("chat-detail:\(viewModel.displayTitle)")
        .pushPresence(viewModel.pushPresence, read: findHidesTranscript ? nil : viewModel.pushReadMark)
    }

    private var chatLifecycle: some View {
        chatScaffold
            .task(id: didCompleteInitialAppearance) {
                await handleInitialAppearanceTask()
            }
            .task {
                guard let skipped = shareNotice?.take(), let toast = ActionToast(sharedSkips: skipped) else { return }
                toastState.show(toast)
            }
            .onChange(of: scenePhase) {
                handleScenePhaseChange(scenePhase)
            }
            .onChange(of: NetworkPathMonitor.shared.changeCount) {
                handleNetworkPathChange()
            }
            .onChange(of: viewModel.activeStreamID) {
                if viewModel.activeStreamID != nil, let previousTurnKey = viewModel.latestRunOutcome?.turnKey {
                    viewModel.expandedTurnKeys.remove(previousTurnKey)
                }
                handleActiveStreamChange()
            }
            .onChange(of: viewModel.transcriptRelayoutScrollToken) {
                cacheFirstSnapUntil = Date().addingTimeInterval(0.35)
            }
            .task(id: viewModel.adoptedHermesDraftCount) {
                guard viewModel.adoptedHermesDraftCount > 0, didHydrateDraft,
                      draftMessage.isEmpty, draftQuotes.isEmpty,
                      viewModel.pendingAttachments.isEmpty else { return }
                didHydrateDraft = false
                await hydrateDraftIfNeeded()
                await restoreDraftAttachmentsIfNeeded()
            }
            .onChange(of: viewModel.isUploadingAttachment) { _, isUploading in
                if !isUploading {
                    applyInitialComposerFocusPolicyIfNeeded()
                }
            }
            .onChange(of: viewModel.uploadAttachmentErrorMessage) { _, newValue in
                if newValue == nil {
                    applyInitialComposerFocusPolicyIfNeeded()
                }
            }
            .modifier(
                ChatDraftSyncModifier(
                    pendingAttachments: viewModel.pendingAttachments,
                    composerSettings: currentComposerSettings,
                    onAttachmentsChange: syncDraftAttachments,
                    onSettingsChange: syncDraftSettings
                )
            )
            .onChange(of: showsLiveActivityResponseExcerpts) {
                viewModel.setShowsLiveActivityResponseExcerpts(showsLiveActivityResponseExcerpts)
            }
            .onChange(of: readRepliesAloud) {
                if isOnScreen { viewModel.setReadRepliesAloud(readRepliesAloud) }
            }
            .onChange(of: screenShortcut.map(ObjectIdentifier.init)) {
                if isOnScreen { ScreenShortcut.shared.offer(screenShortcut, from: viewID) }
            }
            .onDisappear {
                isOnScreen = false
                cancelSessionOpening()
                reconnectAttempt?.cancel()
                reconnectAttempt = nil
                followScrollGeneration += 1
                watchedRunIDs = []
                ScreenShortcut.shared.withdraw(viewID)
                toastState.dismiss()
                composerFocusRevision += 1
                completionScrollPolicy.readerDidInteract()
                hydratedCompletionStreamID = nil
                if continuity.viewDisappeared(viewID) {
                    parkQueuedMessages()
                    viewModel.leaveWaitingSend()
                    viewModel.cancelPastedTextStaging()
                }
                flushDraftsBestEffort()
                appearanceTask?.cancel()
                appearanceTask = nil
                activeStreamStatusRefreshTask?.cancel()
                activeStreamStatusRefreshTask = nil
                gitAvailabilityViewModel.suspendPullRequestReads()
            }
            .onAppear {
                continuity.viewAppeared(viewID, model: viewModel) { [composerText = $draftMessage, toast = toastState] text, reason in
                    composerText.wrappedValue = text
                    if reason == .expired {
                        let notice = String(localized: "Not sent after 10 minutes offline. Your message is back in the composer.")
                        toast.show(ActionToast(message: notice, systemImage: "clock", accessibilityLabel: notice))
                    }
                }
                viewModel.protectDraftAttachments(for: draftKey)
                isOnScreen = true
                viewModel.setReadRepliesAloud(readRepliesAloud)
                ScreenShortcut.shared.offer(screenShortcut, from: viewID)
                gitAvailabilityViewModel.resumePullRequestReads()
                appearanceTask?.cancel()
                appearanceTask = Task {
                    await viewModel.reconnectStreamIfNeeded(modelContext: modelContext)
                    guard !Task.isCancelled else { return }
                    if didCompleteInitialAppearance {
                        await viewModel.refreshApprovalBypassState()
                    }
                    guard !Task.isCancelled else { return }

                    if viewModel.activeStreamID != nil {
                        handleActiveStreamChange()
                        watchRun(replacing: nil, with: viewModel.activeStreamID)
                    }
                }
            }
            .onChange(of: viewModel.responseCompletionHapticTrigger) {
                guard viewModel.responseCompletionHapticTrigger > 0 else { return }
                handleResponseCompletionSideEffects()
            }
            .onChange(of: viewModel.runEndTrigger) {
                guard viewModel.runEndTrigger > 0 else { return }
                handleRunEnd()
            }
            .onChange(of: viewModel.activeStreamID) { previousRunID, runID in
                watchRun(replacing: previousRunID, with: runID)
            }
            .onChange(of: viewModel.completedReply) {
                announceCompletedReply(viewModel.completedReply)
            }
            .onChange(of: viewModel.streamingHapticPulseTrigger, handleStreamingHapticPulse)
    }

    private var chatContent: some View {
        chatLifecycle
            .verticalBarToolbar { hasVerticalBar in
                if let botChat = viewModel.hermesBotChat {
                    ToolbarItem(placement: .topBarLeading) {
                        HermesBotChatPill(turn: botChat) { showsBotProfileEditor = true }
                    }
                } else {
                    ToolbarItem(placement: .principal) {
                        Button { showsChatSettings = true } label: {
                            ChatToolbarTitleLabel(title: browsingPrompts ? String(localized: "Jump to Prompt") : displayTitle,
                                                  subtitle: browsingPrompts ? displayTitle : headerSubtitle)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Chat settings"))
                    }
                }

                if #available(iOS 27.1, *), hasVerticalBar {
                    chatActionRailItems
                } else if usesWorkOverflow {
                    if showsFilesLink {
                        ToolbarItem(placement: .topBarTrailing) { filesLink }
                    }
                    if showsGitMenu {
                        ToolbarItem(placement: .topBarTrailing) { gitActionsMenu }
                    }
                    ToolbarItem(placement: .topBarTrailing) { workOverflow }
                } else {
                    if showsTrailingActions {
                        ToolbarItem(placement: .topBarTrailing) {
                            ChatToolbarActionCluster {
                                if showsBotChatSettingsButton { ChatToolbarActionSlot { botChatSettingsButton } }
                                if viewModel.showsGoalControls { ChatToolbarActionSlot { goalControlMenu } }
                                if showsFilesLink { ChatToolbarActionSlot { filesLink } }
                                if let screenShortcut { ChatToolbarActionSlot { screenButton(screenShortcut) } }
                            }
                        }
                    }
                    if showsGitMenu {
                        ToolbarItem(placement: .topBarTrailing) { gitActionsMenu }
                    }
                    delegatedWorkToolbarItem
                }
            }
            .navigationDestination(item: $pushedSession) { session in
                ChatView(session: session, server: server)
                    .preserveNavigationOnResize()
            }
            .navigationDestination(item: $pushedHermesSession) { chat in
                ChatView(hermesSession: chat, onReplace: { pushedHermesSession = $0 }, onOpenSessions: onOpenHermesSessions)
                    .modifier(SessionScreenModifier(chat: chat))
                    .id(chat.id)
                    .preserveNavigationOnResize()
            }
            .navigationDestination(item: $pushedHermesSessionList) { entry in
                HermesSessionListView(entry: entry).id(entry.id).preserveNavigationOnResize()
            }
            .navigationDestination(isPresented: $showsBotProfileEditor) { botProfileEditor }
            .modifier(HermesTeammateWatchModifier(waits: viewModel.hermesBotChat?.teammateWaits,
                                                  turn: viewModel.hermesActivity?.turn,
                                                  isTurnRunning: viewModel.activeStreamID != nil,
                                                  isVisible: isOnScreen && scenePhase == .active))
            .onChange(of: showsBotProfileEditor) { _, isShown in
                if !isShown, let botChat = viewModel.hermesBotChat { Task { await botChat.settings.refreshProfiles() } }
            }
            .sheet(item: $attachmentPreviewItem) { item in
                ChatAttachmentPreviewView(
                    session: session,
                    server: server,
                    item: item,
                    draftAttachmentStore: draftAttachmentStore
                )
            }
            .onChange(of: attachmentPreviewItem == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .sheet(item: $stagedPasteItem) { item in
                StagedPasteSheet(
                    item: item,
                    load: { await viewModel.stagedPasteText(item.attachment) },
                    save: { await viewModel.saveStagedPaste(item.attachment, text: $0) }
                )
                .preserveNavigationOnResize()
            }
            .onChange(of: stagedPasteItem == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .sheet(item: $transcriptMediaPreviewItem, content: transcriptMediaPreviewView)
            .fullScreenCover(item: $attachmentImageGallery) { gallery in
                ImageLightboxPager(gallery: gallery) { item, page in
                    ChatAttachmentImageLightbox(
                        session: session,
                        server: server,
                        item: item,
                        page: page
                    )
                }
                .preserveNavigationOnResize()
            }
            .onChange(of: attachmentImageGallery == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .sheet(item: $hermesFilePreviewItem) { item in
                BotArtifactPreview(reference: item.reference, title: item.name) {
                    try await hermesFilePreviewData(for: item)
                }
                .preserveNavigationOnResize()
            }
            .onChange(of: hermesFilePreviewItem == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .fullScreenCover(item: $transcriptImageGallery, content: transcriptImageLightbox)
            .onChange(of: transcriptImageGallery == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .onChange(of: transcriptMediaPreviewItem == nil) { _, isDismissed in
                if isDismissed {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .sheet(item: $openedFileReference, content: fileReferenceSheet)
            .sheet(isPresented: $showsChatFiles) { chatFiles }
            .onChange(of: viewModel.hermesWorkspace) {
                openedFileReference = nil
                showsChatFiles = false
                pendingBranchCheckout = nil
                activeGitSheet = nil
                turnDiffPresentation = nil
                gitAvailabilityViewModel.retire()
                if let gitToastID = toastState.toast(at: .top)?.id { toastState.dismiss(gitToastID) }
                gitAlert = nil
                Task { await loadInitialGitAvailability() }
            }
            .sheet(item: $activeGitSheet, onDismiss: runPendingBranchCheckout, content: gitSheet)
            .sheet(item: $turnDiffPresentation, content: turnDiffSheet)
            .onChange(of: presentsWorkspaceSheet) { _, isPresented in
                if isPresented {
                    shouldRestoreComposerFocusAfterPreview = composerIsFocused
                    composerIsFocused = false
                } else {
                    restoreComposerFocusAfterPreviewIfNeeded()
                }
            }
            .alert(item: $gitAlert, content: gitAlertPresentation)
            .fullScreenCover(isPresented: $showsBtwFullScreen) { btwFullScreen }
            .onChange(of: viewModel.hermesSideTasks?.btw == nil) { _, isClosed in
                if isClosed { showsBtwFullScreen = false }
            }
            .sheet(isPresented: $showsDelegatedWork) {
                if let work = viewModel.hermesActivity?.delegatedWork, let checkouts = viewModel.hermesActivity?.checkouts {
                    HermesDelegatedWorkView(work: work, checkouts: checkouts, progress: reviewProgress) { [weak viewModel] in
                        viewModel?.checkoutGit($0)
                    }
                    .themedPageBackground()
                }
            }
            .sheet(isPresented: $showsProcesses) {
                if let processes = viewModel.hermesActivity?.processes {
                    HermesBackgroundProcessesView(model: processes)
                }
            }
            .sheet(item: $servingProfile, content: serveEveryProfileSheet)
            .sheet(isPresented: $showsGoalDetails) {
                if let tasks = viewModel.hermesSideTasks {
                    HermesGoalDetailsSheet(tasks: tasks)
                }
            }
            .onChange(of: canShowGoalDetails) { _, available in
                if !available { showsGoalDetails = false }
            }
            .sheet(isPresented: $showsGoalSheet) {
                GoalSubmissionSheet(
                    goalDraft: $goalDraft,
                    isSubmitting: viewModel.isSubmittingGoal,
                    onSubmit: { submittedGoal in
                        Task { await submitGoalDraft(submittedGoal) }
                    }
                )
            }
            .sheet(isPresented: $showEditSheet) {
                EditMessageSheet(
                    editDraft: $editDraft,
                    onSubmit: {
                        if let context = editContext {
                            Task { await submitEdit(context) }
                        }
                    }
                )
            }
            .sheet(item: $editingQueuedPrompt) { prompt in
                EditMessageSheet(editDraft: $queuedPromptDraft, title: "Edit Prompt", submitTitle: "Save",
                                 footer: "Saving moves this prompt to the end of the queue.") {
                    guard editingQueuedPrompt != nil else { return }
                    editingQueuedPrompt = nil
                    let text = queuedPromptDraft
                    Task { await viewModel.replaceQueuedPrompt(prompt, text: text) }
                }
            }
    }

    private func openFind(_ mode: ChatFind.Mode) {
        guard isOnScreen, !AppLock.shared.isLocked else { return }
        chatFind.open(mode)
    }

    private var chatWithFind: some View {
        chatContent
            .environment(\.chatFind, chatFind)
            .focusedSceneValue(\.findInChat, isOnScreen ? chatFind : nil)
            .onChange(of: chatFind.mode, initial: true) {
                guard chatFind.isPresented else { return }
                chatFind.title = displayTitle
                chatFind.assistant = viewModel.hermesBotChat?.botProfile?.name ?? "Hermes"
                if composerIsFocused { composerFocusRevision += 1 }
                composerIsFocused = false
                completionScrollPolicy.readerDidInteract()
                completedResponseRenderID = nil
            }
            .onChange(of: session.sessionId) { chatFind.close() }
            .onChange(of: viewModel.transcriptRevision) { chatFind.refresh() }
            .onChange(of: AppLock.shared.isLocked) { if AppLock.shared.isLocked { chatFind.close() } }
    }

    var body: some View {
        chatWithFind
            .alert(
                "Discard Later Messages?",
                isPresented: $showEditDiscardConfirmation
            ) {
                Button("Cancel", role: .cancel) {
                    editContext = nil
                    editDraft = ""
                }
                Button("Discard & Edit", role: .destructive) {
                    AppHaptics.play(.warning)
                    showEditSheet = true
                }
            } message: {
                Text(editDiscardWarningMessage)
            }
            .alert(
                "Discard Later Messages?",
                isPresented: $showRegenerateDiscardConfirmation
            ) {
                Button("Cancel", role: .cancel) {
                    regenerateContext = nil
                }
                Button("Discard & Regenerate", role: .destructive) {
                    if let context = regenerateContext {
                        AppHaptics.play(.warning)
                        Task { await submitRegenerate(context) }
                    }
                }
            } message: {
                Text(regenerateDiscardWarningMessage)
            }
            .alert(
                "Start New Session?",
                isPresented: $showProfileNewSessionConfirmation
            ) {
                Button("Cancel", role: .cancel) {
                    pendingProfileSelection = nil
                }
                Button("Start New Session") {
                    if let profile = pendingProfileSelection {
                        if isHermesSession {
                            startHermesSession(in: profile, replacing: false)
                        } else {
                            Task { await switchProfile(profile, startNewSession: true) }
                        }
                    }
                }
            } message: {
                Text(profileSwitchWarningMessage)
            }
            .modifier(
                ClearConversationAlertModifier(
                    pending: $pendingClearConfirmation,
                    onConfirm: confirmClearConversation
                )
            )
            .modifier(HermesModelConfirmationModifier(
                controls: viewModel.hermesSettings?.controls,
                isActive: { !viewModel.modelSelector.isPresented }
            ))
            .modifier(HermesPersonalityConfirmationModifier(
                settings: viewModel.hermesSettings, profile: viewModel.selectedProfileTitle,
                onConfirm: confirmHermesPersonality
            ))
            .modifier(HermesRollbackConfirmationModifier(
                pending: viewModel.pendingHermesRollback, onCancel: viewModel.cancelHermesRollback,
                onConfirm: confirmHermesRollback
            ))
            .alert(
                Text(verbatim: viewModel.pendingHermesFolder.map { String(localized: "Move to \($0.lastPathComponentFallback)?") } ?? ""),
                isPresented: Binding(get: { viewModel.pendingHermesFolder != nil },
                                     set: { if !$0 { viewModel.cancelHermesFolderMove() } }),
                presenting: viewModel.pendingHermesFolder
            ) { folder in
                Button("Cancel", role: .cancel) {}
                Button("Move") {
                    Task {
                        if await viewModel.confirmHermesFolderMove(folder) {
                            AppHaptics.play(.selection)
                        }
                    }
                }
            } message: { folder in
                Text(verbatim: String(localized: "Hermes will work in \(folder) from now on. Files aren't moved."))
            }
            .modifier(StopConfirmationModifier(isPresented: $showsStopConfirmation,
                                               discardsQueuedPrompts: viewModel.stopDiscardsQueuedPrompts) {
                Task { await stopStream() }
            })
            .messageAlert("Message Action Failed", message: $viewModel.messageActionErrorMessage)
            .alert("\(viewModel.replyChatOwner) Is Unavailable", isPresented: $viewModel.isReplyChatUnavailable) {
                Button("OK") {}
            } message: {
                Text("The \(viewModel.replyChatOwner) Profile is missing or its server could not be reached.")
            }
    }

    @ViewBuilder
    private var listenPlaybackBar: some View {
        if viewModel.showsListenPlaybackBar {
            ListenPlaybackBar(viewModel: viewModel, commitsSettledScrub: isHermesSession)
                .transition(viewModel.listenPlaybackPhase == .live ? .identity : ChatMotion.disclosureTransition(reduceMotion: reduceMotion))
        }
    }

    private var gitWriteAvailability: GitWriteAvailability {
        GitWriteAvailability(
            isStreaming: viewModel.activeStreamID != nil,
            isViewingCachedData: viewModel.isViewingCachedData,
            hidesSync: !gitAvailabilityViewModel.supportsSync
        )
    }

    private var canChangeGitBranch: Bool {
        !session.isSessionReadOnly && !gitWriteAvailability.writesDisabled
            && !gitAvailabilityViewModel.isRetired && !gitAvailabilityViewModel.isRunningGitAction
    }

    @ViewBuilder
    private func gitSheet(_ sheet: ActiveGitSheet) -> some View {
        switch sheet {
        case .changes:
            GitWorkspaceView(
                git: gitAvailabilityViewModel.git,
                progress: reviewProgress,
                onAddToPrompt: reviewCommentHook,
                onReturnToChat: closeGitPresentation
            )
        case .commit:
            GitCommitView(
                git: gitAvailabilityViewModel.git,
                writesDisabled: gitWriteAvailability.writesDisabled,
                onCommitted: {
                    Task { await gitAvailabilityViewModel.refreshAfterExternalMutation() }
                }
            )
        case .branches:
            GitBranchPickerSheet(
                branches: gitAvailabilityViewModel.branches,
                currentBranch: gitAvailabilityViewModel.currentBranchName,
                isLoading: gitAvailabilityViewModel.isLoadingBranches,
                isSwitching: gitAvailabilityViewModel.isSwitchingBranch,
                allowsCreate: gitAvailabilityViewModel.supportsSync,
                onSelect: closeBranchPicker(checkingOut:),
                onRefresh: { Task { await gitAvailabilityViewModel.loadBranches() } }
            )
            .disabled(!canChangeGitBranch)
            .themedPageBackground()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func closeBranchPicker(checkingOut target: GitCheckoutTarget) {
        pendingBranchCheckout = target
        activeGitSheet = nil
    }

    private func runPendingBranchCheckout() {
        guard let target = pendingBranchCheckout else { return }
        pendingBranchCheckout = nil
        Task { await performGitCheckout(target) }
    }

    @ViewBuilder
    private func turnDiffSheet(_ presentation: TurnDiffPresentation) -> some View {
        switch presentation {
        case .turnFiles(let files, let initial, let scope):
            GitDiffView(
                git: gitAvailabilityViewModel.git,
                files: files,
                initialFile: initial,
                scope: scope,
                progress: reviewProgress,
                onAddToPrompt: reviewCommentHook,
                onReturnToChat: closeGitPresentation
            )
        }
    }

    private var fileMentionHook: ((WorkspaceFileMention) -> Void)? {
        guard viewModel.offersFilePathSearch, !session.isSessionReadOnly,
              !viewModel.isViewingCachedData, viewModel.followUp?.isSending != true, let scope = workspaceFiles?.scope else { return nil }
        let workspace = viewModel.hermesWorkspace
        let key = draftKey
        let followUpID = viewModel.followUp?.id
        return { mention in
            guard draftKey == key, !AppLock.shared.isLocked, workspaceFiles?.scope == scope,
                  viewModel.hermesWorkspace == workspace, viewModel.offersFilePathSearch,
                  !viewModel.isViewingCachedData, !session.isSessionReadOnly,
                  viewModel.followUp?.id == followUpID, viewModel.followUp?.isSending != true else { return }
            viewModel.recordFileChipReference(mention.path)
            if let followUp = viewModel.followUp {
                viewModel.clearSteerFailure()
                viewModel.editFollowUp(followUp.id, text: mention.appending(to: followUp.text))
            } else {
                draftMessage = mention.appending(to: draftMessage)
                persistDraftEdit(draftMessage)
            }
            shouldRestoreComposerFocusAfterPreview = true
            showsChatFiles = false
            openedFileReference = nil
        }
    }

    private var reviewCommentHook: ((String) -> Void)? {
        guard !session.isSessionReadOnly, viewModel.followUp == nil else { return nil }
        return { markdown in
            guard viewModel.followUp == nil else { return }
            draftMessage = ReviewCommentComposer.appending(markdown, to: draftMessage)
            persistDraftEdit(draftMessage)
        }
    }

    private var presentsWorkspaceSheet: Bool {
        activeGitSheet != nil || turnDiffPresentation != nil || openedFileReference != nil || showsChatFiles
    }

    private func closeGitPresentation() {
        activeGitSheet = nil
        turnDiffPresentation = nil
    }

    private var gitActionsMenu: some View {
        GitActionsMenuButton(
            git: gitAvailabilityViewModel,
            availability: { gitWriteAvailability },
            isReadOnly: session.isSessionReadOnly,
            onBranches: { activeGitSheet = .branches },
            onOpenPullRequest: { SafariView.present($0) },
            onCopyPullRequestLink: { UIPasteboard.general.string = $0.absoluteString },
            onChanges: {
                activeGitSheet = .changes
            },
            onStageEdit: {
                activeGitSheet = .commit
            },
            onCommit: {
                Task { await performQuickCommit(push: false) }
            },
            onCommitAndPush: {
                Task { await performQuickCommit(push: true) }
            },
            onFetch: {
                Task { await performGitRemoteAction(.fetch) }
            },
            onPull: {
                gitAlert = .confirmRemote(.pull)
            },
            onPush: {
                guard gitAvailabilityViewModel.canPush else { return }
                gitAlert = .confirmRemote(.push)
            },
            onCreatePullRequest: { gitAlert = .confirmCreatePullRequest(branch: $0) }
        )
    }

    private var showsTurnEndGit: Bool {
        showsGitControls && gitAvailabilityViewModel.hasRepository
            && viewModel.activeStreamID == nil && latestTranscriptMessageRole == "assistant"
    }

    private var inlineCommitContext: ChatInlineCommitContext? {
        guard showsTurnEndGit, gitAvailabilityViewModel.hasCommittableChanges || gitAvailabilityViewModel.isCommitting
        else { return nil }
        return ChatInlineCommitContext(
            runningPhase: gitAvailabilityViewModel.commitPhase,
            isDisabled: gitWriteAvailability.writesDisabled || gitAvailabilityViewModel.isWriteLocked
                || !gitAvailabilityViewModel.canPush
        )
    }

    private var turnChangesRecapSummary: TurnFileChangeSummary? {
        guard showsTurnEndGit,
              let rows = gitAvailabilityViewModel.turnChangeRows(since: viewModel.hermesTurnBase) else { return nil }
        let git = gitAvailabilityViewModel.git
        let summary = TurnFileChangeAggregator.summarize(
            toolCalls: viewModel.latestTurnToolCalls,
            files: rows.files,
            scope: git?.isHermes == true ? rows.scope : nil,
            rowPath: { path in git.map { $0.rowPath(forToolPath: path) } ?? path }
        )
        return summary.hasChanges ? summary : nil
    }

    private var turnReviewKey: TurnReviewKey {
        TurnReviewKey(git: gitAvailabilityViewModel, base: viewModel.activeStreamID == nil ? viewModel.hermesTurnBase : nil)
    }

    private func presentTurnDiff(for summary: TurnFileChangeSummary?) {
        guard let presentation = TurnDiffPresentation(summary) else { return }
        turnDiffPresentation = presentation
    }

    @MainActor
    private func performQuickCommit(push: Bool) async {
        let git = gitAvailabilityViewModel
        guard !git.isCommitting, !git.isWriteLocked, !push || git.canPush else { return }

        let toastID = toastState.show(.gitProgress(GitCommitPhase.generatingMessage.progressTitle,
                                                   systemImage: GitCommitPhase.generatingMessage.systemImage,
                                                   branch: git.currentBranchName))

        let outcome = await git.quickCommit(push: push) { phase in
            toastState.update(toastID, to: .gitProgress(phase.progressTitle, systemImage: phase.systemImage,
                                                        branch: git.currentBranchName))
        }

        switch outcome {
        case .success(let result):
            var detailLines: [String] = []
            if let sha = result.shortSHA { detailLines.append(String(localized: "Commit \(sha)")) }
            if result.truncatedMessage { detailLines.append(String(localized: "Diff was large; message may be partial.")) }
            if let pushError = result.pushFailureMessage {
                detailLines.append(String(localized: "Push failed: \(pushError)"))
            }
            toastState.update(toastID, to: .gitResult(
                result.pushFailureMessage != nil
                    ? String(localized: "Committed — push failed")
                    : (result.didPush ? String(localized: "Commit & push complete") : String(localized: "Commit complete")),
                succeeded: result.pushFailureMessage == nil,
                branch: result.branch,
                detailLines: detailLines
            ))
            AppHaptics.play(result.pushFailureMessage == nil ? .success : .warning)
        case .nothingToCommit:
            toastState.dismiss(toastID)
            AppHaptics.play(.warning)
            gitAlert = .error(String(localized: "There are no changes to commit."))
        case .tooManyChanges:
            toastState.dismiss(toastID)
            AppHaptics.play(.warning)
            gitAlert = .error(git.actionErrorMessage
                ?? String(localized: "Too many changes to quick-commit. Commit in smaller batches, or use git directly."))
        case .failure:
            toastState.dismiss(toastID)
            AppHaptics.play(.warning)
            if let message = git.actionErrorMessage {
                gitAlert = .error(message)
            }
        case .retired:
            toastState.dismiss(toastID)
        }
    }

    @MainActor
    private func performGitCheckout(_ target: GitCheckoutTarget, stashingChanges: Bool = false) async {
        guard canChangeGitBranch, !Task.isCancelled else { return }
        let git = gitAvailabilityViewModel
        let outcome = await git.checkout(target, stashingChanges: stashingChanges)
        if outcome == .retired || git.isRetired {
            return
        } else if outcome == .requiresStash {
            gitAlert = .dirtyCheckout(target)
        } else if let message = git.actionErrorMessage {
            gitAlert = .error(message)
        }
    }

    @MainActor
    private func performGitRemoteAction(_ action: GitRemoteAction, expectedBranch: String? = nil) async {
        let git = gitAvailabilityViewModel
        let toastID = toastState.show(.gitProgress(action.progressTitle, systemImage: action.systemImage,
                                                   branch: expectedBranch ?? git.currentBranchName))

        let succeeded = await git.performRemoteAction(action, expectedBranch: expectedBranch)
        guard !git.isRetired else {
            toastState.dismiss(toastID)
            return
        }
        if succeeded {
            toastState.update(toastID, to: .gitResult(
                action.successTitle,
                succeeded: true,
                branch: git.currentBranchName,
                detailLines: [git.lastActionMessage]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            ))
            AppHaptics.play(.success)
        } else {
            toastState.dismiss(toastID)
            AppHaptics.play(.warning)
            if let message = git.actionErrorMessage {
                gitAlert = .error(message)
            }
        }
    }

    private var pushConfirmationMessage: String? {
        guard gitAvailabilityViewModel.git?.isHermes == true else {
            return nil
        }
        let branch = gitAvailabilityViewModel.currentBranchName
        return String(localized: "Push \(branch) to its upstream remote, or to origin as a new upstream branch if it has none?")
    }

    private func gitAlertPresentation(_ alert: GitChatAlert) -> Alert {
        switch alert {
        case .confirmRemote(let action):
            let message: String? = action == .pull
                ? String(localized: "Pull uses fast-forward only and will not create a merge commit.")
                : pushConfirmationMessage
            return Alert(
                title: Text(action == .pull ? "Pull Remote Changes?" : "Push Local Commits?"),
                message: message.map(Text.init),
                primaryButton: .default(Text(action == .pull ? "Pull" : "Push")) {
                    Task { await performGitRemoteAction(action) }
                },
                secondaryButton: .cancel()
            )
        case .confirmCreatePullRequest(let branch):
            return Alert(
                title: Text("Create Pull Request?"),
                message: Text("This pushes \(branch) to its remote and opens a pull request on GitHub, titled from its commits."),
                primaryButton: .default(Text("Create")) {
                    Task { await performGitRemoteAction(.createPullRequest, expectedBranch: branch) }
                },
                secondaryButton: .cancel()
            )
        case .dirtyCheckout(let target):
            return Alert(
                title: Text("Uncommitted Changes"),
                message: Text("This workspace has uncommitted changes. Save them temporarily, switch branches, then restore any saved changes for the destination branch."),
                primaryButton: .default(Text("Stash & Switch")) {
                    Task { await performGitCheckout(target, stashingChanges: true) }
                },
                secondaryButton: .cancel()
            )
        case .error(let message):
            return Alert(
                title: Text("Git Action Failed"),
                message: Text(message),
                dismissButton: .default(Text("OK")) {
                    gitAvailabilityViewModel.clearActionError()
                }
            )
        }
    }

    private var composerOffersStop: Bool {
        guard requestInsetID != nil, !session.isSessionReadOnly, !composerHidesStop else { return false }
        return viewModel.activeStreamID != nil && viewModel.followUp == nil && draftQuotes.isEmpty
            && draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!isHermesSession || viewModel.pendingAttachments.isEmpty)
    }

    private func clarificationInset(maximumExpandedHeight: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            if let requests = viewModel.hermesRequests {
                btwInset(maximumExpandedHeight: maximumExpandedHeight)
                if case .approval(let approval)? = hermesInsetRequest {
                    hermesApprovalInset(approval, requests: requests, maximumExpandedHeight: maximumExpandedHeight)
                } else if let request = hermesInsetRequest {
                    hermesRequestInset(request, requests: requests, maximumExpandedHeight: maximumExpandedHeight)
                }
            } else if let clarificationPrompt = viewModel.clarificationPrompt {
                ClarificationRequestInset(
                    prompt: clarificationPrompt,
                    maximumExpandedHeight: maximumExpandedHeight,
                    isResponding: viewModel.isRespondingToClarification,
                    isStopping: viewModel.isCancellingStream,
                    errorMessage: viewModel.clarificationErrorMessage,
                    onSubmit: { response in
                        Task {
                            let didRespond = await viewModel.respondToClarification(response)
                            if didRespond {
                                AppHaptics.play(.selection)
                            }
                        }
                    },
                    onStop: {
                        Task { await cancelStream() }
                    },
                    isComposerFocused: composerIsFocused,
                    onDismissKeyboard: dismissKeyboard,
                    onFootprintChange: { height in
                        clarificationBarHeight = height
                    }
                )
                .id(clarificationPrompt.id)
                .padding(.horizontal, 16)
                .padding(.bottom, composerHeight + 8)
                .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
            } else if let approvalPrompt = viewModel.approvalPrompt {
                webuiApprovalInset(approvalPrompt, maximumExpandedHeight: maximumExpandedHeight)
            }
        }
        .zIndex(9)
        .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: requestInsetID)
        .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: viewModel.hermesSideTasks?.btw?.id)
    }

    @ViewBuilder
    private func btwInset(maximumExpandedHeight: CGFloat) -> some View {
        if let sideTasks = viewModel.hermesSideTasks, let btw = sideTasks.btw {
            Group {
                if hermesInsetRequest == nil {
                    HermesBtwCard(
                        btw: btw,
                        maximumExpandedHeight: maximumExpandedHeight,
                        onExpand: { showsBtwFullScreen = true },
                        onClose: sideTasks.closeBtw
                    )
                } else {
                    HermesBtwBar(btw: btw, onExpand: { showsBtwFullScreen = true }, onClose: sideTasks.closeBtw)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                btwInsetHeight = height
            }
            .id(btw.id)
            .padding(.horizontal, 16)
            .padding(.bottom, composerHeight + 8 + (hermesInsetRequest == nil ? 0 : clarificationBarHeight + 8))
            .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder
    private var btwFullScreen: some View {
        if let sideTasks = viewModel.hermesSideTasks, let btw = sideTasks.btw {
            HermesBtwFullScreen(
                btw: btw,
                sessionTitle: displayTitle,
                runStatus: btwRunStatus,
                onCollapse: { showsBtwFullScreen = false },
                onClose: {
                    showsBtwFullScreen = false
                    sideTasks.closeBtw()
                }
            )
        }
    }

    private var btwRunStatus: ChatActiveRunStatusKind? {
        ChatActiveRunStatusPolicy.presentation(
            isStartingChat: viewModel.isStartingChat,
            hasActiveStream: viewModel.activeStreamID != nil,
            activeStreamRecoveryState: viewModel.activeStreamRecoveryState,
            isCancellingStream: viewModel.isCancellingStream,
            isScrolledNearBottom: false,
            activeRunStartedAt: nil,
            isWaitingForUser: viewModel.isWaitingForUser
        )?.kind
    }

    private func hermesRequestInset(
        _ request: BotPendingRequest,
        requests: HermesChatRequests,
        maximumExpandedHeight: CGFloat
    ) -> some View {
        requestInset(id: request.requestID, summary: request.barSummary, maximumExpandedHeight: maximumExpandedHeight) {
            BotPendingRequestCard(
                request: request,
                identity: viewModel.hermesRequestIdentity ?? "",
                isEnabled: requests.mayAnswer,
                canStop: !viewModel.isCancellingStream,
                isAnswering: requests.answeringRequestID != nil,
                resolution: requests.onScreenResolution,
                onAnswer: { answers in
                    guard let action = requests.prepareAnswer() else { return }
                    Task {
                        if await requests.answerQuestion(action, answers) {
                            AppHaptics.play(.selection)
                        }
                    }
                },
                onSkip: {
                    guard let action = requests.prepareAnswer() else { return }
                    Task { await requests.skipQuestion(action) }
                },
                onCredential: { value in
                    guard let action = requests.prepareAnswer() else { return }
                    Task { await requests.answerCredential(action, value: value) }
                },
                onStop: {
                    Task { await cancelStream() }
                },
                onConnection: { answer in
                    guard let action = requests.prepareAnswer() else { return }
                    Task { await requests.respondToConnection(action, answer) }
                },
                questionDraft: requests.questionDraft,
                compact: maximumExpandedHeight < 240,
                deadline: requests.deadline(for: request.requestID)
            )
        }
    }

    private func requestInset(
        id: String,
        summary: String,
        kind: ClarificationRequestBar.Kind = .input,
        maximumExpandedHeight: CGFloat,
        @ViewBuilder card: () -> some View,
        @ViewBuilder footer: () -> some View = { EmptyView() }
    ) -> some View {
        PendingRequestInset(
            summary: summary,
            kind: kind,
            maximumExpandedHeight: maximumExpandedHeight,
            isStopping: viewModel.isCancellingStream,
            onStop: {
                Task { await cancelStream() }
            },
            isComposerFocused: composerIsFocused,
            onDismissKeyboard: dismissKeyboard,
            onFootprintChange: { height in
                clarificationBarHeight = height
            },
            card: card,
            footer: footer
        )
        .id(id)
        .padding(.horizontal, 16)
        .padding(.bottom, composerHeight + 8)
        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
    }

    private var hermesInsetRequest: BotPendingRequest? {
        viewModel.hermesRequests?.onScreen
    }

    private var requestInsetID: String? {
        hermesInsetRequest?.requestID ?? viewModel.clarificationPrompt?.id ?? viewModel.approvalPrompt?.id
    }

    @ViewBuilder
    private var composerAccessoryStack: some View {
        if composerAccessoryVisibleItemCount > 0 {
            VStack(spacing: composerAccessoryVerticalSpacing) {
                if let hostNotices = viewModel.hermesHostNotices, let notice = hostNotices.shown {
                    HostNoticeRow(notice: notice, waitingCount: hostNotices.waitingCount) {
                        hostNotices.dismiss(notice)
                    }
                    .id(notice.id)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        hostNoticeHeight = height
                    }
                    .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }

                if !composerLocalNotices.isEmpty {
                    PinnedLocalNoticeStack(notices: composerLocalNotices)
                        .allowsHitTesting(false)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            pinnedNoticeStackHeight = height
                        }
                        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }

                if let pinnedPlan {
                    HermesPlanStrip(plan: pinnedPlan) { height in
                        planStripHeight = height
                    }
                    .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }

                if let teammateWaits, let botChat = viewModel.hermesBotChat {
                    HermesTeammateStrip(waits: teammateWaits, avatars: botChat.settings.avatars) { height in
                        teammateStripHeight = height
                    }
                    .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }

                if viewModel.hermesNeedsSignIn {
                    BotComposerPillView(pill: .updateSignIn, onUpdateSignIn: { updateHermesSignIn() })
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            updateSignInPillHeight = height
                        }
                        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }

                if showsShortcutNotice {
                    shortcutNotice
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            shortcutNoticeHeight = height
                        }
                        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal)
            .frame(maxWidth: composerMaximumWidth)
            .padding(.bottom, composerHeight + 8 + clarificationFootprintHeight)
            .zIndex(8)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: composerAccessoryVisibleItemCount)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: composerLocalNotices)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsHostNotice)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: pinnedPlan == nil)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: teammateWaits == nil)
            .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsShortcutNotice)
        }
    }

    private var showsShortcutNotice: Bool { showsShortcutProvenance || waitingShortcut != nil }

    private var showsHostNotice: Bool { viewModel.hermesHostNotices?.shown != nil }

    private var shownTextOrigin: ImportedTextOrigin? {
        guard viewModel.followUp == nil else { return nil }
        if let removed = textBeforeHiddenRemoval { return removed.origin }
        guard let textOrigin, !draftMessage.isEmpty else { return nil }
        return textOrigin
    }

    private var showsShortcutProvenance: Bool { shownTextOrigin != nil }

    private var shortcutNotice: some View {
        ShortcutTextNotice(
            origin: shownTextOrigin,
            hasHiddenCharacters: HiddenPromptCharacters.contains(in: draftMessage),
            canUndoRemoval: textBeforeHiddenRemoval != nil,
            removeHiddenCharacters: {
                guard let origin = shownTextOrigin else { return }
                let before = draftMessage
                persistDraftEdit(HiddenPromptCharacters.removing(from: before))
                draftMessage = HiddenPromptCharacters.removing(from: before)
                textBeforeHiddenRemoval = (before, origin)
            },
            undoRemoval: {
                guard viewModel.followUp == nil, let before = textBeforeHiddenRemoval else { return }
                persistDraftEdit(before.text)
                draftMessage = before.text
                textOrigin = before.origin
                draftStore.setTextOrigin(before.origin, for: draftKey)
            },
            waiting: waitingShortcut,
            dismiss: { if shownTextOrigin != nil { dismissShortcutNotice() } }
        )
    }

    private func dismissShortcutNotice() {
        textOrigin = nil
        textBeforeHiddenRemoval = nil
        draftStore.setTextOrigin(nil, for: draftKey)
    }

    @ViewBuilder private var botProfileEditor: some View {
        if let botChat = viewModel.hermesBotChat, let profile = botChat.botProfile {
            let connection = botChat.engine.connection
            BotProfileEditorView(server: botChat.engine.server, connection: connection, profile: profile,
                                 avatar: botChat.settings.avatars[profile.id])
                .id(connection.id.uuidString + profile.id)
        }
    }

    private var delegatedWork: HermesDelegatedWork? {
        viewModel.isViewingCachedData ? nil : viewModel.hermesActivity?.delegatedWork
    }

    private var workerCheckoutCount: Int {
        guard !viewModel.isViewingCachedData, let activity = viewModel.hermesActivity,
              activity.delegatedWork.activeCount == 0 else { return 0 }
        return activity.checkouts.checkouts.count
    }

    private var visibleProcesses: HermesBackgroundProcesses? {
        guard !viewModel.isViewingCachedData, let processes = viewModel.hermesActivity?.processes,
              processes.showsButton else { return nil }
        return processes
    }

    private var showsBotChatSettingsButton: Bool { viewModel.hermesBotChat != nil }

    private var showsFilesLink: Bool {
        guard showsFilesButton else { return false }
        guard isHermesSession else { return true }
        return !viewModel.showsOfflineCache && (viewModel.hermesWorkspace != nil || hermesRowWorkspace != nil)
    }

    private var showsGitMenu: Bool { showsGitControls && gitAvailabilityViewModel.hasRepository }

    private var showsTrailingActions: Bool {
        showsBotChatSettingsButton || viewModel.showsGoalControls || showsFilesLink
            || screenShortcut != nil
    }

    private var botChatSettingsButton: some View {
        Button { showsChatSettings = true } label: {
            Label("Chat settings", systemImage: "slider.horizontal.3")
        }
        .accessibilityLabel("Chat settings")
    }

    @ContentBuilder private var filesLink: some View {
        if isHermesSession {
            Button("Files", systemImage: "folder") {
                completedResponseRenderID = nil
                outputNavigation.selection = nil
                showsChatFiles = true
            }
            .disabled(viewModel.isViewingCachedData || viewModel.hermesWorkspace == nil)
        } else {
            NavigationLink {
                FileBrowserView(files: workspaceFiles, onAddToPrompt: reviewCommentHook)
            } label: {
                Label("Files", systemImage: "folder")
            }
            .disabled(viewModel.isViewingCachedData)
            .accessibilityLabel("Files")
        }
    }

    @ContentBuilder private var chatFiles: some View {
        if let files = viewModel.hermesWorkspaceFiles,
           let namespace = viewModel.hermesAttachmentCacheNamespace {
            NavigationStack {
                FileBrowserView(
                    files: files.context.supportsFileBrowser ? files : nil,
                    search: viewModel.workspaceFileSearch,
                    chatOutputs: ChatOutputsView(chat: viewModel, files: files, namespace: namespace,
                                                 navigation: outputNavigation,
                                                 loadEarlier: loadEarlierChatOutputs,
                                                 showInChat: showChatOutput,
                                                 onMention: chatOutputMentionHook),
                    onAddToPrompt: reviewCommentHook,
                    onMentionFile: fileMentionHook,
                    onReturnToChat: { showsChatFiles = false }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { showsChatFiles = false }
                    }
                }
            }
            .id(files.context)
            .preferredColorScheme(colorScheme)
            .adaptivePagePresentation()
            .onChange(of: viewModel.isViewingCachedData) {
                if viewModel.isViewingCachedData { showsChatFiles = false }
            }
        }
    }

    private var chatOutputMentionHook: ((WorkspaceFileMention) -> Void)? {
        fileMentionHook.map { insert in
            { mention in
                guard showsChatFiles else { return }
                insert(mention)
            }
        }
    }

    private func loadEarlierChatOutputs() async -> Bool {
        guard viewModel.hasOlderMessages, !viewModel.isLoadingOlderMessages else { return false }
        guard !viewModel.followLatch.isFollowing, let transcript = continuity.reader.visible else {
            return await viewModel.loadOlderMessages()
        }
        var place = transcript.readingPlace
        if place == .top, let first = displayedTranscriptMessages.first {
            place = .row(.init(id: first.renderID, fractionWithinRow: 0))
        }
        return await transcript.loadOlderMessagesPreservingPosition {
            await viewModel.loadOlderMessages()
        } fallback: {
            guard showsChatFiles, !viewModel.followLatch.isFollowing, continuity.reader.visible === transcript,
                  let place else { return }
            transcript.restore(place)
        }
    }

    private func loadRestOfNewestPage() async {
        var transcript: ChatScrollPositionController?
        let loaded = await viewModel.loadRestOfNewestPage {
            transcript = continuity.reader.visible
            try await transcript?.captureAtRest()
        }
        if loaded, !shouldFollowLatestMessage {
            transcript?.restoreAfterPrepend()
        } else {
            transcript?.cancelPreservation()
        }
    }

    private func showChatOutput(_ item: ChatOutputs.Item) {
        guard showsChatFiles else { return }
        if let pageID = item.pageID {
            guard outputNavigation.page?.id == pageID else { return }
            shouldRestoreComposerFocusAfterPreview = false
            showsChatFiles = false
            outputNavigation.selection = item
            return
        }
        let structure = transcriptStructure
        guard let target = item.destination(
            in: displayedTranscriptMessages, showsCards: thinkingAndToolCards.showsCards, headings: structure.turnHeadings,
            terminalReplies: structure.terminalReplyRenderIDs, folds: structure.folds,
            expanded: viewModel.expandedTurnKeys, bottom: bottomAnchorID
        ) else { return }
        if let turn = target.expand { viewModel.expandedTurnKeys.insert(turn) }
        if let row = target.row { continuity.reader.window.reveal(row) }
        shouldRestoreComposerFocusAfterPreview = false
        showsChatFiles = false
        continuity.reader.visible?.cancelPreservation()
        handleFollowEvent(.userScrollBegin)
        completedResponseRenderID = target.renderID
    }

    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private var chatActionRailItems: some ToolbarContent {
        if showsBotChatSettingsButton {
            ToolbarItem(placement: .topBarTrailing) { botChatSettingsButton }
        }
        if viewModel.showsGoalControls {
            ToolbarItem(placement: .topBarTrailing) { goalControlMenu }
                .axisBehavior(.verticalPreferred)
        }
        if showsFilesLink {
            ToolbarItem(placement: .topBarTrailing) { filesLink }
        }
        if showsGitMenu {
            ToolbarItem(placement: .topBarTrailing) { gitActionsMenu }
                .axisBehavior(.verticalPreferred)
        }
        if let screenShortcut {
            ToolbarItem(placement: .topBarTrailing) { screenButton(screenShortcut) }
        }
        if let work = delegatedWork, work.activeCount > 0 {
            ToolbarItem(placement: .topBarTrailing) {
                workerButton(work.activeCount)
            }
            .axisBehavior(.verticalPreferred)
        }
        if let visibleProcesses {
            ToolbarItem(placement: .topBarTrailing) {
                processButton(visibleProcesses)
            }
            .axisBehavior(.verticalPreferred)
        }
    }

    private var usesWorkOverflow: Bool {
        guard horizontalSizeClass == .compact else { return false }
        let workers = (delegatedWork?.activeCount ?? 0) > 0
        let processes = visibleProcesses != nil
        guard workers || processes else { return false }
        let actions = [showsBotChatSettingsButton, viewModel.showsGoalControls, showsFilesLink, showsGitMenu,
                       screenShortcut != nil, workers, processes]
        return actions.count(where: { $0 }) > (dynamicTypeSize.isAccessibilitySize ? 2 : 3)
    }

    private var workOverflow: some View {
        Menu("More", systemImage: "ellipsis") {
            if showsBotChatSettingsButton { botChatSettingsButton }
            if viewModel.showsGoalControls { goalControlMenu }
            if let screenShortcut { screenButton(screenShortcut) }
            if let work = delegatedWork, work.activeCount > 0 {
                Button(workerCountLabel(work.activeCount), systemImage: "person.2", action: openDelegatedWork)
            }
            if let processes = visibleProcesses {
                if let count = processes.runningCount {
                    Button("Processes, \(count) running", systemImage: "terminal") { showsProcesses = true }
                } else {
                    Button("Processes", systemImage: "terminal") { showsProcesses = true }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var delegatedWorkToolbarItem: some ToolbarContent {
        if (delegatedWork?.activeCount ?? 0) > 0 || visibleProcesses != nil {
            if #available(iOS 26, *), showsTrailingActions { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
            ToolbarItem(placement: .topBarTrailing) {
                ChatToolbarActionCluster {
                    if let work = delegatedWork, work.activeCount > 0 { workerButton(work.activeCount) }
                    if let visibleProcesses { processButton(visibleProcesses) }
                }
            }
        }
    }

    private func workerCountLabel(_ count: Int) -> String {
        let title = String(localized: "Active workers")
        return String(localized: "\(title), \(count.formatted())")
    }

    private func workerButton(_ count: Int) -> some View {
        HermesWorkCountButton(symbol: "person.2", count: count, action: openDelegatedWork)
            .accessibilityLabel(workerCountLabel(count))
            .accessibilityHint(Text("Shows worker status, recent output, and interrupt controls."))
    }

    @ViewBuilder
    private func processButton(_ model: HermesBackgroundProcesses) -> some View {
        if let count = model.runningCount {
            HermesWorkCountButton(symbol: "terminal", count: count) { showsProcesses = true }
                .accessibilityLabel("Processes, \(count) running")
        } else {
            Button("Processes", systemImage: "terminal") { showsProcesses = true }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityHint(Text("Couldn’t refresh processes."))
        }
    }

    private func openDelegatedWork() {
        guard let work = delegatedWork, let checkouts = viewModel.hermesActivity?.checkouts else { return }
        showsDelegatedWork = true
        Task { await work.refresh() }
        Task { await checkouts.refresh() }
    }

    private var teammateWaits: HermesTeammateWaits? {
        guard !viewModel.isViewingCachedData, let waits = viewModel.hermesBotChat?.teammateWaits, !waits.isEmpty else { return nil }
        return waits
    }

    private var pinnedPlan: HermesPlan? {
        viewModel.isViewingCachedData ? nil : viewModel.hermesActivity?.pinnedPlan
    }

    private var settledPlanAfterRenderID: String? {
        viewModel.hermesActivity?.settledPlan?.afterRenderID(in: displayedTranscriptMessages)
    }

    private var hermesTurnOutcome: HermesTurnOutcomeRow? {
        guard let activity = viewModel.hermesActivity, activity.failure != nil || activity.notice?.warning != nil else { return nil }
        return HermesTurnOutcomeRow(
            failure: activity.failure, notice: activity.notice,
            offersRetry: activity.retryTarget != nil, mayRetry: viewModel.mayRetryHermesTurn,
            onRetry: {
                Task {
                    await viewModel.retryHermesFailedTurn()
                    if let unsent = viewModel.takeUnsentHermesEdit() { restoreUnsentEdit(unsent) }
                }
            }
        )
    }

    private var screenShortcut: BotScreenOpener? {
        viewModel.errorUnserved == nil ? openBotScreen : nil
    }

    private func screenButton(_ open: BotScreenOpener) -> some View {
        Button { open(takingOver: false) } label: {
            Label("Screen", systemImage: "display")
        }
        .accessibilityLabel("Screen")
    }

    private var botScreenCard: BotScreenCard? {
        guard let openBotScreen, !viewModel.isViewingCachedData, let use = viewModel.hermesScreenUse else { return nil }
        return BotScreenCard(use: use, open: { openBotScreen(takingOver: false) }, takeOver: { openBotScreen(takingOver: true) })
    }

    @ViewBuilder
    private func serveEveryProfileSheet(_ profile: String) -> some View {
        if let connection = try? BotConnectionStore().load(server: server) {
            NavigationStack {
                ServeEveryProfileView(connection: connection, server: server, profile: profile) {
                    servingProfile = nil
                    Task { await loadMessages() }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { servingProfile = nil } }
                }
            }
        }
    }

    private var showsLoadFailureInFind: Bool {
        chatFind.transcriptFailed && !chatFind.isReading && sidebarFind !== chatFind
    }

    private var transcriptLoadFailure: ChatTranscriptLoadFailure? {
        guard !viewModel.isLoading, let message = viewModel.errorMessage else { return nil }
        return ChatTranscriptLoadFailure(
            message: message,
            hostReason: viewModel.errorUnserved?.hostReason,
            retry: viewModel.errorMayRetry ? { await loadMessages() } : nil,
            onServeEveryProfile: viewModel.errorUnserved == nil ? nil : { servingProfile = viewModel.errorUnserved?.profile }
        )
    }

    private func transcript(history: HermesPromptPageContext? = nil) -> some View {
        let page = history?.page
        let live = page == nil ? viewModel : nil
        let structure = history?.structure ?? transcriptStructure
        let isScrolledNearBottom = live != nil && self.isScrolledNearBottom
        return ChatTranscriptView(
            isLoading: live?.isLoading == true,
            loadFailure: live == nil || showsLoadFailureInFind ? nil : transcriptLoadFailure,
            messages: page?.messages ?? viewModel.messages,
            displayedTranscriptMessages: page?.rows ?? displayedTranscriptMessages,
            compressionReferenceCard: page?.compression ?? live?.compressionReferenceCard,
            reasoningGroupsByAnchorID: page?.reasoning ?? viewModel.reasoningGroupsByAnchorID,
            completedToolCallGroupsForAnchor: { anchorMessageID in
                if let page { return page.tools[anchorMessageID] ?? [] }
                return viewModel.completedToolCallGroupsForAnchor(anchorMessageID)
            },
            liveActivitySegments: live?.liveActivitySegments ?? [],
            activitiesByAnchorID: live?.activitiesByAnchorID ?? [:],
            liveReasoningText: live?.liveReasoningText ?? "",
            reasoningAnchorMessageID: live?.reasoningAnchorMessageID,
            liveToolCalls: live?.liveToolCalls ?? [],
            isReplayingLiveToolCalls: live?.isActiveStreamReplayConnection == true,
            toolCallAnchorMessageID: live?.toolCallAnchorMessageID,
            streamingAssistantMessageID: live?.streamingAssistantMessageID,
            liveTokensPerSecond: live?.liveTokensPerSecond,
            activeStreamRecoveryState: live?.activeStreamRecoveryState ?? .idle,
            clarificationPromptID: live == nil ? nil : requestInsetID,
            runStatus: live == nil ? nil : activeRunStatusPresentation,
            showsThinkingAndToolCards: thinkingAndToolCards.showsCards,
            workingRowStartedAt: live == nil ? nil : workingRowStartedAt,
            activityProgress: live == nil ? nil : activityProgress,
            isCompacting: live?.isCompacting == true,
            requestWithdrawal: live?.requestWithdrawal,
            followUpOffers: live == nil ? nil : followUpOffers,
            showsScrollToBottomButton: live != nil && showsScrollToBottomButton,
            shouldFollowLatestMessage: live != nil && shouldFollowLatestMessage,
            isDisclosureSettling: isDisclosureSettling,
            isScrolledNearBottom: isScrolledNearBottom,
            activeStreamID: live?.activeStreamID,
            streamingScrollTrigger: { live?.streamingScrollTrigger ?? 0 },
            transcriptRelayoutScrollToken: live?.transcriptRelayoutScrollToken ?? 0,
            completedResponseRenderID: live == nil ? nil : completedResponseRenderID,
            bottomAnchorID: bottomAnchorID,
            transcriptSpacing: transcriptSpacing,
            transcriptBottomInsetHeight: transcriptBottomInsetHeight,
            scrollToBottomButtonBottomPadding: scrollToBottomButtonBottomPadding,
            localAttachmentPreviews: live?.localAttachmentPreviews ?? [:],
            listeningMessageID: viewModel.listeningMessageID,
            isViewingCachedData: live?.isViewingCachedData == true,
            hasOlderMessages: live?.hasOlderMessages == true,
            isLoadingOlderMessages: live?.isLoadingOlderMessages == true,
            isRegeneratingMessage: live?.isRegeneratingMessage == true,
            isEditingMessage: live?.isEditingMessage == true,
            isForkingMessage: live?.isForkingMessage == true,
            loadAttachmentImage: { path in
                await viewModel.attachmentImageData(path: path)
            },
            attachmentAudio: AttachmentAudioSource(
                load: { path in await viewModel.attachmentRawData(path: path) },
                isHost: isHermesSession,
                loadKey: viewModel.attachmentLoadKey
            ),
            loadTranscriptMediaImage: { [expectedNamespace = viewModel.hermesAttachmentCacheNamespace] reference in
                try await viewModel.transcriptMediaThumbnail(
                    for: reference,
                    expectedHermesNamespace: expectedNamespace
                )
            },
            loadTranscriptMediaData: { reference in
                await viewModel.transcriptMediaData(for: reference)
            },
            transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
            actionContext: { message, visibleIndex in
                if let live { return live.actionContext(for: message, visibleIndex: visibleIndex) }
                guard !message.isSteerMessage else { return nil }
                return MessageActionContext(message: message, visibleIndex: visibleIndex, messagesOffset: nil,
                                            offersHistoryActions: false, offersFork: false, replyID: message.replyID)
            },
            shouldRenderMessageRow: ChatViewModel.hasTranscriptMessageRowContent,
            onLoadMessages: {
                await loadMessages()
            },
            onLoadOlderMessages: {
                await loadOlderMessages()
            },
            onUpdateScrollMetrics: { if live != nil { updateScrollMetrics($0) } },
            onFollowEvent: { if live != nil { handleFollowEvent($0) } },
            onDisclosureToggle: { if live != nil { handleDisclosureToggle() } },
            turnFolds: structure.folds,
            terminalReplyRenderIDs: structure.terminalReplyRenderIDs,
            expandedTurnKeys: history?.expanded ?? viewModel.expandedTurnKeys,
            onToggleTurnFold: history?.toggle ?? toggleTurnFold,
            onDismissKeyboard: dismissKeyboard,
            onScrollToBottom: scrollToBottom,
            onScrollToLatestContent: { scrollToLatestContent($0) },
            onPreviewAttachment: presentSentAttachmentPreview,
            onPreviewTranscriptMedia: presentTranscriptMediaPreview,
            onAskHermex: addSelectedPassageToDraft,
            onToggleListening: { context in
                viewModel.toggleListening(to: context)
            },
            onRegenerate: beginRegenerateResponse,
            onEdit: beginEditMessage,
            onFork: { context in
                forkFromMessage(context)
            },
            onCopy: copyTranscriptMessage,
            newChatItem: newChatItem,
            inlineCommitContext: live == nil ? nil : inlineCommitContext,
            onInlineCommit: {
                Task { await performQuickCommit(push: true) }
            },
            turnChangesSummary: live == nil ? nil : turnChangesRecapSummary,
            onOpenTurnDiff: {
                presentTurnDiff(for: turnChangesRecapSummary)
            },
            onOpenTurnFileDiff: { file in
                turnDiffPresentation = TurnDiffPresentation(turnChangesRecapSummary, initial: file)
            },
            forkOrigin: live == nil ? nil : shownForkOrigin,
            onOpenForkParent: openForkParent,
            settledPlan: live?.hermesActivity?.settledPlan?.plan,
            settledPlanAfterRenderID: live == nil ? nil : settledPlanAfterRenderID,
            turnOutcome: live == nil ? nil : hermesTurnOutcome,
            screenCard: live == nil ? nil : botScreenCard,
            queuedPrompts: live?.queuedPromptMessages ?? [],
            lostTurn: live?.lostTurn,
            onDiscardLostTurn: { Task { await viewModel.discardLostTurn() } },
            queuePause: live?.queuePause,
            onResumeQueue: { Task { await viewModel.resumeQueue() } },
            isCronRun: isCronRun,
            onCopyQueuedPrompt: { text in
                UIPasteboard.general.string = text
                AppHaptics.play(.light)
            },
            queuedPromptActions: live?.queuedPromptActions ?? [:],
            onQueuedPromptAction: handleQueuedPromptAction,
            waitingSend: live?.waitingSendMessage,
            onCancelWaitingSend: viewModel.cancelWaitingSend,
            reader: page?.reader ?? continuity.reader,
            promptJump: live?.promptJump,
            promptPage: history,
            delegatedWork: live == nil ? nil : delegatedWork,
            onOpenDelegatedWork: openDelegatedWork,
            workerCheckoutCount: live == nil ? 0 : workerCheckoutCount,
            turnHeadings: structure.turnHeadings,
            outputNavigation: outputNavigation,
            agentName: agentName
        )
    }

    private var messageContent: some View {
        VStack(spacing: 0) {
            if let jump = viewModel.promptJump, let page = jump.page {
                HermesPromptPageView(
                    jump: jump, page: page, showsCards: thinkingAndToolCards.showsCards, foldsTurns: foldsSettledTurns
                ) { history in
                    transcript(history: history)
                }
                .id(page.id)
            } else {
                transcript()
            }
        }
        .onChange(of: completedResponseRenderID) { _, destination in
            guard destination != nil, let jump = viewModel.promptJump, jump.page != nil else { return }
            jump.backToLatest()
            viewModel.followLatch = .init(isFollowing: false)
        }
        .onChange(of: viewModel.promptJump?.page?.id) { oldID, pageID in
            cancelSessionOpening()
            if let oldID, chatFind.target?.pageID == oldID, chatFind.pendingSelection == nil { chatFind.close() }
            followScrollGeneration += 1
            if pageID != nil { completedResponseRenderID = nil }
            hydratedCompletionStreamID = nil
            completionScrollPolicy.readerDidInteract()
        }
        .onChange(of: viewModel.latestRunOutcome) {
            handleLatestRunOutcomeChange(viewModel.latestRunOutcome)
        }
        .task(id: session.sessionId) {
            await resolveForkOrigin()
        }
        .task(id: viewModel.restOfNewestPageRequest) {
            await loadRestOfNewestPage()
        }
        .task(id: turnReviewKey) { [turnReviewKey] in
            await turnReviewKey.git.loadTurnReview(since: turnReviewKey.base)
        }
        .onChange(of: viewModel.messages.isEmpty, initial: true) { _, isEmpty in
            if !isEmpty { endSessionOpenSignpost() }
        }
        .environment(\.composerChipCatalog, viewModel.composerChipCatalog.withSessions(viewModel.sessionReferences?.catalog))
        .environment(\.sessionReferences, viewModel.sessionReferences?.catalog)
        .transcriptLinks(perform: handleTranscriptLink)
        .environment(\.chatWorkspaceRoot, transcriptWorkspaceRoot)
        .environment(\.resolvesBareMediaPaths, isHermesSession)
        .environment(\.composerTakesQuotes, viewModel.followUp == nil)
        .environment(\.previewsHermesDocuments, isHermesSession)
        .environment(\.toolCallImageContext, toolCallImageContext)
        .transcriptHTMLReports(loadKey: viewModel.attachmentLoadKey, load: isHermesSession ? { [viewModel] reference in
            try await viewModel.transcriptHTMLReportData(for: reference)
        } : nil)
        .task(id: readsFirstPrompts) {
            guard readsFirstPrompts, firstPrompts.isEmpty, let chat = viewModel.hermesBotChat else { return }
            let prompts = await chat.firstPrompts()
            guard !Task.isCancelled else { return }
            firstPrompts = prompts
        }
        .task(id: transcriptSkillReferenceCount) {
            await loadSkillSuggestionsForTranscriptChipsIfNeeded()
        }
        .task(id: transcriptFileChipScanToken) {
            await viewModel.loadFileChipReferences(draft: draftMessage)
        }
        .onChange(of: sessionReferenceScanToken, initial: true) {
            viewModel.loadSessionReferences()
        }
    }

    private var sessionReferenceScanToken: [Int?] {
        [viewModel.messages.count, viewModel.transcriptRevision, viewModel.activeStreamID == nil ? 0 : 1,
         viewModel.attachmentLoadKey, viewModel.promptJump?.page?.id.hashValue]
    }

    private var transcriptFileChipScanToken: [Int] {
        [viewModel.messages.count, viewModel.transcriptRevision, viewModel.fileChipScopeRevision,
         viewModel.showsOfflineCache ? 1 : 0]
    }

    private var transcriptSkillReferenceCount: Int {
        guard !hasRequestedSkillsForTranscriptChips, !viewModel.hasLoadedSkillSlashSuggestions,
              !viewModel.showsOfflineCache else {
            return 0
        }

        return viewModel.messages.reduce(into: 0) { count, message in
            guard message.role == "user",
                  ComposerChipTokenizer.mayContainReference(message.content ?? "")
            else { return }
            count += 1
        }
    }

    private func loadSkillSuggestionsForTranscriptChipsIfNeeded() async {
        guard transcriptSkillReferenceCount > 0 else { return }

        await viewModel.loadSkillSlashSuggestions()

        hasRequestedSkillsForTranscriptChips = true
    }

    private var chatLayoutDirection: LayoutDirection {
        rtlChatLayoutEnabled ? .rightToLeft : .leftToRight
    }

    private var shouldFollowLatestMessage: Bool {
        chatFind.target == nil && viewModel.followLatch.isFollowing
    }

    private var isFollowingLatestContent: Bool {
        shouldFollowLatestMessage && !isDisclosureSettling
    }

    private var showsScrollToBottomButton: Bool {
        ChatScrollPolicy.showsScrollToBottomButton(
            isNearBottom: isScrolledNearBottom,
            isStreaming: viewModel.activeStreamID != nil, isFollowing: shouldFollowLatestMessage
        )
    }

    private var workingRowStartedAt: Date? {
        guard !viewModel.isCancellingStream, viewModel.clarificationPrompt == nil, viewModel.approvalPrompt == nil,
              !viewModel.isWaitingForUser else { return nil }
        return viewModel.activeRunStartedAt
    }

    private var transcriptBottomInsetHeight: CGFloat {
        max(96, composerHeight + 44 + composerAccessorySpacerHeight + clarificationFootprintHeight)
    }

    private var scrollToBottomButtonBottomPadding: CGFloat {
        composerHeight + 12 + composerAccessorySpacerHeight + clarificationFootprintHeight
    }

    private var clarificationFootprintHeight: CGFloat {
        let request = requestInsetID == nil ? 0 : clarificationBarHeight + 8
        return request + (viewModel.hermesSideTasks?.btw == nil ? 0 : btwInsetHeight + 8)
    }

    private var pinnedNoticeSpacerHeight: CGFloat {
        composerLocalNotices.isEmpty ? 0 : pinnedNoticeStackHeight
    }

    private var composerLocalNotices: [String] {
        var notices = viewModel.pinnedLocalNotices
        if let queuedMessagesReceipt = viewModel.queuedMessagesReceipt {
            notices.append(queuedMessagesReceipt)
        }
        if let steeringConfirmationNotice = viewModel.steeringConfirmationNotice {
            notices.append(steeringConfirmationNotice)
        }
        return notices
    }

    private var activityProgress: TranscriptActivityProgress? {
        guard thinkingAndToolCards.showsCards, viewModel.activeStreamID != nil,
              viewModel.activeStreamRecoveryState == .idle, !viewModel.isCompacting,
              !viewModel.isStartingChat, let startedAt = workingRowStartedAt else { return nil }
        return TranscriptActivityProgress.current(
            segments: viewModel.liveActivitySegments, reasoning: viewModel.liveReasoningText,
            tools: viewModel.liveToolCalls, startedAt: startedAt
        )
    }

    private var activeRunStatusPresentation: ChatActiveRunStatusPresentation? {
        guard showsScrollToBottomButton else { return nil }
        return ChatActiveRunStatusPolicy.presentation(
            isStartingChat: viewModel.isStartingChat,
            hasActiveStream: viewModel.activeStreamID != nil,
            activeStreamRecoveryState: viewModel.activeStreamRecoveryState,
            isCancellingStream: viewModel.isCancellingStream,
            isScrolledNearBottom: isScrolledNearBottom,
            activeRunStartedAt: workingRowStartedAt,
            isWaitingForUser: viewModel.isWaitingForUser,
            isCompacting: viewModel.isCompacting
        )
    }

    private var composerAccessorySpacerHeight: CGFloat {
        var height = pinnedNoticeSpacerHeight
        if showsHostNotice {
            height += hostNoticeHeight
        }
        if pinnedPlan != nil {
            height += planStripHeight
        }
        if teammateWaits != nil {
            height += teammateStripHeight
        }
        if viewModel.hermesNeedsSignIn {
            height += updateSignInPillHeight
        }
        if showsShortcutNotice {
            height += shortcutNoticeHeight
        }

        let visibleItemCount = composerAccessoryVisibleItemCount
        if visibleItemCount > 1 {
            height += CGFloat(visibleItemCount - 1) * composerAccessoryVerticalSpacing
        }
        return height
    }

    private var composerAccessoryVisibleItemCount: Int {
        var count = 0
        if showsHostNotice {
            count += 1
        }
        if !composerLocalNotices.isEmpty {
            count += 1
        }
        if pinnedPlan != nil {
            count += 1
        }
        if teammateWaits != nil {
            count += 1
        }
        if viewModel.hermesNeedsSignIn {
            count += 1
        }
        if showsShortcutNotice {
            count += 1
        }
        return count
    }

    private var displayTitle: String {
        let title = viewModel.displayTitle
        guard title == String(localized: "Untitled Session"), session.title != title else { return title }
        if let hermesPreview { return hermesPreview }
        if showsNewChatControls { return String(localized: "New Chat") }
        guard !viewModel.hasOlderMessages, !viewModel.isViewingCachedData,
              let content = displayedTranscriptMessages.lazy.map(\.message)
                .first(where: { $0.role == "user" && !$0.isSteerMessage })?.content,
              let line = MessageAttachment.contentWithoutAttachedFilesMarker(in: content)
                .split(maxSplits: 1, whereSeparator: \.isNewline).first else { return title }
        return String(line.prefix(90))
    }

    private var agentName: String {
        viewModel.hermesBotChat?.botProfile?.name ?? String(localized: "Assistant")
    }

    private var headerSubtitle: String? {
        ChatToolbarSubtitleResolver.subtitle(
            workspacePath: viewModel.selectedWorkspacePath ?? hermesRowWorkspace,
            profileTitle: viewModel.selectedProfileTitle
        )
    }

    private var isEmptyChatReady: Bool {
        isInitialComposerContentReady && !viewModel.isLoading && viewModel.errorMessage == nil
    }

    private var readsFirstPrompts: Bool {
        showsNewChatControls && isEmptyChatReady && viewModel.hermesBotChat?.canReadFirstPrompts == true
    }

    private var showsNewChatControls: Bool {
        viewModel.messages.isEmpty && (session.messageCount ?? 0) == 0 && viewModel.activeStreamID == nil
    }

    private func copyTranscriptMessage(_ context: MessageActionContext) {
        UIPasteboard.general.string = context.copyText
        AppHaptics.play(.light)
    }

    private var transcriptMessages: [TranscriptMessage] {
        viewModel.displayedTranscriptMessages
    }

    private var displayedTranscriptMessages: [TranscriptMessage] {
        transcriptMessages
    }

    private var transcriptStructure: TranscriptStructureMemo.Structure {
        let activityAnchorIDs: Set<String> = thinkingAndToolCards.showsCards
            ? Set(viewModel.displayedReasoningGroups.compactMap(\.anchorMessageID))
                .union(viewModel.completedToolCallGroups.compactMap(\.anchorMessageID))
                .union([viewModel.reasoningAnchorMessageID, viewModel.toolCallAnchorMessageID].compactMap { $0 })
                .union(viewModel.hermesCachedWorkAnchorIDs)
            : []
        let inputs = TranscriptStructureMemo.Inputs(
            structureRevision: viewModel.transcriptStructureRevision,
            activityAnchorIDs: activityAnchorIDs,
            foldsSettledTurns: foldsSettledTurns,
            isStreamActive: viewModel.activeStreamID != nil,
            streamingAssistantMessageID: viewModel.streamingAssistantMessageID,
            latestRunOutcome: viewModel.latestRunOutcome
        )
        return transcriptStructureMemo.structure(for: inputs) {
            inputs.derive(rows: transcriptMessages, messages: viewModel.messages, offset: viewModel.messagesOffset,
                          toolsForAnchor: viewModel.completedToolCallGroupsForAnchor)
        }
    }

    private func toggleTurnFold(_ turnKey: String) {
        handleDisclosureToggle()
        withAnimation(ChatMotion.disclosure(reduceMotion: reduceMotion)) {
            if !viewModel.expandedTurnKeys.insert(turnKey).inserted {
                viewModel.expandedTurnKeys.remove(turnKey)
            }
        }
    }

    private func handleLatestRunOutcomeChange(_ outcome: TranscriptTurnRunOutcome?) {
        guard let outcome, outcome.ending != .completed else { return }
        viewModel.expandedTurnKeys.insert(outcome.turnKey)
    }

    private var latestTranscriptMessageRole: String? {
        transcriptMessages.last?.message.role
    }

    private var needsInitialMessages: Bool {
        loadsInitialMessages && !continuity.didLoadMessages
    }

    private func prepareInitialAppearance() {
        viewModel.setShowsLiveActivityResponseExcerpts(showsLiveActivityResponseExcerpts)
        if needsInitialMessages {
            viewModel.prepareInitialMessageLoad(modelContext: modelContext)
        }
    }

    private func handleInitialAppearanceTask() async {
        await hydrateDraftIfNeeded()
        prepareInitialAppearance()

        guard didCompleteInitialAppearance else { return }

        async let chatStartup: Void = performInitialAsyncWork()
        async let gitAvailability: Void = loadInitialGitAvailability()
        async let draftAttachments: Void = restoreDraftAttachmentsIfNeeded()
        _ = await (chatStartup, gitAvailability, draftAttachments)
    }

    private func performInitialAsyncWork() async {
        guard !Task.isCancelled else { return }
        let draftSettingsInteractionGeneration = viewModel.composerConfigurationInteractionGeneration

        if needsInitialMessages {
            await loadMessages(appliesInitialFocus: false, usesInitialPrefetch: true)
            guard !Task.isCancelled else { return }
            continuity.didLoadMessages = viewModel.errorMessage == nil
            if viewModel.messages.isEmpty { endSessionOpenSignpost() }
        }
        if initialAttachments.isEmpty {
            isInitialComposerContentReady = true
            applyInitialComposerFocusPolicyIfNeeded()
        }
        async let approvalBypassRefresh: Void = viewModel.refreshApprovalBypassState()
        await viewModel.loadComposerConfiguration()
        if !Task.isCancelled {
            await applyRestoredDraftSettingsIfNeeded(
                expectedInteractionGeneration: draftSettingsInteractionGeneration
            )
        }
        await approvalBypassRefresh
        guard !Task.isCancelled else { return }

        await uploadInitialAttachmentsIfNeeded()
        guard !Task.isCancelled else { return }

        isInitialComposerContentReady = true
        applyInitialComposerFocusPolicyIfNeeded()
    }

    private func endSessionOpenSignpost() {
        let sessionID = hermesSessionChatID ?? session.sessionId
        let messages = viewModel.messages.count
        DispatchQueue.main.async {
            SessionOpenSignpost.end(sessionID: sessionID, messages: messages)
        }
    }

    private func loadInitialGitAvailability() async {
        let availabilityViewModel = if isHermesSession {
            GitWorkspaceAvailabilityViewModel(git: viewModel.hermesWorkspace?.isLocal == true ? viewModel.hermesWorkspaceGit : nil)
        } else {
            GitWorkspaceAvailabilityViewModel(session: session, server: server)
        }
        gitAvailabilityViewModel = availabilityViewModel
        await availabilityViewModel.loadIfNeeded()
    }

    private var canShowGoalDetails: Bool {
        !viewModel.isViewingCachedData && viewModel.hermesSideTasks?.goalDetails != nil
    }

    private var goalControlMenu: some View {
        GoalControlsMenu(
            currentGoal: viewModel.currentGoal,
            onOpenDetails: canShowGoalDetails ? { if canShowGoalDetails { showsGoalDetails = true } } : nil,
            isViewingCachedData: viewModel.isViewingCachedData,
            isSetGoalDisabled: isGoalActionDisabled,
            isActionDisabled: isHermesSession
                ? viewModel.isViewingCachedData || viewModel.isSubmittingGoal
                : isGoalActionDisabled,
            onSetGoal: {
                showsGoalSheet = true
            },
            onSubmitCommand: { command in
                Task { await submitGoalCommand(command) }
            },
            automations: viewModel.hermesSideTasks?.automations ?? [],
            allowsAutomationChanges: viewModel.hermesSideTasks?.controlsAutomations == true,
            isAutomationDisabled: viewModel.isViewingCachedData || viewModel.hermesSideTasks?.isChangingAutomation == true
                || viewModel.hermesSideTasks?.canChangeAutomations == false,
            onChangeAutomation: { viewModel.hermesSideTasks?.ask($0) }
        )
        .modifier(HermesAutomationConfirmationModifier(
            sideTasks: viewModel.hermesSideTasks, onConfirm: { control in
                Task { await viewModel.confirmHermesAutomation(control) }
            }
        ))
    }

    private var isGoalActionDisabled: Bool {
        viewModel.isViewingCachedData || viewModel.activeStreamID != nil || viewModel.isSubmittingGoal
    }

    private func loadMessages(appliesInitialFocus: Bool = true, usesInitialPrefetch: Bool = false) async {
        await viewModel.loadMessages(modelContext: modelContext, usesInitialPrefetch: usesInitialPrefetch)
        await viewModel.reconnectStreamIfNeeded(modelContext: modelContext)
        if appliesInitialFocus {
            applyInitialComposerFocusPolicyIfNeeded()
        }
    }

    private func loadOlderMessages() async -> Bool {
        viewModel.followLatch.isFollowing = false

        let signpost = performanceSignposter.beginInterval("Load Earlier")
        let didLoad = await viewModel.loadOlderMessages(modelContext: modelContext)
        let messages = viewModel.messages.count
        DispatchQueue.main.async {
            performanceSignposter.endInterval("Load Earlier", signpost, "messages=\(messages, privacy: .public)")
        }

        return didLoad
    }

    private func submitGoalDraft(_ submittedGoal: String) async {
        await submitGoal(submittedGoal, clearsDraftOnSuccess: true)
    }

    private func submitGoalCommand(_ command: String) async {
        await submitGoal(command, clearsDraftOnSuccess: false)
    }

    private func submitGoal(_ args: String, clearsDraftOnSuccess: Bool) async {
        prepareTranscriptForExplicitSend()

        let didSubmit = await viewModel.submitGoal(args: args, modelContext: modelContext)
        if didSubmit, clearsDraftOnSuccess {
            goalDraft = ""
        }
    }

    private func confirmClearConversation(_ pending: PendingClearConfirmation) {
        Task { await clearConversation(pending) }
    }

    private func confirmHermesPersonality(_ name: String) {
        Task {
            let result = await viewModel.confirmHermesPersonality(name)
            handleSlashExecutionResult(result, parsedCommand: SlashCommandCatalog.command(named: "personality"),
                                       submittedDraft: "", submittedDraftRevision: draftRevision, consumesDraft: false)
        }
    }

    private func confirmHermesRollback(_ request: HermesRollbackRequest) {
        Task {
            let result = await viewModel.confirmHermesRollback(request)
            handleSlashExecutionResult(result, parsedCommand: SlashCommandCatalog.hermesCommand(named: "rollback"),
                                       submittedDraft: "", submittedDraftRevision: draftRevision, consumesDraft: false)
        }
    }

    private func clearConversation(_ pending: PendingClearConfirmation) async {
        let result = await viewModel.clearConversationFromSlashCommand(modelContext: modelContext)
        handleSlashExecutionResult(
            result,
            parsedCommand: SlashCommandCatalog.command(named: "clear"),
            submittedDraft: pending.draft,
            submittedDraftRevision: pending.draftRevision
        )
    }

    private func sendDraftMessage(behavior: StreamingSendBehavior?, followUpID: UUID?) async {
        guard viewModel.followUp?.id == followUpID, followUpID != nil || !viewModel.mayBeSecondTapOnFollowUp else { return }
        chatFind.close()
        guard !attachmentSendInProgress, !viewModel.isUploadingAttachment else { return }
        viewModel.clearSteerFailure()
        if let followUpID {
            await sendFollowUp(followUpID)
            return
        }
        let submittedContent = ComposerDraftContent(text: draftMessage, quotes: draftQuotes)
        let submittedDraft = submittedContent.text
        let outboundMessage = ComposerQuoteMessageFormatter.message(
            text: submittedDraft,
            quotes: submittedContent.quotes,
            forHermes: isHermesSession
        )
        let submittedDraftRevision = draftRevision
        let shouldRestoreFocusAfterSend = composerIsFocused
        let submittedFocusRevision = composerFocusRevision
        let applySubmissionFocus = {
            if isOnScreen, let focus = ChatSendFocusPolicy.focusAfterSubmission(
                succeeded: true, dismissKeyboard: dismissKeyboardAfterSend,
                wasFocused: shouldRestoreFocusAfterSend,
                submittedRevision: submittedFocusRevision, currentRevision: composerFocusRevision,
                hasNewDraft: draftRevision != submittedDraftRevision
            ), !focus || canFocusComposer {
                composerIsFocused = focus
            }
        }

        if isHermesSession, submittedContent.quotes.isEmpty,
           let result = await viewModel.runHermesSlashCommand(submittedDraft, modelContext: modelContext) {
            let name = BotSlashCatalog.invocation(in: submittedDraft)?.name ?? ""
            handleSlashExecutionResult(
                result,
                parsedCommand: SlashCommandCatalog.hermesCommand(named: name),
                submittedDraft: submittedDraft,
                submittedDraftRevision: submittedDraftRevision
            )
            if let unsent = viewModel.takeUnsentHermesEdit() {
                if draftRevision == submittedDraftRevision {
                    draftMessage = unsent
                    persistDraftEdit(unsent)
                } else {
                    restoreUnsentEdit(unsent)
                }
            }
            return
        }

        let parsedCommand = SlashCommandExecutor.parse(submittedDraft)?.command
        if submittedContent.quotes.isEmpty,
           submittedDraft.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"),
           !isHermesSession {
            if parsedCommand?.action == .clear, viewModel.clearConversationRefusal == nil {
                pendingClearConfirmation = PendingClearConfirmation(
                    draft: submittedDraft,
                    draftRevision: submittedDraftRevision
                )
                return
            }
            let result = await SlashCommandExecutor.execute(
                text: submittedDraft,
                viewModel: viewModel,
                modelContext: modelContext
            )
            handleSlashExecutionResult(
                result,
                parsedCommand: parsedCommand,
                submittedDraft: submittedDraft,
                submittedDraftRevision: submittedDraftRevision
            )

            if result != .sendAsMessage {
                if !result.isSuccessfulSubmission {
                    await openCompressionContinuationIfNeeded()
                }
                if result.isSuccessfulSubmission {
                    switch parsedCommand?.action {
                    case .queue, .steer, .interrupt:
                        applySubmissionFocus()
                    default:
                        break
                    }
                }
                return
            }
        }

        let outcome: ChatSendOutcome
        if viewModel.activeStreamID != nil {
            let behavior = behavior ?? streamingSendBehavior
            if ChatScrollPolicy.streamingSendReArmsFollow(behavior) {
                prepareTranscriptForExplicitSend()
            }
            let result = await viewModel.submitStreamingMessage(outboundMessage, behavior: behavior)
            handleSlashExecutionResult(
                result,
                parsedCommand: SlashCommandCatalog.command(named: Self.slashCommandName(for: behavior)),
                submittedDraft: submittedDraft,
                submittedQuotes: submittedContent.quotes,
                submittedDraftRevision: submittedDraftRevision,
                consumesDraft: result.isSuccessfulSubmission
            )
            outcome = result.isSuccessfulSubmission ? .started : .kept
        } else {
            outcome = await sendStandardMessage(
                submittedContent,
                outboundMessage: outboundMessage,
                submittedDraftRevision: submittedDraftRevision
            )
        }

        switch outcome {
        case .kept:
            await openCompressionContinuationIfNeeded()
        case .started:
            AppHaptics.play(.light)
            applySubmissionFocus()
        case .waiting:
            applySubmissionFocus()
        }
    }

    private func sendVoiceNote(audioData: Data, filename: String) async {
        chatFind.close()
        prepareTranscriptForExplicitSend()

        let didSend = await viewModel.sendVoiceNote(
            audioData: audioData,
            filename: filename,
            modelContext: modelContext
        )

        if didSend {
            onConversationStarted()
            AppHaptics.play(.light)
            offerNotificationsIfNeeded()
        }
    }

    private func sendStandardMessage(
        _ submittedContent: ComposerDraftContent,
        outboundMessage: String,
        submittedDraftRevision: Int
    ) async -> ChatSendOutcome {
        let hasStagedAttachments = !viewModel.pendingAttachments.isEmpty
        let trimmedMessage = outboundMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty || hasStagedAttachments else {
            return .kept
        }
        let isPlainText = submittedContent.quotes.isEmpty && !hasStagedAttachments && !trimmedMessage.hasPrefix("/")

        let sendingHermesAttachments = isHermesSession && hasStagedAttachments
        if sendingHermesAttachments { isReconcilingAttachmentDraft = true }
        defer { if sendingHermesAttachments { isReconcilingAttachmentDraft = false } }
        prepareTranscriptForExplicitSend()

        let stagedIDs = Set(viewModel.pendingAttachments.map(\.id))
        let unstagedAttachments = lastSyncedDraftAttachments.filter { !stagedIDs.contains($0.id) }
        let submittedKey = draftKey
        draftStore.beginSourcedSend(for: submittedKey)
        defer { draftStore.endSourcedSend(for: submittedKey) }
        draftStore.setContent(submittedContent, for: draftKey)
        draftMessage = ""
        draftQuotes = []

        let outcome = await viewModel.send(outboundMessage, isPlainText: isPlainText, modelContext: modelContext)
        let didStart = outcome != .kept
        if outcome == .started { onConversationStarted() }
        if didStart {
            draftAttachmentsPendingRetry = unstagedAttachments
            if textOrigin != nil { dismissShortcutNotice() }
        }
        let resolvedContent = draftStore.resolveSubmission(
            submitted: submittedContent,
            current: ComposerDraftContent(text: draftMessage, quotes: draftQuotes),
            didStart: didStart,
            draftWasEdited: draftRevision != submittedDraftRevision,
            preserveRejectedSubmission: sendingHermesAttachments || viewModel.isCompressionRotated
                || submittedKey.isSourcedNewChat,
            for: draftKey
        )
        draftMessage = resolvedContent.text
        draftQuotes = resolvedContent.quotes
        if didStart {
            syncDraftAttachments()
            if outcome == .started { offerNotificationsIfNeeded() }
        }

        return outcome
    }

    private func openCompressionContinuationIfNeeded() async {
        guard isOnScreen, !Task.isCancelled else { return }
        draftStore.setContent(ComposerDraftContent(text: draftMessage, quotes: draftQuotes), for: draftKey)
        syncDraftAttachments()
        if let continuation = await viewModel.compressionContinuationForNavigation(
            from: draftKey, isCurrent: { isOnScreen },
            prepareDraftForHandoff: {
                draftStore.setContent(ComposerDraftContent(text: draftMessage, quotes: draftQuotes), for: draftKey)
                syncDraftAttachments()
            }
        ) {
            if textOrigin != nil { dismissShortcutNotice() }
            draftMessage = ""
            draftQuotes = []
            draftAttachmentsPendingRetry = []
            lastSyncedDraftAttachments = []
            viewModel.clearPendingAttachments()
            pushedSession = continuation
        }
    }

    private func offerNotificationsIfNeeded() {
        guard isOnScreen else { return }
        Task {
            guard let offer = await NotificationOffer.claim(server: server, isCurrent: { isOnScreen }) else { return }
            setNotificationOffer(offer)
        }
    }

    private func setNotificationOffer(_ offer: NotificationOffer.Offer?) {
        withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) { pendingNotificationOffer = offer }
    }

    private func acceptNotificationOffer(_ offer: NotificationOffer.Offer) {
        setNotificationOffer(nil)
        switch offer {
        case .localAlerts: Task { await ResponseCompletionNotificationService.enable() }
        case .push: openNotificationSettings()
        }
    }

    private func handleSlashExecutionResult(
        _ result: SlashCommandExecutionResult,
        parsedCommand: SlashCommand?,
        submittedDraft: String,
        submittedQuotes: [ComposerQuote] = [],
        submittedDraftRevision: Int,
        consumesDraft: Bool = true
    ) {
        switch result {
        case .executed(let message):
            if let message {
                if shouldRenderAsLocalNotice(parsedCommand) {
                    if viewModel.activeStreamID == nil {
                        viewModel.appendLocalNoticeMessage(message)
                    } else {
                        viewModel.pinLocalNoticeMessage(message)
                    }
                } else {
                    viewModel.appendLocalAssistantMessage(message)
                }
            }
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision
                )
            }
        case .openedSession(let session):
            pushedSession = session
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision
                )
            }
        case .openedHermesSession(let chat):
            pushedHermesSession = chat
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision
                )
            }
        case .replacedHermesSession(let chat):
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision
                )
            }
            if let onReplaceHermesSession { onReplaceHermesSession(chat) } else { pushedHermesSession = chat }
        case .openedHermesSessionList(let entry):
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision
                )
            }
            if let onOpenHermesSessions { onOpenHermesSessions(entry) } else { pushedHermesSessionList = entry }
        case .prefill(let text):
            if draftRevision == submittedDraftRevision {
                draftMessage = text
                persistDraftEdit(text)
            }
        case .unsupported(let friendlyMessage):
            viewModel.setSendErrorMessage(friendlyMessage)
            if consumesDraft {
                reconcileConsumedDraft(
                    ComposerDraftContent(text: submittedDraft, quotes: submittedQuotes),
                    submittedDraftRevision: submittedDraftRevision,
                    preserveRejectedSubmission: viewModel.isCompressionRotated
                )
            }
        case .needsSubArg:
            viewModel.setSendErrorMessage(String(localized: "Choose a slash command or continue typing."))
        case .sendAsMessage, .notDelivered:
            break
        }
    }

    private func shouldRenderAsLocalNotice(_ command: SlashCommand?) -> Bool {
        command?.action == .compress ||
            command?.action == .queue ||
            command?.action == .steer ||
            command?.action == .interrupt ||
            command?.action == .background
    }

    private static func slashCommandName(for behavior: StreamingSendBehavior) -> String {
        switch behavior {
        case .steer:
            "steer"
        case .interrupt:
            "interrupt"
        case .queue:
            "queue"
        }
    }

    private var draftKey: ChatDraftKey {
        if let hermesDraftKey = viewModel.hermesDraftKey { return hermesDraftKey }
        return .session(server: server, session: session)
    }

    private func persistDraftEdit(_ text: String) {
        viewModel.clearSteerFailure()
        textBeforeHiddenRemoval = nil
        if text.isEmpty, textOrigin != nil { dismissShortcutNotice() }
        draftRevision &+= 1
        draftStore.setContent(
            ComposerDraftContent(text: text, quotes: draftQuotes),
            for: draftKey
        )
    }

    private var persistedQuotesBinding: Binding<[ComposerQuote]> {
        Binding(
            get: { draftQuotes },
            set: { newValue in
                draftQuotes = newValue
                draftRevision &+= 1
                draftStore.setContent(
                    ComposerDraftContent(text: draftMessage, quotes: newValue),
                    for: draftKey
                )
            }
        )
    }

    private func hydrateDraftIfNeeded() async {
        viewModel.protectDraftAttachments(for: draftKey)
        guard !didHydrateDraft else { return }
        await viewModel.adoptHermesSegmentDraft()
        await draftStore.markUsed(draftKey)
        let textBeforeHydration = draftMessage
        let quotesBeforeHydration = draftQuotes
        var persistedDraft = await draftStore.draft(for: draftKey)
        viewModel.protectDraftAttachments(for: draftKey, restoring: persistedDraft?.attachments ?? [])
        viewModel.restoreSubmissionMark(persistedDraft?.botSubmissionUncertain == true)
        guard !Task.isCancelled,
              draftMessage == textBeforeHydration,
              draftQuotes == quotesBeforeHydration
        else { return }

        let returnedWaitingSend = viewModel.waitingSend == nil ? persistedDraft?.waitingSend?.text : nil
        if returnedWaitingSend != nil { persistedDraft = draftStore.returnWaitingSend(for: draftKey) }
        if textBeforeHydration.isEmpty {
            if let persistedDraft, !persistedDraft.text.isEmpty {
                draftMessage = persistedDraft.text
            }
        } else {
            if let returnedWaitingSend { draftMessage = returnedWaitingSend + "\n\n" + textBeforeHydration }
            draftStore.setDraft(draftMessage, for: draftKey)
        }
        if quotesBeforeHydration.isEmpty {
            draftQuotes = persistedDraft?.quotes ?? []
        } else {
            draftStore.setQuotes(quotesBeforeHydration, for: draftKey)
        }
        didHydrateDraft = true
        textOrigin = persistedDraft?.textOrigin

        restoredDraftSettings = persistedDraft?.settings
        lastSyncedDraftAttachments = persistedDraft?.attachments ?? []
        if let persistedDraft, !persistedDraft.attachments.isEmpty {
            isRestoringDraftAttachments = true
            draftAttachmentsAwaitingRestore = persistedDraft.attachments
        }
    }

    private func restoreDraftAttachmentsIfNeeded() async {
        let records = draftAttachmentsAwaitingRestore
        guard !records.isEmpty else { return }
        draftAttachmentsAwaitingRestore = []
        await restoreDraftAttachments(records)
    }

    private func restoreDraftAttachments(_ records: [ChatDraftAttachment]) async {
        var pendingRetry: [ChatDraftAttachment] = []
        var unrecoverableCount = 0
        var wasCancelled = false

        for (offset, record) in records.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                pendingRetry.append(contentsOf: records[offset...])
                break
            }
            if viewModel.pendingAttachments.contains(where: { $0.id == record.id }) { continue }
            guard let fileName = record.file else {
                unrecoverableCount += 1
                continue
            }

            let data: Data
            do {
                data = try await draftAttachmentStore.data(named: fileName)
            } catch {
                switch ChatDraftAttachmentReadFailure.classify(error) {
                case .unrecoverable:
                    unrecoverableCount += 1
                case .transient:
                    pendingRetry.append(record)
                }
                continue
            }

            if await viewModel.reuploadDraftAttachment(record, data: data) == nil {
                pendingRetry.append(record)
            }
        }

        isRestoringDraftAttachments = false
        draftAttachmentsPendingRetry = pendingRetry
        syncDraftAttachments()

        guard !wasCancelled else { return }
        if !pendingRetry.isEmpty || unrecoverableCount > 0 {
            viewModel.setUploadAttachmentError(
                draftRestoreFailureMessage(retryCount: pendingRetry.count, droppedCount: unrecoverableCount)
            )
        }
    }

    private func draftRestoreFailureMessage(retryCount: Int, droppedCount: Int) -> String {
        switch (retryCount > 0, droppedCount > 0) {
        case (true, false):
            return String(localized: "Couldn't restore \(retryCount) saved attachments yet. They're still saved in this draft.")
        case (false, true):
            return String(localized: "\(droppedCount) saved attachments are no longer available and were removed from this draft.")
        default:
            return String(localized: "Some saved attachments couldn't be restored. Check this draft's attachments before sending.")
        }
    }

    private func syncDraftAttachments() {
        guard didHydrateDraft, !isRestoringDraftAttachments else { return }
        let pendingRecords = viewModel.pendingAttachments
            .map(ChatDraftAttachment.init(pending:))
            .filter { $0.file != nil }
        let retryRecords = draftAttachmentsPendingRetry.filter { retry in
            !pendingRecords.contains(where: { $0.id == retry.id })
        }
        let records = pendingRecords + retryRecords
        draftStore.setAttachments(records, replacing: lastSyncedDraftAttachments, for: draftKey)
        lastSyncedDraftAttachments = records
    }

    private func syncDraftSettings(_ settings: ChatDraftSettings) {
        guard didHydrateDraft, restoresDraftSettings else { return }
        draftStore.setSettings(settings, for: draftKey)
    }

    private var currentComposerSettings: ChatDraftSettings {
        ChatDraftSettings(
            modelID: viewModel.selectedModelID,
            modelProviderID: viewModel.selectedModelProviderID,
            reasoningEffort: viewModel.selectedReasoningEffort,
            profileName: viewModel.selectedProfileName,
            workspacePath: viewModel.selectedWorkspacePath
        )
    }

    private func applyRestoredDraftSettingsIfNeeded(
        expectedInteractionGeneration: Int
    ) async {
        guard restoresDraftSettings, !didApplyRestoredDraftSettings else { return }
        didApplyRestoredDraftSettings = true
        guard let settings = restoredDraftSettings, !Task.isCancelled else { return }
        await viewModel.restoreDraftSettings(
            settings,
            expectedInteractionGeneration: expectedInteractionGeneration
        )
    }

    private func reconcileConsumedDraft(
        _ submittedContent: ComposerDraftContent,
        submittedDraftRevision: Int,
        preserveRejectedSubmission: Bool = false
    ) {
        if textOrigin != nil { dismissShortcutNotice() }
        let resolvedContent = draftStore.resolveConsumedInput(
            submitted: submittedContent,
            current: ComposerDraftContent(text: draftMessage, quotes: draftQuotes),
            draftWasEdited: draftRevision != submittedDraftRevision,
            preserveRejectedSubmission: preserveRejectedSubmission,
            for: draftKey
        )
        draftMessage = resolvedContent.text
        draftQuotes = resolvedContent.quotes
    }

    private func addSelectedPassageToDraft(_ passage: String) {
        guard !passage.isEmpty, viewModel.followUp == nil else { return }
        persistedQuotesBinding.wrappedValue = draftQuotes + [ComposerQuote(text: passage)]
        chatFind.close()
        requestComposerFocusIfPossible(replacingSearch: true)
    }

    private func parkQueuedMessages() {
        let queued = viewModel.takeQueuedMessages()
        guard !queued.isEmpty,
              let parked = draftStore.parkQueuedMessages(queued, for: draftKey)
        else { return }
        draftRevision &+= 1
        draftMessage = parked.text
        lastSyncedDraftAttachments = parked.attachments
        viewModel.appendPendingAttachments(queued.flatMap(\.attachments))
    }

    private func flushDraftsBestEffort() {
        viewModel.keepReplyChatFolder()
        Task {
            try? await draftStore.flush()
        }
    }

    private func cancelStream() async {
        if viewModel.stopNeedsConfirmation {
            showsStopConfirmation = true
            return
        }
        await stopStream()
    }

    private func stopStream() async {
        let didCancel = await viewModel.cancelActiveStream()
        if didCancel {
            AppHaptics.play(.medium)
        }
    }

    private func forkFromMessage(_ context: MessageActionContext) {
        if isHermesSession {
            cancelSessionOpening()
            let opening = UUID()
            forkOpening = opening
            Task {
                let branch = await viewModel.forkHermesSession(from: context, isCurrent: {
                    forkOpening == opening && mayOpenHermesSession
                })
                if let branch { pushedHermesSession = branch }
            }
            return
        }
        Task {
            let session = await viewModel.forkFromMessage(context, modelContext: modelContext)

            if let session {
                pushedSession = session
            }
        }
    }

    private var transcriptWorkspaceRoot: String? {
        viewModel.transcriptWorkspaceRoot(listedFolder: hermesRowWorkspace) ?? session.workspace
    }

    private func newChatItem(for context: MessageActionContext) -> ChatMessageActionItem? {
        guard let reply = viewModel.quotableReply(in: context, workspaceRoot: transcriptWorkspaceRoot) else { return nil }
        return ChatMessageActionItem(
            kind: .newChat,
            title: viewModel.hasReplyChatDraft(for: context)
                ? String(localized: "Resume New Chat") : String(localized: "New Chat from Reply"),
            systemImage: "square.and.pencil",
            isEnabled: viewModel.canOpenReplyChat(for: context),
            perform: {
                guard replyChatOpening == nil else { return }
                cancelSessionOpening()
                replyChatOpening = Task {
                    let chat = await viewModel.openReplyChat(for: context, quoting: reply,
                                                             listedFolder: hermesRowWorkspace,
                                                             isCurrent: { mayOpenHermesSession })
                    guard !Task.isCancelled else { return }
                    replyChatOpening = nil
                    if let chat { pushedHermesSession = chat }
                }
            }
        )
    }

    private var shownForkOrigin: ForkOrigin? {
        isHermesSession ? viewModel.hermesForkOrigin : forkOrigin
    }

    private func resolveForkOrigin() async {
        if isHermesSession {
            await viewModel.checkHermesForkParent(hermesParentKey)
            return
        }
        guard let parentID = ForkOrigin.parentSessionID(of: session) else {
            forkOrigin = nil
            return
        }
        let parent = try? CacheStore.cachedSession(id: parentID, serverURL: server, in: modelContext)
        forkOrigin = ForkOrigin.resolve(session: session, parent: parent)
    }

    private func openForkParent() {
        guard let forkOrigin = shownForkOrigin, !isOpeningForkParent else { return }
        if isHermesSession {
            pushedHermesSession = forkOrigin.parent.flatMap(viewModel.hermesChat(opening:))
            return
        }
        if let parent = forkOrigin.parent {
            pushedSession = parent
            return
        }

        isOpeningForkParent = true
        Task {
            let parent = await viewModel.loadForkParent(id: forkOrigin.parentSessionID)
            isOpeningForkParent = false
            if let parent {
                pushedSession = parent
            }
        }
    }

    private func handleProfileSelection(_ profile: ProfileSummary) {
        viewModel.markComposerConfigurationInteraction()
        if viewModel.isSelectedProfile(profile) {
            return
        }

        if viewModel.messages.isEmpty {
            if isHermesSession {
                startHermesSession(in: profile, replacing: true)
            } else {
                Task { await switchProfile(profile, startNewSession: false) }
            }
        } else {
            pendingProfileSelection = profile
            showProfileNewSessionConfirmation = true
        }
    }

    private func startHermesSession(in profile: ProfileSummary, replacing: Bool) {
        pendingProfileSelection = nil
        guard let name = profile.normalizedName, let chat = viewModel.newHermesSessionChat(profile: name) else { return }
        HermesProfilePreference.save(name, for: server)
        AppHaptics.play(.selection)
        if replacing, let onReplaceHermesSession {
            Task {
                await viewModel.handOffHermesDraft(to: chat)
                onReplaceHermesSession(chat)
            }
        } else {
            pushedHermesSession = chat
        }
    }

    private func switchProfile(_ profile: ProfileSummary, startNewSession: Bool) async {
        let outcome = await viewModel.switchProfile(
            profile,
            startNewSession: startNewSession,
            recordsInteraction: false
        )
        pendingProfileSelection = nil

        if outcome != nil {
            AppHaptics.play(.selection)
        }

        if let session = outcome?.session {
            pushedSession = session
        }
    }

    private func uploadInitialAttachmentsIfNeeded() async {
        guard !didUploadInitialAttachments, !initialAttachments.isEmpty else {
            return
        }

        didUploadInitialAttachments = true
        viewModel.setUploadAttachmentError(nil)
        for attachment in initialAttachments {
            await viewModel.uploadAttachment(
                data: attachment.data,
                filename: attachment.filename,
                previewData: previewData(for: attachment)
            )
        }
    }

    private func previewData(for attachment: SharedAttachmentImport) -> Data? {
        if let typeIdentifier = attachment.typeIdentifier,
           UTType(typeIdentifier)?.conforms(to: .image) == true {
            return attachment.data
        }

        let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif"]
        let fileExtension = URL(fileURLWithPath: attachment.filename).pathExtension.lowercased()
        return imageExtensions.contains(fileExtension) ? attachment.data : nil
    }

    private func handleSelectedFileURLs(_ urls: [URL]) async {
        let fileURLs = urls.filter(\.isFileURL)

        guard !fileURLs.isEmpty else {
            viewModel.setUploadAttachmentError(String(localized: "Select a file to attach it."))
            return
        }

        viewModel.setUploadAttachmentError(nil)
        for url in fileURLs {
            do {
                let file = try loadPastedFile(from: url, suggestedName: nil)
                await viewModel.uploadAttachment(data: file.data, filename: file.filename)
            } catch {
                viewModel.reportAttachmentError(error, filename: url.lastPathComponent)
            }
        }
    }

    private func attach(_ route: ComposerDropRoute) async {
        viewModel.setUploadAttachmentError(nil)
        for provider in route.files {
            do {
                let file = try await loadPastedFile(from: provider)
                await viewModel.uploadAttachment(data: file.data, filename: file.filename)
            } catch {
                viewModel.reportAttachmentError(error, filename: provider.suggestedName ?? String(localized: "Selected file"))
            }
        }
        for provider in route.images {
            do {
                let image = try await loadPastedImage(from: provider)
                await viewModel.uploadAttachment(data: image.data, filename: image.filename, previewData: image.data)
            } catch {
                viewModel.reportAttachmentError(error, filename: provider.suggestedName ?? String(localized: "Selected file"))
            }
        }
    }

    private func loadPastedFile(from provider: NSItemProvider) async throws -> PastedFile {
        let suggestedName = provider.suggestedName
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            return try await loadPastedDocument(from: provider)
        }

        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let url = pastedFileURL(from: item) else {
                    continuation.resume(throwing: PastedFileError.unreadableURL)
                    return
                }

                do {
                    let file = try loadPastedFile(from: url, suggestedName: suggestedName)
                    continuation.resume(returning: file)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func loadPastedDocument(from provider: NSItemProvider) async throws -> PastedFile {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .item) == true }) else {
            throw PastedFileError.unreadableURL
        }
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? PastedFileError.unreadableURL }
                    return try loadPastedFile(from: url, suggestedName: provider.suggestedName)
                })
            }
        }
    }

    private func loadPastedFile(from url: URL, suggestedName: String?) throws -> PastedFile {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try validateAttachmentSize(for: url)
        let data = try Data(contentsOf: url)
        let filename = url.lastPathComponent.isEmpty
            ? suggestedName ?? "pasted-file"
            : url.lastPathComponent
        return PastedFile(data: data, filename: filename)
    }

    private func validateAttachmentSize(for url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize,
              size > (isHermesSession ? BotAttachmentUpload.maximumFileBytes : PendingAttachment.maximumUploadBytes)
        else {
            return
        }
        let filename = url.lastPathComponent.isEmpty ? String(localized: "Selected file") : url.lastPathComponent
        if isHermesSession { throw SkippedBotAttachment(name: filename, reason: .fileTooLarge) }
        throw PastedFileError.fileTooLarge(filename: filename)
    }

    private func loadPastedImage(from provider: NSItemProvider) async throws -> PastedFile {
        let suggestedName = provider.suggestedName
        let typeIdentifier = provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .image)
        } ?? UTType.image.identifier

        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let data else {
                    continuation.resume(throwing: PastedFileError.unreadableImage)
                    return
                }

                continuation.resume(
                    returning: PastedFile(
                        data: data,
                        filename: pastedImageFilename(suggestedName: suggestedName)
                    )
                )
            }
        }
    }

    private func pastedImageFilename(suggestedName: String? = nil) -> String {
        if let suggestedName,
           !suggestedName.isEmpty,
           !URL(fileURLWithPath: suggestedName).pathExtension.isEmpty {
            return suggestedName
        }

        return "image_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(4)).jpg"
    }

    private func pastedFileURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url
        }

        if let data = item as? Data {
            return URL(dataRepresentation: data, relativeTo: nil)
        }

        if let string = item as? String {
            return URL(string: string) ?? URL(fileURLWithPath: string)
        }

        return nil
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase != .active {
            watchedRunIDs = []
            flushDraftsBestEffort()
        }

        switch phase {
        case .background:
            reconnectAttempt?.cancel()
            reconnectAttempt = nil
            cancelSessionOpening()
            if isHermesSession {
                viewModel.suspendStreamForBackground()
            } else if viewModel.activeStreamID != nil {
                beginResponseCompletionBackgroundTask()
            }
        case .active:
            scrollToHydratedCompletionIfReady()
            endResponseCompletionBackgroundTask()
            Task {
                await viewModel.reconnectStreamIfNeeded(modelContext: modelContext)
                watchRun(replacing: nil, with: viewModel.activeStreamID)
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func reconnectNow() {
        guard reconnectAttempt == nil else { return }
        reconnectAttempt = Task {
            guard !Task.isCancelled else { return }
            if viewModel.isHermesReconnecting {
                await viewModel.networkPathDidChange(modelContext: modelContext)
            } else {
                await viewModel.loadMessages(modelContext: modelContext)
                guard !Task.isCancelled else { return }
                await viewModel.reconnectStreamIfNeeded(modelContext: modelContext)
            }
            guard !Task.isCancelled else { return }
            reconnectAttempt = nil
        }
    }

    private func handleNetworkPathChange() {
        Task {
            await viewModel.networkPathDidChange(modelContext: modelContext)
        }
    }

    private func handleActiveStreamChange() {
        guard let activeStreamID = viewModel.activeStreamID else {
            activeStreamStatusRefreshTask?.cancel()
            activeStreamStatusRefreshTask = nil

            if viewModel.runEndTrigger <= lastHandledRunEndTrigger {
                endResponseCompletionBackgroundTask()
            }

            Task { await gitAvailabilityViewModel.refreshAfterExternalMutation() }
            return
        }

        completionScrollPolicy.begin(streamID: activeStreamID, isFollowing: shouldFollowLatestMessage)
        hydratedCompletionStreamID = nil
        completedResponseRenderID = nil
        startActiveStreamStatusRefreshTask(streamID: activeStreamID)
    }

    private func startActiveStreamStatusRefreshTask(streamID: String) {
        activeStreamStatusRefreshTask?.cancel()
        guard !isHermesSession else { return }
        activeStreamStatusRefreshTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                guard viewModel.activeStreamID == streamID else { return }

                if viewModel.isActiveStreamConnectionSuspended {
                    await viewModel.retryFailedReconnectIfNeeded()
                    continue
                }

                await viewModel.recoverStaleActiveStreamIfNeeded(modelContext: modelContext)

                guard viewModel.activeStreamID == streamID else { return }
            }
        }
    }

    private func handleResponseCompletionSideEffects() {
        if !viewModel.responseCompletionNeedsTranscriptRefresh {
            viewModel.cacheCompletedResponse(modelContext: modelContext)
        }

        AppHaptics.play(.success)
    }

    private func handleRunEnd() {
        let runEndTrigger = viewModel.runEndTrigger
        guard runEndTrigger > lastHandledRunEndTrigger else { return }
        lastHandledRunEndTrigger = runEndTrigger
        let sceneIsActive = scenePhase == .active
        let outcome = viewModel.runEndOutcome
        let completion = viewModel.successfulResponseCompletion
        let hermesLink = viewModel.hermesSessionLink

        Task { @MainActor in
            if outcome == .completed, completion?.needsTranscriptRefresh == true {
                await loadMessages()
            }

            let isLatestRunEnd = { viewModel.runEndTrigger == runEndTrigger }
            if isLatestRunEnd(), outcome == .completed {
                hydratedCompletionStreamID = completion?.streamID
                scrollToHydratedCompletionIfReady()
            }
            await ResponseCompletionNotificationService.scheduleRunEndedIfAllowed(
                outcome,
                sessionID: hermesLink?.key ?? session.sessionId,
                hermesProfile: hermesLink?.profile,
                title: viewModel.displayTitle,
                server: server,
                preferenceEnabled: isResponseCompletionNotificationsEnabled,
                sceneIsActive: sceneIsActive,
                isCurrent: isLatestRunEnd
            )
            if isLatestRunEnd() {
                endResponseCompletionBackgroundTask()
            }
        }
    }

    private func watchRun(replacing previousRunID: String?, with runID: String?) {
        watchedRunIDs.formIntersection([previousRunID].compactMap { $0 })
        if let runID, isOnScreen, scenePhase == .active {
            watchedRunIDs.insert(runID)
        }
    }

    private func announceCompletedReply(_ reply: ChatViewModel.CompletedReply?) {
        guard let reply, watchedRunIDs.remove(reply.streamID) != nil,
              UIAccessibility.isVoiceOverRunning, isOnScreen, scenePhase == .active else { return }
        var announcement = AttributedString(reply.text)
        announcement.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(announcement).post()
    }

    private func scrollToHydratedCompletionIfReady() {
        guard isOnScreen, viewModel.promptJump?.page == nil, viewModel.activeStreamID == nil,
              viewModel.errorMessage == nil,
              let streamID = hydratedCompletionStreamID,
              viewModel.successfulResponseCompletion?.streamID == streamID,
              let finalRenderID = ChatCompletionScrollPolicy.finalResponseRenderID(
                  in: displayedTranscriptMessages, terminalReplyRenderIDs: transcriptStructure.terminalReplyRenderIDs
              ),
              completionScrollPolicy.consumeCompletion(
                  streamID: streamID,
                  enabled: !chatFind.isPresented
                      && completionPosition == .beginning,
                  sceneIsActive: scenePhase == .active
              ) else { return }
        hydratedCompletionStreamID = nil
        viewModel.followLatch.isFollowing = false
        completedResponseRenderID = finalRenderID
    }

    private func beginResponseCompletionBackgroundTask() {
        guard responseCompletionBackgroundTask == .invalid else { return }

        let taskIdentifier = UIApplication.shared.beginBackgroundTask(withName: "Hermes response completion") {
            Task { @MainActor in
                endResponseCompletionBackgroundTask()
                viewModel.suspendStreamForBackground()
            }
        }

        responseCompletionBackgroundTask = taskIdentifier
        if taskIdentifier == .invalid {
            viewModel.suspendStreamForBackground()
        }
    }

    private func endResponseCompletionBackgroundTask() {
        guard responseCompletionBackgroundTask != .invalid else { return }

        UIApplication.shared.endBackgroundTask(responseCompletionBackgroundTask)
        responseCompletionBackgroundTask = .invalid
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        chatFind.close()
        AppHaptics.play(.selection)
        scrollToLatestContent(proxy, isUserInitiated: true)
    }

    private func scrollToLatestContent(_ proxy: ScrollViewProxy, isUserInitiated: Bool = false) {
        guard !viewModel.messages.isEmpty || !viewModel.queuedPromptMessages.isEmpty || viewModel.lostTurn != nil
            || viewModel.queuePause != nil
            || viewModel.waitingSendMessage != nil || (delegatedWork?.activeCount ?? 0) > 0 || workerCheckoutCount > 0 else { return }

        if isUserInitiated {
            handleFollowEvent(.reset)
        } else if !isFollowingLatestContent {
            return
        }

        followScrollGeneration += 1
        let generation = followScrollGeneration
        continuity.reader.window.willScroll()

        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, isOnScreen, generation == followScrollGeneration,
                  shouldFollowLatestMessage, isUserInitiated || !isDisclosureSettling else { return }

            let isCacheFirstSnapWindow = cacheFirstSnapUntil.map { Date() < $0 } ?? false
            if isUserInitiated, !isCacheFirstSnapWindow, viewModel.activeStreamID == nil {
                withAnimation(ChatMotion.scrollToLatest(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private func dismissKeyboard() {
        if composerIsFocused { composerFocusRevision += 1 }
        composerIsFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private var canFocusComposer: Bool {
        !chatFind.isPresented && !viewModel.modelSelector.isPresented
            && !viewModel.isViewingCachedData
            && !viewModel.isUploadingAttachment
            && viewModel.uploadAttachmentErrorMessage == nil
    }

    private func handleInitialAppearanceCompletion() {
        didCompleteInitialAppearance = true
        applyInitialComposerFocusPolicyIfNeeded()
    }

    private func applyInitialComposerFocusPolicyIfNeeded() {
        guard !continuity.didApplyInitialComposerFocusPolicy else { return }
        guard didCompleteInitialAppearance, isInitialComposerContentReady else { return }

        if !viewModel.messages.isEmpty || viewModel.modelSelector.isPresented {
            continuity.didApplyInitialComposerFocusPolicy = true
            return
        }

        guard viewModel.errorMessage == nil, canFocusComposer else { return }
        continuity.didApplyInitialComposerFocusPolicy = true
        requestComposerFocusIfPossible()
    }

    private func presentPreviewRestoringComposerFocusIfNeeded(_ present: () -> Void) {
        shouldRestoreComposerFocusAfterPreview = composerIsFocused
        if composerIsFocused {
            composerIsFocused = false
        }
        present()
    }

    private func restoreComposerFocusAfterPreviewIfNeeded() {
        guard shouldRestoreComposerFocusAfterPreview else { return }
        shouldRestoreComposerFocusAfterPreview = false
        requestComposerFocusIfPossible()
    }

    private func requestComposerFocusIfPossible(replacingSearch: Bool = false) {
        guard canFocusComposer else { return }

        Task { @MainActor in
            await Task.yield()
            guard canFocusComposer, replacingSearch || !continuity.isSearchingComposer else { return }
            composerIsFocused = true
        }
    }

    private func handleFollowEvent(_ event: ChatScrollPolicy.FollowEvent) {
        completionScrollPolicy.observe(event)
        switch event {
        case .userScrollBegin, .reset:
            isDisclosureSettling = false
            completedResponseRenderID = nil
        case .contentScrolled(_, let isUserScrolling, let movedAway, _):
            if isUserScrolling || movedAway { completedResponseRenderID = nil }
        default:
            break
        }
        let resolved = ChatScrollPolicy.resolveFollow(current: viewModel.followLatch, event: event)
        if resolved != viewModel.followLatch {
            viewModel.followLatch = resolved
        }
    }

    private func handleDisclosureToggle() {
        completionScrollPolicy.readerDidInteract()
        completedResponseRenderID = nil
        AppHaptics.play(.selection)
        suspendBottomAnchorForDisclosure()
    }

    private func handleStreamingHapticPulse() {
        if isStreamingPulseEnabled { AppHaptics.play(.selection) }
    }

    private func suspendBottomAnchorForDisclosure() {
        disclosureSettleGeneration += 1
        let generation = disclosureSettleGeneration
        isDisclosureSettling = true

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ChatScrollPolicy.disclosureAnchorSuspension))
            guard generation == disclosureSettleGeneration else { return }
            isDisclosureSettling = false
        }
    }

    private func updateScrollMetrics(_ metrics: ChatScrollMetrics) {
        let isNearBottom = metrics.isNearBottom
        let wasNearBottom = isScrolledNearBottom
        isScrolledNearBottom = isNearBottom
        handleFollowEvent(.contentScrolled(
            isAtBottom: ChatScrollPolicy.isAtBottom(distanceFromBottom: metrics.distanceFromBottom),
            isUserScrolling: metrics.isUserInteracting,
            movedAwayFromBottom: metrics.movedAwayFromBottom || (isDisclosureSettling && !isNearBottom),
            wasNearBottom: wasNearBottom || isDisclosureSettling
        ))
    }

    private func prepareTranscriptForExplicitSend() {
        handleFollowEvent(.reset)
    }

    private func beginEditMessage(_ context: MessageActionContext) {
        editDraft = context.copyText
        editContext = context
        let messagesAfter = transcriptMessagesAfter(context)
        if messagesAfter > 0 {
            showEditDiscardConfirmation = true
        } else {
            showEditSheet = true
        }
    }

    private func handleQueuedPromptAction(rowID: String, action: HermesQueuedPrompt.Action) {
        guard let prompt = viewModel.queuedPrompt(rowID: rowID) else { return }
        switch action {
        case .edit:
            queuedPromptDraft = prompt.rawText
            editingQueuedPrompt = prompt
        case .steerNow: Task { await viewModel.steerQueuedPrompt(prompt) }
        case .delete: Task { await viewModel.deleteQueuedPrompt(prompt) }
        }
    }

    private func submitEdit(_ context: MessageActionContext) async {
        editContext = nil
        showEditDiscardConfirmation = false

        let success = await viewModel.editMessage(context, newText: editDraft, modelContext: modelContext)

        if success {
            editDraft = ""
        }
        if let unsent = viewModel.takeUnsentHermesEdit() {
            restoreUnsentEdit(unsent)
            editDraft = ""
        }
    }

    private func beginRegenerateResponse(_ context: MessageActionContext) {
        regenerateContext = context
        let messagesAfter = transcriptMessagesAfter(context)
        if messagesAfter > 0 {
            showRegenerateDiscardConfirmation = true
        } else {
            Task { await submitRegenerate(context) }
        }
    }

    private func submitRegenerate(_ context: MessageActionContext) async {
        regenerateContext = nil
        showRegenerateDiscardConfirmation = false

        _ = await viewModel.regenerateAssistantResponse(context, modelContext: modelContext)
        if let unsent = viewModel.takeUnsentHermesEdit() { restoreUnsentEdit(unsent) }
    }

    private func restoreUnsentEdit(_ text: String) {
        let draft = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : "\(draftMessage)\n\n\(text)"
        draftMessage = draft
        persistDraftEdit(draft)
    }

    private var editDiscardWarningMessage: String {
        guard let context = editContext else { return "" }
        let messagesAfter = transcriptMessagesAfter(context)
        return withHermesCutNote(String(localized: "Editing this message will discard \(messagesAfter) later messages."))
    }

    private var regenerateDiscardWarningMessage: String {
        guard let context = regenerateContext else { return "" }
        let messagesAfter = transcriptMessagesAfter(context)
        return withHermesCutNote(String(localized: "Regenerating this response will discard \(messagesAfter) later messages."))
    }

    private func withHermesCutNote(_ warning: String) -> String {
        guard isHermesSession else { return warning }
        return warning + "\n\n" + String(localized: "The Hermes host removes them for every app. It can't be undone.")
    }

    private var profileSwitchWarningMessage: String {
        guard let profile = pendingProfileSelection else {
            return String(localized: "Switching profiles starts a separate session so this transcript is not retagged.")
        }

        return String(localized: "Switch to \(profile.displayName) and start a new session. This keeps the current transcript on its original profile.")
    }

    private func transcriptMessagesAfter(_ context: MessageActionContext) -> Int {
        viewModel.transcriptMessagesAfter(context)
    }
}

struct ChatToolbarTitleLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(AppFont.subheadline(weight: .semibold))
                .foregroundStyle(.appPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            if showsSubtitle, let subtitle {
                Text(subtitle)
                    .font(AppFont.caption2())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var showsSubtitle: Bool {
        !dynamicTypeSize.isAccessibilitySize
    }

    private var accessibilityLabel: String {
        guard let subtitle else { return title }
        return "\(title), \(subtitle)"
    }
}

struct ChatToolbarActionCluster<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 4) {
            content
        }
        .frame(minHeight: 44)
        .modifier(LegacyToolbarClusterStyle())
        .accessibilityElement(children: .contain)
    }
}

private struct LegacyToolbarClusterStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content
                .padding(.horizontal, 4)
                .background(
                    Color(.appSurface).opacity(colorScheme == .dark ? 0.24 : 0.42),
                    in: Capsule()
                )
                .adaptiveGlass(
                    isInteractive: false,
                    fallbackMaterial: .ultraThinMaterial,
                    in: Capsule()
                )
                .clipShape(Capsule())
                .overlay {
                    Capsule()
                        .stroke(Color(.appSeparator).opacity(colorScheme == .dark ? 0.38 : 0.24), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
        }
    }
}

struct ChatToolbarActionSlot<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .labelStyle(.iconOnly)
            .font(AppFont.body())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

enum ChatToolbarSubtitleResolver {
    static func subtitle(workspacePath: String?, profileTitle: String?) -> String? {
        let workspace = workspacePath?.nonEmpty?.lastPathComponentFallback
        let profile = profileTitle?.nonEmpty.flatMap { $0 == "Profile" ? nil : $0 }
        let parts = [workspace, profile].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct PendingClearConfirmation: Equatable {
    let draft: String
    let draftRevision: Int
}

private struct ClearConversationAlertModifier: ViewModifier {
    @Binding var pending: PendingClearConfirmation?
    let onConfirm: (PendingClearConfirmation) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Clear Conversation?",
            isPresented: Binding(isPresenting: $pending)
        ) {
            Button("Cancel", role: .cancel) {
                pending = nil
            }
            Button("Clear", role: .destructive) {
                guard let confirmed = pending else { return }
                AppHaptics.play(.warning)
                pending = nil
                onConfirm(confirmed)
            }
        } message: {
            Text("This deletes every message in this conversation on the server. It cannot be undone.")
        }
    }
}

private struct StopConfirmationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let discardsQueuedPrompts: Bool
    let onStop: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Stop this response?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Stop", role: .destructive, action: onStop)
            Button("Cancel", role: .cancel) {}
        } message: {
            if discardsQueuedPrompts {
                Text("Queued messages are discarded and the pending approval is denied.")
            } else {
                Text("The pending approval is denied.")
            }
        }
    }
}

private struct PastedFile {
    let data: Data
    let filename: String
}

private enum PastedFileError: LocalizedError {
    case unreadableURL
    case unreadableImage
    case fileTooLarge(filename: String)

    var errorDescription: String? {
        switch self {
        case .unreadableURL:
            String(localized: "Could not read the pasted file.")
        case .unreadableImage:
            String(localized: "Could not read the pasted image.")
        case .fileTooLarge(let filename):
            PendingAttachment.uploadTooLargeMessage(filename: filename)
        }
    }
}

private extension SlashCommandExecutionResult {
    var isSuccessfulSubmission: Bool {
        switch self {
        case .executed, .openedSession, .openedHermesSession, .replacedHermesSession, .openedHermesSessionList:
            true
        case .sendAsMessage, .unsupported, .needsSubArg, .notDelivered, .prefill:
            false
        }
    }
}

private struct ChatDraftSyncModifier: ViewModifier {
    let pendingAttachments: [PendingAttachment]
    let composerSettings: ChatDraftSettings
    let onAttachmentsChange: () -> Void
    let onSettingsChange: (ChatDraftSettings) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: pendingAttachments) { _, _ in
                onAttachmentsChange()
            }
            .onChange(of: composerSettings) { _, newSettings in
                onSettingsChange(newSettings)
            }
    }
}

struct ChatNavigationBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content
                .toolbarBackground(Color(uiColor: .appCanvas), for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

struct HermesModelConfirmationModifier: ViewModifier {
    let controls: BotChatControls?
    let isActive: () -> Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Change chat model?", isPresented: .constant(isActive() && controls?.confirmation != nil),
                                   titleVisibility: .visible) {
            if let controls, let confirmation = controls.confirmation {
                Button("Change model") {
                    controls.cancelConfirmation()
                    Task { await controls.confirm(confirmation) }
                }
                .disabled(!controls.mayChangeModel)
            }
            Button("Cancel", role: .cancel) { controls?.cancelConfirmation() }
        } message: {
            if let confirmation = controls?.confirmation { Text(confirmation.message) }
        }
    }
}

private struct HermesAutomationConfirmationModifier: ViewModifier {
    let sideTasks: HermesChatSideTasks?
    let onConfirm: (BotSessionControl) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Change session control?", isPresented: Binding(
            get: { sideTasks?.pendingAutomation != nil },
            set: { if !$0 { sideTasks?.cancelAutomation() } }
        ), titleVisibility: .visible) {
            if let control = sideTasks?.pendingAutomation {
                Button(control.actionTitle) { onConfirm(control) }
            }
            Button("Cancel", role: .cancel) { sideTasks?.cancelAutomation() }
        } message: {
            if let control = sideTasks?.pendingAutomation { Text(control.consequence) }
        }
    }
}

private struct HermesPersonalityConfirmationModifier: ViewModifier {
    let settings: HermesChatSettings?
    let profile: String
    let onConfirm: (String) -> Void

    func body(content: Content) -> some View {
        let clears = settings?.pendingPersonality == "none"
        let title: LocalizedStringKey = clears ? "Clear the personality for \(profile)?" : "Change the personality for \(profile)?"
        let confirm: LocalizedStringKey = clears ? "Clear" : "Change"
        let message: LocalizedStringKey = clears
            ? "New chats in \(profile) start without one on every device, and this chat switches now."
            : "New chats in \(profile) use it on every device, and this chat switches now."
        content.alert(
            title,
            isPresented: Binding(
                get: { settings?.pendingPersonality != nil },
                set: { if !$0 { settings?.cancelPersonality() } }
            )
        ) {
            Button("Cancel", role: .cancel) { settings?.cancelPersonality() }
            if let name = settings?.pendingPersonality {
                Button(confirm) {
                    settings?.cancelPersonality()
                    onConfirm(name)
                }
            }
        } message: {
            Text(message)
        }
    }
}

private struct HermesRollbackConfirmationModifier: ViewModifier {
    let pending: HermesRollbackRequest?
    let onCancel: () -> Void
    let onConfirm: (HermesRollbackRequest) -> Void

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: pending.map { String(localized: "Restore checkpoint \($0.checkpoint.number)?") } ?? ""),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { onCancel() } }),
            presenting: pending
        ) { request in
            Button("Cancel", role: .cancel) { onCancel() }
            Button("Restore", role: .destructive) { onConfirm(request) }
        } message: { request in
            Text(verbatim: Self.message(request))
        }
    }

    private static func message(_ request: HermesRollbackRequest) -> String {
        let checkpoint = [ChatViewModel.checkpointTime(request.checkpoint.timestamp), request.checkpoint.message]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let consequence = request.filePath.map {
            String(localized: "\($0) goes back to how it was at this checkpoint. Its current content is overwritten.")
        } ?? String(localized: "Files the agent changed since this checkpoint go back to how they were. Edits you made yourself are kept. If the newest turn made these changes, it is removed from the chat.")
        return checkpoint.isEmpty ? consequence : "\(checkpoint)\n\n\(consequence)"
    }
}

private struct HermesFilePreviewItem: Identifiable {
    let id = UUID()
    let reference: TranscriptMediaReference
    var name: String? = nil
    var isSentAttachment = false
}
