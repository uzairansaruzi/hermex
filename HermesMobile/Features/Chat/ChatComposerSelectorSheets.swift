import SwiftUI

struct ChatSettingsSheet<WorkspacePicker: View, ProfileControl: View>: View {
    let workspaceTitle: String
    let isWorkspaceDisabled: Bool
    var onFind: (() -> Void)?
    let profileNote: String?
    let contextSnapshot: ContextWindowSnapshot?
    let promptCache: PromptCacheClock?
    var loadContextBreakdown: (() async -> HermesContextBreakdown?)?
    var promptJump: HermesPromptJump?
    var onJumpToPrompt: () -> Void = {}
    @ViewBuilder let workspacePicker: () -> WorkspacePicker
    @ViewBuilder let profileControl: () -> ProfileControl

    @Environment(\.dismiss) private var dismiss
    @State private var showsWorkspacePicker = false

    var body: some View {
        NavigationStack {
            AppList {
                Button { showsWorkspacePicker = true } label: {
                    LabeledContent {
                        Text(workspaceTitle).lineLimit(1).truncationMode(.middle)
                    } label: {
                        Label("Workspace", systemImage: "folder")
                    }
                }
                .disabled(isWorkspaceDisabled)

                LabeledContent {
                    profileControl()
                } label: {
                    Label {
                        Text("Profile")
                        if let profileNote { Text(profileNote) }
                    } icon: {
                        Image(systemName: "person.crop.circle")
                    }
                }

                LabeledContent {
                    ContextWindowIndicatorView(snapshot: contextSnapshot, loadBreakdown: loadContextBreakdown)
                } label: {
                    Label {
                        Text("Context")
                        if let contextSnapshot { Text(ContextWindowFormatter.tokensLabel(from: contextSnapshot)) }
                    } icon: {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                    }
                }

                if let onFind {
                    Button("Find in Chat", systemImage: "magnifyingglass", action: onFind)
                }

                if let promptCache {
                    PromptCacheTimeline(clock: promptCache) { state in
                        if let state { PromptCacheSettingsRow(clock: promptCache, state: state) }
                    }
                }

                if let promptJump, promptJump.isAvailable {
                    Button("Jump to Prompt", systemImage: "text.bubble", action: onJumpToPrompt)
                        .disabled(promptJump.source == nil)
                }
            }
            .themedPageBackground()
            .navigationTitle("Chat settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsWorkspacePicker) { workspacePicker() }
        }
        .themedPageBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct HermesPromptSheet: View {
    let jump: HermesPromptJump
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if let source = jump.source {
                    HermesPromptList(jump: jump, source: source, query: query) { dismiss() }
                        .id(source)
                } else {
                    ContentUnavailableView("Not connected", systemImage: "wifi.slash")
                }
            }
            .themedPageBackground()
            .navigationTitle("Jump to Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter prompts")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        jump.cancelNavigation()
                        dismiss()
                    }
                }
            }
        }
        .themedPageBackground()
    }
}

private struct HermesPromptList: View {
    let jump: HermesPromptJump
    let source: HermesPromptJump.Source
    let query: String
    let onOpen: () -> Void
    @Environment(\.calendar) private var calendar
    @State private var timeline: HermesPromptJump.Timeline?
    @State private var failed = false
    @State private var retry = 0
    @State private var selection: HermesPrompt?
    @State private var alert: String?

    var body: some View {
        let days = timeline?.days(matching: query, calendar: calendar) ?? []
        AppList {
            ForEach(days) { day in
                Section {
                    ForEach(day.prompts) { prompt in
                        promptButton(prompt)
                    }
                } header: {
                    if let date = day.id {
                        if calendar.isDateInToday(date) {
                            Text("Today")
                        } else if calendar.isDateInYesterday(date) {
                            Text("Yesterday")
                        } else {
                            Text(date, format: .dateTime.month().day().year())
                        }
                    } else {
                        Text("Unknown Date")
                    }
                }
            }
        }
        .overlay {
            if failed {
                ContentUnavailableView {
                    Label("Could Not Load Prompts", systemImage: "exclamationmark.triangle")
                } actions: {
                    if jump.isAvailable { Button("Try Again") { retry += 1 } }
                }
            } else if timeline == nil {
                Text("Loading…").foregroundStyle(.appSecondary)
            } else if timeline?.prompts.isEmpty == true {
                ContentUnavailableView("No prompts", systemImage: "text.bubble")
            } else if days.isEmpty {
                ContentUnavailableView("No matching prompts", systemImage: "magnifyingglass")
            }
        }
        .task(id: retry) { await load() }
        .task(id: selection?.id) { await openSelection() }
        .alert(Text(verbatim: alert ?? ""), isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {}
    }

    private func promptButton(_ prompt: HermesPrompt) -> some View {
        Button { selection = prompt } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: prompt.preview)
                        .foregroundStyle(.appPrimary)
                        .multilineTextAlignment(.leading)
                    if let date = prompt.date {
                        Text(date, style: .time)
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if selection == prompt {
                    Text("Loading…").font(AppFont.caption())
                } else {
                    Image(systemName: "chevron.forward")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.appTertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .disabled(selection != nil)
    }

    private func load() async {
        guard !Task.isCancelled, timeline == nil else { return }
        failed = false
        do {
            let loaded = try await jump.timeline(for: source)
            guard !Task.isCancelled, jump.source == source else { return }
            timeline = loaded
        } catch {
            guard !Task.isCancelled, jump.source == source else { return }
            failed = true
        }
    }

    private func openSelection() async {
        guard let selection, let timeline else { return }
        do {
            try await jump.select(selection, in: timeline)
            guard !Task.isCancelled, jump.source == source else { return }
            onOpen()
        } catch {
            guard !Task.isCancelled, jump.source == source else { return }
            self.selection = nil
            if !(error is CancellationError) { alert = HermesPromptJump.message(for: error) }
        }
    }
}

enum ModelSettingsRow: Equatable {
    case model
    case thinking
    case fast
    case approvals
}

enum ModelSettingsRowStatus: Equatable {
    case failed(String)
    case notice(String)

    static func resolve(
        row: ModelSettingsRow,
        lastChanged: ModelSettingsRow?,
        isUpdating: Bool,
        errorMessage: String?,
        notice: String?
    ) -> Self? {
        guard row == lastChanged, !isUpdating else { return nil }
        if let errorMessage { return .failed(errorMessage) }
        if let notice { return .notice(notice) }
        return nil
    }
}

@MainActor @Observable
final class ComposerModelSelector {
    @ObservationIgnored var restoresComposerFocus = false
    var startsCompact = false
    var showsSettings = false
    var catalog: ModelPickerDraft?

    var isPresented: Bool {
        get { showsSettings || catalog != nil }
        set {
            showsSettings = newValue
            catalog = nil
            if !newValue { restoresComposerFocus = false }
        }
    }
}

struct ModelSettingsSheet<AllModels: View>: View {
    let selection: ComposerModelEffortSelection
    let groups: [ModelCatalogGroup]
    let startsCompact: Bool
    let isFavorite: Bool?
    let onToggleFavorite: (ModelCatalogOption) -> Void
    let favorites: [ModelCatalogOption]
    let recents: [ModelCatalogOption]
    let isDisabled: Bool
    let isUpdating: Bool
    let errorMessage: String?
    let showsCatalogError: Bool
    let notice: String?
    let fastMode: Bool?
    let mayChangeFastMode: Bool
    let approvals: ComposerApprovals?
    let onSelectModel: (ModelCatalogOption) -> Void
    let onSelectEffort: (String) async -> Bool
    let onSelectFastMode: (Bool) -> Void
    let onSetYolo: (Bool) -> Void
    let onSelectApprovalMode: (HermesApprovalMode) -> Void
    @Binding var catalog: ModelPickerDraft?
    let allModelsPicker: (ModelPickerDraft, @escaping (ModelCatalogOption) -> Void) -> AllModels

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var lastChanged: ModelSettingsRow?
    @State private var levelSender = ThinkingLevelSender()

    private var shownSelection: ComposerModelEffortSelection {
        levelSender.pendingLevel.map(selection.replacingEffort(with:)) ?? selection
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    currentModelRow
                    if selection.showsEffortControl { thinkingRow }
                    if let fastMode { fastRow(isOn: fastMode) }
                    if let approvals { approvalsRow(approvals) }
                }

                if !favorites.isEmpty {
                    Section("Favorites") {
                        ForEach(favorites, id: \.favoriteKey, content: modelRow)
                    }
                }

                if !recents.isEmpty {
                    Section("Recent") {
                        ForEach(recents, id: \.favoriteKey, content: modelRow)
                    }
                }
            }
            .listSectionSpacing(14)
            .themedPageBackground()
            .navigationTitle("Model settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let isFavorite {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { onToggleFavorite(selection.model) } label: {
                            Image(systemName: isFavorite ? "star.fill" : "star")
                                .foregroundStyle(isFavorite ? Color.orange : Color(.appText))
                        }
                        .accessibilityLabel(isFavorite
                            ? Text("Remove \(selection.modelLabel) from favorites")
                            : Text("Add \(selection.modelLabel) to favorites"))
                        .accessibilityValue(Text(verbatim: groups.selectionDetail(for: selection.model) ?? ""))
                        .disabled(isUpdating)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $catalog) { allModelsPicker($0, select) }
        }
        .adaptiveFormPresentation()
        .presentationDetents(startsCompact && !dynamicTypeSize.isAccessibilitySize
            ? [.height(420), .large] : [.large])
        .presentationDragIndicator(.visible)
    }

    private var currentModelRow: some View {
        let model = shownSelection.model
        return Button { catalog = ModelPickerDraft() } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    ModelProviderMark(providerID: shownSelection.modelProviderID, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: shownSelection.modelLabel)
                            .font(AppFont.headline())
                            .foregroundStyle(.appPrimary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .truncationMode(.middle)
                        if let detail = groups.selectionDetail(for: model), !detail.isEmpty {
                            Text(verbatim: detail)
                                .font(AppFont.footnote())
                                .foregroundStyle(.appSecondary)
                                .lineLimit(2)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            ViewThatFits(in: .horizontal) {
                                Text("All models")
                                    .font(AppFont.subheadline(weight: .medium))
                                    .fixedSize()
                                Color.clear.frame(width: 0, height: 1)
                            }
                        }
                        Image(systemName: "chevron.forward")
                            .font(AppFont.caption(weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.appSecondary)
                }
                statusLine(for: .model)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("All models"))
    }

    @ViewBuilder
    private var thinkingRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let only = selection.staticEffort {
                LabeledContent("Thinking", value: only.title)
            } else {
                ThinkingControl(selection: shownSelection, isDisabled: isDisabled, isCovered: catalog != nil) { level in
                    guard !isUpdating || levelSender.isSending else { return }
                    lastChanged = .thinking
                    levelSender.request(level, send: onSelectEffort)
                }
                .allowsHitTesting(!isUpdating || levelSender.isSending)
            }
            statusLine(for: .thinking)
        }
    }

    private func fastRow(isOn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Fast", isOn: Binding(get: { isOn }, set: { enabled in
                lastChanged = .fast
                onSelectFastMode(enabled)
            }))
            .disabled(isDisabled || !mayChangeFastMode || isUpdating)
            statusLine(for: .fast)
        }
    }

    private func approvalsRow(_ approvals: ComposerApprovals) -> some View {
        NavigationLink {
            ApprovalChoicesView(
                approvals: approvals,
                isDisabled: isDisabled,
                status: approvalsStatus(approvals),
                onSetYolo: { enabled in
                    lastChanged = .approvals
                    onSetYolo(enabled)
                },
                onSelectMode: { mode in
                    lastChanged = .approvals
                    onSelectApprovalMode(mode)
                }
            )
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent("Approvals") {
                    if let value = approvals.value { Text(verbatim: value) }
                }
                ModelSettingsStatusLine(status: approvalsStatus(approvals))
            }
        }
    }

    private func approvalsStatus(_ approvals: ComposerApprovals) -> ModelSettingsRowStatus? {
        ModelSettingsRowStatus.resolve(
            row: .approvals, lastChanged: lastChanged, isUpdating: approvals.isChanging,
            errorMessage: approvals.errorMessage, notice: nil
        )
    }

    private func modelRow(_ option: ModelCatalogOption) -> some View {
        let name = ModelDisplayNames.displayLabel(for: option.id, displayName: option.displayName)
        let detail = groups.selectionDetail(for: option)
        return Button { select(option) } label: {
            HStack(spacing: 10) {
                ModelProviderMark(providerID: option.providerID ?? option.id.modelIDProviderPrefix, size: 32)
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(verbatim: name)
                            .fixedSize()
                        Spacer(minLength: 8)
                        if let detail {
                            Text(verbatim: detail)
                                .font(AppFont.subheadline())
                                .foregroundStyle(.appSecondary)
                                .fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                        if let detail {
                            Text(verbatim: detail)
                                .font(AppFont.footnote())
                                .foregroundStyle(.appSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(AppFont.callout(weight: .medium))
                .foregroundStyle(.appPrimary)
                .multilineTextAlignment(.leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
        .disabled(isDisabled || isUpdating)
    }

    private func select(_ option: ModelCatalogOption) {
        guard !isDisabled, !isUpdating,
              !option.matchesSelection(modelID: selection.model.id, providerID: selection.modelProviderID) else { return }
        lastChanged = .model
        onSelectModel(option)
    }

    private func statusLine(for row: ModelSettingsRow) -> some View {
        ModelSettingsStatusLine(status: ModelSettingsRowStatus.resolve(
            row: row, lastChanged: showsCatalogError ? .model : lastChanged,
            isUpdating: isUpdating, errorMessage: errorMessage, notice: notice
        ))
    }
}

private struct ModelSettingsStatusLine: View {
    let status: ModelSettingsRowStatus?

    var body: some View {
        switch status {
        case .failed(let message):
            Text(verbatim: message).font(AppFont.caption()).foregroundStyle(.red)
        case .notice(let message):
            Text(verbatim: message).font(AppFont.caption()).foregroundStyle(.appSecondary)
        case nil:
            EmptyView()
        }
    }
}

private struct ApprovalChoicesView: View {
    let approvals: ComposerApprovals
    let isDisabled: Bool
    let status: ModelSettingsRowStatus?
    let onSetYolo: (Bool) -> Void
    let onSelectMode: (HermesApprovalMode) -> Void

    @State private var confirmsOff = false

    var body: some View {
        AppList {
            Section {
                Toggle(isOn: Binding(get: { approvals.isYoloOn }, set: onSetYolo)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "YOLO")
                        Text("This chat runs commands without asking")
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                    }
                }
                .disabled((isDisabled && !approvals.canTurnOffYolo) || approvals.isChanging || approvals.isYoloLocked)
            } appFooter: {
                if approvals.isYoloLocked {
                    Text("The host runs without approval prompts, so this chat can't turn YOLO off.")
                }
            }

            if approvals.offersModes {
                Section("All chats in this Profile") {
                    modeRow(.smart, description: "Automatically assess actions and ask when needed")
                    modeRow(.manual, description: "Ask before actions that require approval")
                    modeRow(.off, description: "Run without approval prompts")
                        .confirmationDialog("Turn off approval prompts?", isPresented: $confirmsOff, titleVisibility: .visible) {
                            Button("Turn Off Approvals", role: .destructive) { onSelectMode(.off) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Every chat in this Profile will run commands without asking.")
                        }
                }
            }

            if status != nil {
                ModelSettingsStatusLine(status: status)
            }
        }
        .themedPageBackground()
        .navigationTitle("Approvals")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func modeRow(_ mode: HermesApprovalMode, description: LocalizedStringKey) -> some View {
        let isCurrent = approvals.mode == mode.rawValue
        return Button {
            guard !isCurrent else { return }
            if mode == .off { confirmsOff = true } else { onSelectMode(mode) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ComposerApprovals.title(for: mode)).foregroundStyle(.appPrimary)
                    Text(description).font(AppFont.caption()).foregroundStyle(.appSecondary)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(AppFont.body(weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || approvals.isChanging)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

struct ComposerWorkspacePickerSheet: View {
    var allowsCustomPath = false
    let workspaceRoots: [WorkspaceRoot]
    let selectedWorkspacePath: String?
    let suggestions: [String]
    var managementServer: URL?
    let onLoadSuggestions: (String) async -> Void
    let onSelect: (String) async -> Void
    var onRegistryChanged: () async -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var prefix = ""
    @State private var acceptedWorkspacePath: String?
    @State private var showsManagerSheet = false

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    TextField("Workspace path", text: $prefix)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if allowsCustomPath, !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section { workspaceButton(path: prefix.trimmingCharacters(in: .whitespacesAndNewlines), name: nil) }
                }

                if let effectiveSelectedWorkspacePath, !effectiveSelectedWorkspacePath.isEmpty {
                    Section("Current") {
                        workspaceButton(path: effectiveSelectedWorkspacePath, name: String(localized: "Current Workspace"))
                    }
                }

                if !savedWorkspaceRows.isEmpty {
                    Section("Saved Workspaces") {
                        ForEach(savedWorkspaceRows) { row in
                            workspaceButton(path: row.path, name: row.name)
                        }
                    }
                }

                if !suggestionRows.isEmpty {
                    Section("Suggestions") {
                        ForEach(suggestionRows, id: \.self) { path in
                            workspaceButton(path: path, name: nil)
                        }
                    }
                }

                if savedWorkspaceRows.isEmpty && suggestionRows.isEmpty {
                    ContentUnavailableView {
                        Label("No Workspaces", systemImage: "folder")
                    }
                }
            }
            .themedPageBackground()
            .navigationTitle("Choose Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if managementServer != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Manage") {
                            showsManagerSheet = true
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task(id: prefix) {
                if !prefix.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                await onLoadSuggestions(prefix)
            }
            .sheet(isPresented: $showsManagerSheet) {
                if let managementServer {
                    WorkspaceManagerView(server: managementServer) {
                        await onRegistryChanged()
                    }
                    .adaptiveFormPresentation()
                }
            }
        }
        .adaptiveFormPresentation()
    }

    private func workspaceButton(path: String, name: String?) -> some View {
        Button {
            guard acceptedWorkspacePath == nil else { return }
            acceptedWorkspacePath = path
            dismiss()
            Task {
                await onSelect(path)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: path == effectiveSelectedWorkspacePath ? "checkmark.circle.fill" : "folder")
                    .foregroundStyle(path == effectiveSelectedWorkspacePath ? Color.accentColor : Color(.appTextSecondary))
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(name?.isEmpty == false ? name ?? path.lastPathComponentFallback : path.lastPathComponentFallback)
                        .font(AppFont.body())
                        .foregroundStyle(.appPrimary)

                    Text(path)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .disabled(acceptedWorkspacePath != nil)
    }

    private var savedWorkspaceRows: [WorkspacePickerRow] {
        workspaceRoots.compactMap { root in
            guard let path = root.path, !path.isEmpty else { return nil }
            return WorkspacePickerRow(path: path, name: root.name)
        }
        .deduplicated()
    }

    private var suggestionRows: [String] {
        let savedPaths = Set(savedWorkspaceRows.map(\.path))
        var seen = Set<String>()
        return suggestions.compactMap { path in
            guard !path.isEmpty,
                  !savedPaths.contains(path),
                  path != effectiveSelectedWorkspacePath,
                  seen.insert(path).inserted else { return nil }
            return path
        }
    }

    private var effectiveSelectedWorkspacePath: String? {
        acceptedWorkspacePath ?? selectedWorkspacePath
    }
}

private struct WorkspacePickerRow: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String?
}

private extension Array where Element == WorkspacePickerRow {
    func deduplicated() -> [WorkspacePickerRow] {
        var seen = Set<String>()
        return filter { seen.insert($0.path).inserted }
    }
}

extension String {
    var lastPathComponentFallback: String {
        let component = (self as NSString).lastPathComponent
        return component.isEmpty ? self : component
    }
}

private struct PromptCacheSettingsRow: View {
    let clock: PromptCacheClock
    let state: PromptCacheState

    var body: some View {
        LabeledContent {
            Text(state.timeLeft ?? String(localized: "Cold"))
                .monospacedDigit()
                .accessibilityLabel(Text(verbatim: state.spokenTimeLeft ?? String(localized: "Cold")))
        } label: {
            Label {
                Text("Prompt Cache")
                switch state {
                case .live: Text("Until \(clock.warmUntil, format: .dateTime.hour().minute())")
                case .cold: Text("Next message re-processes the full prompt")
                }
            } icon: {
                Image(systemName: state.systemImage).foregroundStyle(state.tint)
            }
        }
    }
}
