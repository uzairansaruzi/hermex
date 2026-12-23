import Foundation

enum DeviceAccessArea: String, CaseIterable, Identifiable, Sendable {
    case calendar, reminders, contacts, location, alarms

    var id: Self { self }

    static var offered: [Self] {
        if #available(iOS 26.0, *) { allCases } else { allCases.filter { $0 != .alarms } }
    }
}

enum DeviceContactField: String, Codable, CaseIterable, Sendable {
    case phone, email, birthday, address
}

struct DeviceAccessShare: Codable, Equatable, Sendable {
    var readsCalendars = false
    var addsEvents = false
    var calendarIDs: Set<String> = []
    var readsReminders = false
    var editsReminders = false
    var contactFields: Set<DeviceContactField> = []
    var readsLocation = false
    var managesAlarms = false

    var sharesCalendar: Bool { (readsCalendars || addsEvents) && !calendarIDs.isEmpty }
    var sharesAnything: Bool { !grants.isEmpty }

    func shares(_ area: DeviceAccessArea) -> Bool { grants.contains { $0.hasPrefix(area.rawValue + ".") } }

    func narrowed(to other: DeviceAccessShare) -> DeviceAccessShare {
        DeviceAccessShare(readsCalendars: readsCalendars && other.readsCalendars, addsEvents: addsEvents && other.addsEvents,
                          calendarIDs: calendarIDs.intersection(other.calendarIDs),
                          readsReminders: readsReminders && other.readsReminders, editsReminders: editsReminders && other.editsReminders,
                          contactFields: contactFields.intersection(other.contactFields),
                          readsLocation: readsLocation && other.readsLocation, managesAlarms: managesAlarms && other.managesAlarms)
    }

    var grants: [String] {
        let shared: [(Bool, String)] = [
            (sharesCalendar && readsCalendars, "calendar.read"), (sharesCalendar && addsEvents, "calendar.write"),
            (readsReminders, "reminders.read"), (editsReminders, "reminders.write"),
            (!contactFields.isEmpty, "contacts.read"), (readsLocation, "location.read"),
            (managesAlarms, "alarms.manage")
        ]
        return shared.filter(\.0).map(\.1)
    }
}

extension DeviceAccessShare {
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        readsCalendars = try saved.decodeIfPresent(Bool.self, forKey: .readsCalendars) ?? false
        addsEvents = try saved.decodeIfPresent(Bool.self, forKey: .addsEvents) ?? false
        calendarIDs = try saved.decodeIfPresent(Set<String>.self, forKey: .calendarIDs) ?? []
        readsReminders = try saved.decodeIfPresent(Bool.self, forKey: .readsReminders) ?? false
        editsReminders = try saved.decodeIfPresent(Bool.self, forKey: .editsReminders) ?? false
        contactFields = try saved.decodeIfPresent(Set<DeviceContactField>.self, forKey: .contactFields) ?? []
        readsLocation = try saved.decodeIfPresent(Bool.self, forKey: .readsLocation) ?? false
        managesAlarms = try saved.decodeIfPresent(Bool.self, forKey: .managesAlarms) ?? false
    }
}

enum DeviceAccessToggle: Hashable, Sendable {
    case readCalendars, addEvents, readReminders, editReminders, contact(DeviceContactField), location, alarms

    var area: DeviceAccessArea {
        switch self {
        case .readCalendars, .addEvents: .calendar
        case .readReminders, .editReminders: .reminders
        case .contact: .contacts
        case .location: .location
        case .alarms: .alarms
        }
    }

    func needsConsent(from share: DeviceAccessShare) -> Bool {
        self != .alarms && (self == .readCalendars || self == .readReminders || !share.shares(area))
    }

    func isOn(in share: DeviceAccessShare) -> Bool {
        switch self {
        case .readCalendars: share.sharesCalendar && share.readsCalendars
        case .addEvents: share.sharesCalendar && share.addsEvents
        case .readReminders: share.readsReminders
        case .editReminders: share.editsReminders
        case .contact(let field): share.contactFields.contains(field)
        case .location: share.readsLocation
        case .alarms: share.managesAlarms
        }
    }

    func set(_ isOn: Bool, in share: inout DeviceAccessShare) {
        switch self {
        case .readCalendars: share.readsCalendars = isOn
        case .addEvents: share.addsEvents = isOn
        case .readReminders: share.readsReminders = isOn
        case .editReminders: share.editsReminders = isOn
        case .contact(let field): if isOn { share.contactFields.insert(field) } else { share.contactFields.remove(field) }
        case .location: share.readsLocation = isOn
        case .alarms: share.managesAlarms = isOn
        }
    }
}

extension DeviceAccessArea {
    var toggles: [DeviceAccessToggle] {
        switch self {
        case .calendar: [.readCalendars, .addEvents]
        case .reminders: [.readReminders, .editReminders]
        case .contacts: DeviceContactField.allCases.map(DeviceAccessToggle.contact)
        case .location: [.location]
        case .alarms: [.alarms]
        }
    }
}
