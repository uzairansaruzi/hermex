import SwiftUI

struct OnboardingAgentPromptPage: View {
    @Binding var shownPrompt: OnboardingSetupPrompt
    @Binding var copiedPrompts: Set<OnboardingSetupPrompt>

    var body: some View {
        VStack(spacing: 16) {
            OnboardingStepHeader(
                stepNumber: 1,
                icon: "terminal",
                title: shownPrompt.title,
                description: shownPrompt.description
            )

            OnboardingAgentPromptCard(
                prompt: shownPrompt.text,
                isCopied: copiedPrompts.contains(shownPrompt),
                onCopy: { copiedPrompts.insert(shownPrompt) }
            )

            Button {
                shownPrompt = shownPrompt.alternative
            } label: {
                Text(shownPrompt.switchTitle)
                    .font(AppFont.subheadline(weight: .medium))
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 44)
            }
        }
    }
}
