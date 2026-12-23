import Observation
import SwiftUI

@MainActor @Observable final class DeviceAlarmsModel {
    private(set) var alarms: [DeviceAlarm] = []
    var deletionFailure: String?

    @ObservationIgnored private let source: any DeviceAlarms = DeviceAccess.shared.sources.alarms

    func follow() async {
        await refresh()
        for await _ in source.changes { await refresh() }
    }

    func delete(_ alarm: DeviceAlarm) async {
        do {
            try await source.cancel(alarm.id)
            await refresh()
        } catch {
            await refresh()
            if alarms.contains(where: { $0.id == alarm.id }) { deletionFailure = error.localizedDescription }
        }
    }

    private func refresh() async {
        guard let current = try? await source.alarms(), !Task.isCancelled else { return }
        alarms = current.sorted { ($0.firesAt() ?? .distantFuture) < ($1.firesAt() ?? .distantFuture) }
    }
}

struct DeviceAlarmsView: View {
    let model: DeviceAlarmsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppList { DeviceAlarmsSection(model: model) }
            .settingsPage(String(localized: "Alarms and Timers"))
            .task { await model.follow() }
            .alarmDeletionAlert(model)
            .onChange(of: model.alarms.isEmpty) { if model.alarms.isEmpty { dismiss() } }
    }
}

struct DeviceAlarmsSection: View {
    let model: DeviceAlarmsModel

    var body: some View {
        if !model.alarms.isEmpty {
            Section { ForEach(model.alarms) { alarm in row(alarm) } }
        }
    }

    private func row(_ alarm: DeviceAlarm) -> some View {
        LabeledContent {
            switch alarm.schedule {
            case .once(let date): Text(date, format: .dateTime.weekday().day().month().hour().minute())
            case .clock(_, _, let weekdays):
                VStack(alignment: .trailing, spacing: 2) {
                    if let next = alarm.firesAt() { Text(next, format: .dateTime.hour().minute()) }
                    if !weekdays.isEmpty { Text(verbatim: weekdays.summary).font(AppFont.footnote()) }
                }
            case .timer(_, let end):
                if let end { Text(timerInterval: Date()...max(Date(), end), countsDown: true).monospacedDigit() }
            }
        } label: {
            if let label = alarm.label { Text(verbatim: label) } else { Text(alarm.isTimer ? "Timer" : "Alarm") }
        }
        .swipeActions {
            Button(role: .destructive) { Task { await model.delete(alarm) } } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

extension View {
    func alarmDeletionAlert(_ model: DeviceAlarmsModel) -> some View {
        alert("Couldn't Delete", isPresented: Binding(get: { model.deletionFailure != nil }, set: { if !$0 { model.deletionFailure = nil } }),
              presenting: model.deletionFailure) { _ in } message: { Text(verbatim: $0) }
    }
}

private extension [Locale.Weekday] {
    var summary: String {
        if count == 7 { return String(localized: "Daily") }
        let symbols = Calendar.current.shortWeekdaySymbols
        return compactMap(\.dayOfWeek).sorted().map { symbols[$0 - 1] }.formatted(.list(type: .and, width: .narrow))
    }
}
