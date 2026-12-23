import EventKit
import Foundation
import os

struct DeviceReminderList: Equatable, Sendable {
    let id: String
    let title: String
    var isWritable = true
    var isDefault = false
}

enum DeviceReminderDue: Equatable, Sendable {
    case at(Date)
    case on(DateComponents)
}

enum DeviceReminderPriority: String, Sendable {
    case none, low, medium, high

    init(_ value: Int) {
        self = switch value {
        case 1...4: .high
        case 5: .medium
        case 6...9: .low
        default: .none
        }
    }

    var value: Int {
        switch self {
        case .none: 0
        case .high: 1
        case .medium: 5
        case .low: 9
        }
    }
}

struct DeviceReminder: Equatable, Sendable {
    let id: String
    var title: String
    var listID: String
    var notes: String?
    var due: DeviceReminderDue?
    var priority = DeviceReminderPriority.none
    var isCompleted = false
    var completedAt: Date?
}

struct DeviceReminderChange: Equatable, Sendable {
    enum Due: Equatable, Sendable {
        case set(DeviceReminderDue)
        case clear
    }

    var title: String?
    var notes: String?
    var due: Due?
    var listID: String?
    var priority: DeviceReminderPriority?
    var isCompleted: Bool?
}

enum DeviceReminderFilter: Equatable, Sendable {
    case incomplete, all
    case completed(from: Date, to: Date?)
}

protocol DeviceReminders: DeviceSource {
    func lists() async -> [DeviceReminderList]
    func reminders(_ filter: DeviceReminderFilter, in listIDs: Set<String>) async -> [DeviceReminder]
    func add(_ new: DeviceReminderChange) async throws -> String
    func change(_ id: String, _ change: DeviceReminderChange) async throws -> Bool
}

actor EventKitReminders: DeviceReminders {
    private lazy var store = EKEventStore()
    private nonisolated let wasJustGranted = OSAllocatedUnfairLock(initialState: false)

    nonisolated var permission: DevicePermission {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: wasJustGranted.withLock { $0 } ? .granted : .notAsked
        default: .refused
        }
    }

    func requestPermission() async -> Bool {
        let isGranted = (try? await store.requestFullAccessToReminders()) ?? false
        wasJustGranted.withLock { $0 = isGranted }
        return isGranted
    }

    func lists() -> [DeviceReminderList] {
        let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder).map {
            DeviceReminderList(id: $0.calendarIdentifier, title: $0.title, isWritable: $0.allowsContentModifications,
                               isDefault: $0.calendarIdentifier == defaultID)
        }
    }

    func reminders(_ filter: DeviceReminderFilter, in listIDs: Set<String>) async -> [DeviceReminder] {
        let lists = store.calendars(for: .reminder).filter { listIDs.contains($0.calendarIdentifier) }
        guard !lists.isEmpty else { return [] }
        let predicate = switch filter {
        case .incomplete: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        case .completed(let start, let end): store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: lists)
        case .all: store.predicateForReminders(in: lists)
        }
        return await withCheckedContinuation { found in
            store.fetchReminders(matching: predicate) { found.resume(returning: ($0 ?? []).map(DeviceReminder.init)) }
        }
    }

    func add(_ new: DeviceReminderChange) throws -> String {
        let reminder = EKReminder(eventStore: store)
        try save(new, to: reminder)
        return reminder.calendarItemIdentifier
    }

    func change(_ id: String, _ change: DeviceReminderChange) throws -> Bool {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, reminder.refresh() else { return false }
        do { try save(change, to: reminder) } catch {
            reminder.reset()
            throw error
        }
        return true
    }

    private func save(_ change: DeviceReminderChange, to reminder: EKReminder) throws {
        if let listID = change.listID {
            guard let list = store.calendar(withIdentifier: listID) else { throw EKError(.noCalendar) }
            reminder.calendar = list
        }
        if let title = change.title { reminder.title = title }
        if let notes = change.notes { reminder.notes = notes.isEmpty ? nil : notes }
        if let priority = change.priority { reminder.priority = priority.value }
        if let due = change.due { set(due, on: reminder) }
        if let isCompleted = change.isCompleted, isCompleted != reminder.isCompleted { reminder.isCompleted = isCompleted }
        try store.save(reminder, commit: true)
    }

    private func set(_ due: DeviceReminderChange.Due, on reminder: EKReminder) {
        let gregorian = Calendar(identifier: .gregorian)
        if case .at(let old) = DeviceReminder(reminder).due {
            reminder.alarms?.filter { $0.absoluteDate == old }.forEach(reminder.removeAlarm)
        }
        var parts: DateComponents?
        switch due {
        case .clear: break
        case .set(.on(let day)):
            parts = day
            parts?.calendar = gregorian
        case .set(.at(let date)):
            parts = gregorian.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
            reminder.addAlarm(EKAlarm(absoluteDate: date))
        }
        reminder.startDateComponents = parts
        reminder.dueDateComponents = parts
    }
}

private extension DeviceReminder {
    init(_ reminder: EKReminder) {
        var due: DeviceReminderDue?
        if let parts = reminder.dueDateComponents {
            if parts.hour == nil {
                due = .on(DateComponents(year: parts.year, month: parts.month, day: parts.day))
            } else {
                due = (parts.calendar ?? Calendar(identifier: .gregorian)).date(from: parts).map(DeviceReminderDue.at)
            }
        }
        self.init(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", listID: reminder.calendar?.calendarIdentifier ?? "",
                  notes: reminder.notes, due: due, priority: DeviceReminderPriority(reminder.priority),
                  isCompleted: reminder.isCompleted, completedAt: reminder.completionDate)
    }
}

struct DeviceReminderAnswers: Sendable {
    private static let longestNotes = 500
    private static let longestPage = 100_000

    let reminders: any DeviceReminders
    var timeZone = TimeZone.current
    var now = Date()

    func list(_ arguments: BotJSON) async -> DeviceAccessAnswer {
        for name in ["due_start", "due_end", "completed_start", "completed_end"] where arguments[name].text != nil && instant(name, arguments) == nil {
            return .failed("\(name) must be an ISO 8601 date and time with a timezone, such as 2026-12-24T09:00:00Z.")
        }
        let status = arguments["status"].text ?? "incomplete"
        let filter: DeviceReminderFilter = switch status {
        case "completed": .completed(from: instant("completed_start", arguments) ?? now.addingTimeInterval(-365 * 86_400),
                                     to: instant("completed_end", arguments))
        case "all": .all
        default: .incomplete
        }
        let lists = await reminders.lists()
        let asked = arguments["list_ids"].list.map { Set($0.compactMap(\.text)) }
        let ids = Set(lists.map(\.id)).intersection(asked ?? Set(lists.map(\.id)))
        let start = instant("due_start", arguments), end = instant("due_end", arguments)
        let includesUndated = arguments["include_undated"].flag ?? (start == nil && end == nil)
        let query = arguments["query"].text
        var found = await reminders.reminders(filter, in: ids).filter { reminder in
            if let query, ![reminder.title, reminder.notes ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return false }
            guard let due = moment(reminder.due) else { return includesUndated }
            return start.map { due >= $0 } ?? true && end.map { due < $0 } ?? true
        }
        found.sort(by: comesFirst)
        let offset = min(max(arguments["offset"].integer ?? 0, 0), found.count)
        let names = Dictionary(lists.map { ($0.id, $0.title) }) { first, _ in first }
        let listed = BotJSON.array(lists.map {
            .object(["id": .string($0.id), "title": .string($0.title), "writable": .bool($0.isWritable), "default": .bool($0.isDefault)])
        })
        var page: [BotJSON] = [], length = Self.escapedLength(listed)
        for reminder in found.dropFirst(offset).prefix(min(max(arguments["limit"].integer ?? 50, 1), 100)) {
            let next = json(reminder, in: names[reminder.listID])
            length += Self.escapedLength(next)
            guard page.isEmpty || length <= Self.longestPage else { break }
            page.append(next)
        }
        var data: [String: BotJSON] = [
            "time_zone": .string(timeZone.identifier),
            "reminders": .array(page),
            "lists": listed,
            "total": .number(Double(found.count))
        ]
        if offset + page.count < found.count { data["next_offset"] = .number(Double(offset + page.count)) }
        return .succeeded(data)
    }

    func create(_ arguments: BotJSON) async -> PreparedWrite {
        let lists = await reminders.lists()
        switch change(arguments, lists: lists) {
        case .failure(let refusal): return .refused(refusal.answer)
        case .success(var new):
            guard new.title != nil else { return .refused(.failed("A reminder needs a title.")) }
            guard let list = lists.first(where: { $0.id == new.listID }) ?? lists.first(where: { $0.isDefault && $0.isWritable }) else {
                return .refused(.failed("This iPhone has no default Reminders list. Name a writable list."))
            }
            new.listID = list.id
            return .ready { [new] in
                await answer { try await reminders.add(new) }
            }
        }
    }

    func update(_ arguments: BotJSON) async -> PreparedWrite {
        guard let id = arguments["id"].text, !id.isEmpty else { return .refused(.failed("Name the id of a reminder.")) }
        let lists = await reminders.lists()
        switch change(arguments, lists: lists) {
        case .failure(let refusal): return .refused(refusal.answer)
        case .success(let change):
            guard change != DeviceReminderChange() else { return .refused(.failed("Name at least one field to change.")) }
            return .ready {
                await answer { try await reminders.change(id, change) ? id : nil }
            }
        }
    }

    func complete(_ arguments: BotJSON) async -> PreparedWrite {
        await update(.object(["id": arguments["id"], "completed": .bool(true)]))
    }

    private struct Refusal: Error { let answer: DeviceAccessAnswer }

    private func change(_ arguments: BotJSON, lists: [DeviceReminderList]) -> Result<DeviceReminderChange, Refusal> {
        func refused(_ reason: String) -> Result<DeviceReminderChange, Refusal> { .failure(Refusal(answer: .failed(reason))) }
        var change = DeviceReminderChange()
        if let title = arguments["title"].text?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !title.isEmpty else { return refused("A reminder needs a title.") }
            change.title = title
        }
        change.notes = arguments["notes"].text
        change.isCompleted = arguments["completed"].flag
        if let text = arguments["priority"].text {
            guard let priority = DeviceReminderPriority(rawValue: text) else { return refused("priority is none, low, medium or high.") }
            change.priority = priority
        }
        if let text = arguments["due"].text {
            guard let date = DeviceTime.instant(text) else { return refused("due must be an ISO 8601 date and time with a timezone.") }
            change.due = .set(.at(date))
        } else if let text = arguments["due_date"].text {
            guard let day = Self.day(text) else { return refused("due_date must be a date as YYYY-MM-DD.") }
            change.due = .set(.on(day))
        } else if arguments["clear_due"].flag == true {
            change.due = .clear
        }
        let id = arguments["list_id"].text, title = arguments["list"].text
        if id != nil || title != nil {
            let named = lists.filter { list in
                if let id { list.id == id } else { list.title.localizedCaseInsensitiveCompare(title ?? "") == .orderedSame }
            }
            guard let list = named.first else { return refused("There is no such Reminders list.") }
            guard named.count == 1 else { return refused("More than one list has that title. Use list_id.") }
            guard list.isWritable else { return refused("That Reminders list is read-only.") }
            change.listID = list.id
        }
        return .success(change)
    }

    private func answer(_ save: () async throws -> String?) async -> DeviceAccessAnswer {
        do {
            guard let id = try await save() else { return .failed("That reminder is no longer on this iPhone.") }
            return .succeeded(["reminder": .object(["id": .string(id)])])
        } catch {
            return .failed("iOS could not save the reminder: \(error.localizedDescription)")
        }
    }

    private func json(_ reminder: DeviceReminder, in list: String?) -> BotJSON {
        var fields: [String: BotJSON] = [
            "id": .string(reminder.id), "title": .string(String(reminder.title.prefix(300))),
            "list": .string(list ?? ""), "list_id": .string(reminder.listID),
            "priority": .string(reminder.priority.rawValue), "completed": .bool(reminder.isCompleted)
        ]
        if let notes = reminder.notes, !notes.isEmpty { fields["notes"] = .string(String(notes.prefix(Self.longestNotes))) }
        fields["completed_at"] = reminder.completedAt.map { .string(DeviceTime.string($0, in: timeZone)) }
        switch reminder.due {
        case .at(let date): fields["due"] = .string(DeviceTime.string(date, in: timeZone))
        case .on(let day):
            fields["due_date"] = .string(String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))
            fields["all_day"] = .bool(true)
        case nil: break
        }
        return .object(fields)
    }

    private static func escapedLength(_ json: BotJSON) -> Int {
        let text = (try? JSONEncoder().encode(json)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return text.utf16.reduce(0) { $0 + ($1 < 128 ? 1 : 6) }
    }

    private func moment(_ due: DeviceReminderDue?) -> Date? {
        switch due {
        case .at(let date): return date
        case .on(var day):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            (day.hour, day.minute) = (23, 59)
            return calendar.date(from: day)
        case nil: return nil
        }
    }

    private func comesFirst(_ left: DeviceReminder, _ right: DeviceReminder) -> Bool {
        if left.isCompleted != right.isCompleted { return right.isCompleted }
        if left.isCompleted { return (left.completedAt ?? .distantPast, left.id) > (right.completedAt ?? .distantPast, right.id) }
        return (moment(left.due) ?? .distantFuture, left.id) < (moment(right.due) ?? .distantFuture, right.id)
    }

    private func instant(_ name: String, _ arguments: BotJSON) -> Date? { arguments[name].text.flatMap(DeviceTime.instant) }

    private static func day(_ text: String) -> DateComponents? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard text.count == 10, parts.count == 3 else { return nil }
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: parts[0], month: parts[1], day: parts[2])
        return day.isValidDate ? DateComponents(year: parts[0], month: parts[1], day: parts[2]) : nil
    }
}
