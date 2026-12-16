import SwiftUI

struct OnboardingTailscalePage: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            OnboardingStepHeader(
                stepNumber: 2,
                icon: "network",
                title: String(localized: "Join your private network"),
                description: String(localized: "Use the same private network as your server. On the next screen, enter the address your agent gives you.")
            )

            VStack(alignment: .leading, spacing: 16) {
                tailscaleStep(number: 1, text: String(localized: "Install your network’s app, such as Tailscale or NetBird, from the App Store."))
                tailscaleStep(number: 2, text: String(localized: "Sign in with the same account you used on your server."))
                tailscaleStep(number: 3, text: String(localized: "Keep it connected while using Hermex."))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.appSurface), in: .rect(cornerRadius: 20))

            Button(action: openTailscaleInAppStore) {
                Label("Get Tailscale on the App Store", systemImage: "arrow.up.forward.square")
                    .font(AppFont.subheadline(weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityHint("Opens the Tailscale page in the App Store.")
        }
    }

    private func openTailscaleInAppStore() {
        openURL(OnboardingFlowPolicy.tailscaleAppStoreURL, completion: { accepted in
            guard !accepted else { return }
            openURL(OnboardingFlowPolicy.tailscaleAppStoreFallbackURL)
        })
    }

    private func tailscaleStep(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number, format: .number)
                .font(AppFont.caption(weight: .bold))
                .frame(minWidth: 24, minHeight: 24)
                .background(Color(.appFillTertiary), in: Circle())

            Text(text)
                .font(AppFont.callout())
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
