import SwiftUI

struct FileBrowserView: View {
    private enum Scope { case chat, workspace }

    let onAPIError: (Error) -> Void
    let onAddToPrompt: ((String) -> Void)?
    let onMentionFile: ((WorkspaceFileMention) -> Void)?
    let onReturnToChat: (() -> Void)?
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

    private let files: (any WorkspaceFileClient)?
    private let search: FileWorkspaceSearch?
    private let chatOutputs: ChatOutputsView?
    @State private var scope = Scope.chat
    @State private var hasOpenedWorkspace = false
    @State private var viewModel: FileBrowserViewModel
    @State private var searchText = ""
    @State private var searchAttempt = 0
    @State private var openedFile: FileTreeNode?
    @State private var openedFilePrefetch: Task<FileResponse, Error>?

    init(
        files: (any WorkspaceFileClient)?,
        search: FileWorkspaceSearch? = nil,
        chatOutputs: ChatOutputsView? = nil,
        onAPIError: @escaping (Error) -> Void,
        onAddToPrompt: ((String) -> Void)? = nil,
        onMentionFile: ((WorkspaceFileMention) -> Void)? = nil,
        onReturnToChat: (() -> Void)? = nil
    ) {
        self.files = files
        self.search = search
        self.chatOutputs = chatOutputs
        self.onAPIError = onAPIError
        self.onAddToPrompt = onAddToPrompt
        self.onMentionFile = onMentionFile
        self.onReturnToChat = onReturnToChat
        _viewModel = State(initialValue: FileBrowserViewModel(files: files))
    }

    var body: some View {
        VStack(spacing: 0) {
            if chatOutputs != nil, files != nil {
                Picker("Files", selection: $scope) {
                    Text("This Chat").tag(Scope.chat)
                    Text("Workspace").tag(Scope.workspace)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            if let chatOutputs, files == nil || scope == .chat {
                chatOutputs
            } else {
                workspace
            }
        }
        .themedPageBackground()
        .task(id: WorkspaceLoadKey(scope: files?.scope, requested: hasOpenedWorkspace)) {
            guard hasOpenedWorkspace else { return }
            await viewModel.switchWorkspace(to: files)
            guard !Task.isCancelled else { return }
            await viewModel.loadInitialRootIfNeeded()
            guard !Task.isCancelled else { return }
            handleLastError()
        }
        .preserveNavigationOnResize()
        .navigationTitle("Files")
        .onAppear { UsageReports.shared.record(.workspace) }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openedFile) { node in
            FilePreviewView(
                files: viewModel.files,
                entry: node.entry,
                prefetchedFile: openedFilePrefetch,
                onAPIError: onAPIError,
                onAddToPrompt: onAddToPrompt,
                onMentionFile: mentionAction,
                onReturnToChat: onReturnToChat
            )
            .id(node.id)
        }
        .onChange(of: files?.scope) {
            openedFile = nil
            openedFilePrefetch?.cancel()
            openedFilePrefetch = nil
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            searchBar
            content
                .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.workspace)
        }
        .onAppear { hasOpenedWorkspace = true }
        .task(id: WorkspaceSearchKey(query: searchText, scope: files?.scope, attempt: searchAttempt)) {
            await viewModel.searchWorkspace(searchText, in: files?.scope, using: search)
        }
    }

    @ViewBuilder
    private var content: some View {
        let visibleNodes = viewModel.visibleNodes(matching: searchText)
        let workspaceSearch = search == nil ? nil
            : viewModel.workspaceSearchState(for: searchText, in: files?.scope, hiding: visibleNodes)
        let showsWorkspaceSection = workspaceSearch.map { $0 != .found([]) } ?? false

        if !viewModel.tree.isRootLoaded && viewModel.errorMessage == nil && !showsWorkspaceSection {
            ProgressView("Loading files...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage = viewModel.errorMessage, !viewModel.tree.isRootLoaded, !showsWorkspaceSection {
            ContentUnavailableView {
                Label("Could Not Load Files", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task {
                        await viewModel.retryRoot()
                        handleLastError()
                    }
                }
            }
        } else if visibleNodes.isEmpty, !showsWorkspaceSection {
            ContentUnavailableView {
                Label(searchText.isEmpty ? "No Files" : "No Matches", systemImage: searchText.isEmpty ? "folder" : "magnifyingglass")
            }
        } else {
            AppList(rows: .plain) {
                if let workspaceSearch, showsWorkspaceSection {
                    workspaceSection(workspaceSearch)
                    if !visibleNodes.isEmpty {
                        Section {
                            treeRows(visibleNodes)
                        } header: {
                            sectionHeader("Open Folders")
                        }
                    }
                } else {
                    treeRows(visibleNodes)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await viewModel.refresh()
                handleLastError()
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if viewModel.isLoadingRoot {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading files...")
                    }
                    .font(AppFont.footnote())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .background(Color(.appSurface))
                } else if let errorMessage = viewModel.errorMessage {
                    HStack(spacing: 12) {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(2)

                        Spacer(minLength: 0)

                        Button("Try Again") {
                            Task {
                                await viewModel.retryRoot()
                                handleLastError()
                            }
                        }
                        .font(AppFont.footnote(weight: .semibold))
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .background(Color(.appSurface))
                }
            }
        }
    }

    private func treeRows(_ visibleNodes: [VisibleFileTreeNode]) -> some View {
        ForEach(visibleNodes) { item in
            FileTreeRowView(
                item: item,
                isExpanded: viewModel.isExpanded(item.node.path),
                isLoading: viewModel.isLoading(item.node.path),
                isSelected: item.node.path == viewModel.selectedPath,
                hasLoadFailure: viewModel.loadFailure(for: item.node.path) != nil,
                childCount: viewModel.childCount(of: item.node.path),
                onPressDown: { viewModel.prefetchFile(at: item.node.path) },
                onTap: { open(item.node) }
            )
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowSeparator(.hidden)
            .contextMenu {
                fileActions(path: item.node.path, canMention: item.node.canMention)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                fileActions(path: item.node.path, canMention: item.node.canMention)
            }
        }
    }

    private var mentionAction: ((WorkspaceFileMention) -> Void)? {
        guard viewModel.files?.scope == files?.scope, viewModel.files?.supportsFileMentions == true else { return nil }
        return onMentionFile
    }

    @ViewBuilder
    private func fileActions(path: String, canMention: Bool) -> some View {
        if canMention, let onMentionFile = mentionAction, let mention = WorkspaceFileMention(path: path) {
            Button("Mention in Chat", systemImage: "at") {
                if mentionAction != nil { onMentionFile(mention) }
            }
            .tint(.swipeBackground(.appAccent))
        }
        if let copyablePath = FilePreviewViewModel.copyablePath(path) {
            Button("Copy Path", systemImage: "link") {
                UIPasteboard.general.string = copyablePath
                ChatHaptics.copied(isEnabled: isHapticsEnabled)
            }
            .tint(.swipeBackground(.systemGray))
        }
    }

    private func workspaceSection(_ state: WorkspaceSearchState) -> some View {
        Section {
            switch state {
            case .searching:
                Text("Searching…")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
            case .openFoldersOnly, .unavailable:
                HStack(spacing: 12) {
                    Label("Workspace search unavailable", systemImage: state == .openFoldersOnly ? "magnifyingglass" : "exclamationmark.triangle")
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)

                    if state == .unavailable {
                        Spacer(minLength: 0)
                        Button("Try Again") { searchAttempt += 1 }
                            .font(AppFont.footnote(weight: .semibold))
                            .buttonStyle(.borderless)
                    }
                }
                .frame(minHeight: 42)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)
            case .found(let matches):
                ForEach(matches) { match in
                    WorkspaceSearchRowView(match: match) { open(match) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                        .listRowSeparator(.hidden)
                        .contextMenu { fileActions(path: match.path, canMention: !match.isDirectory) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            fileActions(path: match.path, canMention: !match.isDirectory)
                        }
                }
            }
        } header: {
            sectionHeader("Workspace")
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(AppFont.footnote(weight: .semibold))
            .foregroundStyle(.appSecondary)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)

            TextField("Search files", text: $searchText)
                .font(AppFont.body())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppFont.body())
                        .foregroundStyle(.appSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear file search")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, searchText.isEmpty ? 14 : 2)
        .frame(minHeight: 46)
        .background(Color(.appText).opacity(0.065), in: Capsule())
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.appCanvas))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func open(_ node: FileTreeNode) {
        if node.isDirectory {
            Task {
                await viewModel.toggleDirectory(node.path)
                handleLastError()
            }
            return
        }

        openedFilePrefetch = viewModel.takePrefetch(for: node.path)
        openedFile = node
        Task { await viewModel.select(path: node.path) }
    }

    private func open(_ match: ComposerFilePathSearch.Match) {
        guard let node = viewModel.openWorkspaceHit(match) else { return }
        openedFilePrefetch = nil
        openedFile = node
    }

    private func handleLastError() {
        if let error = viewModel.takeLastError() {
            onAPIError(error)
        }
    }
}

private struct WorkspaceLoadKey: Equatable {
    let scope: String?
    let requested: Bool
}


private extension FileTreeNode {
    var canMention: Bool { !isDirectory && !isSymlink && entry.targetOutsideWorkspace != true }
}

private struct WorkspaceSearchKey: Equatable {
    let query: String
    let scope: String?
    let attempt: Int
}

private struct WorkspaceSearchRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let match: ComposerFilePathSearch.Match
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Color.clear.frame(width: 12, height: 1)

                FileIcon.resolve(match.name).image
                    .resizable()
                    .scaledToFit()
                    .frame(width: 19, height: 19)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(match.name)
                        .font(AppFont.callout(weight: .medium))
                        .foregroundStyle(.appPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)

                    if !match.parentPath.isEmpty {
                        Text(match.parentPath)
                            .font(AppFont.mono(style: .caption))
                            .foregroundStyle(.appSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(FileTreeRowButtonStyle(isSelected: false, onPressChanged: { _ in }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(match.parentPath.isEmpty ? match.name : String(localized: "\(match.name), in \(match.parentPath)"))
    }
}

private struct FileTreeRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: VisibleFileTreeNode
    let isExpanded: Bool
    let isLoading: Bool
    let isSelected: Bool
    let hasLoadFailure: Bool
    let childCount: Int?
    let onPressDown: () -> Void
    let onTap: () -> Void

    private var node: FileTreeNode { item.node }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 9) {
                if node.isDirectory {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.appSecondary)
                        .frame(width: 12)
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }

                icon
                    .frame(width: 22)

                Text(node.name)
                    .font(AppFont.callout(weight: isSelected || node.isDirectory ? .semibold : .regular))
                    .foregroundStyle(.appPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                trailingAccessory
            }
            .padding(.leading, 8 + CGFloat(min(item.depth, dynamicTypeSize.isAccessibilitySize ? 3 : 7)) * 16)
            .padding(.trailing, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(FileTreeRowButtonStyle(isSelected: isSelected, onPressChanged: { isPressed in
            if isPressed, !node.isDirectory {
                onPressDown()
            }
        }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        if node.isDirectory {
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else if hasLoadFailure {
                Image(systemName: "exclamationmark.triangle")
                    .font(AppFont.caption())
                    .foregroundStyle(.orange)
            } else if let childCount {
                Text(childCount, format: .number)
                    .font(AppFont.caption(weight: .medium))
                    .foregroundStyle(.appSecondary)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(.appText).opacity(0.065), in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if node.isDirectory || node.isSymlink {
            Image(systemName: node.isSymlink ? "link" : isExpanded ? "folder.fill" : "folder")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(isExpanded ? Color.accentColor : Color(.appTextSecondary))
        } else {
            FileIcon.resolve(node.name).image
                .resizable()
                .scaledToFit()
                .frame(width: 19, height: 19)
        }
    }

    private var accessibilityLabel: String {
        let kind: String
        if node.isSymlink {
            kind = String(localized: "Link")
        } else {
            kind = node.isDirectory ? String(localized: "Folder") : String(localized: "File")
        }
        return String(localized: "\(kind), \(node.name)")
    }

    private var accessibilityValue: String {
        guard node.isDirectory else { return "" }
        if hasLoadFailure { return String(localized: "Could Not Load Files") }
        return isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")
    }
}

private struct FileTreeRowButtonStyle: ButtonStyle {
    let isSelected: Bool
    let onPressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(background(isPressed: configuration.isPressed))
            )
            .onChange(of: configuration.isPressed) { _, isPressed in
                onPressChanged(isPressed)
            }
    }

    private func background(isPressed: Bool) -> Color {
        if isPressed { return Color(.appFillTertiary) }
        return isSelected ? Color(.appFillSecondary) : .clear
    }
}
