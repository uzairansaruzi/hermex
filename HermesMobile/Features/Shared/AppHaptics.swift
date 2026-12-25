import UIKit

enum AppHaptics {
    static let isEnabledKey = "appHaptics.isEnabled"
    static let streamingPulseIsEnabledKey = "appHaptics.streamingPulse.isEnabled"

    enum Feedback {
        case light, medium, selection, success, warning
    }

    @MainActor
    static func play(_ feedback: Feedback) {
        guard UserDefaults.standard.object(forKey: isEnabledKey) as? Bool ?? true else { return }
        switch feedback {
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    struct StreamingPulseThrottle: Equatable {
        static let defaultInterval: TimeInterval = 0.32

        var interval: TimeInterval = StreamingPulseThrottle.defaultInterval
        private var lastPulseAt: TimeInterval?

        mutating func shouldPulse(at now: TimeInterval) -> Bool {
            if let lastPulseAt, now - lastPulseAt < interval {
                return false
            }
            lastPulseAt = now
            return true
        }

        mutating func reset() {
            lastPulseAt = nil
        }
    }
}

@MainActor
enum ChatHaptics {
    static func copied(isEnabled: Bool) {
        AppHaptics.play(.light)
    }
}
