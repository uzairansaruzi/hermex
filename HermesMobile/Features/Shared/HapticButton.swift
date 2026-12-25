import SwiftUI

struct HapticButton<Label: View>: View {
    var feedbackStyle = AppHaptics.Feedback.light
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            AppHaptics.play(feedbackStyle)
            action()
        } label: {
            label
        }
    }
}
