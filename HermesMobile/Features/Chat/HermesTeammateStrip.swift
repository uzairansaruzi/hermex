import SwiftUI

final class TeammateChatOpener {
    var handler: (BotProfile) -> Void = { _ in }

    func callAsFunction(_ teammate: BotProfile) { handler(teammate) }
}

extension EnvironmentValues {
    @Entry var openTeammateChat: TeammateChatOpener? = nil
}

struct TeammateChatOpenerModifier: ViewModifier {
    let handler: (BotProfile) -> Void
    @State private var opener = TeammateChatOpener()

    func body(content: Content) -> some View {
        opener.handler = handler
        return content.environment(\.openTeammateChat, opener)
    }
}

struct HermesTeammateWatchModifier: ViewModifier {
    let waits: HermesTeammateWaits?
    let turn: Int?
    let isTurnRunning: Bool
    let isVisible: Bool

    private struct Watch: Equatable {
        let generation: Int
        let turn: Int?
        let isTurnRunning: Bool
        let unopenedTaps: Int
    }

    private var watch: Watch? {
        guard isVisible, let waits, let generation = waits.generation else { return nil }
        return Watch(generation: generation, turn: turn, isTurnRunning: isTurnRunning, unopenedTaps: waits.unopenedTaps)
    }

    func body(content: Content) -> some View {
        content.task(id: watch) {
            guard let watch, let waits else { return }
            await waits.watch(whileTurnRuns: watch.isTurnRunning)
        }
    }
}

@MainActor private final class ChatCover {
    weak var view: UIView?

    var isCovered: Bool { view?.owningViewController?.presentedViewController != nil }
}

private struct ChatCoverProbe: UIViewRepresentable {
    let cover: ChatCover

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        cover.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { cover.view = view }
}

struct HermesTeammateStrip: View {
    let waits: HermesTeammateWaits
    let avatars: [String: UIImage]
    let onCollapsedHeightChange: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openTeammateChat) private var openTeammateChat
    @State private var showsOngoing = false
    @State private var opening: HermesTeammateDelivery?
    @State private var cover = ChatCover()

    private var isExpanded: Bool { showsOngoing && !waits.ongoing.isEmpty }
    private var pinned: [HermesTeammateDelivery] { waits.needingYou + waits.failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    rows(pinned, showsPreview: false)
                    if !waits.ongoing.isEmpty {
                        if !pinned.isEmpty { Divider() }
                        ongoingLine
                        if showsOngoing {
                            Divider()
                            rows(waits.ongoing, showsPreview: true)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: TranscriptLogRowMetrics.bodyWindowHeight)
            .fixedSize(horizontal: false, vertical: true)

            if waits.isStale {
                Divider()
                Label("Couldn’t refresh. List may be out of date.", systemImage: "arrow.clockwise")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
            }
        }
        .chatTimelineAccessorySurface(
            fallbackMaterial: .regularMaterial,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .frame(maxWidth: 560)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Teammates"))
        .onGeometryChange(for: CGFloat?.self) { [isExpanded] proxy in
            isExpanded ? nil : proxy.size.height
        } action: { collapsedHeight in
            if let collapsedHeight { onCollapsedHeightChange(collapsedHeight) }
        }
        .onChange(of: waits.ongoing.isEmpty) { _, isEmpty in
            if isEmpty { showsOngoing = false }
        }
        .task(id: opening) {
            guard let requested = opening else { return }
            let teammate = await waits.teammateToOpen(for: requested)
            guard !Task.isCancelled, opening == requested else { return }
            opening = nil
            if let teammate, !cover.isCovered { openTeammateChat?(teammate) }
        }
        .onDisappear { opening = nil }
        .background { ChatCoverProbe(cover: cover).accessibilityHidden(true) }
    }

    private func rows(_ deliveries: [HermesTeammateDelivery], showsPreview: Bool) -> some View {
        ForEach(deliveries) { delivery in
            if delivery.id != deliveries.first?.id { Divider() }
            HermesTeammateRow(
                delivery: delivery,
                teammate: waits.teammate(for: delivery),
                avatar: avatars[delivery.target],
                isMissing: waits.isMissing(delivery),
                showsPreview: showsPreview,
                isOpening: opening?.id == delivery.id,
                open: { opening = delivery },
                dismiss: delivery.hasFailed ? { waits.dismiss(delivery) } : nil
            )
        }
    }

    private var ongoingLine: some View {
        Button {
            withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) { showsOngoing.toggle() }
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(waits.ongoing.prefix(3)) { delivery in
                        TeammateAvatar(delivery: delivery, teammate: waits.teammate(for: delivery),
                                       avatar: avatars[delivery.target], size: 22)
                    }
                }
                Text(ongoingSummary)
                    .font(AppFont.footnote())
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: showsOngoing ? "chevron.down" : "chevron.up")
                    .font(AppFont.caption2(weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.appSecondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsOngoing ? Text("Expanded") : Text("Collapsed"))
    }

    private var ongoingSummary: String {
        let ongoing = waits.ongoing
        let working = ongoing.filter { $0.state == .working }
        let workingCount = Set(working.map(\.target)).count
        if workingCount > 1 { return String(localized: "\(workingCount) teammates are working") }
        if let delivery = working.first {
            return String(localized: "\(delivery.name(of: waits.teammate(for: delivery))) is working")
        }
        guard ongoing.count == 1, let delivery = ongoing.first else { return String(localized: "In progress") }
        let name = delivery.name(of: waits.teammate(for: delivery))
        switch delivery.state {
        case .queued: return String(localized: "\(name) is queued")
        case .pickedUp: return String(localized: "\(name) picked it up")
        default: return String(localized: "In progress")
        }
    }
}

private extension HermesTeammateDelivery {
    func name(of teammate: BotProfile?) -> String { teammate?.name ?? handle ?? target }
}

private extension HermesTeammateDelivery.State {
    var label: String {
        switch self {
        case .queued: String(localized: "Queued")
        case .pickedUp: String(localized: "Picked up")
        case .working: String(localized: "Working")
        case .inProgress: String(localized: "In progress")
        case .waitingOnYou("approval"): String(localized: "Needs your approval")
        case .waitingOnYou("clarify"): String(localized: "Needs your answer")
        case .waitingOnYou: String(localized: "Waiting for you")
        case .failed("unknown_outcome", _): String(localized: "Outcome unknown. May have acted and won’t be resent.")
        case .failed(let reason, let detail): String(localized: "Failed: \(Self.explanation(reason: reason, detail: detail))")
        }
    }

    var tint: Color {
        switch self {
        case .waitingOnYou: Color("AttentionApproval")
        case .working: Color("AttentionWorking")
        case .failed: .red
        case .queued, .pickedUp, .inProgress: Color(.appTextSecondary)
        }
    }

    private static func explanation(reason: String?, detail: String?) -> String {
        switch reason {
        case "provider_auth_or_access": String(localized: "provider rejected credentials")
        case "provider_quota_limit": String(localized: "provider out of credits")
        case "provider_rate_limit": String(localized: "rate limited by provider")
        case "provider_server_error": String(localized: "provider server error")
        case "missing_config": String(localized: "no model or provider set up")
        case "model_unavailable": String(localized: "model unavailable")
        case "context_overflow": String(localized: "conversation too long for model")
        case "runtime_offline": String(localized: "Profile is offline")
        case "queued_expired": String(localized: "not picked up in time")
        case "delivery_timeout": String(localized: "timed out")
        case "agent_blocked": String(localized: "blocked")
        case "cancelled": String(localized: "request canceled")
        default: detail?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? String(localized: "no reason given")
        }
    }
}

private struct TeammateAvatar: View {
    let delivery: HermesTeammateDelivery
    let teammate: BotProfile?
    let avatar: UIImage?
    let size: CGFloat

    var body: some View {
        if let profile = teammate ?? BotProfile(.object(["name": .string(delivery.target)])) {
            BotAvatarView(profile: profile, avatar: teammate == nil ? nil : avatar, size: size, motion: .still)
        }
    }
}

private struct HermesTeammateRow: View {
    let delivery: HermesTeammateDelivery
    let teammate: BotProfile?
    let avatar: UIImage?
    let isMissing: Bool
    let showsPreview: Bool
    let isOpening: Bool
    let open: () -> Void
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if teammate != nil {
                Button(action: open) { content }
                    .buttonStyle(.plain)
                    .disabled(isOpening)
            } else {
                content.accessibilityElement(children: .combine)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(AppFont.footnote(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private var content: some View {
        HStack(spacing: 11) {
            TeammateAvatar(delivery: delivery, teammate: teammate, avatar: avatar, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(verbatim: delivery.name(of: teammate))
                        .font(AppFont.callout(weight: .semibold))
                        .foregroundStyle(.appPrimary)
                    if let since = delivery.since { TeammateElapsedTime(since: since) }
                }
                if showsPreview, let preview = delivery.preview {
                    Text(verbatim: preview)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                        .lineLimit(1)
                }
                Text(verbatim: delivery.state.label)
                    .font(AppFont.footnote(weight: delivery.needsYou ? .semibold : .regular))
                    .foregroundStyle(delivery.state.tint)
                    .lineLimit(4)
                if isMissing {
                    Text("Not found on this server")
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if teammate != nil, dismiss == nil {
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

private struct TeammateElapsedTime: View {
    let since: Date

    var body: some View {
        TimelineView(.everyMinute) { context in
            let elapsed = Duration.seconds(max(60, context.date.timeIntervalSince(since)))
            Text(verbatim: elapsed.formatted(Self.format(.narrow)))
                .font(AppFont.caption().monospacedDigit())
                .foregroundStyle(.appSecondary)
                .accessibilityLabel(Text(verbatim: elapsed.formatted(Self.format(.wide))))
        }
    }

    private static func format(_ width: Duration.UnitsFormatStyle.UnitWidth) -> Duration.UnitsFormatStyle {
        .units(allowed: [.days, .hours, .minutes], width: width, maximumUnitCount: 1,
               fractionalPart: .hide(rounded: .down))
    }
}
