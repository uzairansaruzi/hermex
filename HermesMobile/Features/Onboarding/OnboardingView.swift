import SwiftUI

struct OnboardingView: View {
    @Bindable var authManager: AuthManager
    private let savedServer: URL?
    @State private var isAddingServer: Bool
    @State private var isShowingSetup = false

    init(authManager: AuthManager, savedServer: URL? = nil) {
        self.authManager = authManager
        self.savedServer = savedServer
        _isAddingServer = State(initialValue: savedServer != nil)
    }

    var body: some View {
        NavigationStack {
            OnboardingWelcomePage(addServer: { isAddingServer = true }, setUp: { isShowingSetup = true })
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $isShowingSetup) {
                    OnboardingNetworkPage { isAddingServer = true }
                }
        }
        .sheet(isPresented: $isAddingServer) {
            AddServerView(authManager: authManager, entry: .onboarding, savedServer: savedServer)
        }
    }
}

private struct OnboardingNetworkPage: View {
    let addServer: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        colorScheme == .dark ? .onboardingGold : Color(red: 0.54, green: 0.35, blue: 0)
    }

    var body: some View {
        OnboardingSetupPage {
            NetworkIllustration()
                .frame(maxWidth: 320)
            Text("How will you connect?")
                .font(AppFont.title(weight: .bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                choice(.tailscale, subtitle: String(localized: "Private access at home and away"))
                Divider()
                choice(.wifi, subtitle: String(localized: "On a trusted local network"))
                Divider()
                choice(.https, subtitle: String(localized: "A tunnel or reverse proxy"))
            }
            .padding(.horizontal, 16)
            .background(Color(.appSurface), in: .rect(cornerRadius: 20))

            NavigationLink {
                OnboardingAgentPromptPage(route: .webUI, addServer: addServer)
            } label: {
                Text("Using Hermes Web UI instead?")
                    .font(AppFont.subheadline(weight: .medium))
                    .frame(minHeight: 44)
            }
        } footer: {
            Button("I have a server address", action: addServer)
                .buttonStyle(OnboardingPrimaryButtonStyle())
        }
    }

    private func choice(_ route: OnboardingSetupPrompt, subtitle: String) -> some View {
        NavigationLink {
            OnboardingAgentPromptPage(route: route, addServer: addServer)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: route.icon)
                    .font(AppFont.title3())
                    .foregroundStyle(accent)
                    .frame(minWidth: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { heading(route) }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) { heading(route) }
                    }
                    Text(subtitle).font(AppFont.footnote()).foregroundStyle(Color(.appText).opacity(0.7))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func heading(_ route: OnboardingSetupPrompt) -> some View {
        Text(route.title).font(AppFont.body(weight: .medium))
        if route == .tailscale {
            Text("Recommended").font(AppFont.caption(weight: .semibold)).foregroundStyle(accent)
        }
    }
}

private struct NetworkIllustration: View {
    var body: some View {
        HermexPixelField(tint: .onboardingGold)
            .aspectRatio(2.2, contentMode: .fit)
            .overlay {
                HStack(spacing: 9) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 76, weight: .light))
                        .overlay {
                            Text(verbatim: "H").font(.system(size: 29, weight: .black, design: .monospaced))
                                .foregroundStyle(Color.onboardingGold)
                        }
                    ForEach(0..<5, id: \.self) { _ in
                        Circle().fill(Color.onboardingGold).frame(width: 4, height: 4)
                    }
                    Image(systemName: "iphone")
                        .font(.system(size: 76, weight: .light))
                        .overlay {
                            Image(systemName: "wifi").font(.system(size: 16, weight: .bold))
                                .foregroundStyle(Color.onboardingGold)
                        }
                }
                .fixedSize()
            }
            .accessibilityHidden(true)
    }
}

#Preview {
    OnboardingView(authManager: AuthManager())
}
