import SwiftUI

struct OnboardingView: View {
    @Bindable var authManager: AuthManager
    private let savedServer: URL?
    @State private var isAddingServer: Bool
    @State private var isShowingSetup = false
    @State private var currentPage = 0
    @State private var shownSetupPrompt = OnboardingFlowPolicy.initialSetupPrompt
    @State private var copiedSetupPrompts: Set<OnboardingSetupPrompt> = []
    @State private var bypassedSetupPrompts: Set<OnboardingSetupPrompt> = []
    @State private var isShowingCopyReminder = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(authManager: AuthManager, savedServer: URL? = nil) {
        self.authManager = authManager
        self.savedServer = savedServer
        _isAddingServer = State(initialValue: savedServer != nil)
    }

    var body: some View {
        NavigationStack {
            OnboardingWelcomePage(addServer: { isAddingServer = true }, setUp: { isShowingSetup = true })
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $isShowingSetup) { setupPages }
        }
        .sheet(isPresented: $isAddingServer) {
            AddServerView(authManager: authManager, entry: .onboarding, savedServer: savedServer)
        }
    }

    private var setupPages: some View {
        TabView(selection: $currentPage) {
            setupPage(OnboardingFlowPolicy.agentPromptPageIndex) {
                OnboardingAgentPromptPage(
                    shownPrompt: $shownSetupPrompt,
                    copiedPrompts: $copiedSetupPrompts
                )
            }

            setupPage(OnboardingFlowPolicy.agentPromptPageIndex + 1) {
                OnboardingTailscalePage()
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color(.appCanvas).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: currentPage) { oldPage, newPage in
            handlePageChange(from: oldPage, to: newPage)
        }
        .alert("Copy the setup prompt first", isPresented: $isShowingCopyReminder) {
            Button("Stay Here", role: .cancel) {}
            Button("Continue Anyway") {
                bypassedSetupPrompts.insert(shownSetupPrompt)
                advance()
            }
        } message: {
            Text(shownSetupPrompt.copyReminderMessage)
        }
    }

    private func setupPage<Content: View>(_ index: Int, @ViewBuilder content: @escaping () -> Content) -> some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    content()
                    Spacer(minLength: 20)
                        .frame(maxHeight: horizontalSizeClass == .regular ? 56 : .infinity)

                    Button(action: handlePrimaryAction) {
                        if OnboardingFlowPolicy.page(after: index) == nil {
                            Text("Add your server")
                        } else {
                            Text("Continue")
                        }
                    }
                    .buttonStyle(OnboardingPrimaryButtonStyle())

                    if index == OnboardingFlowPolicy.agentPromptPageIndex {
                        Button {
                            isAddingServer = true
                        } label: {
                            Text("Already have a server?")
                                .font(AppFont.subheadline(weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityHint("Skips setup and opens the connect screen.")
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .tag(index)
    }

    private func handlePrimaryAction() {
        if OnboardingFlowPolicy.shouldShowCopyReminder(
            page: currentPage,
            shownPrompt: shownSetupPrompt,
            copiedPrompts: copiedSetupPrompts,
            bypassedPrompts: bypassedSetupPrompts
        ) {
            isShowingCopyReminder = true
            return
        }
        advance()
    }

    private func handlePageChange(from oldPage: Int, to newPage: Int) {
        guard OnboardingFlowPolicy.shouldInterceptForwardNavigationFromAgentPrompt(
            from: oldPage,
            to: newPage,
            shownPrompt: shownSetupPrompt,
            copiedPrompts: copiedSetupPrompts,
            bypassedPrompts: bypassedSetupPrompts
        ) else {
            return
        }

        isShowingCopyReminder = true
        currentPage = oldPage
    }

    private func advance() {
        guard let next = OnboardingFlowPolicy.page(after: currentPage) else {
            isAddingServer = true
            return
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
            currentPage = next
        }
    }
}

#Preview {
    OnboardingView(authManager: AuthManager())
}
