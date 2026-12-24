import UIKit

enum SessionHapticFeedback {
    case lightImpact
    case selection
    case warning
}

@MainActor
enum SessionHaptics {
    static func sessionCreated(isEnabled: Bool) {
        emit(.lightImpact, isEnabled: isEnabled)
    }

    static func pinStateChanged(isEnabled: Bool) {
        emit(.lightImpact, isEnabled: isEnabled)
    }

    static func archiveStateChanged(isEnabled: Bool) {
        emit(.lightImpact, isEnabled: isEnabled)
    }

    static func sessionDeleted(isEnabled: Bool) {
        emit(.warning, isEnabled: isEnabled)
    }

    static func sessionRenamed(isEnabled: Bool) {
        emit(.selection, isEnabled: isEnabled)
    }

    private static func emit(_ feedback: SessionHapticFeedback, isEnabled: Bool) {
        guard isEnabled else { return }
        switch feedback {
        case .lightImpact:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}
