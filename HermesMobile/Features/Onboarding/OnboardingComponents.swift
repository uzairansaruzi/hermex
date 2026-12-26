import SwiftUI
import UIKit

extension Color {
    static let onboardingGold = Color(red: 1, green: 0.75, blue: 0.15)
}

struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var usesAppAccent = false

    func makeBody(configuration: Configuration) -> some View {
        let ink = usesAppAccent ? Color(.appOnAccent) : .black
        let fill = usesAppAccent ? Color(.appAccent) : .onboardingGold
        configuration.label
            .font(AppFont.body(weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? ink : Color(.appTextSecondary))
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(isEnabled ? fill : Color(.appFillTertiary), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

struct OnboardingStepHeader: View {
    let stepNumber: Int
    let icon: String
    let title: String
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(AppFont.headline())
                    .foregroundStyle(.black)
                    .frame(minWidth: 36, minHeight: 36)
                    .background(Color.onboardingGold, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)

                Text("STEP \(stepNumber)")
                    .font(AppFont.caption(weight: .bold))
                    .foregroundStyle(Color(.appText).opacity(0.70))
                    .kerning(1)

                Spacer()
                ForEach(1...OnboardingFlowPolicy.setupPageCount, id: \.self) { step in
                    Capsule()
                        .fill(step == stepNumber ? Color(.appText) : Color(.appFill))
                        .frame(width: step == stepNumber ? 24 : 8, height: 8)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Page \(stepNumber) of \(OnboardingFlowPolicy.setupPageCount)"))

            Text(title)
                .font(AppFont.title(weight: .bold))
                .accessibilityAddTraits(.isHeader)

            Text(description)
                .font(AppFont.callout())
                .foregroundStyle(Color(.appText).opacity(0.70))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct OnboardingAgentPromptCard: View {
    let prompt: String
    @State private var isCopied = false
    @State private var showsPrompt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt)
                .font(AppFont.mono(style: .footnote))
                .lineLimit(4)
                .forcedLeftToRight()
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    copyButton
                    Spacer(minLength: 0)
                    previewButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    copyButton
                    previewButton
                }
            }
        }
        .padding(16)
        .background(Color(.appSurface), in: .rect(cornerRadius: 20))
        .sheet(isPresented: $showsPrompt) {
            NavigationStack {
                ScrollView {
                    Text(prompt)
                        .font(AppFont.mono(style: .footnote))
                        .forcedLeftToRight()
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .safeAreaInset(edge: .bottom) {
                    copyButton
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(.appMaterial(.bar))
                }
                .themedPageBackground()
                .navigationTitle("Prompt")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsPrompt = false }
                    }
                }
            }
            .adaptivePagePresentation()
        }
    }

    private var previewButton: some View {
        Button {
            showsPrompt = true
        } label: {
            Text("Preview")
                .font(AppFont.callout(weight: .medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = prompt
            AppHaptics.play(.light)
            isCopied = true
        } label: {
            Label(isCopied ? String(localized: "Copied") : String(localized: "Copy prompt"), systemImage: isCopied ? "checkmark" : "doc.on.doc")
                .font(AppFont.callout(weight: .semibold))
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCopied ? String(localized: "Agent setup prompt copied") : String(localized: "Copy agent setup prompt"))
    }
}

struct HermexPixelField: View {
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pitch = size.width / 24
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            Path { pixels in
                for row in -7...7 {
                    for column in -11...11 {
                        let x = CGFloat(column) / 12
                        let y = CGFloat(row) / 8
                        let side = min(3.5, pitch * 0.25) * max(0, 1 - x * x - y * y)
                        guard side > 0 else { continue }
                        pixels.addRect(CGRect(
                            x: center.x + CGFloat(column) * pitch - side / 2,
                            y: center.y + CGFloat(row) * pitch - side / 2,
                            width: side, height: side
                        ))
                    }
                }
            }
            .fill(Color(.appText).opacity(0.16))
            Path { stars in
                for (x, y, scale) in [(-8, -4, 1.0), (5, -5, 0.55), (9, 4, 0.8), (-4, 5, 0.5)] {
                    let unit = pitch * scale * 0.35
                    let midX = center.x + CGFloat(x) * pitch
                    let midY = center.y + CGFloat(y) * pitch
                    for row in -2...2 {
                        let width = CGFloat(5 - 2 * abs(row)) * unit
                        stars.addRect(CGRect(x: midX - width / 2, y: midY + (CGFloat(row) - 0.5) * unit, width: width, height: unit))
                    }
                }
            }
            .fill(tint)
        }
        .accessibilityHidden(true)
    }
}

struct OnboardingSetupPage<Content: View, Footer: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    content
                    Spacer(minLength: 0)
                    VStack(spacing: 4) { footer }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.appCanvas).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}
