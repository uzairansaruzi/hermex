import PhotosUI
import SwiftUI
import UIKit

struct ComposerRetryableStatus {
    let message: String
    let onRetry: () -> Void
}

private struct ComposerStatusView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String
    let isError: Bool
    let onRetry: (() -> Void)?
    let fixPrompt: String?
    let onCancel: (() -> Void)?
    let onFix: (() -> Void)?
    let onDismiss: (() -> Void)?
    let hasFailedAttachment: Bool
    @State private var didCopyFixPrompt = false

    var body: some View {
        let layout = (fixPrompt != nil || onCancel != nil) && dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            Text(text)
                .font(AppFont.caption())
                .foregroundStyle(textColor)
                .lineLimit(onCancel != nil ? 2 : hasFailedAttachment ? 3 : nil)
                .truncationMode(.middle)
                .accessibilityLabel(Text(text))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let onRetry {
                Button("Retry", action: onRetry)
                    .font(AppFont.caption(weight: .semibold))
                    .buttonStyle(.borderless)
            }

            if let onCancel {
                Button("Cancel", action: onCancel)
                    .font(AppFont.caption(weight: .semibold))
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }

            if let onFix {
                Button("Fix on This Phone", action: onFix)
                    .font(AppFont.caption(weight: .semibold))
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let fixPrompt {
                fixPromptButton(fixPrompt)
            }

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(AppFont.caption(weight: .bold))
                        .foregroundStyle(textColor)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(borderColor, lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
        .onChange(of: text) { didCopyFixPrompt = false }
    }

    private func fixPromptButton(_ prompt: String) -> some View {
        Button {
            UIPasteboard.general.string = prompt
            didCopyFixPrompt = true
            AccessibilityNotification.Announcement(String(localized: "Fix prompt copied")).post()
        } label: {
            if didCopyFixPrompt {
                Label("Copied", systemImage: "checkmark")
                    .labelStyle(.titleAndIcon)
            } else {
                Text("Copy fix prompt")
            }
        }
        .font(AppFont.caption(weight: .semibold))
        .buttonStyle(.borderless)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(didCopyFixPrompt ? Text("Fix prompt copied") : Text("Copy fix prompt"))
        .accessibilityHint(Text("Copies a prompt that asks your Hermes agent to restart Hermes WebUI."))
    }

    private var textColor: Color {
        isError ? Color(.appText) : Color(.appTextSecondary)
    }

    private var backgroundColor: Color {
        isError ? Color.red.opacity(0.08) : Color(.appSurface)
    }

    private var borderColor: Color {
        isError ? Color.red.opacity(0.25) : Color(.appSeparator).opacity(0.25)
    }
}

private struct ComposerQuoteDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let quote: ComposerQuote
    let onRemove: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: quote.text)
                    .font(AppFont.body())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .themedPageBackground()
            .navigationTitle("Quoted passage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Remove Quote", systemImage: "trash", role: .destructive, action: onRemove)
                        .labelStyle(.iconOnly)
                }
            }
        }
    }
}

struct ComposerFollowUp {
    let id: UUID
    let title: String
    let isSending: Bool
    let waitsForResponse: Bool
    let onCancel: () -> Void
}

private struct ComposerFollowUpStrip: View {
    let followUp: ComposerFollowUp
    let isDictating: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left")
                .font(AppFont.caption(weight: .semibold))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)

            Text("Following up: \(followUp.title)")
                .font(AppFont.footnote(weight: .semibold))
                .foregroundStyle(.appPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: followUp.onCancel) {
                Image(systemName: "xmark")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.chatTactile(.icon))
            .disabled(followUp.isSending || isDictating)
            .accessibilityLabel("Cancel")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
    }
}

struct MessageComposerView: View {
    @Environment(\.composerViewportIsShort) private var viewportIsShort
    @Environment(\.composerViewportHeight) private var viewportHeight
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .subheadline) private var noticeHeight = ChatComposerMetrics.actionSize
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(HeaderLogoColor.storageKey) private var headerLogoColorHex = HeaderLogoColor.defaultHex
    @AppStorage(PrimaryActionTintSettings.isEnabledKey) private var tintsPrimaryActions = false
    @AppStorage(AppAppearanceSettings.accentHexKey) private var accentHex: String?
    @AppStorage(SessionChatPreferences.showsPromptCacheTimerKey) private var showsPromptCacheTimer = false
    @ScaledMetric(relativeTo: .body) private var actionIconSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var plusIconSize: CGFloat = 20

    private let circleSize = ChatComposerMetrics.actionSize
    private let pillInset = ChatComposerMetrics.pillInset

    var followUp: ComposerFollowUp?
    @Binding var draftMessage: String
    @Binding var quotes: [ComposerQuote]
    @Binding var isFocused: Bool
    let isSending: Bool
    let isCompressingSession: Bool
    let isWaitingForStream: Bool
    let isCancellingStream: Bool
    let access: ChatComposerAccess
    let errorMessage: String?
    let errorFixPrompt: String?
    let onFixError: (() -> Void)?
    let configurationErrorMessage: String?
    let contextWindowSnapshot: ContextWindowSnapshot?
    var promptCacheWarmUntil: Date? = nil
    var loadContextBreakdown: (() async -> HermesContextBreakdown?)? = nil
    let gitViewModel: GitWorkspaceAvailabilityViewModel
    let modelGroups: [ModelCatalogGroup]
    let selectedModelID: String?
    let selectedModelProviderID: String?
    let selectedModelTitle: String
    let workspaceRoots: [WorkspaceRoot]
    let selectedWorkspacePath: String?
    let workspaceSuggestions: [String]
    let workspaceManagementServer: URL?
    let personalitySuggestions: [String]
    let skillSuggestions: [SkillSlashSuggestion]
    let hasLoadedSkillSuggestions: Bool
    let agentCommands: [AgentCommand]
    let profileOptions: [ProfileSummary]
    let isSingleProfileMode: Bool
    let selectedProfileName: String?
    let selectedProfileTitle: String
    let selectedReasoningEffort: String?
    let supportedReasoningEfforts: [String]?
    let supportsReasoningEffort: Bool?
    let showsReasoningControl: Bool
    let isUpdatingConfiguration: Bool
    let pendingAttachments: [PendingAttachment]
    var attachmentTransfer: AttachmentTransfer?
    var sendingAttachmentIDs: Set<UUID> = []
    let isUploadingAttachment: Bool
    let isSendingVoiceNote: Bool
    let autoStartsVoiceInput: Bool
    let apiClient: APIClient?
    let sessionID: String?
    let server: URL
    let searchFilePaths: ((String) async -> Void)?
    let chipFilePaths: Set<String>
    var botMentions: BotMentions? = nil
    var mentionAvatars: [String: UIImage] = [:]
    var sessionReferences: HermesSessionReferences?
    var onOpenSessionReference: (HermesSessionReference) -> Void = { _ in }
    var offersGitReferences = false
    var checkGitReferences: (() async -> Void)?
    let filePathSearch: ComposerFilePathSearch
    let uploadAttachmentErrorMessage: String?
    let steerFailure: ComposerRetryableStatus?
    let streamingSendBehavior: StreamingSendBehavior
    let onSend: (StreamingSendBehavior?) -> Void
    let onSendVoiceNote: (Data, String) -> Void
    let onCancel: () -> Void
    let onSelectModel: (ModelCatalogOption) -> Void
    let onModelPickerOpen: () async -> Void
    let onSelectReasoningEffort: (String) async -> Bool
    let onLoadWorkspaceSuggestions: (String) async -> Void
    let onWorkspaceRegistryChanged: () async -> Void
    let onLoadPersonalitySuggestions: () async -> Void
    let onLoadSkillSuggestions: () async -> Void
    let onSelectWorkspace: (String) async -> Void
    let onSelectProfile: (ProfileSummary) -> Void
    let onHeightChange: (_ height: CGFloat, _ isResting: Bool) -> Void
    let onPhotoMediaSelected: ([HermexPickedMedia]) -> Void
    let onFileURLsSelected: ([URL]) -> Void
    let onAttach: (ComposerDropRoute) -> Void
    let onRemoveAttachment: (UUID) -> Void
    let onPreviewAttachment: (PendingAttachment) -> Void
    let onDismissUploadAttachmentError: () -> Void
    let onDismissError: (() -> Void)?
    let onSelectFileReference: (String) -> Void
    let onFileReferenceCandidatesChange: (String) async -> Void
    let onDraftEdit: (String) -> Void
    var recallLastSentText: (() -> String?)? = nil
    var onPasteLargeText: ((String) -> Void)? = nil
    let onOpenFileReference: (String) -> Void
    let onOpenGitBranches: () -> Void
    let onSelectGitBranch: (GitCheckoutTarget) -> Void
    let onRefreshGitBranches: () -> Void
    var showsSessionControls = true
    var slashScope = SlashCommandScope.webui
    var hostSlashCompletion: HermesSlashCompletion?
    var onCompleteHostSlashArgument: (String?) async -> Void = { _ in }
    var showsModelAndProfileControls = false
    var onFindInChat: ((ChatFind.Mode) -> Void)?
    var configurationNotice: String?
    var sentReasoningEffort: String?
    var fastMode: Bool?
    var mayChangeFastMode = false
    var onSelectFastMode: (Bool) -> Void = { _ in }
    var isChatSettingsPresented: Binding<Bool> = .constant(false)
    var promptJump: HermesPromptJump?
    @Bindable var modelSelector: ComposerModelSelector
    var modelConfirmationControls: BotChatControls?
    var approvals: ComposerApprovals?
    var onSetYolo: (Bool) -> Void = { _ in }
    var onSelectApprovalMode: (HermesApprovalMode) -> Void = { _ in }
    var showsNewChatControls = false
    var canShowStartMark = false
    var firstPrompts: [HermesAgentPrompt] = []
    var uploadsAttachmentsOnSend = false
    var onCancelAttachmentUpload: (() -> Void)?
    var hermesTranscriber: ComposerTranscriber?
    var hermesLiveTranscriber: ComposerLiveTranscriber?
    var editorPosition: Binding<ComposerEditorPosition?>?

    @State private var textInputHeight: CGFloat = 22
    @State private var composerSelection = ComposerSelection()
    @State private var expandsDraft = false
    @State private var toolSearch: ComposerToolSearch?
    @State private var dismissedSuggestionsAnchor: SuggestionAnchor?
    @State private var mentionHighlight: (row: BotAtPanelSection.RowID, search: MentionSearch)?
    @State private var noticeMessage: String?
    @State private var showsWorkspaceSheet = false
    @State private var showsGitBranchPicker = false
    @State private var afterChatSettingsDismiss: (() -> Void)?
    @State private var optimisticWorkspacePath: String?
    @State private var modelsByKey: [ModelFavoriteKey: ModelCatalogOption] = [:]
    @State private var favoriteModelKeys: [ModelFavoriteKey] = []
    @State private var recentModelKeys: [ModelFavoriteKey] = []
    @State private var keyboardIsVisible = false
    @State private var isCardOpen = false
    @State private var cardFallback: DispatchWorkItem?
    @State private var shouldRestoreFocusAfterPresentation = false
    @State private var selectedQuote: ComposerQuote?
    @State private var choosingSendBehavior = false
    @State private var sendHold = ChatComposerSendHold()
    @State private var sendHoldWorkItem: DispatchWorkItem?
    @GestureState private var isPressingSend = false

    @State private var showMediaPicker = false
    @State private var pendingAttachmentSource: HermexAttachmentSource?
    @State private var showPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var photoImportError: String?
    @State private var showFileImporter = false
    @State private var voiceInput = ComposerVoiceInputController()
    @State private var restoresFocusAfterDictation = false
    @State private var voiceNoteRecorder = ComposerVoiceNoteRecorder()
    @State private var voiceNoteStart: Task<Void, Never>?
    @State private var voiceNoteCancelArmed = false
    @State private var voiceNoteIsHeld = true
    @State private var didAutoStartVoiceInput = false
    @AppStorage(ComposerSTTProviderPreference.storageKey) private var sttProviderPreference = ComposerSTTProviderPreference.defaultValue
    @AppStorage(SectionVisibilitySettings.chatGitKey) private var showsGitControls = true

    private var isReadOnly: Bool {
        !access.allowsEditing
    }

    private var holdsHostControls: Bool {
        !access.allowsHostControls
    }

    private var slashTrigger: ComposerSlashTrigger? {
        guard !areSuggestionsDismissed else { return nil }
        return ComposerSlashTrigger.detect(in: draftMessage, selection: composerSelection.range, scope: slashScope)
    }

    private struct SuggestionAnchor: Equatable {
        let draft: String
        let caret: NSRange
    }

    private var areSuggestionsDismissed: Bool {
        toolSearch != nil || isDictating || dismissedSuggestionsAnchor == SuggestionAnchor(draft: draftMessage, caret: composerSelection.range)
    }

    private var hostSlashArgumentText: String? {
        guard !holdsHostControls, fileTrigger == nil, let trigger = slashTrigger, trigger.startsDraft,
              ParsedSlashQuery(query: trigger.text, scope: slashScope).isHostArgumentMode else { return nil }
        return trigger.text
    }

    private var fileTrigger: ComposerFileTrigger? {
        guard !holdsHostControls, !areSuggestionsDismissed, searchFilePaths != nil || showsMentionSections,
              let trigger = ComposerFileTrigger.detect(in: draftMessage, selection: composerSelection.range),
              !showsMentionSections || !trigger.text.hasPrefix(HermesSessionReference.marker) else {
            return nil
        }
        return trigger
    }

    private var showsMentionSections: Bool { botMentions != nil || sessionReferences != nil }

    private struct MentionSearch: Equatable {
        let query: String
        let location: Int
        let fileScope: Int
    }

    private var mentionSearch: MentionSearch? {
        guard showsMentionSections, let fileTrigger else { return nil }
        return MentionSearch(query: fileTrigger.query, location: fileTrigger.range.location, fileScope: filePathSearch.scopeRevision)
    }

    private var gitReferenceCheck: [Int]? {
        guard showsGitControls, checkGitReferences != nil, let mentionSearch else { return nil }
        return [mentionSearch.location, mentionSearch.fileScope]
    }

    private func gitReferences(matching query: String) -> [HermesGitReference] {
        offersGitReferences && showsGitControls ? HermesGitReference.matching(query) : []
    }

    private func searchMentions(_ query: String) async {
        async let files: Void? = searchFilePaths?(query)
        await sessionReferences?.search(query)
        _ = await files
    }

    private var showsFileAutocomplete: Bool {
        fileQuery != nil
    }

    private var fileQuery: String? {
        if let toolSearch { return toolSearch.tool == .files ? toolSearch.query : nil }
        return fileTrigger?.query
    }

    private var slashQuery: String? {
        if let toolSearch { return toolSearch.tool == .files ? nil : toolSearch.query }
        guard fileTrigger == nil else { return nil }
        return slashTrigger?.panelQuery(scope: slashScope, skills: skillSuggestions,
                                        hasLoadedSkills: hasLoadedSkillSuggestions, hostCompletion: hostSlashCompletion)
    }

    private var showsSlashAutocomplete: Bool {
        slashQuery != nil
    }

    private var showsSlashAutocompleteSkillsOnly: Bool {
        if let toolSearch { return toolSearch.tool == .skills }
        return !(slashTrigger?.startsDraft ?? true)
    }

    private func editDraft(_ text: String) {
        draftMessage = text
        onDraftEdit(text)
    }

    private func pickCompletion(_ replacement: String) {
        if let search = toolSearch {
            guard search.tool != .files else { return }
            finishToolSearch(inserting: replacement)
        } else if let trigger = slashTrigger {
            let completed = trigger.applying(replacement, to: draftMessage)
            editDraft(completed.draft)
            composerSelection = composerSelection.moved(to: completed.selection)
            AppHaptics.play(.selection)
        }
    }

    private var mentionSections: [BotAtPanelSection] {
        guard let mentionSearch else { return [] }
        return BotAtPanelSection.sections(
            botCompletions: botMentions?.completions(query: mentionSearch.query) ?? [],
            gitReferences: gitReferences(matching: mentionSearch.query),
            sessionMatches: sessionReferences?.matches(for: mentionSearch.query) ?? [],
            fileMatches: filePathSearch.matches, isLoadingFiles: filePathSearch.isLoading
        )
    }

    private func highlightedMention(in sections: [BotAtPanelSection]) -> BotAtPanelSection.RowID? {
        guard let mentionHighlight, mentionHighlight.search == mentionSearch,
              sections.contains(where: { $0.rowIDs.contains(mentionHighlight.row) }) else { return nil }
        return mentionHighlight.row
    }

    private func moveMentionHighlight(by step: Int) {
        let sections = mentionSections
        guard let mentionSearch,
              let row = sections.row(after: highlightedMention(in: sections), movingBy: step) else { return }
        mentionHighlight = (row, mentionSearch)
    }

    private func acceptHighlightedMention() {
        let sections = mentionSections
        guard let row = highlightedMention(in: sections) else { return }
        for section in sections {
            switch section {
            case .bots(let completions): completions.first { .bot($0.id) == row }.map(applyBotCompletion)
            case .git(let references): references.first { .git($0) == row }.map(applyGitCompletion)
            case .sessions(let cards): cards.first { .session($0.id) == row }.map(applySessionCompletion)
            case .files(let matches): matches.first { .file($0.id) == row }.map(applyFileCompletion)
            }
        }
    }

    private func applyBotCompletion(_ item: BotMentions.Completion) {
        guard let trigger = fileTrigger else { return }
        let completed = trigger.applying("@" + item.tag + " ", to: draftMessage)
        editDraft(completed.draft)
        composerSelection = composerSelection.moved(to: completed.selection)
        AppHaptics.play(.selection)
    }

    private func applyGitCompletion(_ reference: HermesGitReference) {
        guard let trigger = fileTrigger, gitReferences(matching: trigger.query).contains(reference) else { return }
        let completed = trigger.applying(reference.rawValue + " ", to: draftMessage)
        editDraft(completed.draft)
        composerSelection = composerSelection.moved(to: completed.selection)
        AppHaptics.play(.selection)
    }

    private var mentionAutocomplete: some View {
        let sections = mentionSections
        return Group {
            if !sections.isEmpty {
                BotAtAutocompleteView(
                    sections: sections, avatars: mentionAvatars, highlighted: highlightedMention(in: sections),
                    onSelectBot: applyBotCompletion,
                    onSelectGit: applyGitCompletion,
                    onSelectSession: applySessionCompletion,
                    onSelectFile: applyFileCompletion
                )
            }
        }
    }

    private func applySessionCompletion(_ card: HermesSessionCard) {
        guard let trigger = fileTrigger, let sessionReferences,
              let card = sessionReferences.matches(for: trigger.query).first(where: { $0.id == card.id }) else { return }
        let completed = trigger.applying(sessionReferences.reference(to: card).source + " ", to: draftMessage)
        editDraft(completed.draft)
        composerSelection = composerSelection.moved(to: completed.selection)
        AppHaptics.play(.selection)
    }

    private func applyFileCompletion(_ match: ComposerFilePathSearch.Match) {
        if let search = toolSearch {
            guard search.tool == .files, searchFilePaths != nil, filePathSearch.matches.contains(match) else { return }
            if match.isDirectory {
                toolSearch?.text = "\(match.path)/"
            } else {
                finishToolSearch(inserting: "@\(match.path) ", filePath: match.path)
            }
            return
        }
        guard let trigger = fileTrigger else { return }

        let completed = trigger.applying(
            match.isDirectory ? "@\(match.path)/" : "@\(match.path) ",
            to: draftMessage
        )
        editDraft(completed.draft)
        composerSelection = composerSelection.moved(to: completed.selection)

        if !match.isDirectory {
            onSelectFileReference(match.path)
        }
        AppHaptics.play(.selection)
    }

    private var parsedSlashQuery: ParsedSlashQuery {
        ParsedSlashQuery(query: slashQuery ?? "", scope: slashScope)
    }

    private struct SlashSuggestionLoad: Hashable {
        enum List: Hashable {
            case skills
            case personalities
            case workspaces(String)
        }

        let list: List?
        let isOffline: Bool
    }

    private var slashSuggestionList: SlashSuggestionLoad.List? {
        guard showsSlashAutocomplete, toolSearch == nil else { return nil }
        guard parsedSlashQuery.isSubArgMode, let command = parsedSlashQuery.command else { return .skills }

        switch command.subArgs {
        case .workspaces:
            return .workspaces(parsedSlashQuery.argQuery)
        case .personalities:
            return .personalities
        case .skills:
            return .skills
        case .models, .reasoningLevels, .goalActions, .none:
            return nil
        }
    }

    @ViewBuilder private var suggestions: some View {
        if mentionSearch != nil {
            mentionAutocomplete
        } else if let fileQuery, let searchFilePaths {
            FilePathAutocompleteView(
                query: fileQuery,
                search: filePathSearch,
                load: searchFilePaths,
                onSelect: applyFileCompletion
            )
        } else if let slashQuery {
            SlashCommandAutocompleteView(
                query: slashQuery,
                selectedModelID: selectedModelID,
                modelGroups: modelGroups,
                workspaceRoots: workspaceRoots,
                workspaceSuggestions: workspaceSuggestions,
                personalitySuggestions: personalitySuggestions,
                skillSuggestions: toolSearch?.tool == .commands ? [] : skillSuggestions,
                agentCommands: agentCommands,
                skillsOnly: showsSlashAutocompleteSkillsOnly,
                selectedReasoningEffort: selectedReasoningEffort,
                scope: slashScope,
                prioritizesSetup: toolSearch?.tool == .commands && showsNewChatControls,
                reasoningLevels: slashScope.isHermes
                    ? supportedReasoningEfforts ?? [] : SlashCommandCatalog.reasoningLevels,
                hostCompletion: hostSlashCompletion,
                onPick: pickCompletion
            )
        }
    }

    private var availableTools: [ComposerTool] {
        guard showsModelAndProfileControls, access.allowsHostControls, !isDictating, !voiceNoteRecorder.isRecording else { return [] }
        var tools: [ComposerTool] = []
        if !agentCommands.isEmpty || !slashScope.builtins.isEmpty { tools.append(.commands) }
        if !skillSuggestions.isEmpty { tools.append(.skills) }
        if searchFilePaths != nil { tools.append(.files) }
        return tools
    }

    private var hasUntouchedDraft: Bool {
        showsSetupControls && draftMessage.isEmpty && quotes.isEmpty && pendingAttachments.isEmpty && composerStatus == nil
    }

    private var showsStartTools: Bool { hasUntouchedDraft && !availableTools.isEmpty }

    private var showsFirstPrompts: Bool {
        hasUntouchedDraft && !firstPrompts.isEmpty && followUp == nil && !viewportIsShort
    }

    private func draft(_ prompt: HermesAgentPrompt) {
        guard showsFirstPrompts else { return }
        editDraft(prompt.text)
        composerSelection = composerSelection.moved(to: NSRange(location: prompt.text.utf16.count, length: 0))
        isCardOpen = true
        isFocused = true
        AppHaptics.play(.selection)
    }

    private var startTools: some View {
        ComposerToolButtons(tools: availableTools, onSelect: startSearch)
    }

    private func startSearch(_ tool: ComposerTool) {
        guard availableTools.contains(tool) else { return }
        toolSearch = ComposerToolSearch(tool: tool, draft: draftMessage, selection: composerSelection.range)
        isFocused = false
    }

    private func finishToolSearch(inserting token: String? = nil, filePath: String? = nil) {
        guard let search = toolSearch else { return }
        toolSearch = nil
        guard !isReadOnly, search.draft == draftMessage else { return }
        if let token, availableTools.contains(search.tool), let result = search.inserting(token, into: draftMessage) {
            editDraft(result.draft)
            composerSelection = composerSelection.moved(to: result.selection)
            if let filePath { onSelectFileReference(filePath) }
            AppHaptics.play(.selection)
        } else {
            composerSelection = composerSelection.moved(to: search.selection)
        }
        isCardOpen = true
        isFocused = true
    }

    private var composerContent: some View {
        VStack(spacing: 0) {
            if let search = toolSearch {
                VStack(spacing: 0) {
                    suggestions
                        .environment(\.showsComposerShortcutSearch, true)
                        .layoutPriority(-1)
                    Divider()
                    ComposerToolField(
                        search: search,
                        text: Binding(get: { toolSearch?.text ?? "" }, set: { toolSearch?.text = $0 }),
                        onClose: { finishToolSearch() }
                    )
                }
                .modifier(ChatComposerSurfaceStyle(isExpanded: true))
            } else {
                suggestions
                    .padding(.bottom, 6)
                    .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                    .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsSlashAutocomplete)
                    .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsFileAutocomplete)
                    .layoutPriority(-1)

                if showsSetupControls {
                    if showsFirstPrompts {
                        ComposerFirstPrompts(prompts: firstPrompts, onSelect: draft)
                            .padding(.horizontal, -13)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                    if showsStartTools { startTools }
                    newChatControls
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.bottom, 4)
                        .transition(.opacity)
                }
            }

            composerSurface
                .frame(height: toolSearch == nil ? nil : 0)
                .opacity(toolSearch == nil ? 1 : 0)
                .allowsHitTesting(toolSearch == nil)
                .accessibilityHidden(toolSearch != nil)
                .preference(key: ComposerHidesResponseStop.self, value: toolSearch != nil || isDictating)
        }
    }

    private var composerWithLifecycle: some View {
        VStack(spacing: 6) {
            if voiceNoteRecorder.isRecording {
                ComposerVoiceRecordingBar(
                    elapsed: voiceNoteRecorder.elapsed,
                    isCancelArmed: voiceNoteCancelArmed,
                    isHeld: voiceNoteIsHeld,
                    onStop: { finishVoiceNote(translationHeight: 0) },
                    onCancel: cancelVoiceNote
                )
                .padding(.horizontal, 16)
            } else if let voiceNoteStatus {
                ComposerVoiceStatusView(status: voiceNoteStatus, onDismiss: voiceNoteRecorder.dismissError)
            } else if let voiceStatus {
                ComposerVoiceStatusView(status: voiceStatus, onDismiss: voiceInput.dismissError)
            } else if let composerStatus {
                ComposerStatusView(
                    text: composerStatus.text,
                    isError: composerStatus.isError,
                    onRetry: composerStatus.onRetry,
                    fixPrompt: composerStatus.fixPrompt,
                    onCancel: composerStatus.onCancel,
                    onFix: composerStatus.onFix,
                    onDismiss: composerStatus.onDismiss,
                    hasFailedAttachment: attachmentTransfer?.failed != nil && composerStatus.text == errorMessage
                )
            }

            composerContent
                .padding(.horizontal, 13)
        }
        .animation(isExpanded ? ChatMotion.keyboard(reduceMotion: reduceMotion)
            : ChatMotion.composerChrome(reduceMotion: reduceMotion), value: usesCardLayout)
        .padding(.bottom, keyboardIsVisible || (isFocused && viewportIsShort) ? 10 : 0)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            onHeightChange(height, isResting)
        }
        .background(alignment: .bottom) {
            if keyboardIsVisible {
                LinearGradient(
                    stops: [
                        .init(color: Color(.appCanvas).opacity(0), location: 0),
                        .init(color: Color(.appCanvas), location: 0.8)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 60)
                .allowsHitTesting(false)
            }
        }
        .background {
            if canShowStartMark && showsStartTools && toolSearch == nil && botMentions == nil {
                ComposerStartMark(tint: HeaderLogoColor.color(for: headerLogoColorHex))
            }
        }
        .background {
            HermexKeyboardRetainingOverlay(isPresented: showMediaPicker) {
                HermexAttachmentPickerView(
                    imageCapacity: imageCapacity,
                    onChooseSource: { pendingAttachmentSource = $0 },
                    tools: availableTools,
                    onChooseTool: startSearch,
                    onRecordVoiceNote: isVoiceNoteRecordingDisabled ? nil : { startVoiceNoteRecording(isHeld: false) },
                    onExpand: prepareForComposerPresentation,
                    onAdd: addPhotos,
                    onDismiss: {
                        showMediaPicker = false
                    }
                )
            }
            .frame(width: 0, height: 0)
        }
        .background {
            HermexKeyboardRetainingOverlay(isPresented: choosingSendBehavior) {
                SendChoiceCard(
                    choices: sendChoices,
                    onPick: pickSendBehavior,
                    onDismiss: closeSendChoices
                )
            }
            .frame(width: 0, height: 0)
        }
        .onChange(of: sendChoices) { _, choices in
            guard choices.isEmpty else { return }
            cancelScheduledSendChoices()
            closeSendChoices()
        }
        .onChange(of: areSuggestionsDismissed) { _, dismissed in
            if !dismissed { dismissedSuggestionsAnchor = nil }
        }
        .onChange(of: isPressingSend) { _, isPressing in
            if isPressing {
                scheduleSendChoices()
            } else {
                cancelScheduledSendChoices()
            }
        }
        .task(id: [draftMayReferenceSkill, access.isOffline]) {
            await loadSkillSuggestionsForChipsIfNeeded()
        }
        .task(id: ComposerChipTokenizer.fileReferenceCandidates(in: draftMessage)) {
            await onFileReferenceCandidatesChange(draftMessage)
        }
        .onChange(of: mentionSearch) { mentionHighlight = nil }
        .task(id: mentionSearch) {
            if let mentionSearch { await searchMentions(mentionSearch.query) }
        }
        .task(id: gitReferenceCheck) {
            if gitReferenceCheck != nil { await checkGitReferences?() }
        }
        .onChange(of: HermesSessionReference.references(in: draftMessage, isComplete: !isFocused), initial: true) { _, references in
            sessionReferences?.resolve(references)
        }
        .task(id: SlashSuggestionLoad(list: slashSuggestionList, isOffline: access.isOffline)) {
            await loadSlashSuggestions()
        }
        .task(id: hostSlashArgumentText) {
            await onCompleteHostSlashArgument(hostSlashArgumentText)
        }
        .task(id: AppLock.shared.isLocked) {
            if AppLock.shared.isLocked {
                voiceInput.suspend()
                cancelVoiceNote()
            } else if scenePhase == .active {
                voiceInput.resume()
            }
            autoStartVoiceInputIfNeeded()
        }
        .onChange(of: sessionID) { _, _ in
            pendingAttachmentSource = nil
            showPhotoPicker = false
            selectedPhotos = []
            photoImportError = nil
            restoresFocusAfterDictation = false
            voiceInput.leaveComposer()
            cancelVoiceNote()
            voiceNoteRecorder.dismissError()
            voiceInput.dismissError()
        }
        .onChange(of: followUp?.id) { previousID, id in
            if previousID != nil { voiceInput.endFollowUp() }
            if id != nil { voiceInput.beginFollowUp() }
            let kept = id == nil ? editorPosition?.wrappedValue : nil
            let position = kept?.draft == draftMessage ? kept : nil
            toolSearch = nil
            expandsDraft = position?.expanded == true
            composerSelection = composerSelection.moved(
                to: position?.selection ?? NSRange(location: (draftMessage as NSString).length, length: 0)
            )
        }
        .onChange(of: isDictating) { _, isDictating in
            if !isDictating { restoreFocusAfterDictation() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                if !selectedPhotos.isEmpty {
                    selectedPhotos = []
                    photoImportError = String(localized: "Couldn’t add media")
                }
                voiceInput.suspend()
                cancelVoiceNote()
            } else {
                voiceInput.resume()
                autoStartVoiceInputIfNeeded()
            }
        }
        .onChange(of: voiceNoteRecorder.elapsed) { _, elapsed in
            if voiceNoteRecorder.isRecording, elapsed >= ComposerVoiceNoteRecorder.maximumDuration {
                finishVoiceNote(translationHeight: 0)
            }
        }
        .onChange(of: showsGitBranchPicker) { _, isPresented in
            if isPresented {
                prepareForComposerPresentation()
            } else {
                restoreFocusAfterPresentationDismissalSettles()
            }
        }
        .onChange(of: showMediaPicker) { _, isPresented in
            guard !isPresented else { return }
            guard let source = pendingAttachmentSource else {
                restoreFocusAfterPresentationDismissalSettles()
                return
            }
            pendingAttachmentSource = nil
            prepareForComposerPresentation()
            switch source {
            case .files:
                showFileImporter = true
            case .photos:
                showPhotoPicker = true
            }
        }
    }

    private var imageCapacity: Int {
        max(0, (uploadsAttachmentsOnSend
            ? HermexAttachmentPickerPolicy.maximumBotAttachments
            : HermexAttachmentPickerPolicy.maximumSessionImages) - pendingAttachments.count)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty, !Task.isCancelled else { return }
        photoImportError = nil
        do {
            let media = try await HermexPickedPhotoImporter.prepare(
                items.map { item in { try await item.loadTransferable(type: Data.self) } },
                batchName: "photo_\(Int(Date().timeIntervalSince1970))"
            )
            guard !Task.isCancelled, selectedPhotos == items else { return }
            addPhotos(media)
            selectedPhotos = []
            restoreFocusAfterPresentationDismissalSettles()
        } catch {
            guard !Task.isCancelled, selectedPhotos == items else { return }
            selectedPhotos = []
            photoImportError = error.localizedDescription
        }
    }

    private func addPhotos(_ media: [HermexPickedMedia]) {
        guard !media.isEmpty else { return }
        onPhotoMediaSelected(media)
    }

    var body: some View {
        composerWithLifecycle
        .sheet(isPresented: $modelSelector.isPresented, onDismiss: restoreFocusAfterPresentationIfNeeded) {
            if !modelSelector.showsSettings, let draft = modelSelector.catalog {
                allModelsPicker(draft, onSelect: selectModel)
            } else {
                modelSettingsSheet.preserveNavigationOnResize()
            }
        }
        .onChange(of: modelSelector.isPresented, initial: true) {
            guard modelSelector.isPresented else { return }
            if isFocused { modelSelector.restoresComposerFocus = true }
            shouldRestoreFocusAfterPresentation = modelSelector.restoresComposerFocus
            isFocused = false
        }
        .sheet(isPresented: $showsWorkspaceSheet, onDismiss: restoreFocusAfterPresentationIfNeeded) {
            workspacePickerSheet()
        }
        .sheet(isPresented: isChatSettingsPresented, onDismiss: chatSettingsDidDismiss) {
            chatSettingsSheet.preserveNavigationOnResize()
        }
        .onChange(of: isChatSettingsPresented.wrappedValue) { _, isPresented in
            if isPresented { prepareForComposerPresentation() }
        }
        .sheet(item: $selectedQuote, onDismiss: restoreFocusAfterPresentationIfNeeded) { quote in
            ComposerQuoteDetailView(
                quote: quote,
                onRemove: {
                    removeQuote(quote.id)
                    selectedQuote = nil
                }
            )
            .themedPageBackground()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotos,
            maxSelectionCount: max(1, imageCapacity),
            selectionBehavior: .ordered,
            matching: .images,
            preferredItemEncoding: .current
        )
        .onChange(of: showPhotoPicker) { _, presented in
            if !presented { restoreFocusAfterPresentationDismissalSettles() }
        }
        .task(id: selectedPhotos) { [selectedPhotos] in
            await importPhotos(selectedPhotos)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                onFileURLsSelected(urls)
            case let .failure(error):
                if isFileImporterCancellation(error) {
                    restoreFocusAfterPresentationDismissalSettles()
                    return
                }

                shouldRestoreFocusAfterPresentation = false
                noticeMessage = error.localizedDescription
            }
        }
        .messageAlert("Composer Option", message: $noticeMessage)
        .onChange(of: selectedWorkspacePath) { _, newValue in
            if optimisticWorkspacePath == newValue {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: isUpdatingConfiguration) { _, isUpdating in
            if !isUpdating {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: configurationErrorMessage) { _, newValue in
            if newValue != nil {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: showFileImporter) { _, isPresented in
            if !isPresented {
                restoreFocusAfterPresentationDismissalSettles()
            }
        }
        .onAppear { isCardOpen = isFocused }
        .onChange(of: attachmentTransfer?.currentIndex != nil && dynamicTypeSize.isAccessibilitySize) { _, uploading in
            if uploading { isFocused = false }
        }
        .onChange(of: editorPosition != nil, initial: true) { _, ready in
            guard ready, !isReadOnly, let position = editorPosition?.wrappedValue, position.draft == draftMessage else { return }
            composerSelection = composerSelection.moved(to: position.selection)
            expandsDraft = position.expanded
            if let search = position.search, access.allowsHostControls {
                toolSearch = search
            } else if position.focused, !modelSelector.isPresented {
                isFocused = true
                isCardOpen = true
            }
        }
        .onChange(of: currentEditorPosition) { _, position in
            if let position { editorPosition?.wrappedValue = position }
        }
        .onChange(of: toolSearch != nil && !access.allowsHostControls) { _, invalid in
            if invalid { toolSearch = nil }
        }
        .onChange(of: draftMessage) { _, draft in
            if let toolSearch, toolSearch.draft != draft { self.toolSearch = nil }
        }
        .onChange(of: draftMessage.isEmpty) { _, empty in
            if empty { expandsDraft = false }
        }
        .onChange(of: isFocused) { _, focused in
            cardFallback?.cancel()
            guard focused else {
                if !shouldRestoreFocusAfterPresentation && toolSearch == nil { expandsDraft = false }
                isCardOpen = false
                return
            }
            if keyboardIsVisible || toolSearch != nil {
                toolSearch = nil
                isCardOpen = true
            } else {
                let fallback = DispatchWorkItem { isCardOpen = isFocused }
                cardFallback = fallback
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: fallback)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardIsVisible = true
            cardFallback?.cancel()
            if isFocused { isCardOpen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardIsVisible = false
        }
        .onAppear {
            favoriteModelKeys = ModelFavoritesStore(server: server).favoriteKeys
        }
        .onChange(of: modelGroups, initial: true) {
            modelsByKey = modelGroups.catalogOptionsByFavoriteKey()
        }
        .onChange(of: modelHistoryUpdate, initial: true) {
            recentModelKeys = ModelRecentsStore(server: server).recentKeys
        }
        .onDisappear {
            selectedPhotos = []
            restoresFocusAfterDictation = false
            voiceInput.leaveComposer()
            cancelVoiceNote()
            cancelScheduledSendChoices()
            cardFallback?.cancel()
        }
        .animation(ChatMotion.keyboard(reduceMotion: reduceMotion), value: keyboardIsVisible)
    }

    private var currentEditorPosition: ComposerEditorPosition? {
        guard editorPosition != nil, followUp == nil else { return nil }
        return ComposerEditorPosition(
            draft: draftMessage, selection: toolSearch?.selection ?? composerSelection.range,
            focused: isFocused, expanded: expandsDraft, search: toolSearch
        )
    }

    private var isResting: Bool {
        toolSearch == nil && !usesCardLayout && !voiceNoteRecorder.isRecording && voiceNoteStatus == nil && voiceStatus == nil
            && composerStatus == nil
    }

    private var isExpanded: Bool {
        isCardOpen
            || isDictating
            || !quotes.isEmpty
            || shouldRestoreFocusAfterPresentation
    }

    private var isDictating: Bool {
        voiceInput.state != .idle
    }

    private var failedTakeHeadroom: CGFloat {
        voiceInput.failedTake != nil && dynamicTypeSize.isAccessibilitySize ? noticeHeight : 0
    }

    private var showsSetupControls: Bool {
        guard !fillsViewport, showsNewChatControls, showsConfigurationControls, !isDictating, !showsSlashAutocomplete,
              !showsFileAutocomplete, !voiceNoteRecorder.isRecording, voiceStatus == nil, voiceNoteStatus == nil else { return false }
        return !viewportIsShort || (quotes.isEmpty && pendingAttachments.isEmpty && composerStatus == nil)
    }

    private var usesCardLayout: Bool {
        isExpanded || followUp != nil || !pendingAttachments.isEmpty || !draftMessage.isEmpty
            || voiceInput.failedTake != nil
    }

    private var canExpandDraft: Bool {
        !isReadOnly && !isDictating && !isSending && !draftMessage.isEmpty && !showsSlashAutocomplete
            && !showsFileAutocomplete && !voiceNoteRecorder.isRecording && composerStatus == nil
            && voiceStatus == nil && voiceNoteStatus == nil
    }

    private var fillsViewport: Bool { expandsDraft && isExpanded && canExpandDraft }

    private var expansionButton: some View {
        Button {
            withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) {
                expandsDraft.toggle()
                if expandsDraft {
                    isCardOpen = true
                    isFocused = true
                }
                composerSelection = composerSelection.moved(to: composerSelection.range)
            }
        } label: {
            Image(systemName: fillsViewport ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.appSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.chatTactile(.compactControl))
        .accessibilityLabel(fillsViewport ? Text("Collapse draft") : Text("Expand draft"))
    }

    private var composerSurface: some View {
        let showsCard = usesCardLayout && toolSearch == nil
        let showsPill = !usesCardLayout && toolSearch == nil
        return VStack(spacing: 0) {
            if showsCard {
                if let followUp { ComposerFollowUpStrip(followUp: followUp, isDictating: isDictating) }
                ComposerAttachmentStripView(
                    attachments: pendingAttachments,
                    transfer: attachmentTransfer,
                    sendingAttachmentIDs: sendingAttachmentIDs,
                    onRemove: onRemoveAttachment,
                    onPreview: onPreviewAttachment
                )
                .transition(.opacity)
            }

            HStack(alignment: .center, spacing: 4) {
                if showsPill && !access.isOffline {
                    plusButton
                }

                ComposerTextInputView(
                    text: Binding(get: { draftMessage }, set: editDraft),
                    selection: $composerSelection,
                    isFocused: $isFocused,
                    inputHeight: $textInputHeight,
                    isDisabled: isReadOnly,
                    isCollapsed: !isExpanded,
                    isSearching: toolSearch != nil,
                    keyboardCommands: keyboardCommands,
                    verticalPadding: 11,
                    chipSkills: skillSuggestions,
                    chipFilePaths: chipFilePaths,
                    chipBots: botMentions?.chipReferences(avatars: mentionAvatars) ?? [:],
                    chipSessions: sessionReferences?.catalog,
                    quotes: quotes,
                    onAttach: onAttach,
                    onTapChip: { token in
                        if let path = token.filePath {
                            onOpenFileReference(path)
                        } else if let reference = token.sessionReference {
                            onOpenSessionReference(reference)
                        }
                    },
                    onTapQuote: presentQuote,
                    onRemoveQuote: removeQuote,
                    recallLastSentText: recallLastSentText,
                    onPasteLargeText: onPasteLargeText,
                    acceptsAttachments: followUp == nil,
                    documentID: followUp?.id,
                    collapsedHorizontalPadding: usesCardLayout || access.isOffline ? 16 : 4,
                    collapsedLineLimit: usesCardLayout ? 2 : 1,
                    fillsViewport: fillsViewport
                )
                .environment(\.composerViewportHeight, viewportHeight - failedTakeHeadroom)
                .allowsHitTesting(!isDictating)

                if showsCard && !isExpanded && canExpandDraft {
                    expansionButton
                }

                if showsPill {
                    let showsAction = access.isOffline || isWaitingForStream || isSending || isCompressingSession
                    if showsConfigurationControls && !access.isOffline {
                        let showsName = !showsAction && dynamicTypeSize <= .xLarge
                        modelEffortControl(showsName ? .resting : .icon)
                            .frame(maxWidth: showsName ? 172 : nil, alignment: .trailing)
                    }

                    if !access.isOffline || voiceNoteRecorder.isRecording { voiceControlButton }
                    if showsAction { actionButton }
                }
            }
            .padding(.horizontal, usesCardLayout ? 0 : pillInset)
            .padding(.vertical, usesCardLayout ? 0 : pillInset)

            if showsCard {
                if isDictating {
                    ComposerDictationPreview(voiceInput: voiceInput)
                } else if let take = voiceInput.failedTake, verticalSizeClass != .compact {
                    failedTakeStrip(take)
                }

                Group {
                    if isDictating {
                        dictationRow
                    } else {
                        toolbarRow
                    }
                }
                .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: isDictating)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
        .padding(.top, usesCardLayout ? 2 : 0)
        .animation(nil, value: usesCardLayout)
        .modifier(ChatComposerSurfaceStyle(isExpanded: usesCardLayout, fillsViewport: fillsViewport))
    }

    private func failedTakeStrip(_ take: ComposerFailedTake, isInToolbar: Bool = false) -> some View {
        ComposerFailedTakeStrip(
            take: take,
            headroom: failedTakeHeadroom,
            isInToolbar: isInToolbar,
            canRetry: !isReadOnly && !isSending && !isUpdatingConfiguration,
            onDiscard: voiceInput.discardFailedTake,
            onRetry: { voiceInput.retryFailedTake(draftState: voiceDraftState, updateDraft: updateVoiceDraft) }
        )
    }

    private var toolbarRow: some View {
        HStack(alignment: .center, spacing: 4) {
            if !access.isOffline {
                plusButton
                if showsConfigurationControls {
                    modelEffortControl(dynamicTypeSize.isAccessibilitySize ? .resting : .expanded)
                }
            }

            if let take = voiceInput.failedTake, verticalSizeClass == .compact {
                failedTakeStrip(take, isInToolbar: true)
            } else {
                Spacer(minLength: 0)
            }
            if canExpandDraft && isExpanded && (expandsDraft || textInputHeight > (viewportIsShort ? 44 : 72)) {
                expansionButton
            }
            if !access.isOffline || voiceNoteRecorder.isRecording { voiceControlButton }
            actionButton
        }
    }

    private var newChatControls: some View {
        HStack(spacing: 4) {
            workspaceSelector
            gitBranchPicker
            Spacer(minLength: 0)
            profileSelector(onSelect: onSelectProfile)
        }
        .font(AppFont.footnote())
    }

    private var composerPromptCache: PromptCacheClock? {
        guard showsPromptCacheTimer, !isWaitingForStream else { return nil }
        return promptCacheWarmUntil.map(PromptCacheClock.init)
    }

    private var showsConfigurationControls: Bool {
        showsSessionControls || showsModelAndProfileControls
    }

    private var chatSettingsSheet: some View {
        ChatSettingsSheet(
            workspaceTitle: workspaceTitle,
            isWorkspaceDisabled: isConfigurationControlDisabled,
            onFind: onFindInChat.map { action in
                {
                    shouldRestoreFocusAfterPresentation = false
                    closeChatSettings { action(.messages) }
                }
            },
            profileNote: nil,
            contextSnapshot: contextWindowSnapshot,
            promptCache: promptCacheWarmUntil.map(PromptCacheClock.init),
            loadContextBreakdown: loadContextBreakdown,
            promptJump: promptJump,
            onJumpToPrompt: {
                shouldRestoreFocusAfterPresentation = false
                closeChatSettings { onFindInChat?(.prompts) }
            },
            workspacePicker: { workspacePickerSheet(perform: closeChatSettings(then:)) },
            profileControl: {
                profileSelector { profile in closeChatSettings { onSelectProfile(profile) } }
            }
        )
    }

    private func closeChatSettings(then action: @escaping () -> Void) {
        afterChatSettingsDismiss = action
        isChatSettingsPresented.wrappedValue = false
    }

    private func chatSettingsDidDismiss() {
        restoreFocusAfterPresentationIfNeeded()
        afterChatSettingsDismiss?()
        afterChatSettingsDismiss = nil
    }

    private func workspacePickerSheet(
        perform: @escaping (@escaping () -> Void) -> Void = { $0() }
    ) -> some View {
        ComposerWorkspacePickerSheet(
            allowsCustomPath: !showsSessionControls,
            workspaceRoots: workspaceRoots,
            selectedWorkspacePath: displayedWorkspacePath,
            suggestions: workspaceSuggestions,
            managementServer: holdsHostControls ? nil : workspaceManagementServer,
            onLoadSuggestions: onLoadWorkspaceSuggestions,
            onSelect: { path in
                guard !holdsHostControls else { return }
                optimisticWorkspacePath = path
                showsWorkspaceSheet = false
                perform { Task { await onSelectWorkspace(path) } }
            },
            onRegistryChanged: onWorkspaceRegistryChanged
        )
        .themedPageBackground()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var dictationRow: some View {
        let finish = actionAppearance(isStop: false, isDisabled: false)
        return ComposerDictationRow(
            voiceInput: voiceInput,
            circleSize: circleSize,
            finishBackground: finish.background,
            finishForeground: finish.foreground
        )
    }

    private var voiceControlButton: some View {
        ComposerVoiceControlButton(
            isDisabled: isVoiceInputDisabled,
            color: metaControlColor,
            isRecordingVoiceNote: voiceNoteRecorder.isRecording,
            supportsVoiceNotes: showsSessionControls,
            onTap: toggleVoiceInput,
            onRecordingStart: startVoiceNoteRecording(isHeld:),
            onRecordingDragChanged: { height in
                guard voiceNoteIsHeld else { return }
                voiceNoteCancelArmed = ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: height)
            },
            onRecordingEnd: { height in
                guard voiceNoteIsHeld else { return }
                finishVoiceNote(translationHeight: height)
            },
            onRecordingDetached: {
                voiceNoteIsHeld = false
                voiceNoteCancelArmed = false
                voiceNoteStart?.cancel()
            }
        )
    }

    private var actionButton: some View {
        Button(action: actionButtonPressed) {
            Group {
                if sendButton.waitsForConnection && usesCardLayout {
                    Label(sendButton.accessibilityLabel, systemImage: sendButton.systemName)
                        .font(AppFont.subheadline(weight: .semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .frame(minHeight: circleSize)
                } else {
                    actionButtonLabel
                        .frame(width: circleSize, height: circleSize)
                }
            }
            .background(actionButtonBackground)
            .foregroundStyle(actionButtonForeground)
            .clipShape(Capsule())
        }
        .buttonStyle(.chatTactile(.icon))
        .simultaneousGesture(sendHoldGesture)
        .disabled(isActionButtonDisabled)
        .accessibilityLabel(sendButton.accessibilityLabel)
        .accessibilityValue(blockedSendReason ?? "")
        .accessibilityActions {
            ForEach(sendChoices, id: \.self) { behavior in
                Button(behavior.title) { pickSendBehavior(behavior) }
            }
        }
    }

    @ViewBuilder
    private var actionButtonLabel: some View {
        if isSending || isCancellingStream || isCompressingSession {
            ProgressView()
                .tint(actionButtonForeground)
                .scaleEffect(0.9)
        } else {
            Image(systemName: sendButton.systemName)
                .font(.system(size: min(actionIconSize + 2, 24), weight: .semibold))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
    }

    private var sendHoldGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPressingSend) { _, isPressing, _ in
                isPressing = true
            }
    }

    private func scheduleSendChoices() {
        sendHold.pressBegan()
        cancelScheduledSendChoices()
        guard !sendChoices.isEmpty else { return }
        let item = DispatchWorkItem {
            sendHold.openedChoices()
            choosingSendBehavior = true
        }
        sendHoldWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ComposerVoiceNoteGesture.holdActivationDelay,
            execute: item
        )
    }

    private func cancelScheduledSendChoices() {
        sendHoldWorkItem?.cancel()
        sendHoldWorkItem = nil
    }

    private func closeSendChoices() {
        choosingSendBehavior = false
        sendHold.choicesClosed(isPressing: isPressingSend)
    }

    private func pickSendBehavior(_ behavior: StreamingSendBehavior) {
        closeSendChoices()
        guard sendChoices.contains(behavior) else { return }
        voiceInput.prepareToSubmitDraft()
        onSend(behavior)
    }

    private var draftMayReferenceSkill: Bool {
        ComposerChipTokenizer.mayContainReference(draftMessage)
    }

    private func loadSkillSuggestionsForChipsIfNeeded() async {
        guard draftMayReferenceSkill, skillSuggestions.isEmpty else { return }
        await onLoadSkillSuggestions()
    }

    private func loadSlashSuggestions() async {
        switch slashSuggestionList {
        case .workspaces(let query):
            await onLoadWorkspaceSuggestions(query)
        case .personalities:
            await onLoadPersonalitySuggestions()
        case .skills:
            await onLoadSkillSuggestions()
        case nil:
            break
        }
    }

    private var plusButton: some View {
        Button {
            showMediaPicker = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: min(plusIconSize, 26), weight: .medium))
                .foregroundStyle(.appPrimary)
                .frame(width: circleSize, height: circleSize)
                .contentShape(Circle())
        }
        .buttonStyle(.chatTactile(.icon))
        .disabled(!controlGate.allowsAttaching || !selectedPhotos.isEmpty || followUp != nil)
        .accessibilityLabel("Composer options")
    }

    @ViewBuilder
    private var gitBranchPicker: some View {
        if showsGitControls, gitViewModel.hasRepository {
            GitBranchPickerButton(
                currentBranch: gitViewModel.currentBranchName,
                branches: gitViewModel.branches,
                isLoading: gitViewModel.isLoadingBranches,
                isSwitching: gitViewModel.isSwitchingBranch,
                isDisabled: holdsHostControls || isWaitingForStream || gitViewModel.isWriteLocked,
                allowsCreate: gitViewModel.supportsSync,
                onOpenSheet: onOpenGitBranches,
                onSelect: { if !holdsHostControls { onSelectGitBranch($0) } },
                onRefresh: onRefreshGitBranches,
                showsPicker: $showsGitBranchPicker
            )
        }
    }

    private var metaControlFont: Font {
        AppFont.subheadline()
    }

    private var metaChevronFont: Font {
        AppFont.caption2()
    }

    private var workspaceSelector: some View {
        ComposerWorkspaceSelectorButton(
            title: workspaceTitle,
            isDisabled: isConfigurationControlDisabled,
            color: metaControlColor,
            controlFont: metaControlFont,
            chevronFont: metaChevronFont
        ) {
            prepareForComposerPresentation()
            showsWorkspaceSheet = true
        }
    }

    private func profileSelector(onSelect: @escaping (ProfileSummary) -> Void) -> some View {
        ComposerProfileSelectorMenu(
            profileOptions: profileOptions,
            selectedProfileName: selectedProfileName,
            selectedProfileTitle: selectedProfileTitle,
            isStatic: isSingleProfileMode,
            isDisabled: isConfigurationControlDisabled,
            color: metaControlColor,
            controlFont: metaControlFont,
            chevronFont: metaChevronFont,
            onSelectProfile: onSelect
        )
    }

    private func modelEffortControl(_ presentation: ComposerModelLabelPresentation) -> some View {
        ComposerModelLabelButton(
            presentation: presentation,
            selection: currentModelEffortSelection,
            isDisabled: !controlGate.allowsModelSettings(approvals: approvals),
            color: Color(.appText),
            controlFont: AppFont.subheadline(weight: .semibold),
            chevronFont: metaChevronFont,
            promptCache: composerPromptCache
        ) {
            showModelSettings()
        } shortcuts: {
            if controlGate.allowsConfiguration {
                ComposerModelShortcuts(
                    groups: modelGroups,
                    favorites: alternativeFavorites,
                    recents: alternativeRecents,
                    keyboardIsVisible: keyboardIsVisible,
                    onSelect: selectModel
                )
                Button {
                    modelSelector.catalog = ModelPickerDraft()
                } label: {
                    Label("All models", systemImage: "magnifyingglass")
                }
            }
            if controlGate.allowsModelSettings(approvals: approvals) {
                Button(action: showModelSettings) {
                    Label("Model settings", systemImage: "slider.horizontal.3")
                }
            }
        }
    }

    private enum ModelHistoryUpdate: Equatable {
        case hermes(Int)
        case webUI(ModelFavoriteKey?)
    }

    private var modelHistoryUpdate: ModelHistoryUpdate {
        if let modelConfirmationControls { return .hermes(modelConfirmationControls.modelPickRevision) }
        return .webUI(selectedModelID.map { ModelFavoriteKey(modelID: $0, providerID: selectedModelProviderID) })
    }

    private func isAlternative(_ option: ModelCatalogOption) -> Bool {
        !option.matchesSelection(modelID: selectedModelID, providerID: selectedModelProviderID)
    }

    private func savedModel(_ key: ModelFavoriteKey) -> ModelCatalogOption {
        modelsByKey[key] ?? key.fallbackOption
    }

    private var alternativeFavorites: [ModelCatalogOption] {
        favoriteModelKeys.map(savedModel).filter(isAlternative)
    }

    private var alternativeRecents: [ModelCatalogOption] {
        recentModelKeys.filter { !favoriteModelKeys.contains($0) }.map(savedModel).filter(isAlternative)
    }

    private func toggleModelFavorite(_ option: ModelCatalogOption) {
        favoriteModelKeys = ModelFavoritesStore(server: server).toggleFavorite(for: option)
    }

    private func showModelSettings() {
        modelSelector.startsCompact = alternativeFavorites.isEmpty && alternativeRecents.isEmpty
        modelSelector.isPresented = true
    }

    private var modelSettingsSheet: some View {
        let selection = currentModelEffortSelection
        return ModelSettingsSheet(
            selection: selection,
            groups: modelGroups,
            startsCompact: modelSelector.startsCompact,
            isFavorite: selectedModelID?.isEmpty == false ? favoriteModelKeys.contains(selection.model.favoriteKey) : nil,
            onToggleFavorite: toggleModelFavorite,
            favorites: alternativeFavorites,
            recents: alternativeRecents,
            isDisabled: !controlGate.allowsConfigurationIgnoringUpdates,
            isUpdating: isUpdatingConfiguration,
            errorMessage: configurationErrorMessage,
            showsCatalogError: modelConfirmationControls?.showsCatalogError == true,
            notice: configurationNotice,
            fastMode: fastMode,
            mayChangeFastMode: mayChangeFastMode,
            approvals: approvals,
            onSelectModel: selectModel,
            onSelectEffort: onSelectReasoningEffort,
            onSelectFastMode: onSelectFastMode,
            onSetYolo: onSetYolo,
            onSelectApprovalMode: onSelectApprovalMode,
            catalog: $modelSelector.catalog,
            allModelsPicker: allModelsPicker
        )
        .modifier(HermesModelConfirmationModifier(
            controls: modelConfirmationControls,
            isActive: { modelSelector.showsSettings && modelSelector.catalog == nil }
        ))
    }

    private func allModelsPicker(_ draft: ModelPickerDraft, onSelect: @escaping (ModelCatalogOption) -> Void) -> some View {
        ModelPickerSheet(
            configuration: .composer,
            draft: draft,
            effortTitle: currentModelEffortSelection.effortTitle ?? String(localized: "Model settings"),
            onShowSettings: modelSelector.showsSettings ? nil : showModelSettings,
            modelGroups: modelGroups,
            selectedModelID: selectedModelID,
            selectedModelProviderID: selectedModelProviderID,
            favoriteModelKeys: favoriteModelKeys,
            recentModelKeys: recentModelKeys,
            isSelected: { option in
                option.matchesSelection(
                    modelID: selectedModelID,
                    providerID: selectedModelProviderID
                )
            },
            loadStatus: draft.didRefresh ? .loaded : .loading,
            isSelectionDisabled: isConfigurationControlDisabled,
            onSelect: { option in
                draft.didSelect = true
                onSelect(option)
            },
            onToggleFavorite: toggleModelFavorite,
            onDeleteSavedCustom: { option in
                favoriteModelKeys = ModelFavoritesStore(server: server).removeFavorite(for: option)
                recentModelKeys = ModelRecentsStore(server: server).removeRecent(for: option)
            }
        )
        .themedPageBackground()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modifier(HermesModelConfirmationModifier(
            controls: modelConfirmationControls,
            isActive: { modelSelector.catalog === draft && !draft.didSelect }
        ))
        .task {
            guard !draft.didRefresh else { return }
            await onModelPickerOpen()
            if !Task.isCancelled { draft.didRefresh = true }
        }
    }

    private var currentModelEffortSelection: ComposerModelEffortSelection {
        ComposerModelEffortSelection(
            model: selectedModelOption,
            effort: selectedReasoningEffort,
            supportedEfforts: supportedReasoningEfforts,
            supportsEffort: showsReasoningControl ? supportsReasoningEffort : false,
            sentEffort: sentReasoningEffort,
            keepsUnofferedEffort: slashScope.isHermes
        )
    }

    private var selectedModelOption: ModelCatalogOption {
        if let selectedModelID, let selectedModelProviderID,
           let option = modelsByKey[ModelFavoriteKey(modelID: selectedModelID, providerID: selectedModelProviderID)] {
            return option
        }
        if let selectedModelID,
           let match = modelGroups.lazy.flatMap(\.allModels).firstMatchingSelection(
               modelID: selectedModelID,
               providerID: selectedModelProviderID
           ) {
            return match
        }

        let fallbackID = selectedModelID ?? selectedModelTitle
        return ModelCatalogOption(
            id: fallbackID,
            displayName: fallbackID.isEmpty ? selectedModelTitle : fallbackID,
            providerID: selectedModelProviderID
        )
    }

    private func selectModel(_ option: ModelCatalogOption) {
        guard controlGate.allowsConfiguration, isAlternative(option) else { return }
        onSelectModel(option)
    }

    private var composerStatus: (text: String, isError: Bool, onRetry: (() -> Void)?, fixPrompt: String?,
                                 onCancel: (() -> Void)?, onFix: (() -> Void)?, onDismiss: (() -> Void)?)? {
        if let readOnlyMessage = access.readOnlyMessage {
            return (readOnlyMessage, false, nil, nil, nil, nil, nil)
        } else if let errorMessage, let onFixError {
            return (errorMessage, true, nil, nil, nil, onFixError, nil)
        } else if access.isOffline, sendBlock == .offline {
            return (ChatComposerSendBlock.offline.accessibilityValue, false, nil, nil, nil, nil, nil)
        } else if isWaitingForStream && isCancellingStream {
            return (String(localized: "Stopping response..."), false, nil, nil, nil, nil, nil)
        } else if isCompressingSession {
            return (String(localized: "Compressing context..."), false, nil, nil, nil, nil, nil)
        } else if let transfer = attachmentTransfer, let index = transfer.currentIndex {
            let file = transfer.files[index]
            let status = file.mark == .preparing
                ? String(localized: "Preparing \(index + 1) of \(transfer.files.count) · \(file.name)")
                : String(localized: "Uploading \(index + 1) of \(transfer.files.count) · \(file.name)")
            return (status, false, nil, nil, onCancelAttachmentUpload, nil, nil)
        } else if let photoImportError {
            return (photoImportError, true, nil, nil, nil, nil, {
                self.photoImportError = nil
                restoreFocusAfterPresentationDismissalSettles()
            })
        } else if !selectedPhotos.isEmpty && !isUploadingAttachment {
            return (String(localized: "Preparing"), false, nil, nil, {
                selectedPhotos = []
                restoreFocusAfterPresentationDismissalSettles()
            }, nil, nil)
        } else if let uploadAttachmentErrorMessage {
            return (uploadAttachmentErrorMessage, true, nil, nil, nil, nil, onDismissUploadAttachmentError)
        } else if isSendingVoiceNote {
            return (String(localized: "Sending voice note..."), false, nil, nil, nil, nil, nil)
        } else if isUploadingAttachment {
            return (String(localized: "Uploading attachment..."), false, nil, nil, onCancelAttachmentUpload, nil, nil)
        } else if let steerFailure {
            return (steerFailure.message, true, {
                voiceInput.prepareToSubmitDraft()
                steerFailure.onRetry()
            }, nil, nil, nil, nil)
        } else if let errorMessage {
            return (errorMessage, true, nil, errorFixPrompt, nil, nil, onDismissError)
        } else if let configurationErrorMessage {
            return (configurationErrorMessage, true, nil, nil, nil, nil, onDismissError)
        } else if let configurationNotice {
            return (configurationNotice, false, nil, nil, nil, nil, nil)
        } else if isUpdatingConfiguration, !modelSelector.isPresented {
            return (String(localized: "Updating composer settings..."), false, nil, nil, nil, nil, nil)
        }

        return nil
    }

    private var voiceStatus: ComposerVoiceStatus? {
        guard !isDictating, let errorMessage = voiceInput.errorMessage else { return nil }
        return ComposerVoiceStatus(
            text: errorMessage,
            systemImage: "exclamationmark.triangle",
            isError: true,
            deniedPermission: voiceInput.deniedPermission
        )
    }

    private var voiceNoteStatus: ComposerVoiceStatus? {
        if voiceNoteRecorder.isRequestingPermission {
            return ComposerVoiceStatus(
                text: String(localized: "Requesting microphone access..."),
                systemImage: "mic.badge.plus",
                isError: false
            )
        }

        if let errorMessage = voiceNoteRecorder.errorMessage {
            return ComposerVoiceStatus(
                text: errorMessage,
                systemImage: "exclamationmark.triangle",
                isError: true,
                deniedPermission: voiceNoteRecorder.microphoneDenied ? .microphone : nil
            )
        }

        return nil
    }

    private var metaControlColor: Color {
        Color(.appTextSecondary)
    }

    private var workspaceTitle: String {
        guard let selectedWorkspacePath = displayedWorkspacePath,
              !selectedWorkspacePath.isEmpty
        else {
            return String(localized: "Workspace")
        }

        if let root = workspaceRoots.first(where: { $0.path == selectedWorkspacePath }),
           let name = root.name,
           !name.isEmpty {
            return name
        }

        return selectedWorkspacePath.lastPathComponentFallback
    }

    private var displayedWorkspacePath: String? {
        optimisticWorkspacePath ?? selectedWorkspacePath
    }

    private var controlGate: ChatComposerControlGate {
        ChatComposerControlGate(
            access: access, isSending: isSending, isCompressingSession: isCompressingSession,
            isWaitingForStream: isWaitingForStream, isUpdatingConfiguration: isUpdatingConfiguration
        )
    }

    private var isConfigurationControlDisabled: Bool {
        !controlGate.allowsConfiguration
    }

    private var isVoiceInputDisabled: Bool {
        if voiceInput.isListening {
            return false
        }

        return holdsHostControls
            || isSending
            || isCompressingSession
            || isUploadingAttachment
            || isUpdatingConfiguration
            || voiceInput.isRequestingPermission
    }

    private var isVoiceNoteRecordingDisabled: Bool {
        !showsSessionControls
            || holdsHostControls
            || isSending
            || isSendingVoiceNote
            || isCompressingSession
            || isUploadingAttachment
            || isUpdatingConfiguration
    }

    private func actionAppearance(isStop: Bool, isDisabled: Bool) -> ChatComposerActionAppearance {
        ChatComposerActionAppearance(
            isStop: isStop, isDisabled: isDisabled,
            colorScheme: colorScheme, tintsPrimaryActions: tintsPrimaryActions,
            tint: PrimaryActionTintSettings.colors(accentHex: accentHex, serverHex: headerLogoColorHex)
        )
    }

    private var actionButtonBackground: Color {
        actionAppearance(isStop: showsStopButton, isDisabled: isActionButtonDisabled).background
    }
    private var actionButtonForeground: Color {
        actionAppearance(isStop: showsStopButton, isDisabled: isActionButtonDisabled).foreground
    }

    private var trimmedDraftMessage: String {
        draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sendButton: ChatComposerSendButton {
        ChatComposerSendButton(
            isWaitingForStream: isWaitingForStream && followUp == nil,
            hasText: !trimmedDraftMessage.isEmpty,
            hasQuotes: !quotes.isEmpty,
            defaultBehavior: streamingSendBehavior,
            stagedFilesDropSteer: uploadsAttachmentsOnSend && !pendingAttachments.isEmpty,
            waitsForConnection: access.isOffline && sendBlock == nil
        )
    }

    private var showsStopButton: Bool {
        sendButton.showsStop
    }

    private var sendChoices: [StreamingSendBehavior] {
        isActionButtonDisabled ? [] : sendButton.choices
    }

    private var isActionButtonDisabled: Bool {
        if isReadOnly {
            return true
        }

        if showsStopButton {
            return isCancellingStream
        }

        return ChatComposerSendGate.isDisabled(
            hasText: !trimmedDraftMessage.isEmpty,
            hasQuotes: !quotes.isEmpty,
            hasStagedAttachments: !pendingAttachments.isEmpty,
            block: sendBlock
        )
    }

    private var sendBlock: ChatComposerSendBlock? {
        ChatComposerSendBlock(
            isWaitingForConnection: access.hasWaitingSend,
            isOffline: access.holdsSendOffline(
                isPlainText: quotes.isEmpty && pendingAttachments.isEmpty && !trimmedDraftMessage.hasPrefix("/")
            ),
            isSending: isSending,
            isCompressingSession: isCompressingSession,
            isUploadingAttachment: isUploadingAttachment || !selectedPhotos.isEmpty,
            isUpdatingConfiguration: isUpdatingConfiguration,
            isResponding: followUp?.waitsForResponse == true
        )
    }

    private var blockedSendReason: String? {
        guard !isReadOnly, !showsStopButton,
              !trimmedDraftMessage.isEmpty || !quotes.isEmpty || !pendingAttachments.isEmpty else { return nil }
        return sendBlock?.accessibilityValue
    }

    private func actionButtonPressed() {
        guard sendHold.activate() else { return }
        actionButtonTapped()
    }

    private func actionButtonTapped() {
        guard !isActionButtonDisabled else { return }
        if showsStopButton {
            onCancel()
        } else {
            voiceInput.prepareToSubmitDraft()
            onSend(sendButton.runningBehavior)
        }
    }

    private var keyboardCommands: ComposerKeyboardCommands {
        let button = sendButton
        var commands = ComposerKeyboardCommands()
        if !button.showsStop, !isActionButtonDisabled {
            commands.send = .init(title: button.accessibilityLabel) {
                guard !showsStopButton else { return }
                actionButtonTapped()
            }
        }
        if let alternate = isActionButtonDisabled ? nil : button.alternateBehavior {
            commands.alternateSend = .init(title: alternate.settingsDescription) { pickSendBehavior(alternate) }
        }
        if choosingSendBehavior {
            commands.escape = .init(title: String(localized: "Close"), perform: closeSendChoices)
        } else if showsSlashAutocomplete || showsFileAutocomplete {
            commands.escape = .init(title: String(localized: "Close")) {
                dismissedSuggestionsAnchor = SuggestionAnchor(draft: draftMessage, caret: composerSelection.range)
            }
        } else if isWaitingForStream, !isReadOnly, !isCancellingStream {
            commands.escape = .init(title: String(localized: "Stop response"), perform: onCancel)
        }
        let mentions = choosingSendBehavior ? [] : mentionSections
        if mentions.contains(where: { !$0.rowIDs.isEmpty }) {
            commands.moveHighlight = moveMentionHighlight
            if highlightedMention(in: mentions) != nil { commands.acceptHighlight = acceptHighlightedMention }
        }
        return commands
    }

    @MainActor
    private func autoStartVoiceInputIfNeeded() {
        guard autoStartsVoiceInput, !didAutoStartVoiceInput else { return }
        guard scenePhase == .active, !AppLock.shared.isLocked else { return }
        didAutoStartVoiceInput = true
        guard !voiceInput.isListening, !isVoiceInputDisabled else { return }
        toggleVoiceInput()
    }

    @MainActor
    private func toggleVoiceInput() {
        guard !voiceNoteRecorder.isRecording, !voiceNoteRecorder.isRequestingPermission else { return }
        voiceNoteRecorder.dismissError()
        if !voiceInput.isListening { ChatAudioPlaybackCenter.shared.active?.interruptPlayback() }
        voiceInput.transcribe = hermesTranscriber ?? apiClient?.dictationTranscriber
        voiceInput.transcribeLive = hermesLiveTranscriber
        voiceInput.allowsRetry = hermesTranscriber != nil
        voiceInput.providerPreference = sttProviderPreference
        restoresFocusAfterDictation = isFocused
        if isFocused {
            UIApplication.shared.sendAction(#selector(ComposerChipTextView.resignForDictation), to: nil, from: nil, for: nil)
            isFocused = false
        }
        let start = voiceInput.scheduleToggle(draftState: voiceDraftState, updateDraft: updateVoiceDraft)
        Task {
            await start.value
            if !isDictating { restoreFocusAfterDictation() }
        }
    }

    private func voiceDraftState() -> ComposerVoiceDraftState {
        ComposerVoiceDraftState(text: draftMessage, selection: composerSelection)
    }

    private func updateVoiceDraft(_ update: ComposerVoiceDraftUpdate) {
        editDraft(update.text)
        composerSelection = composerSelection.moved(to: update.caret)
    }

    private func restoreFocusAfterDictation() {
        guard restoresFocusAfterDictation else { return }
        restoresFocusAfterDictation = false
        isCardOpen = true
        isFocused = true
    }

    @MainActor
    private func startVoiceNoteRecording(isHeld: Bool) {
        guard scenePhase == .active, !AppLock.shared.isLocked, !isVoiceNoteRecordingDisabled,
              voiceNoteRecorder.state == .idle else { return }
        voiceInput.dismissError()
        ChatAudioPlaybackCenter.shared.active?.interruptPlayback()
        voiceNoteIsHeld = isHeld

        if voiceInput.isListening {
            voiceInput.stopKeepingTranscript()
        }
        voiceNoteCancelArmed = false
        voiceNoteStart?.cancel()
        voiceNoteStart = Task { [voiceNoteRecorder] in await voiceNoteRecorder.begin() }
    }

    @MainActor
    private func finishVoiceNote(translationHeight: CGFloat) {
        voiceNoteStart?.cancel()
        voiceNoteStart = nil
        let shouldCancel = ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: translationHeight)
        voiceNoteCancelArmed = false

        guard !shouldCancel else {
            voiceNoteRecorder.cancel()
            return
        }

        guard let note = voiceNoteRecorder.finish() else { return }
        onSendVoiceNote(note.data, note.filename)
    }

    @MainActor
    private func cancelVoiceNote() {
        voiceNoteStart?.cancel()
        voiceNoteStart = nil
        voiceNoteCancelArmed = false
        voiceNoteRecorder.cancel()
    }

    private var canFocusTextView: Bool {
        toolSearch == nil && !modelSelector.isPresented && !isReadOnly
    }

    private func prepareForComposerPresentation() {
        guard isFocused else { return }
        shouldRestoreFocusAfterPresentation = true
        isFocused = false
    }

    private func presentQuote(_ quote: ComposerQuote) {
        prepareForComposerPresentation()
        selectedQuote = quote
    }

    private func removeQuote(_ id: UUID) {
        quotes.removeAll { $0.id == id }
    }

    private func restoreFocusAfterPresentationIfNeeded() {
        guard shouldRestoreFocusAfterPresentation, !showMediaPicker, !showPhotoPicker, selectedPhotos.isEmpty,
              photoImportError == nil else { return }
        shouldRestoreFocusAfterPresentation = false
        requestTextViewFocusIfPossible()
    }

    private func restoreFocusAfterPresentationDismissalSettles() {
        guard shouldRestoreFocusAfterPresentation else { return }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard shouldRestoreFocusAfterPresentation else { return }
            restoreFocusAfterPresentationIfNeeded()
        }
    }

    private func requestTextViewFocusIfPossible() {
        guard canFocusTextView else { return }
        isCardOpen = true

        Task { @MainActor in
            await Task.yield()
            guard canFocusTextView else {
                isCardOpen = isFocused
                return
            }
            isFocused = true
        }
    }

    private func isFileImporterCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain
            && nsError.code == CocoaError.Code.userCancelled.rawValue
    }
}
