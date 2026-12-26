import SwiftUI

struct OnboardingAgentPromptPage: View {
    let route: OnboardingSetupPrompt
    let addServer: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        OnboardingSetupPage {
            OnboardingStepHeader(stepNumber: 2, icon: route.icon, title: route.title, description: route.description)

            if route == .https {
                Text("Can’t reach Hermes?")
                    .font(AppFont.headline())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            OnboardingAgentPromptCard(prompt: route.text)

            if route == .wifi {
                Label {
                    Text("Use only a trusted network. HTTP sends your password and chats in plain text.")
                        .foregroundStyle(Color(.appText).opacity(0.7))
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .font(AppFont.subheadline())
            }
            if route == .tailscale || route == .webUI {
                OnboardingTailscaleLink()
            }
            Link(destination: route.guide) {
                Label("Manual setup", systemImage: "book")
                    .font(AppFont.callout(weight: .medium))
                    .frame(minHeight: 44)
            }
        } footer: {
            Button("Add your server", action: addServer)
                .buttonStyle(OnboardingPrimaryButtonStyle())
            Button("Choose another network") { dismiss() }
                .font(AppFont.subheadline(weight: .medium))
                .frame(minHeight: 44)
        }
    }
}
