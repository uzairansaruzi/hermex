import SwiftUI

extension View {
    func pendingRequestCardSurface(cornerRadius: CGFloat) -> some View {
        background(
            Color(.appSurface),
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(.primary.opacity(0.10), lineWidth: 1)
        )
    }

    func pendingRequestBlockSurface() -> some View {
        modifier(PendingRequestBlockSurface())
    }

    func pendingRequestFieldSurface(focused: Bool = false) -> some View {
        modifier(PendingRequestFieldSurface(focused: focused))
    }

    @ViewBuilder
    func pendingRequestChoiceSurface(reduceTransparency: Bool) -> some View {
        if reduceTransparency {
            background(Color(.appRaised), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color(.appSeparator), lineWidth: 1)
                )
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.primary.opacity(0.10), lineWidth: 1)
                )
        }
    }
}

extension EnvironmentValues {
    @Entry var pendingRequestExpansion: Binding<Bool>?
    @Entry var composerOffersStop = false
}

struct PendingRequestCollapseButton: View {
    var isApproval = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(AppFont.caption(weight: .semibold))
                .frame(width: size, height: size)
                .background(.primary.opacity(0.08), in: Circle())
                .foregroundStyle(.appSecondary)
                .chatMinimumHitTarget(in: Circle())
        }
        .buttonStyle(.chatTactile(.icon))
        .accessibilityLabel(isApproval ? Text("Collapse approval") : Text("Collapse clarification"))
    }
}

struct ApprovalCommandText: View {
    let command: String

    var body: some View {
        Text(verbatim: command)
            .font(AppFont.mono(style: .footnote))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
            .pendingRequestBlockSurface()
    }
}

struct PendingRequestSubmitButton: View {
    let isBusy: Bool
    let canSubmit: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 40

    static func fill(canSubmit: Bool, colorScheme: ColorScheme) -> Color {
        guard canSubmit else {
            return colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        }
        return colorScheme == .dark ? .white : .black
    }

    var body: some View {
        Button(action: action) {
            label
                .frame(width: size, height: size)
                .background(Self.fill(canSubmit: canSubmit, colorScheme: colorScheme))
                .foregroundStyle(foreground)
                .clipShape(Circle())
        }
        .buttonStyle(.chatTactile(.icon))
        .disabled(isBusy || !canSubmit)
    }

    @ViewBuilder
    private var label: some View {
        if isBusy {
            ProgressView().tint(foreground).scaleEffect(0.82)
        } else {
            Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
        }
    }

    private var foreground: Color {
        guard canSubmit else { return Color(.appTextSecondary) }
        return colorScheme == .dark ? .black : .white
    }
}

struct ComposerHidesResponseStop: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct PendingRequestFocus: PreferenceKey {
    static let defaultValue: UUID? = nil

    static func reduce(value: inout UUID?, nextValue: () -> UUID?) {
        value = nextValue() ?? value
    }
}

private struct PendingRequestFieldSurface: ViewModifier {
    let focused: Bool
    @State private var anchor = UUID()
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.primary.opacity(colorScheme == .dark ? 0.13 : 0.10), lineWidth: 1)
            )
            .id(anchor)
            .preference(key: PendingRequestFocus.self, value: focused ? anchor : nil)
    }

    private var fill: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.045)
    }
}

private struct PendingRequestBlockSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.primary.opacity(0.06), lineWidth: 1)
            )
    }

    private var fill: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }
}
