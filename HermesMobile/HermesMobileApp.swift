import SwiftUI
import SwiftData

struct HermexSceneActions {
    let canCreateNewChat: Bool
    let createNewChat: () -> Void
    let searchSessions: () -> Void
    let openChat: (_ position: Int) -> Void
    let openAdjacentChat: (_ offset: Int) -> Void
    var openScreen: (() -> Void)?
}

extension FocusedValues {
    @Entry var findInChat: ChatFind?

    @Entry var hermexSceneActions: HermexSceneActions?
}

struct HermexCommands: Commands {
    @FocusedValue(\.hermexSceneActions) private var focusedActions
    @FocusedValue(\.findInChat) private var findInChat

    @MainActor private var actions: HermexSceneActions? {
        AppLock.shared.isLocked ? nil : focusedActions
    }

    @MainActor private var openScreen: (() -> Void)? {
        guard !AppLock.shared.isLocked else { return nil }
        let shortcut = ScreenShortcut.shared
        guard shortcut.hasChat else { return focusedActions?.openScreen }
        return shortcut.opener.map { opener in { opener(takingOver: false) } }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") {
                actions?.createNewChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(actions?.canCreateNewChat != true)
        }

        CommandGroup(after: .newItem) {
            Button("Search Sessions") {
                actions?.searchSessions()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(actions == nil)

            Button("Find in Chat") {
                if !AppLock.shared.isLocked { findInChat?.open() }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(findInChat == nil || AppLock.shared.isLocked)

            if let findInChat, findInChat.isPresented, !AppLock.shared.isLocked {
                Button("Previous match") { findInChat.step(-1) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Next match") { findInChat.step(1) }
                    .keyboardShortcut("g", modifiers: .command)
            }
        }

        CommandGroup(after: .sidebar) {
            Button("Open Screen") { openScreen?() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(openScreen == nil)
        }

        CommandGroup(after: .sidebar) {
            Group {
                Button("Next Chat") { actions?.openAdjacentChat(1) }
                    .keyboardShortcut(.tab, modifiers: .control)
                Button("Previous Chat") { actions?.openAdjacentChat(-1) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                Button("Next Chat") { actions?.openAdjacentChat(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Chat") { actions?.openAdjacentChat(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])

                Divider()

                ForEach(1...9, id: \.self) { position in
                    Button("Go to Chat \(position)") { actions?.openChat(position) }
                        .keyboardShortcut(KeyEquivalent(Character(String(position))), modifiers: .command)
                }
            }
            .disabled(actions == nil)
        }
    }
}

@main
struct HermesMobileApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    @State private var authManager: AuthManager
    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system
    private let cacheContainer: ModelContainer

    init() {
        LaunchSignpost.begin()
        TemporaryFile.sweepLeftovers()
        let container = CacheContainer.open()
        cacheContainer = container
        let auth = AuthManager()
        auth.clearCache = { try? CacheStore.clearCache(for: $0, in: container.mainContext) }
        _authManager = State(initialValue: auth)
        CacheContainer.purgeOldHistoryAfterLaunch(in: cacheContainer)
        _ = RatingPromptState.shared
        ChatTranscriptDisplaySettings.migrateThinkingAndToolCards()
        CodeDisplaySettings.migrateWrapSetting()
        AppBarFont.applyAtLaunch()
        NetworkPathMonitor.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(authManager: authManager)
                .preferredColorScheme(appTheme.colorScheme)
                .background(WindowBackgroundPainter())
                .appRootFont()
                #if DEBUG
                .task(id: authManager.state) { await DevAutoLogin.run(authManager: authManager) }
                .overlay(alignment: .topLeading) {
                    if HitchMeter.isEnabled {
                        HitchMeterOverlay()
                    }
                }
                #endif
        }
        .modelContainer(cacheContainer)
        .commands {
            HermexCommands()
            SidebarCommands()
        }
    }
}

private struct WindowBackgroundPainter: UIViewRepresentable {
    final class PaintingView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.backgroundColor = .appCanvas
            window?.tintColor = .appAccent
        }
    }

    func makeUIView(context: Context) -> PaintingView { PaintingView() }
    func updateUIView(_ view: PaintingView, context: Context) {}
}
