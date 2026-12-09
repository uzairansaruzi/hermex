import SwiftUI

struct ContextWindowIndicatorPresentation: Equatable {
    let percentage: Double?

    init(snapshot: ContextWindowSnapshot?) {
        percentage = snapshot?.percentage
    }

    var percentageLabel: String {
        guard let percentage else { return "–" }
        return "\(Int(percentage * 100))"
    }

    var isInteractive: Bool {
        percentage != nil
    }
}

struct ContextWindowIndicatorView: View {
    let snapshot: ContextWindowSnapshot?

    @Environment(\.colorScheme) private var colorScheme
    @State private var showPopover = false
    private let ringSize: CGFloat = 30
    private let tapTargetSize: CGFloat = 44

    var body: some View {
        Button(action: showContextDetails) {
            ZStack {
                Circle()
                    .stroke(trackColor, lineWidth: 3)
                    .frame(width: ringSize, height: ringSize)

                if let percentage = presentation.percentage {
                    Circle()
                        .trim(from: 0, to: CGFloat(min(percentage, 1.0)))
                        .stroke(
                            progressColor,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round)
                        )
                        .frame(width: ringSize, height: ringSize)
                        .rotationEffect(.degrees(-90))
                }

                Text(presentation.percentageLabel)
                    .font(AppFont.fixed(size: 9, weight: .semibold))
                    .foregroundStyle(presentation.isInteractive ? AnyShapeStyle(.appPrimary) : AnyShapeStyle(.appSecondary))
            }
            .frame(width: ringSize, height: ringSize)
            .frame(width: tapTargetSize, height: tapTargetSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!presentation.isInteractive)
        .accessibilityLabel(presentation.isInteractive ? "Context usage" : "Context usage loading")
        .accessibilityValue(presentation.isInteractive ? "\(presentation.percentageLabel) percent" : "")
        .popover(isPresented: $showPopover) {
            if let snapshot {
                ContextWindowPopover(snapshot: snapshot)
                    .presentationCompactAdaptation(.none)
                    .presentationBackground(.clear)
            }
        }
    }

    private var presentation: ContextWindowIndicatorPresentation {
        ContextWindowIndicatorPresentation(snapshot: snapshot)
    }

    private func showContextDetails() {
        guard presentation.isInteractive else { return }
        showPopover = true
    }

    private var trackColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)
    }

    private var progressColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.82)
    }
}

private struct ContextWindowPopover: View {
    let snapshot: ContextWindowSnapshot
    private let popoverCornerRadius: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ContextWindowFormatter.tokensLabel(from: snapshot))
                .font(AppFont.subheadline())
                .fontWeight(.semibold)

            Divider()

            ContextWindowInfoRow(
                label: String(localized: "Input"),
                value: ContextWindowFormatter.inputTokensLabel(from: snapshot)
            )
            ContextWindowInfoRow(
                label: String(localized: "Output"),
                value: ContextWindowFormatter.outputTokensLabel(from: snapshot)
            )
            ContextWindowInfoRow(
                label: String(localized: "Threshold"),
                value: ContextWindowFormatter.thresholdLabel(from: snapshot)
            )
            ContextWindowInfoRow(
                label: String(localized: "Cost"),
                value: ContextWindowFormatter.costLabel(from: snapshot)
            )
        }
        .padding()
        .frame(width: 220)
        .adaptiveGlass(
            .regular,
            fallbackMaterial: .regularMaterial,
            in: RoundedRectangle(cornerRadius: popoverCornerRadius, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: popoverCornerRadius, style: .continuous))
    }
}

private struct ContextWindowInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
            Spacer()
            Text(value)
                .font(AppFont.caption())
                .fontWeight(.medium)
        }
    }
}

enum PromptCacheState: Equatable {
    case live(minutesLeft: Int)
    case cold

    var systemImage: String {
        switch self {
        case .live: "flame.fill"
        case .cold: "snowflake"
        }
    }

    var tint: Color {
        switch self {
        case .live: .orange
        case .cold: .cyan
        }
    }

    var timeLeft: String? {
        guard case .live(let minutes) = self else { return nil }
        guard minutes > 0 else { return String(localized: "<1m") }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    var spokenTimeLeft: String? {
        guard case .live(let minutes) = self else { return nil }
        guard minutes > 0 else { return String(localized: "less than a minute") }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    var accessibilityValue: String {
        spokenTimeLeft.map { String(localized: "Prompt cache, \($0) left") } ?? String(localized: "Prompt cache cold")
    }
}

struct PromptCacheClock: Hashable {
    let warmUntil: Date

    func state(at now: Date) -> PromptCacheState {
        let remaining = warmUntil.timeIntervalSince(now)
        return remaining > 0 ? .live(minutesLeft: Int(remaining) / 60) : .cold
    }

    func nextChange(after date: Date) -> Date? {
        guard case .live(let minutes) = state(at: date) else { return nil }
        return warmUntil.addingTimeInterval(0.5 - Double(minutes * 60))
    }
}

struct PromptCacheTimeline<Content: View>: View {
    let clock: PromptCacheClock?
    @ViewBuilder let content: (PromptCacheState?) -> Content
    @State private var tick = Date()

    var body: some View {
        content(clock?.state(at: max(tick, Date())))
            .task(id: clock) {
                tick = Date()
                while let next = clock?.nextChange(after: tick) {
                    try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
                    guard !Task.isCancelled else { return }
                    tick = Date()
                }
            }
    }
}

struct PromptCacheTimerLabel: View {
    let state: PromptCacheState

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: state.systemImage)
                .imageScale(.small)
                .foregroundStyle(state.tint)
            if let timeLeft = state.timeLeft {
                Text(timeLeft).monospacedDigit()
            }
        }
    }
}
