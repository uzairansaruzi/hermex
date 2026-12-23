import EventKit
import Foundation
import SwiftUI

struct DeviceCalendarInfo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let account: String
    let isWritable: Bool
    let isDefault: Bool
    var color = Color.accentColor
}

struct DeviceCalendarEvent: Equatable, Sendable {
    var id: String?
    let title: String
    let start: Date
    let end: Date
    var isAllDay = false
    var location: String?
    var notes: String?
    let calendarID: String
}

enum DeviceCalendarPermission: Equatable, Sendable {
    case notAsked, granted, refused
}

protocol DeviceCalendar: Sendable {
    var permission: DeviceCalendarPermission { get }
    func requestPermission() async -> Bool
    func calendars() async -> [DeviceCalendarInfo]
    func events(from start: Date, to end: Date, in calendarIDs: Set<String>) async -> [DeviceCalendarEvent]
    func add(_ event: DeviceCalendarEvent) async throws -> String?
}

actor EventKitCalendar: DeviceCalendar {
    private lazy var store = EKEventStore()

    nonisolated var permission: DeviceCalendarPermission {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined, .writeOnly: .notAsked
        default: .refused
        }
    }

    func requestPermission() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func calendars() -> [DeviceCalendarInfo] {
        guard permission == .granted else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map {
            DeviceCalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "",
                               isWritable: $0.allowsContentModifications, isDefault: $0.calendarIdentifier == defaultID,
                               color: Color(cgColor: $0.cgColor))
        }
    }

    func events(from start: Date, to end: Date, in calendarIDs: Set<String>) -> [DeviceCalendarEvent] {
        let calendars = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars)).map {
            DeviceCalendarEvent(id: $0.eventIdentifier, title: $0.title ?? "", start: $0.startDate, end: $0.endDate,
                                isAllDay: $0.isAllDay, location: $0.location, calendarID: $0.calendar.calendarIdentifier)
        }
    }

    func add(_ event: DeviceCalendarEvent) throws -> String? {
        guard let calendar = store.calendar(withIdentifier: event.calendarID) else { throw EKError(.noCalendar) }
        let new = EKEvent(eventStore: store)
        new.calendar = calendar
        new.title = event.title
        new.startDate = event.start
        new.endDate = event.end
        new.notes = event.notes
        try store.save(new, span: .thisEvent, commit: true)
        return new.eventIdentifier
    }
}

struct DeviceCalendarAnswers {
    static let mostEvents = 50
    static let longestRange: TimeInterval = 31 * 86_400 + 3_600

    let calendar: any DeviceCalendar
    let share: DeviceAccessShare
    var timeZone = TimeZone.current

    func events(_ arguments: BotJSON) async -> DeviceAccessAnswer {
        guard let (start, end) = Self.range(arguments) else { return Self.badRange }
        guard end.timeIntervalSince(start) <= Self.longestRange else { return .failed("The range is longer than 31 days.") }
        let shared = await sharedCalendars()
        guard !shared.isEmpty else { return .unavailable("The shared calendars are no longer on this iPhone.") }
        let asked = arguments["calendar_ids"].list.map { Set($0.compactMap(\.text)) }
        let ids = Set(shared.keys).intersection(asked ?? Set(shared.keys))
        guard !ids.isEmpty else { return .unavailable("Those calendars are not shared with this agent.") }
        let found = await calendar.events(from: start, to: end, in: ids).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        return .succeeded([
            "time_zone": .string(timeZone.identifier),
            "events": .array(found.prefix(Self.mostEvents).map { json($0, in: shared[$0.calendarID]) }),
            "truncated": .bool(found.count > Self.mostEvents)
        ])
    }

    enum Draft {
        case event(DeviceCalendarEvent, DeviceCalendarInfo)
        case refused(DeviceAccessAnswer)
    }

    func draft(_ arguments: BotJSON) async -> Draft {
        guard let title = arguments["title"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return .refused(.failed("An event needs a title."))
        }
        guard let (start, end) = Self.range(arguments) else { return .refused(Self.badRange) }
        let shared = await sharedCalendars()
        let writable = shared.values.filter(\.isWritable)
        let target: DeviceCalendarInfo?
        if let id = arguments["calendar_id"].text {
            target = writable.first { $0.id == id }
        } else {
            target = writable.first(where: \.isDefault) ?? (writable.count == 1 ? writable.first : nil)
        }
        guard let target else {
            return .refused(writable.isEmpty ? .unavailable("No shared calendar accepts new events.")
                            : .failed("Choose the calendar_id of a shared writable calendar."))
        }
        return .event(DeviceCalendarEvent(title: title, start: start, end: end, notes: arguments["notes"].text,
                                          calendarID: target.id), target)
    }

    func add(_ event: DeviceCalendarEvent, to target: DeviceCalendarInfo) async -> DeviceAccessAnswer {
        do {
            var saved = event
            saved.id = try await calendar.add(event)
            return .succeeded(["time_zone": .string(timeZone.identifier), "event": json(saved, in: target)])
        } catch {
            return .failed("iOS could not save the event: \(error.localizedDescription)")
        }
    }

    private func sharedCalendars() async -> [String: DeviceCalendarInfo] {
        let shared = await calendar.calendars().filter { share.calendarIDs.contains($0.id) }
        return Dictionary(shared.map { ($0.id, $0) }) { first, _ in first }
    }

    private func json(_ event: DeviceCalendarEvent, in calendar: DeviceCalendarInfo?) -> BotJSON {
        var fields: [String: BotJSON] = [
            "title": .string(String(event.title.prefix(300))), "all_day": .bool(event.isAllDay),
            "calendar": .string(calendar?.title ?? ""), "calendar_id": .string(event.calendarID)
        ]
        fields["id"] = event.id.map(BotJSON.string)
        if let location = event.location, !location.isEmpty { fields["location"] = .string(String(location.prefix(300))) }
        if event.isAllDay {
            let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
            fields["first_day"] = .string(event.start.formatted(day))
            fields["last_day"] = .string(max(event.start, event.end.addingTimeInterval(-1)).formatted(day))
        } else {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = timeZone
            fields["start"] = .string(formatter.string(from: event.start))
            fields["end"] = .string(formatter.string(from: event.end))
        }
        return .object(fields)
    }

    private static let badRange = DeviceAccessAnswer.failed("start and end must be ISO 8601 dates and times with a timezone, and end must be after start.")

    private static func range(_ arguments: BotJSON) -> (Date, Date)? {
        guard let start = arguments["start"].text.flatMap(instant), let end = arguments["end"].text.flatMap(instant),
              end > start else { return nil }
        return (start, end)
    }

    private static func instant(_ text: String) -> Date? {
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
