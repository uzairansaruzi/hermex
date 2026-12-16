import SwiftUI

struct MemoryView: View {
    let server: URL
    let onAPIError: (Error) -> Void
    private let profile: String?

    @State private var viewModel: MemoryViewModel
    @State private var editingSection: MemorySection?
    @State private var refreshID = UUID()

    init(server: URL, onAPIError: @escaping (Error) -> Void) {
        self.server = server
        self.onAPIError = onAPIError
        profile = nil
        _viewModel = State(initialValue: MemoryViewModel(server: server))
    }

    init(server: URL, client: any MemoryDataClient, profile: String, onAPIError: @escaping (Error) -> Void) {
        self.server = server
        self.onAPIError = onAPIError
        self.profile = profile
        _viewModel = State(initialValue: MemoryViewModel(server: server, client: client))
    }

    var body: some View {
        content
            .themedPageBackground()
            .navigationTitle("Memory")
            .onAppear { UsageReports.shared.record(.memory) }
            .modifier(MemoryProfileSubtitle(profile: profile))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshID = UUID()
                    } label: {
                        if viewModel.isLoading {
                            ProgressView()
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isBusy)
                }
            }
            .sheet(item: $editingSection) { section in
                MemoryEditSheet(
                    section: section,
                    initialContent: viewModel.content(for: section),
                    limit: viewModel.characterLimit(for: section),
                    isReadOnly: viewModel.isReadOnly(section),
                    notesNextSession: viewModel.features.editsApplyNextSession,
                    supportsEntries: viewModel.features.supportsEntries && section != .soul,
                    isSaving: viewModel.isSaving,
                    isReloading: viewModel.isReloading,
                    isConflicted: viewModel.conflictedSection == section,
                    errorMessage: viewModel.actionErrorMessage
                ) { content, loaded in
                    let didSave = await viewModel.save(section: section, content: content, loaded: loaded)
                    if !Task.isCancelled, let lastError = viewModel.lastError {
                        onAPIError(lastError)
                    }
                    return didSave
                } onReload: {
                    let text = await viewModel.reload(section)
                    if !Task.isCancelled, let lastError = viewModel.lastError {
                        onAPIError(lastError)
                    }
                    return text
                }
            }
            .task(id: refreshID) {
                await loadMemory()
            }
            .transcriptLinks()
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && !viewModel.hasLoaded {
            ProgressView("Loading memory...")
        } else if let errorMessage = viewModel.errorMessage, !viewModel.hasLoaded {
            ContentUnavailableView {
                Label("Could Not Load Memory", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    refreshID = UUID()
                }
            }
        } else if !viewModel.hasLoaded {
            ProgressView("Loading memory...")
        } else {
            AppList {
                ForEach(viewModel.visibleSections) { section in
                    Section {
                        MemoryDocument(
                            title: section.title,
                            systemImage: section.systemImage,
                            modifiedAt: viewModel.modifiedAt(for: section),
                            isEditingDisabled: viewModel.isBusy,
                            onEdit: viewModel.isReadOnly(section) ? nil : {
                                viewModel.clearActionError()
                                editingSection = section
                            }
                        ) {
                            MemorySectionContent(
                                section: section,
                                content: viewModel.content(for: section),
                                supportsEntries: viewModel.features.supportsEntries && section != .soul
                            )
                        }
                    }
                }

                if viewModel.showsProjectContext {
                    Section {
                        MemoryDocument(
                            title: String(localized: "Project Context"),
                            systemImage: "folder.badge.gearshape",
                            modifiedAt: viewModel.projectContextMtime
                        ) {
                            MarkdownRenderer(content: viewModel.projectContextText ?? "")
                        }
                    } appFooter: {
                        ProjectContextSectionFooter(
                            detail: viewModel.projectContextDetail,
                            isShadowed: viewModel.isProjectContextShadowed
                        )
                    }
                }
            }
            .listSectionSpacing(.compact)
            .refreshable {
                await loadMemory()
            }
            .environment(\.markdownTableEdgeFadeColor, Color(.appGroupedSurface))
        }
    }

    private func loadMemory() async {
        await viewModel.load()

        if !Task.isCancelled, let lastError = viewModel.lastError {
            onAPIError(lastError)
        }
    }
}

private struct MemoryDocument<Content: View>: View {
    let title: String
    let systemImage: String
    let modifiedAt: Date?
    var isEditingDisabled = false
    var onEdit: (() -> Void)?
    @ViewBuilder let content: Content

    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: systemImage)
                            .font(AppFont.title3())
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(AppFont.headline())
                            if let modifiedAt {
                                Text("Modified \(modifiedAt, style: .relative) ago")
                                    .font(AppFont.caption())
                                    .foregroundStyle(.appSecondary)
                            }
                        }
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                            .font(AppFont.caption(weight: .semibold))
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(isExpanded ? Text("Collapse section") : Text("Expand section"))

                if let onEdit {
                    Button(action: onEdit) {
                        Label("Edit \(title)", systemImage: "pencil")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(isEditingDisabled)
                    .buttonStyle(.borderless)
                } else {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.appSecondary)
                        .accessibilityLabel(Text("Read-only"))
                        .frame(minWidth: 44)
                }
            }
            if isExpanded {
                content
                    .padding(.bottom, 6)
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }
}

private struct MemoryProfileSubtitle: ViewModifier {
    let profile: String?

    func body(content: Content) -> some View {
        if #available(iOS 26, *), let profile {
            content.navigationSubtitle(profile)
        } else {
            content
        }
    }
}

private struct ProjectContextSectionFooter: View {
    let detail: String?
    let isShadowed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let detail {
                Text(verbatim: detail)
            }
            if isShadowed {
                Text("A workspace-local file is overriding the global project context.")
            }
        }
    }
}

private struct MemorySectionContent: View {
    let section: MemorySection
    let content: String
    let supportsEntries: Bool

    var body: some View {
        let entries = supportsEntries ? MemoryCanonicalizer.entries(in: content) : []
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (supportsEntries && entries.isEmpty) {
            Text(section.emptyMessage)
                .foregroundStyle(.appSecondary)
                .italic()
        } else if supportsEntries {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(entries.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    MarkdownRenderer(content: entries[index])
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = entries[index]
                            }
                        }
                }
            }
        } else {
            MarkdownRenderer(content: content)
        }
    }
}

private struct MemoryDraft {
    struct Entry: Identifiable {
        let id = UUID()
        var text: String
    }

    var source: String
    var entries: [Entry]
    let usesEntries: Bool

    init(_ text: String, usesEntries: Bool) {
        self.usesEntries = usesEntries
        source = text
        entries = usesEntries ? MemoryCanonicalizer.entries(in: text).map { Entry(text: $0) } : []
    }

    var text: String {
        usesEntries ? entries.map(\.text).joined(separator: MemoryCanonicalizer.separator) : source
    }
}

private struct MemoryEditSheet: View {
    let section: MemorySection
    let limit: Int?
    let isReadOnly: Bool
    let notesNextSession: Bool
    let supportsEntries: Bool
    let isSaving: Bool
    let isReloading: Bool
    let isConflicted: Bool
    let errorMessage: String?
    let onSave: (String, String) async -> Bool
    let onReload: () async -> String?

    @State private var draft: MemoryDraft
    @State private var removed: (entry: MemoryDraft.Entry, index: Int)?
    @FocusState private var focusedEntry: UUID?
    @FocusState private var isEditingText: Bool
    @State private var loaded: String
    @State private var review: MemoryReview?
    @State private var showsReview = false
    @State private var isConfirmingDiscard = false
    @State private var operation: Operation?
    private enum Operation { case save, reload }
    @Environment(\.dismiss) private var dismiss

    init(
        section: MemorySection,
        initialContent: String,
        limit: Int?,
        isReadOnly: Bool,
        notesNextSession: Bool,
        supportsEntries: Bool,
        isSaving: Bool,
        isReloading: Bool,
        isConflicted: Bool,
        errorMessage: String?,
        onSave: @escaping (String, String) async -> Bool,
        onReload: @escaping () async -> String?
    ) {
        self.section = section
        self.limit = limit
        self.isReadOnly = isReadOnly
        self.notesNextSession = notesNextSession
        self.supportsEntries = supportsEntries
        self.isSaving = isSaving
        self.isReloading = isReloading
        self.isConflicted = isConflicted
        self.errorMessage = errorMessage
        self.onSave = onSave
        self.onReload = onReload
        _draft = State(initialValue: MemoryDraft(initialContent, usesEntries: supportsEntries))
        _loaded = State(initialValue: initialContent)
    }

    private var isBusy: Bool { isSaving || isReloading || operation != nil }
    private var needsReview: Bool { !isReadOnly && (isConflicted || review != nil) }

    var body: some View {
        let content = draft.text
        let count = limit.map { MemoryCharacterCount(draft: content, limit: $0) }
        let hasChanges = supportsEntries
            ? MemoryCanonicalizer.canonical(content) != MemoryCanonicalizer.canonical(loaded)
            : content != loaded
        NavigationStack {
            VStack(spacing: 0) {
                if needsReview || errorMessage != nil || isReadOnly || notesNextSession || count != nil {
                    ViewThatFits(in: .vertical) {
                        editorStatus(count).fixedSize(horizontal: false, vertical: true)
                        ScrollView { editorStatus(count) }
                    }
                    .background(Color(.appSurface))
                    Divider()
                }

                if draft.usesEntries {
                    entryEditor
                        .disabled(isBusy || isReadOnly)
                    if !isReadOnly {
                        Divider()
                        entryActions.disabled(isBusy)
                    }
                } else {
                    TextEditor(text: $draft.source)
                        .focused($isEditingText)
                        .font(AppFont.mono())
                        .scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(isBusy || isReadOnly)
                        .accessibilityLabel(section.title)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(minHeight: 88)
                }
            }
            .themedPageBackground()
            .navigationTitle("Edit \(section.title)")
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { isConfirmingDiscard = true } else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
                    .confirmationDialog("Discard Changes", isPresented: $isConfirmingDiscard, titleVisibility: .hidden) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }

                if supportsEntries {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            removed = nil
                            draft = MemoryDraft(content, usesEntries: !draft.usesEntries)
                        } label: {
                            if draft.usesEntries {
                                Label("Plain text", systemImage: "text.alignleft")
                            } else {
                                Label("Entries", systemImage: "list.bullet")
                            }
                        }
                        .disabled(isBusy)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        focusedEntry = nil
                        isEditingText = false
                        operation = .save
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!hasChanges || isBusy || isReadOnly || needsReview || count?.isOver == true)
                }
            }
        }
        .task(id: operation) {
            guard let operation else { return }
            switch operation {
            case .save:
                let saved = await onSave(content, loaded)
                guard !Task.isCancelled else { return }
                self.operation = nil
                if saved { dismiss() }
            case .reload:
                let text = await onReload()
                guard !Task.isCancelled else { return }
                self.operation = nil
                guard let text else { return }
                let comparison = MemoryReview(
                    title: section.title, loaded: loaded, draft: content, server: text, usesEntries: draft.usesEntries
                )
                if comparison.changes.isEmpty || text == loaded {
                    let merged = comparison.content(keepingDraft: [])
                    if text != loaded, merged != content {
                        removed = nil
                        draft = MemoryDraft(merged, usesEntries: draft.usesEntries)
                    }
                    loaded = text
                    review = nil
                } else {
                    review = comparison
                    showsReview = true
                }
            }
        }
        .sheet(isPresented: $showsReview) {
            if let review {
                EditReview(changes: review.changes) { keepingDraft in
                    let merged = review.content(keepingDraft: keepingDraft)
                    removed = nil
                    draft = MemoryDraft(merged, usesEntries: draft.usesEntries)
                    loaded = review.server
                    self.review = nil
                }
            }
        }
        .interactiveDismissDisabled(isBusy || hasChanges)
        .adaptiveFormPresentation()
    }

    private var entryEditor: some View {
        ScrollViewReader { proxy in
            AppList {
                ForEach($draft.entries) { $entry in
                    TextField("Memory entry", text: $entry.text, axis: .vertical)
                        .font(AppFont.body())
                        .textFieldStyle(.plain)
                        .focused($focusedEntry, equals: entry.id)
                        .padding(.vertical, 6)
                        .id(entry.id)
                        .listRowSeparator(.visible)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                guard let index = draft.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                                removed = (draft.entries.remove(at: index), index)
                            }
                        }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: CGSize.self) { geometry in
                geometry.containerSize
            } action: { oldSize, newSize in
                if let focusedEntry, oldSize.width != newSize.width || newSize.height < oldSize.height {
                    proxy.scrollTo(focusedEntry, anchor: .center)
                }
            }
            .onChange(of: focusedEntry) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(minHeight: 72)
    }

    private var entryActions: some View {
        HStack(spacing: 12) {
            Button {
                if let empty = draft.entries.first(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    focusedEntry = empty.id
                } else {
                    let entry = MemoryDraft.Entry(text: "")
                    draft.entries.append(entry)
                    focusedEntry = entry.id
                }
            } label: {
                Label("Add entry", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            if let removed {
                Button {
                    draft.entries.insert(removed.entry, at: min(removed.index, draft.entries.count))
                    self.removed = nil
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            if focusedEntry != nil {
                Button {
                    focusedEntry = nil
                } label: {
                    Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .font(AppFont.body(weight: .medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
        .background(Color(.appSurface))
    }

    private func editorStatus(_ count: MemoryCharacterCount?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if needsReview || isReadOnly {
                if needsReview {
                    Label("Changed on the host", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(AppFont.headline())
                }
                HStack(spacing: 24) {
                    if needsReview {
                        Button("Review", systemImage: "arrow.left.arrow.right") {
                            focusedEntry = nil
                            isEditingText = false
                            operation = .reload
                        }
                        .disabled(isBusy)
                    }
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = draft.text
                    }
                }
                .frame(minHeight: 44)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(AppFont.footnote())
                    .foregroundStyle(.red)
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    editNotice
                    Spacer(minLength: 0)
                    if let count { MemoryEditCount(count: count) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let count { MemoryEditCount(count: count) }
                    editNotice
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var editNotice: some View {
        Group {
            if isReadOnly {
                Label("Read-only", systemImage: "lock.fill")
            } else if notesNextSession {
                Text("Edits apply from the agent's next session.")
            }
        }
        .font(AppFont.footnote())
        .foregroundStyle(.appSecondary)
    }
}

private struct MemoryEditCount: View {
    let count: MemoryCharacterCount

    var body: some View {
        let used = count.count.formatted()
        let limit = count.limit.formatted()
        Group {
            if count.isOver {
                Text("\(used) / \(limit) · \(count.overBy.formatted()) over")
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("\(used) of \(limit) characters, \(count.overBy.formatted()) over the limit"))
            } else {
                Text(verbatim: "\(used) / \(limit)")
                    .foregroundStyle(.appSecondary)
                    .accessibilityLabel(Text("\(used) of \(limit) characters"))
            }
        }
        .font(AppFont.footnote(weight: .medium))
        .monospacedDigit()
    }
}

private extension MemorySection {
    var title: String {
        switch self {
        case .memory:
            return String(localized: "My Notes")
        case .user:
            return String(localized: "User Profile")
        case .soul:
            return String(localized: "Agent Soul")
        }
    }

    var emptyMessage: String {
        switch self {
        case .memory:
            return String(localized: "No notes yet.")
        case .user:
            return String(localized: "No profile yet.")
        case .soul:
            return String(localized: "No soul defined yet.")
        }
    }

    var systemImage: String {
        switch self {
        case .memory:
            return "brain"
        case .user:
            return "person.crop.circle"
        case .soul:
            return "sparkles"
        }
    }
}
