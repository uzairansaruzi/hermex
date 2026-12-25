import Foundation

struct CronScheduleDescription: Equatable {
    let recurrence: String
    let sentence: String
}

struct TaskScheduleSelection: Equatable {
    enum Kind: CaseIterable {
        case once, daily, weekdays, weekends, weekly, custom

        var label: String {
            switch self {
            case .once: String(localized: "Once")
            case .daily: String(localized: "Daily")
            case .weekdays: String(localized: "Weekdays")
            case .weekends: String(localized: "Weekends")
            case .weekly: String(localized: "Weekly")
            case .custom: String(localized: "Custom")
            }
        }
    }

    var kind: Kind?
    var runAt: Date
    var time = Date(timeIntervalSinceReferenceDate: 9 * 3600)
    var weekday = 1
    var custom = ""

    static func runsOnce(_ expression: String) -> Bool {
        let text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("in ") { return true }
        guard text.split(whereSeparator: \.isWhitespace).count < 5 else { return false }
        return CronDateValue.isoDate(from: text) != nil
            || text.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil
    }

    init(_ expression: String, now: Date = .now) {
        runAt = Date(timeIntervalSinceReferenceDate: floor(now.timeIntervalSinceReferenceDate / 60) * 60 + 3600)
        guard !expression.isEmpty else { return }
        if expression.contains("T"), let date = CronDateValue.isoDate(from: expression) {
            kind = .once
            runAt = date
            return
        }
        let fields = expression.split(whereSeparator: \.isWhitespace)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*",
              let clock = Self.clock(minute: fields[0], hour: fields[1]) else {
            kind = .custom
            custom = expression
            return
        }
        switch fields[4] {
        case "*": kind = .daily
        case "1-5", "1,2,3,4,5": kind = .weekdays
        case "0,6", "6,0", "6,7", "7,6", "6-7": kind = .weekends
        default:
            guard let day = Int(fields[4]), (0...7).contains(day) else {
                kind = .custom
                custom = expression
                return
            }
            kind = .weekly
            weekday = day % 7
        }
        time = clock
    }

    static func clock(minute: Substring, hour: Substring) -> Date? {
        guard let minute = Int(minute), (0...59).contains(minute),
              let hour = Int(hour), (0...23).contains(hour) else { return nil }
        return Date(timeIntervalSinceReferenceDate: TimeInterval((hour * 60 + minute) * 60))
    }

    func expression(preserving original: String) -> String {
        let edited = expression
        guard kind != .custom, !original.isEmpty else { return edited }
        let initial = Self(original)
        return initial.kind == kind && initial.expression == edited ? original : edited
    }

    var expression: String {
        let days: String
        switch kind {
        case .none: return ""
        case .once: return runAt.ISO8601Format()
        case .custom: return custom
        case .daily: days = "*"
        case .weekdays: days = "1-5"
        case .weekends: days = "0,6"
        case .weekly: days = String(weekday)
        }
        var clock = Calendar(identifier: .gregorian)
        clock.timeZone = .gmt
        return "\(clock.component(.minute, from: time)) \(clock.component(.hour, from: time)) * * \(days)"
    }
}

enum CronScheduleHumanizer {
    static func describe(
        _ expression: String?,
        locale: Locale = .current,
        calendar: Calendar = .current
    ) -> CronScheduleDescription? {
        guard let expression else { return nil }
        let selection = TaskScheduleSelection(expression)
        guard let kind = selection.kind else { return nil }
        switch kind {
        case .once:
            let style = Date.FormatStyle(
                date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone
            )
            return CronScheduleDescription(recurrence: kind.label, sentence: style.format(selection.runAt))
        case .daily, .weekdays, .weekends:
            return description(kind.label, at: selection.time, locale: locale, calendar: calendar)
        case .weekly:
            var names = calendar
            names.locale = locale
            let day = names.standaloneWeekdaySymbols[selection.weekday]
            return description(String(localized: "Weekly on \(day)"), at: selection.time, locale: locale, calendar: calendar)
        case .custom:
            let fields = expression.split(whereSeparator: \.isWhitespace)
            guard fields.count == 5, fields[3] == "*", fields[4] == "*" else { return nil }
            if fields[2] == "*" { return interval(minute: fields[0], hour: fields[1], locale: locale) }
            guard let day = Int(fields[2]), (1...31).contains(day), let ordinal = ordinalText(day, locale: locale),
                  let time = TaskScheduleSelection.clock(minute: fields[0], hour: fields[1]) else { return nil }
            return description(String(localized: "Monthly on the \(ordinal)"), at: time, locale: locale, calendar: calendar)
        }
    }

    private static func description(
        _ recurrence: String, at time: Date, locale: Locale, calendar: Calendar
    ) -> CronScheduleDescription {
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: .gmt)
        return CronScheduleDescription(
            recurrence: recurrence,
            sentence: String(localized: "\(recurrence) at \(clock.format(time))")
        )
    }

    private static func interval(minute: Substring, hour: Substring, locale: Locale) -> CronScheduleDescription? {
        let duration: String
        if hour == "*" {
            guard let step = minute == "*" ? 1 : stepValue(minute, in: 1...59) else { return nil }
            guard step > 1 else {
                let text = String(localized: "Every minute")
                return CronScheduleDescription(recurrence: text, sentence: text)
            }
            duration = durationText(.seconds(step * 60), in: .minutes, locale: locale)
        } else {
            guard minute == "0", let step = stepValue(hour, in: 2...23) else { return nil }
            duration = durationText(.seconds(step * 3600), in: .hours, locale: locale)
        }
        let text = String(localized: "Every \(duration)")
        return CronScheduleDescription(recurrence: text, sentence: text)
    }

    private static func stepValue(_ field: Substring, in range: ClosedRange<Int>) -> Int? {
        guard field.hasPrefix("*/"), let step = Int(field.dropFirst(2)), range.contains(step) else { return nil }
        return step
    }

    static func countdown(
        to date: Date,
        from now: Date = .now,
        locale: Locale = .current
    ) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval >= 60 else {
            return interval > 0 ? String(localized: "Due now") : String(localized: "Overdue")
        }

        let allowed: Set<Duration.UnitsFormatStyle.Unit>
        if interval < 3_600 {
            allowed = [.minutes]
        } else if interval < 86_400 {
            allowed = [.hours, .minutes]
        } else {
            allowed = [.days, .hours]
        }

        let duration = Duration.seconds(interval)
            .formatted(.units(allowed: allowed, width: .narrow, maximumUnitCount: 2).locale(locale))
        return String(localized: "in \(duration)", comment: "Countdown to a task's next run, e.g. 'in 12h 21m'")
    }

    private static func durationText(_ duration: Duration, in unit: Duration.UnitsFormatStyle.Unit, locale: Locale) -> String {
        duration.formatted(.units(allowed: [unit], width: .wide).locale(locale))
    }

    private static func ordinalText(_ value: Int, locale: Locale) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: value))
    }
}
