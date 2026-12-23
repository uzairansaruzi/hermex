import AlarmKit
import Foundation

struct DeviceAlarm: Equatable, Identifiable, Sendable {
    struct Owner: Codable, Equatable, Sendable {
        let deviceID: String
        let profile: String
    }

    enum Schedule: Equatable, Sendable {
        case once(Date)
        case clock(hour: Int, minute: Int, weekdays: [Locale.Weekday])
        case timer(TimeInterval, endsAt: Date?)
    }

    enum State: String, Sendable {
        case scheduled, countdown, paused, alerting
    }

    let id: UUID
    var owner: Owner?
    var label: String?
    var schedule: Schedule
    var state = State.scheduled

    var isTimer: Bool { if case .timer = schedule { true } else { false } }

    func firesAt(after now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch schedule {
        case .once(let date): return date
        case .timer(_, let end): return end
        case .clock(let hour, let minute, let weekdays):
            let days: [Int?] = weekdays.isEmpty ? [nil] : weekdays.map { ($0.dayOfWeek) }
            return days.compactMap {
                calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, weekday: $0), matchingPolicy: .nextTime)
            }.min()
        }
    }
}

extension Locale.Weekday {
    static let named: KeyValuePairs<String, Locale.Weekday> = [
        "sunday": .sunday, "monday": .monday, "tuesday": .tuesday, "wednesday": .wednesday,
        "thursday": .thursday, "friday": .friday, "saturday": .saturday
    ]

    var name: String? { Self.named.first { $0.value == self }?.key }
    var dayOfWeek: Int? { Self.named.map(\.value).firstIndex(of: self).map { $0 + 1 } }
}

protocol DeviceAlarms: DeviceSource {
    var changes: AsyncStream<Void> { get }
    func alarms() async throws -> [DeviceAlarm]
    func set(_ alarm: DeviceAlarm) async throws
    func cancel(_ id: UUID) async throws
}

struct UnsupportedAlarms: DeviceAlarms {
    var permission: DevicePermission { .refused }
    var changes: AsyncStream<Void> { AsyncStream { $0.finish() } }
    func requestPermission() async -> Bool { false }
    func alarms() async -> [DeviceAlarm] { [] }
    func set(_ alarm: DeviceAlarm) async throws { throw CocoaError(.featureUnsupported) }
    func cancel(_ id: UUID) async throws { throw CocoaError(.featureUnsupported) }
}

@available(iOS 26.0, *)
actor AlarmKitAlarms: DeviceAlarms {
    private struct Details: Codable {
        var owner: DeviceAlarm.Owner?
        var label: String?
        var endsAt: Date?
    }

    private static let detailsKey = "deviceAlarmDetails"
    private static let snooze: TimeInterval = 540

    private var beingSet: Set<String> = []

    nonisolated var permission: DevicePermission {
        switch AlarmManager.shared.authorizationState {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    nonisolated var changes: AsyncStream<Void> {
        AsyncStream { continuation in
            let updates = Task {
                for await _ in AlarmManager.shared.alarmUpdates { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    func requestPermission() async -> Bool { (try? await AlarmManager.shared.requestAuthorization()) == .authorized }

    func alarms() throws -> [DeviceAlarm] {
        let details = details
        return try AlarmManager.shared.alarms.map { alarm in
            let known = details[alarm.id.uuidString]
            let schedule: DeviceAlarm.Schedule = switch alarm.schedule {
            case .fixed(let date): .once(date)
            case .relative(let clock):
                if case .weekly(let days) = clock.repeats {
                    .clock(hour: clock.time.hour, minute: clock.time.minute, weekdays: days)
                } else {
                    .clock(hour: clock.time.hour, minute: clock.time.minute, weekdays: [])
                }
            default: .timer(alarm.countdownDuration?.preAlert ?? 0, endsAt: known?.endsAt)
            }
            let state: DeviceAlarm.State = switch alarm.state {
            case .countdown: .countdown
            case .paused: .paused
            case .alerting: .alerting
            default: .scheduled
            }
            return DeviceAlarm(id: alarm.id, owner: known?.owner, label: known?.label, schedule: schedule, state: state)
        }
    }

    func set(_ alarm: DeviceAlarm) async throws {
        let id = alarm.id.uuidString
        beingSet.insert(id)
        defer { beingSet.remove(id) }
        var details = details
        if let running = try? AlarmManager.shared.alarms {
            let kept = beingSet.union(running.map(\.id.uuidString))
            details = details.filter { kept.contains($0.key) }
        }
        details[id] = Details(owner: alarm.owner, label: alarm.label, endsAt: alarm.isTimer ? alarm.firesAt() : nil)
        UserDefaults.standard.set(try JSONEncoder().encode(details), forKey: Self.detailsKey)
        _ = try await AlarmManager.shared.schedule(id: alarm.id, configuration: configuration(alarm))
    }

    func cancel(_ id: UUID) throws { try AlarmManager.shared.cancel(id: id) }

    private var details: [String: Details] {
        UserDefaults.standard.data(forKey: Self.detailsKey).flatMap { try? JSONDecoder().decode([String: Details].self, from: $0) } ?? [:]
    }

    private func configuration(_ alarm: DeviceAlarm) -> AlarmManager.AlarmConfiguration<DeviceAlarmMetadata> {
        let title = alarm.label ?? (alarm.isTimer ? String(localized: "Timer") : String(localized: "Alarm"))
        let shown = LocalizedStringResource(stringLiteral: title)
        let snooze = alarm.isTimer ? nil : AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz")
        let alert = if #available(iOS 26.1, *) {
            AlarmPresentation.Alert(title: shown, secondaryButton: snooze, secondaryButtonBehavior: snooze == nil ? nil : .countdown)
        } else {
            AlarmPresentation.Alert(title: shown, stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"),
                                    secondaryButton: snooze, secondaryButtonBehavior: snooze == nil ? nil : .countdown)
        }
        let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert, countdown: .init(title: shown)),
                                         metadata: DeviceAlarmMetadata(title: title, isTimer: alarm.isTimer), tintColor: .orange)
        let schedule: Alarm.Schedule
        switch alarm.schedule {
        case .timer(let duration, _): return .timer(duration: duration, attributes: attributes)
        case .once(let date): schedule = .fixed(date)
        case .clock(let hour, let minute, let weekdays):
            schedule = .relative(.init(time: .init(hour: hour, minute: minute), repeats: weekdays.isEmpty ? .never : .weekly(weekdays)))
        }
        return .init(countdownDuration: .init(preAlert: nil, postAlert: Self.snooze), schedule: schedule, attributes: attributes)
    }
}

struct DeviceAlarmAnswers: Sendable {
    private static let longestLabel = 100

    let alarms: any DeviceAlarms
    let owner: DeviceAlarm.Owner
    var calendar = Calendar.current
    var now = Date()

    func list() async -> DeviceAccessAnswer {
        do {
            let set = try await alarms.alarms().filter { $0.owner == owner }
            return .succeeded(["time_zone": .string(calendar.timeZone.identifier), "alarms": .array(set.map(json))])
        } catch {
            return .failed("iOS could not list the alarms: \(error.localizedDescription)")
        }
    }

    func create(_ arguments: BotJSON) -> PreparedWrite {
        if let text = arguments["at"].text {
            guard let date = DeviceTime.instant(text) else { return .refused(.failed("at must be an ISO 8601 date and time with a timezone.")) }
            guard date > now else { return .refused(.failed("at is in the past.")) }
            return add(.once(date), arguments)
        }
        let time = arguments["time"].text?.split(separator: ":").compactMap { Int($0) } ?? []
        guard time.count == 2, 0..<24 ~= time[0], 0..<60 ~= time[1] else { return .refused(.failed("time must be HH:MM on a 24-hour clock.")) }
        let named = arguments["weekdays"].list ?? []
        let weekdays = Locale.Weekday.named.filter { day in named.contains(.string(day.key)) }.map(\.value)
        guard weekdays.count == Set(named).count else { return .refused(.failed("weekdays are English day names, such as monday.")) }
        return add(.clock(hour: time[0], minute: time[1], weekdays: weekdays), arguments)
    }

    func start(_ arguments: BotJSON) -> PreparedWrite {
        guard let seconds = arguments["duration_seconds"].number, 1...86_400 ~= seconds else {
            return .refused(.failed("duration_seconds must be between 1 and 86400."))
        }
        return add(.timer(seconds, endsAt: nil), arguments)
    }

    func cancel(_ arguments: BotJSON) async -> PreparedWrite {
        let known: [DeviceAlarm]
        do { known = try await alarms.alarms() } catch {
            return .refused(.failed("iOS could not list the alarms: \(error.localizedDescription)"))
        }
        guard let id = arguments["id"].text.flatMap(UUID.init), known.contains(where: { $0.id == id && $0.owner == owner }) else {
            return .refused(.failed("There is no such alarm or timer. It may have already rung."))
        }
        return .ready {
            do {
                try await alarms.cancel(id)
                return .succeeded(["id": .string(id.uuidString), "cancelled": .bool(true)])
            } catch {
                return .failed("iOS could not cancel it: \(error.localizedDescription)")
            }
        }
    }

    private func add(_ schedule: DeviceAlarm.Schedule, _ arguments: BotJSON) -> PreparedWrite {
        let label = arguments["label"].text?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longestLabel)
        var alarm = DeviceAlarm(id: UUID(), owner: owner, label: label.flatMap { $0.isEmpty ? nil : String($0) }, schedule: schedule)
        if case .timer(let duration, _) = schedule {
            alarm.schedule = .timer(duration, endsAt: now.addingTimeInterval(duration))
            alarm.state = .countdown
        }
        return .ready { [alarm] in
            do {
                try await alarms.set(alarm)
                return .succeeded(["time_zone": .string(calendar.timeZone.identifier), "alarm": json(alarm)])
            } catch {
                return .failed("iOS could not set it: \(error.localizedDescription)")
            }
        }
    }

    private func json(_ alarm: DeviceAlarm) -> BotJSON {
        var fields: [String: BotJSON] = [
            "id": .string(alarm.id.uuidString), "kind": .string(alarm.isTimer ? "timer" : "alarm"), "state": .string(alarm.state.rawValue)
        ]
        fields["label"] = alarm.label.map(BotJSON.string)
        let isSnoozed = !alarm.isTimer && alarm.state == .countdown
        fields["fires_at"] = isSnoozed ? nil : alarm.firesAt(after: now, calendar: calendar).map { .string(DeviceTime.string($0, in: calendar.timeZone)) }
        switch alarm.schedule {
        case .once(let date): fields["at"] = .string(DeviceTime.string(date, in: calendar.timeZone))
        case .timer(let duration, _): fields["duration_seconds"] = .number(duration)
        case .clock(let hour, let minute, let weekdays):
            fields["time"] = .string(String(format: "%02d:%02d", hour, minute))
            if !weekdays.isEmpty { fields["weekdays"] = .array(weekdays.compactMap(\.name).map(BotJSON.string)) }
        }
        return .object(fields)
    }
}
