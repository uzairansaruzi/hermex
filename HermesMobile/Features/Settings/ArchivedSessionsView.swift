import SwiftUI

struct ArchivedSessionsView: View {
    let server: URL

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel: ArchivedSessionsViewModel
    @State private var openedSession: SessionSummary?
    @State private var openedHermesChat: HermesSessionChat?
    @State private var sessionPendingDeletion: SessionSummary?
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var bulk = BulkSelection()
    @AppStorage(SessionRowDisplaySettings.showMessageCountKey) private var showsSessionMessageCount = true
    @AppStorage(SessionRowDisplaySettings.showWorkspaceKey) private var showsSessionWorkspace = true

    init(server: URL) {
        self.server = server
        _viewModel = State(initialValue: ArchivedSessionsViewModel(server: server))
    }

    init(server: URL, hermes: HermesArchiveSource) {
        self.server = server
        _viewModel = State(initialValue: ArchivedSessionsViewModel(server: server, hermes: hermes))
    }

    var body: some View {
        let list = bulkList
        content(selectingIn: list)
            .bulkSelectionPanel(list, actions: [.unarchive], showsClose: false)
            .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
            .themedPageBackground()
            .navigationTitle("Archived Sessions")
            .toolbar {
                if viewModel.isHermes {
                    ToolbarItem(placement: .topBarTrailing) {
                        if bulk.isActive {
                            BulkSelectionCloseButton(selection: bulk)
                        } else {
                            Button("Select", action: beginSelecting)
                                .disabled(viewModel.sessions.isEmpty)
                        }
                    }
                }
            }
            .searchable(text: $searchText, isPresented: $isSearching, prompt: "Search sessions")
            .preserveNavigationOnResize(while: isSearching || !searchText.isEmpty)
            .navigationDestination(item: $openedSession) { session in
                ChatView(session: session, server: server)
            }
            .navigationDestination(item: $openedHermesChat) { chat in
                ChatView(hermesSession: chat).modifier(SessionScreenModifier(chat: chat)).id(chat.id)
                    .preserveNavigationOnResize()
            }
            .task {
                await load()
            }
            .refreshable {
                await load()
            }
            .onDisappear {
                bulk.end()
                if viewModel.isHermes, openedHermesChat == nil { viewModel.close() }
            }
            .onChange(of: scenePhase) {
                guard viewModel.isHermes else { return }
                switch scenePhase {
                case .background:
                    bulk.stop()
                    viewModel.close()
                case .active where openedHermesChat == nil && !viewModel.isConnected: Task { await load() }
                default: break
                }
            }
            .onChange(of: openedHermesChat == nil) { _, closed in
                if closed, viewModel.isHermes, !viewModel.isConnected { Task { await load() } }
            }
            .modifier(SessionDeletionConfirmation(session: $sessionPendingDeletion, delete: delete))
            .messageAlert("Action Failed", message: $viewModel.actionErrorMessage)
    }

    private var shownSessions: [SessionSummary] {
        SessionListViewModel.sortedSessions(viewModel.sessions, matching: searchText)
    }

    private var bulkList: BulkSelectionList? {
        guard bulk.isActive else { return nil }
        return BulkSelectionList(selection: bulk, candidates: viewModel.bulkCandidates(in: shownSessions))
    }

    private func beginSelecting() {
        bulk.begin(BulkSource(
            candidates: { viewModel.bulkCandidates(in: shownSessions) },
            change: { await viewModel.changeArchived($0 == .archive, $1, permit: $2) },
            stillApplies: { action, item in
                action == .unarchive ? viewModel.canArchiveAgain(item) : viewModel.isListed(item)
            }
        ))
    }

    @ViewBuilder
    private func content(selectingIn list: BulkSelectionList?) -> some View {
        let sessions = shownSessions
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if viewModel.isLoading && viewModel.sessions.isEmpty {
                    CompactStatusRow(title: String(localized: "Loading archived sessions..."), systemImage: "archivebox")
                        .padding(.horizontal, 24)
                } else if let errorMessage = viewModel.errorMessage, viewModel.sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        CompactStatusRow(title: String(localized: "Could not load archived sessions"), systemImage: "exclamationmark.triangle")

                        Text(errorMessage)
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(3)

                        Button("Try Again") {
                            Task { await load() }
                        }
                        .font(AppFont.subheadline(weight: .medium))
                        .foregroundStyle(.appPrimary)
                    }
                    .padding(.horizontal, 24)
                } else if viewModel.sessions.isEmpty && !viewModel.hasMore {
                    CompactStatusRow(title: String(localized: "No archived sessions"), systemImage: "archivebox")
                        .padding(.horizontal, 24)
                } else {
                    if sessions.isEmpty && !viewModel.hasMore {
                        CompactStatusRow(title: String(localized: "No matching sessions"), systemImage: "magnifyingglass")
                            .padding(.horizontal, 24)
                    }
                    VStack(spacing: 2) {
                        ForEach(sessions) { session in
                            if let list {
                                selectableRow(for: session, in: list)
                            } else {
                                archivedSessionRow(for: session)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    if viewModel.hasMore {
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            loadMoreRow
                        } else {
                            loadMoreRow.onAppear { Task { await viewModel.loadMore() } }
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 44)
        }
    }

    private var loadMoreRow: some View {
        Button("Load more") { Task { await viewModel.loadMore() } }
            .font(AppFont.subheadline())
            .foregroundStyle(.appSecondary)
            .disabled(viewModel.isLoadingMore)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func selectableRow(for session: SessionSummary, in list: BulkSelectionList) -> some View {
        Button {
            bulk.toggle(session.bulkItem)
        } label: {
            BulkSelectableLabel(item: session.bulkItem, list: list, contentInset: 12) { rowContent(for: session) }
                .padding(.leading, 12)
        }
        .buttonStyle(.plain)
        .bulkSelectable(session.bulkItem, in: list)
    }

    private func rowContent(for session: SessionSummary) -> some View {
        SessionRowView(
            session: session,
            showsMessageCount: showsSessionMessageCount,
            showsWorkspace: showsSessionWorkspace
        )
    }

    private func archivedSessionRow(for session: SessionSummary) -> some View {
        HStack(spacing: 0) {
            Button {
                if let bot = viewModel.hermesBot(for: session) {
                    AppIntentRouter.shared.requestDeepLink(HermesDeepLink.botURL(for: bot))
                } else if viewModel.isHermes {
                    openedHermesChat = viewModel.hermesChat(for: session)
                } else {
                    openedSession = session
                }
            } label: {
                rowContent(for: session)
            }
            .buttonStyle(.plain)

            unarchiveButton(for: session)
        }
        .contextMenu {
            Button {
                unarchive(session)
            } label: {
                Label("Unarchive", systemImage: "arrow.up.bin")
            }
            .disabled(viewModel.isChanging(session))

            if viewModel.isHermes {
                Button(role: .destructive) {
                    sessionPendingDeletion = session
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(viewModel.isChanging(session))
            }
        }
    }

    private func unarchiveButton(for session: SessionSummary) -> some View {
        Button {
            unarchive(session)
        } label: {
            Group {
                if viewModel.isUnarchiving(session) {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.up.bin")
                        .font(AppFont.body())
                        .foregroundStyle(.appSecondary)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isChanging(session))
        .accessibilityLabel("Unarchive")
    }

    private func unarchive(_ session: SessionSummary) {
        Task {
            let didUnarchive = await viewModel.unarchive(session)
            if didUnarchive {
                AppHaptics.play(.light)
            }
        }
    }

    private func delete(_ session: SessionSummary) {
        Task {
            if await viewModel.delete(session, modelContext: modelContext) {
                AppHaptics.play(.warning)
            }
        }
    }

    private func load() async {
        await viewModel.load()
    }
}
