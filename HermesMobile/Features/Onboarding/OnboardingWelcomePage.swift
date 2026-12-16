import SwiftUI

struct OnboardingWelcomePage: View {
    let addServer: () -> Void
    let setUp: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 740 && proxy.size.width > proxy.size.height
                && !dynamicTypeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(spacing: 44)) : AnyLayout(VStackLayout(spacing: 24))

            ScrollView {
                layout {
                    WelcomeWordmark()
                        .frame(maxWidth: 420)

                    VStack(spacing: 30) {
                        introduction
                        actions
                    }
                    .frame(maxWidth: 410)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.appCanvas).ignoresSafeArea())
    }

    private var introduction: some View {
        VStack(spacing: 12) {
            Text("Your Hermes agent, anywhere.")
                .font(AppFont.largeTitle(weight: .bold))
                .accessibilityAddTraits(.isHeader)

            Text("Connect to your self-hosted server over a private network, such as Tailscale or NetBird.")
                .font(AppFont.callout())
                .foregroundStyle(Color(.appText).opacity(0.70))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        VStack(spacing: 8) {
            Button(action: addServer) {
                HStack(spacing: 8) {
                    Text("Add your server")
                    Image(systemName: "arrow.forward")
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(OnboardingPrimaryButtonStyle())

            Button(action: setUp) {
                Label("Set up Hermes", systemImage: "terminal")
                    .font(AppFont.callout(weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct WelcomeWordmark: View {
    var body: some View {
        Color.clear
            .aspectRatio(1.55, contentMode: .fit)
            .overlay {
                HermexPixelField(tint: .onboardingGold)
                HermesHeaderLogo(selectedColor: HeaderLogoColor.color(for: HeaderLogoColor.defaultHex))
                    .padding(.horizontal, 16)
            }
    }
}
