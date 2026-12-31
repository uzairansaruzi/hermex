import Foundation
import SwiftUI

struct ComposerVoiceStatus: Equatable {
    let text: String
    let systemImage: String
    let isError: Bool
    var deniedPermission: ComposerVoicePermission?
}

struct ComposerVoiceStatusView: View {
    @Environment(\.openURL) private var openURL
    let status: ComposerVoiceStatus
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let permission = status.deniedPermission, let url = URL(string: UIApplication.openSettingsURLString) {
                Button {
                    onDismiss()
                    openURL(url)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: permission == .microphone ? "mic.slash" : "waveform.slash")
                            .font(AppFont.body())
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(permission == .microphone ? "Microphone access is disabled." : "Speech recognition is disabled.")
                                .font(AppFont.footnote())
                                .foregroundStyle(.appPrimary)
                            Text("Open Settings")
                                .font(AppFont.footnote(weight: .semibold))
                                .foregroundStyle(.tint)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Label(status.text, systemImage: status.systemImage)
                    .font(AppFont.footnote())
                    .foregroundStyle(status.isError ? Color(.appText) : Color(.appTextSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if status.isError {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(Color(.appFillTertiary), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 14)
    }
}

struct ComposerDictationPreview: View {
    let voiceInput: ComposerVoiceInputController

    var body: some View {
        if let preview = voiceInput.dictationPreview {
            VStack(spacing: 9) {
                Divider()
                Text(preview)
                    .lineLimit(2)
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottomLeading) {
                        Text(preview)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .clipped()
            }
            .font(AppFont.callout())
            .foregroundStyle(.appSecondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Dictation preview"))
            .accessibilityValue(Text(verbatim: preview))
        }
    }
}

private struct ComposerStripHeadroom: Layout {
    let reserved: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(reduced(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: reduced(proposal))
    }

    private func reduced(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: proposal.height.map { max(0, $0 - reserved) })
    }
}

struct ComposerFailedTakeStrip: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let take: ComposerFailedTake
    let headroom: CGFloat
    let isInToolbar: Bool
    let canRetry: Bool
    let onDiscard: () -> Void
    let onRetry: () -> Void

    var body: some View {
        if isInToolbar {
            compact(titleLines: 1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        } else {
            strip
        }
    }

    private var strip: some View {
        VStack(spacing: 6) {
            Divider()
            ComposerStripHeadroom(reserved: headroom) {
                ViewThatFits(in: .vertical) {
                    labeled
                    compact(titleLines: 2)
                    compact(titleLines: 1)
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.bottom, 6)
    }

    private var labeled: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    status
                    HStack(spacing: 2) { actions }.fixedSize()
                }
            }
            VStack(alignment: .trailing, spacing: 4) {
                status
                HStack(spacing: 2) { actions }.fixedSize()
            }
            VStack(alignment: .trailing, spacing: 4) {
                status
                actions
            }
        }
    }

    private func compact(titleLines: Int) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                titleText.lineLimit(titleLines)
                detailText.lineLimit(1)
            }
            .minimumScaleFactor(0.6)
            .modifier(describedStatus)
            .accessibilityShowsLargeContentViewer { Text(verbatim: visibleDetail(isRetrying: take.isRetrying)) }
            iconActions
        }
    }

    @ViewBuilder private var actions: some View {
        Button(action: onDiscard) {
            Text("Discard")
                .font(AppFont.subheadline())
                .foregroundStyle(.appSecondary)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        retryButton {
            Text("Retry")
                .font(AppFont.subheadline(weight: .semibold))
                .foregroundStyle(.appPrimary)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Color(.appFillTertiary), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private var iconActions: some View {
        HStack(spacing: 2) {
            Button(action: onDiscard) {
                actionIcon("trash").foregroundStyle(.appSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Discard"))
            .accessibilityShowsLargeContentViewer { Label("Discard", systemImage: "trash") }
            retryButton {
                actionIcon("arrow.clockwise")
                    .foregroundStyle(.appPrimary)
                    .background { Circle().fill(Color(.appFillTertiary)).padding(5) }
            }
        }
    }

    @ViewBuilder private func retryButton(@ViewBuilder label: () -> some View) -> some View {
        if take.isRetrying {
            label().hidden()
        } else {
            Button(action: onRetry, label: label)
                .buttonStyle(.plain)
                .disabled(!canRetry)
                .accessibilityLabel(Text("Retry"))
                .accessibilityShowsLargeContentViewer { Label("Retry", systemImage: "arrow.clockwise") }
        }
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .frame(width: ChatComposerMetrics.actionSize, height: ChatComposerMetrics.actionSize)
            .contentShape(Rectangle())
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleText
            detailText
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
        }
        .modifier(describedStatus)
    }

    private var titleText: some View {
        ZStack(alignment: .topLeading) {
            Text(title(isRetrying: !take.isRetrying)).hidden()
            Text(title(isRetrying: take.isRetrying))
        }
        .font(AppFont.subheadline())
        .foregroundStyle(.appPrimary)
    }

    private var detailText: some View {
        Text(verbatim: visibleDetail(isRetrying: false))
            .opacity(take.isRetrying ? 0 : 1)
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                if take.isRetrying { Text(verbatim: visibleDetail(isRetrying: true)) }
            }
            .font(AppFont.footnote().monospacedDigit())
            .foregroundStyle(.appSecondary)
    }

    private func visibleDetail(isRetrying: Bool) -> String {
        detail(length: AudioDurationFormatter.string(from: duration), separator: " · ", isRetrying: isRetrying)
    }

    private var describedStatus: ComposerFailedTakeDescription {
        ComposerFailedTakeDescription(
            title: title(isRetrying: take.isRetrying),
            value: detail(length: spokenLength, separator: ". ", isRetrying: take.isRetrying)
        )
    }

    private func detail(length: String, separator: String, isRetrying: Bool) -> String {
        isRetrying ? length : length + separator + take.reason
    }

    private func title(isRetrying: Bool) -> LocalizedStringKey {
        isRetrying ? "Transcribing again..." : "Couldn't transcribe"
    }

    private var duration: TimeInterval { take.recording.duration }

    private var spokenLength: String {
        let length = Duration.seconds(duration.rounded(.down))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return String(localized: "Saved voice recording, \(length), not transcribed")
    }
}

private struct ComposerFailedTakeDescription: ViewModifier {
    let title: LocalizedStringKey
    let value: String

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(Text(verbatim: value))
    }
}

struct ComposerDictationRow: View {
    let voiceInput: ComposerVoiceInputController
    let circleSize: CGFloat
    let finishBackground: Color
    let finishForeground: Color

    var body: some View {
        HStack(spacing: 8) {
            Button(action: voiceInput.cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.appSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Cancel"))

            if let capture {
                HStack(spacing: 8) {
                    ComposerDictationWaveform(meter: voiceInput.levelMeter)
                    if let startedAt = voiceInput.captureStartedAt {
                        TimelineView(.periodic(from: startedAt, by: 1)) { context in
                            Text(AudioDurationFormatter.string(from: context.date.timeIntervalSince(startedAt)))
                                .font(AppFont.caption().monospacedDigit())
                                .foregroundStyle(.appSecondary)
                        }
                        .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(capture)

                Button(action: voiceInput.stopKeepingTranscript) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .frame(width: circleSize, height: circleSize)
                        .background(finishBackground)
                        .foregroundStyle(finishForeground)
                        .clipShape(Circle())
                }
                .buttonStyle(.chatTactile(.icon))
                .accessibilityLabel(Text("Stop voice input"))
            } else {
                Text(waitingLabel)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)

                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.appTertiary)
                    .frame(width: circleSize, height: circleSize)
                    .background(Color(.appFillTertiary))
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }

        }
    }

    private var capture: String? {
        switch voiceInput.state {
        case .listening: String(localized: "Listening...")
        case .serverListening: String(localized: "Recording...")
        case .idle, .requestingPermission, .transcribing: nil
        }
    }

    private var waitingLabel: String {
        guard voiceInput.state == .transcribing else { return String(localized: "Requesting voice permissions...") }
        return voiceInput.isTryingOnDevice
            ? String(localized: "Trying on this device...")
            : String(localized: "Transcribing...")
    }
}

struct ComposerDictationWaveform: View {
    let meter: ComposerVoiceLevelMeter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barSpacing: CGFloat = 5
    private static let barWidth: CGFloat = 2
    private static let minimumBarHeight: CGFloat = 2
    private static let restingLevel: Float = 0.2

    var body: some View {
        let levels = reduceMotion ? nil : meter.levels
        Canvas { context, size in
            let capacity = Int(size.width / Self.barSpacing)
            let count = levels.map { min($0.count, capacity) } ?? capacity
            for index in 0..<count {
                let level = levels.map { CGFloat($0[$0.count - count + index]) } ?? CGFloat(Self.restingLevel)
                let height = Self.minimumBarHeight + level * (size.height - Self.minimumBarHeight)
                let bar = CGRect(
                    x: size.width - CGFloat(count - index) * Self.barSpacing,
                    y: (size.height - height) / 2,
                    width: Self.barWidth,
                    height: height
                )
                context.opacity = 0.25 + 0.75 * level
                context.fill(Path(roundedRect: bar, cornerRadius: Self.barWidth / 2), with: .foreground)
            }
        }
        .frame(height: 24)
        .foregroundStyle(.appPrimary)
        .accessibilityHidden(true)
    }
}

struct ComposerVoiceControlButton: View {
    let isDisabled: Bool
    let color: Color
    let isRecordingVoiceNote: Bool
    var supportsVoiceNotes = true
    let onTap: () -> Void
    let onRecordingStart: (_ isHeld: Bool) -> Void
    let onRecordingDragChanged: (CGFloat) -> Void
    let onRecordingEnd: (CGFloat) -> Void
    let onRecordingDetached: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isPressing = false
    @State private var didTriggerRecording = false
    @State private var holdWorkItem: DispatchWorkItem?

    @ViewBuilder var body: some View {
        if supportsVoiceNotes {
            label
                .gesture(pressGesture)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    if !isDisabled { onTap() }
                }
                .accessibilityAction(named: Text("Record voice note")) {
                    onRecordingStart(false)
                }
                .onDisappear(perform: releasePress)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { releasePress() }
                }
        } else {
            Button {
                onTap()
            } label: {
                label
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
        }
    }

    private var label: some View {
        Image(systemName: symbolName)
            .font(.system(size: 18, weight: .regular))
            .frame(width: 44, height: 44)
            .background(Circle().fill(Color(.appFillTertiary)).frame(width: 34, height: 34))
            .foregroundStyle(isRecordingVoiceNote ? Color.red : color)
            .scaleEffect(reduceMotion ? 1 : (isRecordingVoiceNote ? 1.3 : 1))
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: isRecordingVoiceNote)
            .contentShape(Circle())
            .opacity(isDisabled && !isRecordingVoiceNote ? 0.4 : 1)
            .accessibilityLabel(accessibilityLabel)
    }

    private var symbolName: String {
        isRecordingVoiceNote ? "mic.fill" : "mic"
    }

    private var accessibilityLabel: Text {
        Text(isRecordingVoiceNote ? String(localized: "Recording voice note") : String(localized: "Voice input"))
    }

    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isPressing {
                    isPressing = true
                    scheduleRecordingStart()
                }
                if isRecordingVoiceNote {
                    onRecordingDragChanged(value.translation.height)
                }
            }
            .onEnded { value in
                guard isPressing else { return }
                cancelScheduledRecordingStart()
                let triggered = didTriggerRecording
                isPressing = false
                didTriggerRecording = false

                if triggered {
                    onRecordingEnd(value.translation.height)
                } else if !isDisabled {
                    onTap()
                }
            }
    }

    private func scheduleRecordingStart() {
        didTriggerRecording = false
        let item = DispatchWorkItem {
            guard isPressing else { return }
            didTriggerRecording = true
            onRecordingStart(true)
        }
        holdWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ComposerVoiceNoteGesture.holdActivationDelay,
            execute: item
        )
    }

    private func cancelScheduledRecordingStart() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
    }

    private func releasePress() {
        cancelScheduledRecordingStart()
        if didTriggerRecording { onRecordingDetached() }
        isPressing = false
        didTriggerRecording = false
    }
}

struct ComposerVoiceRecordingBar: View {
    let elapsed: TimeInterval
    let isCancelArmed: Bool
    var isHeld = true
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .opacity(isCancelArmed ? 0.4 : 1)

            Text(AudioDurationFormatter.string(from: elapsed))
                .font(AppFont.callout().monospacedDigit())
                .foregroundStyle(.appPrimary)

            Spacer(minLength: 8)

            if isHeld {
                Label(
                    isCancelArmed
                        ? String(localized: "Release to cancel")
                        : String(localized: "Slide up to cancel"),
                    systemImage: isCancelArmed ? "xmark.circle.fill" : "chevron.up"
                )
                .font(AppFont.caption())
                .foregroundStyle(isCancelArmed ? Color.red : Color(.appTextSecondary))
            } else {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Cancel recording")
                Button(action: onStop) {
                    Image(systemName: "arrow.up")
                        .fontWeight(.semibold)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Stop and send")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.appSurface))
        )
        .accessibilityElement(children: isHeld ? .ignore : .contain)
        .accessibilityLabel(Text("Recording voice note, \(AudioDurationFormatter.string(from: elapsed))"))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityAction(named: Text("Stop and send"), onStop)
        .accessibilityAction(named: Text("Cancel recording"), onCancel)
    }
}
