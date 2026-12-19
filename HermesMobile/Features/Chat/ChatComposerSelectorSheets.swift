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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsWorkspacePicker = false

    var body: some View {
        NavigationStack {
            AppList {
                Button { showsWorkspacePicker = true } label: {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text(workspaceTitle)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.forward")
                                .font(AppFont.caption(weight: .semibold))
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Label("Workspace", systemImage: "folder")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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

                ContextWindowIndicatorView(snapshot: contextSnapshot, loadBreakdown: loadContextBreakdown)

                if let onFind {
                    Button("Find in Chat", systemImage: "magnifyingglass", action: onFind)
                }

                if let promptJump, promptJump.isAvailable {
                    Button("Jump to Prompt", systemImage: "text.bubble", action: onJumpToPrompt)
                        .disabled(promptJump.source == nil)
                }

                if let promptCache {
                    PromptCacheTimeline(clock: promptCache) { state in
                        if let state { PromptCacheSettingsRow(clock: promptCache, state: state) }
                    }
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var prefix = ""
    @State private var loadedPrefix: String?
    @State private var acceptedWorkspacePath: String?
    @State private var showsManagerSheet = false
    @State private var registryRevision = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        let rows = WorkspacePickerRows(
            workspaceRoots: workspaceRoots,
            current: selectedWorkspacePath,
            suggestions: loadedPrefix == query ? suggestions : [],
            query: query,
            allowsCustomPath: allowsCustomPath
        )
        NavigationStack {
            AppList {
                Section {
                    pathField
                    if let custom = rows.custom, HermesFolderCompletion.completes(custom.path) {
                        workspaceButton(custom, custom: true)
                    }
                }

                if let current = rows.current {
                    Section("Current") { workspaceButton(current, selected: true) }
                }

                if !rows.saved.isEmpty {
                    Section("Saved Workspaces") {
                        ForEach(rows.saved) { row in workspaceButton(row) }
                    }
                }

                if !rows.suggestions.isEmpty {
                    Section("Suggestions") {
                        ForEach(rows.suggestions) { row in workspaceButton(row) }
                    }
                }

                if let custom = rows.custom, !HermesFolderCompletion.completes(custom.path) {
                    Section { workspaceButton(custom, custom: true) }
                }

                if loadedPrefix == query, rows.isEmpty {
                    ContentUnavailableView {
                        Label("No Workspaces", systemImage: "folder")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .themedPageBackground()
            .navigationTitle("Choose Workspace")
            .editorNavigationBar()
            .toolbar {
                if managementServer != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Manage") { showsManagerSheet = true }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: SuggestionRequest(query: query, registryRevision: registryRevision)) {
                let requested = query
                loadedPrefix = nil
                if !requested.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                await onLoadSuggestions(requested)
                guard !Task.isCancelled, requested == query else { return }
                loadedPrefix = requested
            }
            .sheet(isPresented: $showsManagerSheet) {
                if let managementServer {
                    WorkspaceManagerView(server: managementServer) {
                        loadedPrefix = nil
                        await onRegistryChanged()
                        registryRevision += 1
                    }
                    .adaptiveFormPresentation()
                }
            }
        }
        .adaptiveFormPresentation()
    }

    private var query: String { prefix.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var pathField: some View {
        HStack(spacing: 6) {
            if allowsCustomPath, let parent = WorkspacePickerRows.parent(of: query) {
                Button {
                    prefix = parent
                } label: {
                    Image(systemName: "arrow.up.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Parent folder")
                .accessibilityValue(parent)
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
            }

            TextField("Workspace path", text: $prefix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .truncationMode(.middle)
                .submitLabel(.done)
                .focused($isFocused)
                .onSubmit { isFocused = false }

            if !prefix.isEmpty {
                Button {
                    prefix = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.appSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .frame(minHeight: 44)
        .buttonStyle(.plain)
    }

    private func workspaceButton(_ row: WorkspacePickerRow, selected: Bool = false, custom: Bool = false) -> some View {
        let showsPath = row.title != row.path || custom
        let scrollsPath = showsPath && dynamicTypeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    guard acceptedWorkspacePath == nil else { return }
                    acceptedWorkspacePath = row.path
                    dismiss()
                    guard !selected else { return }
                    Task { await onSelect(row.path) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected ? "checkmark.circle.fill" : custom ? "arrow.turn.down.right" : "folder")
                            .foregroundStyle(selected ? Color.accentColor : Color(.appTextSecondary))
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(minWidth: 22)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(custom ? String(localized: "Use this folder") : row.title)
                                .font(AppFont.body(weight: selected ? .semibold : .regular))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                .foregroundStyle(.appPrimary)
                            if showsPath && !scrollsPath {
                                Text(verbatim: row.path)
                                    .font(AppFont.footnote())
                                    .foregroundStyle(.appSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityValue(Text(verbatim: row.path), isEnabled: scrollsPath)
                .accessibilityAddTraits(selected ? .isSelected : [])

                if allowsCustomPath, !custom, HermesFolderCompletion.completes(row.path) {
                    Button {
                        prefix = row.path.hasSuffix("/") ? row.path : row.path + "/"
                        isFocused = false
                    } label: {
                        Image(systemName: "arrow.forward.circle")
                            .font(AppFont.title3())
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Open \(row.title)"))
                    .accessibilityValue(row.path)
                }
            }

            if scrollsPath {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: row.path)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                        .fixedSize()
                        .frame(minHeight: 44)
                }
                .defaultScrollAnchor(.trailing, for: .initialOffset)
                .defaultScrollAnchor(.leading, for: .alignment)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .disabled(acceptedWorkspacePath != nil)
    }
}

private struct SuggestionRequest: Equatable {
    let query: String
    let registryRevision: Int
}

struct WorkspacePickerRows {
    let current: WorkspacePickerRow?
    let custom: WorkspacePickerRow?
    let saved: [WorkspacePickerRow]
    let suggestions: [WorkspacePickerRow]

    var isEmpty: Bool { current == nil && custom == nil && saved.isEmpty && suggestions.isEmpty }

    init(workspaceRoots: [WorkspaceRoot], current: String?, suggestions: [String], query: String, allowsCustomPath: Bool) {
        func key(_ path: String) -> String {
            guard allowsCustomPath, path.count > 1, path.hasSuffix("/") else { return path }
            return String(path.dropLast())
        }

        let currentPath = current.flatMap { $0.isEmpty ? nil : $0 }
        let currentKey = currentPath.map(key)
        let selectedName = workspaceRoots.first { $0.path.map(key) == currentKey }?.name
        self.current = currentPath.flatMap { path in
            let matches = !HermesFolderCompletion.completes(query)
                && (path.localizedStandardContains(query) || selectedName?.localizedStandardContains(query) == true)
            guard query.isEmpty || key(query) == currentKey || matches else { return nil }
            return WorkspacePickerRow(path: path, name: selectedName)
        }

        var seen = Set([self.current.map { key($0.path) }].compactMap { $0 })
        saved = workspaceRoots.compactMap { root in
            guard let path = root.path, !path.isEmpty,
                  query.isEmpty || path.localizedStandardContains(query) || root.name?.localizedStandardContains(query) == true,
                  seen.insert(key(path)).inserted else { return nil }
            return WorkspacePickerRow(path: path, name: root.name)
        }
        self.suggestions = suggestions.compactMap { path in
            guard !path.isEmpty, seen.insert(key(path)).inserted else { return nil }
            return WorkspacePickerRow(path: path)
        }
        custom = allowsCustomPath && !query.isEmpty && !seen.contains(key(query))
            ? WorkspacePickerRow(path: query) : nil
    }

    static func parent(of path: String) -> String? {
        guard HermesFolderCompletion.completes(path), path != "/", path != "~/" else { return nil }
        let trimmed = path.hasSuffix("/") ? path.dropLast() : path[...]
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        return String(trimmed[...slash])
    }
}

struct WorkspacePickerRow: Identifiable, Equatable {
    var id: String { path }
    let path: String
    var name: String?

    var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? path.lastPathComponentFallback }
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
                if case .live = state {
                    Text("Until \(clock.warmUntil, format: .dateTime.hour().minute())")
                }
            } icon: {
                Image(systemName: state.systemImage).foregroundStyle(state.tint)
            }
        }
    }
}
