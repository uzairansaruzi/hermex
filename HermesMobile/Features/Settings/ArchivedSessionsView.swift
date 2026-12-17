import SwiftUI

struct ArchivedSessionsView: View {
    let server: URL
    let onAPIError: (Error) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel: ArchivedSessionsViewModel
    @State private var openedSession: SessionSummary?
    @State private var openedHermesChat: HermesSessionChat?
    @State private var sessionPendingDeletion: SessionSummary?
    @State private var searchText = ""
    @AppStorage(SessionRowDisplaySettings.showMessageCountKey) private var showsSessionMessageCount = true
    @AppStorage(SessionRowDisplaySettings.showWorkspaceKey) private var showsSessionWorkspace = true
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

    init(server: URL, onAPIError: @escaping (Error) -> Void) {
        self.server = server
        self.onAPIError = onAPIError
        _viewModel = State(initialValue: ArchivedSessionsViewModel(server: server))
    }

    init(server: URL, hermes: HermesArchiveSource) {
        self.server = server
        onAPIError = { _ in }
        _viewModel = State(initialValue: ArchivedSessionsViewModel(server: server, hermes: hermes))
    }

    var body: some View {
        content
            .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
            .themedPageBackground()
            .navigationTitle("Archived Sessions")
            .searchable(text: $searchText, prompt: "Search sessions")
            .navigationDestination(item: $openedSession) { session in
                ChatView(session: session, server: server, onAPIError: onAPIError)
            }
            .navigationDestination(item: $openedHermesChat) { chat in
                ChatView(hermesSession: chat).modifier(SessionScreenModifier(chat: chat)).id(chat.id)
            }
            .task {
                await load()
            }
            .refreshable {
                await load()
            }
            .onDisappear {
                if viewModel.isHermes, openedHermesChat == nil { viewModel.close() }
            }
            .onChange(of: scenePhase) {
                guard viewModel.isHermes else { return }
                switch scenePhase {
                case .background: viewModel.close()
                case .active where openedHermesChat == nil && !viewModel.isConnected: Task { await load() }
                default: break
                }
            }
            .onChange(of: openedHermesChat == nil) { _, closed in
                if closed, viewModel.isHermes, !viewModel.isConnected { Task { await load() } }
            }
            .modifier(SessionDeletionConfirmation(session: $sessionPendingDeletion, delete: delete))
            .alert(
                "Action Failed",
                isPresented: Binding(
                    get: { viewModel.actionErrorMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            viewModel.clearActionError()
                        }
                    }
                )
            ) {
                Button("OK") {
                    viewModel.clearActionError()
                }
            } message: {
                Text(viewModel.actionErrorMessage ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        let sessions = SessionListViewModel.sortedSessions(viewModel.sessions, matching: searchText)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if viewModel.isLoading && viewModel.sessions.isEmpty {
                    ArchivedStatusRow(title: String(localized: "Loading archived sessions..."), systemImage: "archivebox")
                        .padding(.horizontal, 24)
                } else if let errorMessage = viewModel.errorMessage, viewModel.sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ArchivedStatusRow(title: String(localized: "Could not load archived sessions"), systemImage: "exclamationmark.triangle")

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
                    ArchivedStatusRow(title: String(localized: "No archived sessions"), systemImage: "archivebox")
                        .padding(.horizontal, 24)
                } else {
                    if sessions.isEmpty && !viewModel.hasMore {
                        ArchivedStatusRow(title: String(localized: "No matching sessions"), systemImage: "magnifyingglass")
                            .padding(.horizontal, 24)
                    }
                    VStack(spacing: 2) {
                        ForEach(sessions) { session in
                            archivedSessionRow(for: session)
                        }
                    }
                    .padding(.horizontal, 12)
                    if viewModel.hasMore {
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ArchivedStatusRow(
                                title: String(localized: "Only chats already loaded are filtered."),
                                systemImage: "line.3.horizontal.decrease"
                            )
                            .padding(.horizontal, 24)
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
                SessionRowView(
                    session: session,
                    showsMessageCount: showsSessionMessageCount,
                    showsWorkspace: showsSessionWorkspace
                )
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
            handleLastError()
            if didUnarchive {
                SessionHaptics.archiveStateChanged(isEnabled: isHapticsEnabled)
            }
        }
    }

    private func delete(_ session: SessionSummary) {
        Task {
            if await viewModel.delete(session, modelContext: modelContext) {
                SessionHaptics.sessionDeleted(isEnabled: isHapticsEnabled)
            }
        }
    }

    private func load() async {
        await viewModel.load()
        handleLastError()
    }

    private func handleLastError() {
        if let lastError = viewModel.lastError {
            onAPIError(lastError)
        }
    }
}

private struct ArchivedStatusRow: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(AppFont.body())
                .foregroundStyle(.appSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)

            Text(title)
                .font(AppFont.subheadline())
                .foregroundStyle(.appSecondary)
                .lineLimit(2)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 42)
    }
}
