import SwiftUI
import UIKit

struct HermesDesktopTaskRequestBody: View {
    let task: BotDesktopTaskRequest
    let identity: String
    let canStop: Bool
    let onStop: () -> Void

    var body: some View {
        HermesRequestHeader(
            systemImage: "desktopcomputer", tint: Color(.appTextSecondary),
            title: String(localized: "Hermes Desktop is handling this"), identity: identity
        )
        Text(task.kind.title)
            .font(AppFont.subheadline())
            .foregroundStyle(.appPrimary)
            .fixedSize(horizontal: false, vertical: true)
        Button(role: .destructive, action: onStop) {
            Label("Stop current work", systemImage: "stop.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(.chatDecision(.destructive))
        .disabled(!canStop)
    }
}

struct HermesConnectionRequestBody: View {
    let operation: BotConnectionOperation
    let identity: String
    let isEnabled: Bool
    let isAnswering: Bool
    let onConnection: (BotConnectionOperation.Answer) -> Void

    var body: some View {
        HermesRequestHeader(systemImage: "link", tint: Color(.appTextSecondary), title: String(localized: "Connect apps"), identity: identity)
        TimelineView(.everyMinute) { context in
            let minutes = BotConnectionOperation.minutesLeft(until: operation.deadline, now: context.date)
            let left = Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes], width: .abbreviated))
            Text("Waiting · \(left) left")
                .font(AppFont.subheadline(weight: .semibold))
        }
        ForEach(operation.targets) { target in
            HermesConnectionTargetRow(target: target, isEnabled: isEnabled, isAnswering: isAnswering,
                                      onConnection: onConnection)
        }
        Button { onConnection(.continueWithout) } label: {
            Text("Continue without").frame(maxWidth: .infinity)
        }
        .buttonStyle(.chatDecision(.secondary))
        .disabled(!isEnabled || isAnswering)
    }
}

private struct HermesConnectionTargetRow: View {
    let target: BotConnectionOperation.Target
    let isEnabled: Bool
    let isAnswering: Bool
    let onConnection: (BotConnectionOperation.Answer) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var values: [String: String] = [:]
    @FocusState private var focusedKey: String?

    private var canAct: Bool { isEnabled && !isAnswering }

    private var env: [String: String] { target.env(from: values) }

    private var canConnect: Bool { canAct && target.accepts(env) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name)
                        .font(AppFont.callout(weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle { Text(subtitle).font(AppFont.caption()).foregroundStyle(.appSecondary) }
                }
                Spacer(minLength: 8)
                stateLabel
            }
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            guidance
            if target.canConnect {
                ForEach(target.requiredEnv) { field in envField(field) }
            }
            if target.canSkip || target.canConnect || target.linkToOpen != nil {
                buttons
            }
        }
        .pendingRequestBlockSurface()
        .accessibilityElement(children: .contain)
        .preserveNavigationOnResize(while: focusedKey != nil || values.values.contains { !$0.isEmpty })
    }

    private var subtitle: String? {
        guard target.kind == .mcp else { return nil }
        switch target.action {
        case .install: return String(localized: "MCP server · Install")
        case .enable: return String(localized: "MCP server · Enable")
        case .authorize: return String(localized: "MCP server · Sign in")
        default: return String(localized: "MCP server")
        }
    }

    private var notes: [String] {
        var seen = Set<String>()
        return [target.discoveryError, target.detail, target.instructions].compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    private var stateLabel: some View {
        let (title, symbol, tint): (String, String?, Color) = switch target.state {
        case .pending, .initiated: (String(localized: "Waiting"), nil, .secondary)
        case .connected: (String(localized: "Connected"), "checkmark.circle.fill", .green)
        case .skipped: (String(localized: "Skipped"), nil, .secondary)
        case .failed: (String(localized: "Failed"), "exclamationmark.circle.fill", .red)
        case .expired: (String(localized: "Expired"), "clock.badge.exclamationmark", .red)
        case .notConnected: (String(localized: "Not connected"), nil, .secondary)
        case .unavailable: (String(localized: "Unavailable"), nil, .secondary)
        case nil: (String(localized: "Unknown"), nil, .secondary)
        }
        return HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title)
        }
        .font(AppFont.caption(weight: .semibold))
        .foregroundStyle(tint)
        .fixedSize()
    }

    @ViewBuilder private var guidance: some View {
        if target.finishesOnTheMac {
            Text("Finish on the Mac.").font(AppFont.caption(weight: .semibold))
        } else if target.linkToOpen == nil, target.canSkip, !target.canConnect, target.state == .failed || target.state == .expired {
            Text("Skip it and ask Hermes to try again.")
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let url = target.linkToOpen {
                Button { UIApplication.shared.open(url) } label: {
                    Label("Open link", systemImage: "safari").frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.primary))
                .disabled(!isEnabled)
                .accessibilityLabel(Text("Open link for \(target.name)"))
            } else if target.canConnect {
                Button(action: connect) {
                    Text("Connect").frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.primary))
                .disabled(!canConnect)
                .accessibilityLabel(Text("Connect \(target.name)"))
            }
            if target.canSkip {
                Button { onConnection(.skip(target: target.name)) } label: {
                    Text("Skip").frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.secondary))
                .disabled(!canAct)
                .accessibilityLabel(Text("Skip \(target.name)"))
            }
        }
    }

    private func envField(_ field: BotConnectionOperation.EnvField) -> some View {
        let header = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
        return VStack(alignment: .leading, spacing: 6) {
            header {
                Text(verbatim: field.name)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                if field.isSecret {
                    Text("secret").font(AppFont.caption2(weight: .semibold)).foregroundStyle(.appSecondary)
                } else if !field.isRequired {
                    Text("optional").font(AppFont.caption2(weight: .semibold)).foregroundStyle(.appSecondary)
                }
            }
            if let prompt = field.prompt {
                Text(prompt)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if field.isSecret {
                    SecureField("Secret value", text: binding(for: field))
                        .textContentType(.password)
                } else {
                    TextField(String(localized: "Value"), text: binding(for: field))
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(connect)
            .focused($focusedKey, equals: field.name)
            .pendingRequestFieldSurface(focused: focusedKey == field.name)
            .disabled(!canAct)
            .accessibilityLabel(Text(verbatim: field.name))
        }
    }

    private func binding(for field: BotConnectionOperation.EnvField) -> Binding<String> {
        Binding(get: { field.value(in: values) }, set: { values[field.name] = $0 })
    }

    private func connect() {
        guard canConnect else { return }
        let outgoing = env
        values = [:]
        onConnection(.connect(target: target.name, env: outgoing))
    }
}

struct HermesRequestHeader: View {
    let systemImage: String
    let tint: Color
    let title: String
    let identity: String
    var deadline: BotPromptDeadline? = nil
    @Environment(\.pendingRequestExpansion) private var expansion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppFont.headline())
                    .fixedSize(horizontal: false, vertical: true)
                HermesRequestDetailLine(identity: identity, deadline: deadline)
            }
            Spacer(minLength: 8)
            if let expansion {
                PendingRequestCollapseButton { expansion.wrappedValue = false }
            }
        }
    }
}

struct HermesRequestDetailLine: View {
    let identity: String
    let deadline: BotPromptDeadline?

    var body: some View {
        if let deadline {
            TimelineView(BotPromptDeadlineSchedule(deadline: deadline)) { context in
                line(deadline.timeLeft(at: context.date))
            }
        } else {
            line(nil)
        }
    }

    @ViewBuilder private func line(_ timeLeft: BotPromptDeadline.TimeLeft?) -> some View {
        if let timeLeft {
            let label = timeLeft.label
            let detail = identity.isEmpty ? "" : " · \(identity)"
            Text(Self.styled(label, isUrgent: timeLeft.isUnderOneMinute) + AttributedString(detail))
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: String(localized: "Time to respond, \(label)") + detail))
        } else if !identity.isEmpty {
            Text(identity).font(AppFont.caption()).foregroundStyle(.appSecondary)
        }
    }

    private static func styled(_ label: String, isUrgent: Bool) -> AttributedString {
        var styled = AttributedString(label)
        styled.font = AppFont.caption(weight: .semibold)
        if isUrgent { styled.foregroundColor = Color(.appText) }
        return styled
    }
}

private struct BotPromptDeadlineSchedule: TimelineSchedule {
    let deadline: BotPromptDeadline

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        sequence(first: startDate) { date in
            deadline.nextChange(after: date) ?? (date < .distantFuture ? .distantFuture : nil)
        }
    }
}

private extension BotPromptDeadline.TimeLeft {
    var isUnderOneMinute: Bool {
        if case .minutes = self { return false }
        return true
    }

    var label: String {
        switch self {
        case .minutes(let minutes): return String(localized: "\(Self.duration(.seconds(60 * minutes), in: [.hours, .minutes])) left")
        case .underOneMinute: return String(localized: "Under \(Self.duration(.seconds(60), in: [.minutes])) left")
        case .underThirtySeconds: return String(localized: "Under \(Self.duration(.seconds(30), in: [.seconds])) left")
        }
    }

    private static func duration(_ duration: Duration, in units: Set<Duration.UnitsFormatStyle.Unit>) -> String {
        duration.formatted(.units(allowed: units, width: .abbreviated))
    }
}
