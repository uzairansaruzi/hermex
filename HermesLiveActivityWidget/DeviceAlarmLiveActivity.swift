import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 26.0, *)
struct DeviceAlarmLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<DeviceAlarmMetadata>.self) { context in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    DeviceAlarmTitle(metadata: context.attributes.metadata).font(.subheadline.weight(.semibold)).lineLimit(2)
                    DeviceAlarmCountdown(state: context.state, alignment: .leading).font(.largeTitle.weight(.light))
                }
                Spacer(minLength: 8)
                DeviceAlarmStopButton(id: context.state.alarmID)
            }
            .padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DeviceAlarmTitle(metadata: context.attributes.metadata).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) { DeviceAlarmStopButton(id: context.state.alarmID) }
                DynamicIslandExpandedRegion(.bottom) {
                    DeviceAlarmCountdown(state: context.state, alignment: .leading)
                        .font(.largeTitle.weight(.light))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 6)
                }
            } compactLeading: {
                DeviceAlarmSymbol(metadata: context.attributes.metadata)
            } compactTrailing: {
                DeviceAlarmCountdown(state: context.state, alignment: .trailing).frame(maxWidth: 56)
            } minimal: {
                DeviceAlarmSymbol(metadata: context.attributes.metadata)
            }
            .keylineTint(context.attributes.tintColor)
        }
    }
}

@available(iOS 26.0, *)
private struct DeviceAlarmTitle: View {
    let metadata: DeviceAlarmMetadata?

    var body: some View {
        Label { Text(verbatim: metadata?.title ?? "Hermex") } icon: { DeviceAlarmSymbol(metadata: metadata) }
    }
}

@available(iOS 26.0, *)
private struct DeviceAlarmSymbol: View {
    let metadata: DeviceAlarmMetadata?

    var body: some View {
        Image(systemName: metadata?.isTimer == true ? "timer" : "alarm").foregroundStyle(.orange).accessibilityHidden(true)
    }
}

@available(iOS 26.0, *)
private struct DeviceAlarmCountdown: View {
    let state: AlarmPresentationState
    let alignment: TextAlignment

    var body: some View {
        if case .countdown(let countdown) = state.mode {
            Text(timerInterval: countdown.startDate...max(countdown.startDate, countdown.fireDate), countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(alignment)
        }
    }
}

@available(iOS 26.0, *)
private struct DeviceAlarmStopButton: View {
    let id: UUID

    var body: some View {
        Button(intent: StopDeviceAlarmIntent(alarmID: id)) {
            Label("Stop", systemImage: "xmark").labelStyle(.iconOnly).font(.body.weight(.semibold)).frame(width: 28, height: 28)
        }
        .buttonBorderShape(.circle)
        .tint(.primary)
    }
}
