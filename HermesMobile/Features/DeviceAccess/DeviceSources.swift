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

    subscript(area: DeviceAccessArea) -> any DeviceSource {
        switch area {
        case .calendar: calendar
        case .reminders: reminders
        case .contacts: contacts
        case .location: location
        }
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

    static func instant(_ text: String) -> Date? {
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
