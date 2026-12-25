import SwiftUI

struct ChatTactileButtonStyle: ButtonStyle {
    enum Variant {
        case icon
        case compactControl
        case capsule
        case card
        case thumbnail

        var pressedScale: CGFloat {
            switch self {
            case .icon:
                0.945
            case .compactControl:
                1
            case .capsule:
                0.975
            case .card:
                0.985
            case .thumbnail:
                0.98
            }
        }

        var pressedOpacity: Double {
            switch self {
            case .icon, .compactControl:
                0.94
            case .capsule, .card, .thumbnail:
                0.96
            }
        }

        var duration: TimeInterval {
            switch self {
            case .icon, .compactControl:
                0.16
            case .capsule, .card, .thumbnail:
                0.20
            }
        }

        var scaleAnchor: UnitPoint {
            switch self {
            case .compactControl:
                .leading
            case .icon, .capsule, .card, .thumbnail:
                .center
            }
        }
    }

    struct Shadow {
        let color: Color
        let opacity: Double
        let radius: CGFloat
        let y: CGFloat
        let pressedOpacity: Double
        let pressedRadius: CGFloat
        let pressedY: CGFloat
    }

    let variant: Variant
    let shadow: Shadow?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isEnabled && configuration.isPressed
        let shadow = shadow ?? Shadow(
            color: .clear,
            opacity: 0,
            radius: 0,
            y: 0,
            pressedOpacity: 0,
            pressedRadius: 0,
            pressedY: 0
        )

        configuration.label
            .scaleEffect(reduceMotion ? 1 : (isPressed ? variant.pressedScale : 1), anchor: variant.scaleAnchor)
            .opacity(isEnabled ? (isPressed ? variant.pressedOpacity : 1) : 0.62)
            .shadow(
                color: shadow.color.opacity(isPressed ? shadow.pressedOpacity : shadow.opacity),
                radius: isPressed ? shadow.pressedRadius : shadow.radius,
                y: isPressed ? shadow.pressedY : shadow.y
            )
            .animation(animation, value: isPressed)
    }

    private var animation: Animation? {
        ChatMotion.press(duration: variant.duration, reduceMotion: reduceMotion)
    }
}

extension ButtonStyle where Self == ChatTactileButtonStyle {
    static func chatTactile(
        _ variant: ChatTactileButtonStyle.Variant,
        shadow: ChatTactileButtonStyle.Shadow? = nil
    ) -> ChatTactileButtonStyle {
        ChatTactileButtonStyle(variant: variant, shadow: shadow)
    }
}

extension View {
    func chatMinimumHitTarget<HitShape: Shape>(
        horizontalPadding: CGFloat = 8,
        verticalPadding: CGFloat = 8,
        in shape: HitShape
    ) -> some View {
        modifier(ChatMinimumHitTargetModifier(
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            shape: shape
        ))
    }
}

private struct ChatMinimumHitTargetModifier<HitShape: Shape>: ViewModifier {
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let shape: HitShape

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .contentShape(shape)
            .padding(.horizontal, -horizontalPadding)
            .padding(.vertical, -verticalPadding)
    }
}

struct ChatDecisionButtonStyle: ButtonStyle {
    enum Emphasis {
        case primary
        case secondary
        case destructive
    }

    let emphasis: Emphasis

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isEnabled && configuration.isPressed

        configuration.label
            .font(AppFont.callout(weight: .semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(backgroundColor(isPressed: isPressed), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .scaleEffect(reduceMotion ? 1 : (isPressed ? 0.975 : 1))
            .opacity(isEnabled ? (isPressed ? 0.96 : 1) : 0.62)
            .animation(animation, value: isPressed)
    }

    private var foregroundColor: Color {
        guard isEnabled else {
            return Color(.appTextSecondary)
        }

        switch emphasis {
        case .primary:
            return Color(.appCanvas)
        case .secondary:
            return Color(.appText)
        case .destructive:
            return .red
        }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        guard isEnabled else {
            return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
        }

        switch emphasis {
        case .primary:
            return Color(.appText)
        case .secondary:
            return colorScheme == .dark ? Color.white.opacity(isPressed ? 0.12 : 0.08) : Color.black.opacity(isPressed ? 0.07 : 0.045)
        case .destructive:
            return Color.red.opacity(isPressed ? 0.16 : 0.10)
        }
    }

    private var borderColor: Color {
        switch emphasis {
        case .primary:
            return .clear
        case .secondary:
            return Color(.appSeparator).opacity(colorScheme == .dark ? 0.36 : 0.24)
        case .destructive:
            return Color.red.opacity(colorScheme == .dark ? 0.36 : 0.26)
        }
    }

    private var animation: Animation? {
        ChatMotion.press(duration: 0.18, reduceMotion: reduceMotion)
    }
}

extension ButtonStyle where Self == ChatDecisionButtonStyle {
    static func chatDecision(_ emphasis: ChatDecisionButtonStyle.Emphasis) -> ChatDecisionButtonStyle {
        ChatDecisionButtonStyle(emphasis: emphasis)
    }
}
