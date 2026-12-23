import AlarmKit
import AppIntents
import Foundation

@available(iOS 26.0, *)
struct DeviceAlarmMetadata: AlarmMetadata {
    let title: String
    let isTimer: Bool
}

@available(iOS 26.0, *)
struct StopDeviceAlarmIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop"
    static let isDiscoverable = false

    @Parameter(title: "Alarm") var alarmID: String

    init() {}
    init(alarmID: UUID) { self.alarmID = alarmID.uuidString }

    func perform() async throws -> some IntentResult {
        let manager = AlarmManager.shared
        if let id = UUID(uuidString: alarmID), let alarm = try manager.alarms.first(where: { $0.id == id }) {
            if alarm.schedule == nil { try manager.cancel(id: id) } else { try manager.stop(id: id) }
        }
        return .result()
    }
}
