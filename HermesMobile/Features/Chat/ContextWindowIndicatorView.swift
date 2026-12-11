import SwiftUI

struct ContextWindowIndicatorPresentation: Equatable {
    let percentage: Double?
    let loadsBreakdown: Bool

    init(snapshot: ContextWindowSnapshot?, loadsBreakdown: Bool = false) {
        percentage = snapshot?.percentage
        self.loadsBreakdown = loadsBreakdown
    }

    var percentageLabel: String {
        guard let percentage else { return "–" }
        return "\(Int(percentage * 100))"
    }

    var isInteractive: Bool {
        percentage != nil || loadsBreakdown
    }
}

struct ContextWindowIndicatorView: View {
    let snapshot: ContextWindowSnapshot?
    var loadBreakdown: (() async -> HermesContextBreakdown?)?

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
                    .foregroundStyle(presentation.percentage != nil ? AnyShapeStyle(.appPrimary) : AnyShapeStyle(.appSecondary))
            }
            .frame(width: ringSize, height: ringSize)
            .frame(width: tapTargetSize, height: tapTargetSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!presentation.isInteractive)
        .accessibilityLabel(presentation.isInteractive ? "Context usage" : "Context usage loading")
        .accessibilityValue(presentation.percentage != nil ? "\(presentation.percentageLabel) percent" : "")
        .popover(isPresented: $showPopover) {
            if presentation.isInteractive {
                ContextWindowPopover(snapshot: snapshot, loadBreakdown: loadBreakdown)
                    .presentationCompactAdaptation(.none)
                    .presentationBackground(.clear)
            }
        }
    }

    private var presentation: ContextWindowIndicatorPresentation {
        ContextWindowIndicatorPresentation(snapshot: snapshot, loadsBreakdown: loadBreakdown != nil)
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
    let snapshot: ContextWindowSnapshot?
    let loadBreakdown: (() async -> HermesContextBreakdown?)?
    @State private var breakdown = BreakdownState.loading
    private let popoverCornerRadius: CGFloat = 18

    private enum BreakdownState: Equatable {
        case loading
        case loaded(HermesContextBreakdown)
        case unavailable
    }

    var body: some View {
        ScrollView {
            content
                .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 220)
        .adaptiveGlass(
            .regular,
            fallbackMaterial: .regularMaterial,
            in: RoundedRectangle(cornerRadius: popoverCornerRadius, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: popoverCornerRadius, style: .continuous))
        .task {
            guard let loadBreakdown else { return }
            let loaded = await loadBreakdown()
            guard !Task.isCancelled else { return }
            breakdown = loaded.map(BreakdownState.loaded) ?? .unavailable
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(AppFont.subheadline())
                    .fontWeight(.semibold)
                if headlineIsEstimate {
                    Text("Estimated")
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                }
            }

            if !usageRows.isEmpty {
                Divider()
                ForEach(usageRows, id: \.label) { row in
                    ContextWindowInfoRow(label: row.label, value: row.value)
                }
            }

            switch breakdown {
            case .loading:
                EmptyView()
            case .unavailable:
                Divider()
                Text("Breakdown unavailable")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
            case .loaded(let loaded):
                if !loaded.categories.isEmpty {
                    Divider()
                    ForEach(loaded.categories) { category in
                        ContextWindowInfoRow(label: category.label, value: ContextWindowFormatter.formatTokens(category.tokens))
                    }
                    ContextWindowInfoRow(label: String(localized: "Estimated"),
                                         value: ContextWindowFormatter.formatTokens(loaded.estimatedTotal))
                }
                if !loaded.files.isEmpty {
                    Divider()
                    Text("Context files")
                        .font(AppFont.caption())
                        .fontWeight(.semibold)
                        .foregroundStyle(.appSecondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(loaded.files) { file in
                        ContextWindowInfoRow(
                            label: file.label,
                            value: file.isLoaded ? ContextWindowFormatter.formatTokens(file.tokens)
                                : [ContextWindowFormatter.formatTokens(file.tokens), String(localized: "Not loaded")].joined(separator: " · ")
                        )
                    }
                }
            }
        }
    }

    private var shownSnapshot: ContextWindowSnapshot? {
        if let snapshot { return snapshot }
        if case .loaded(let loaded) = breakdown { return loaded.snapshot }
        return nil
    }

    private var headlineIsEstimate: Bool {
        guard case .loaded(let loaded) = breakdown, loaded.isEstimated, let estimate = loaded.snapshot else { return false }
        return shownSnapshot == estimate
    }

    private var headline: String {
        if let shownSnapshot { return ContextWindowFormatter.tokensLabel(from: shownSnapshot) }
        return breakdown == .loading ? "–" : String(localized: "Unavailable")
    }

    private var usageRows: [(label: String, value: String)] {
        guard let snapshot else { return [] }
        guard loadBreakdown != nil else {
            return [
                (String(localized: "Input"), ContextWindowFormatter.inputTokensLabel(from: snapshot)),
                (String(localized: "Output"), ContextWindowFormatter.outputTokensLabel(from: snapshot)),
                (String(localized: "Threshold"), ContextWindowFormatter.thresholdLabel(from: snapshot)),
                (String(localized: "Cost"), ContextWindowFormatter.costLabel(from: snapshot))
            ]
        }
        return [(String(localized: "Input"), snapshot.inputTokens), (String(localized: "Output"), snapshot.outputTokens)]
            .compactMap { label, tokens in tokens.map { (label, ContextWindowFormatter.formatTokens($0)) } }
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
        .accessibilityElement(children: .combine)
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
