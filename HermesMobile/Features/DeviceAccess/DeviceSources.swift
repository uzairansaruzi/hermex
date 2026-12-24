import Foundation

enum DevicePermission: Equatable, Sendable {
    case notAsked, granted, refused
}

protocol DeviceSource: Sendable {
    var permission: DevicePermission { get }
    func requestPermission() async -> Bool
}

struct DeviceSources: Sendable {
    var calendar: any DeviceCalendar = EventKitCalendar()
    var reminders: any DeviceReminders = EventKitReminders()
    var contacts: any DeviceContacts = ContactsStore()
    var location: any DeviceLocation = CoreLocationSource()
    var alarms = Self.systemAlarms
    var health: any DeviceHealth = HealthKitStore()

    subscript(area: DeviceAccessArea) -> any DeviceSource {
        switch area {
        case .calendar: calendar
        case .reminders: reminders
        case .contacts: contacts
        case .location: location
        case .alarms: alarms
        case .health: health
        }
    }

    private static var systemAlarms: any DeviceAlarms {
        if #available(iOS 26.0, *) { AlarmKitAlarms() } else { UnsupportedAlarms() }
    }
}

enum PreparedWrite: Sendable {
    case ready(@Sendable () async -> DeviceAccessAnswer)
    case refused(DeviceAccessAnswer)
}

enum DeviceTime {
    static func string(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    static func day(_ date: Date, in timeZone: TimeZone) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }

    static func day(_ text: String) -> DateComponents? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard text.count == 10, parts.count == 3 else { return nil }
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: parts[0], month: parts[1], day: parts[2])
        return day.isValidDate ? DateComponents(year: parts[0], month: parts[1], day: parts[2]) : nil
    }

    static func instant(_ text: String) -> Date? {
        guard day(String(text.prefix(10))) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        if let date = formatter.date(from: text) { return date }
        let minutes = DateFormatter()
        minutes.locale = Locale(identifier: "en_US_POSIX")
        minutes.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return minutes.date(from: text)
    }
}

extension BotJSON {
    var escapedLength: Int {
        let text = (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return text.utf16.reduce(0) { $0 + ($1 < 128 ? 1 : 6) }
    }
}
