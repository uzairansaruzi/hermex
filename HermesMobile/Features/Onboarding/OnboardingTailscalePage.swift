import SwiftUI

struct OnboardingTailscaleLink: View {
    var body: some View {
        Link(destination: URL(staticString: "https://apps.apple.com/app/tailscale/id1470499037")) {
            Label("Get Tailscale on the App Store", systemImage: "arrow.up.forward.square")
                .font(AppFont.subheadline(weight: .medium))
                .frame(minHeight: 44)
        }
        .accessibilityHint("Opens the Tailscale page in the App Store.")
    }
}
