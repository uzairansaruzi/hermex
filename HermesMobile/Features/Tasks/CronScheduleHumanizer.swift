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
              let minute = Int(fields[0]), (0...59).contains(minute),
              let hour = Int(fields[1]), (0...23).contains(hour) else {
            kind = .custom
            custom = expression
            return
        }
        switch fields[4] {
        case "*": kind = .daily
        case "1-5", "1,2,3,4,5": kind = .weekdays
        case "0,6", "6,0", "6,7": kind = .weekends
        default:
            guard let day = Int(fields[4]), (0...7).contains(day) else {
                kind = .custom
                custom = expression
                return
            }
            kind = .weekly
            weekday = day % 7
        }
        time = Date(timeIntervalSinceReferenceDate: TimeInterval((hour * 60 + minute) * 60))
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
        if expression.contains("T"), let date = CronDateValue.isoDate(from: expression) {
            let style = Date.FormatStyle(
                date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone
            )
            return CronScheduleDescription(recurrence: String(localized: "Once"), sentence: style.format(date))
        }

        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { return nil }

        let (minuteField, hourField, dayOfMonthField, monthField, dayOfWeekField) =
            (fields[0], fields[1], fields[2], fields[3], fields[4])

        guard monthField == "*" else { return nil }

        if let recurrence = intervalRecurrence(
            minuteField: minuteField,
            hourField: hourField,
            dayOfMonthField: dayOfMonthField,
            dayOfWeekField: dayOfWeekField,
            locale: locale
        ) {
            return CronScheduleDescription(recurrence: recurrence, sentence: recurrence)
        }

        guard let minute = fixedValue(minuteField, in: 0...59),
              let hour = fixedValue(hourField, in: 0...23),
              let recurrence = calendarRecurrence(
                  dayOfMonthField: dayOfMonthField,
                  dayOfWeekField: dayOfWeekField,
                  locale: locale
              )
        else { return nil }

        let time = timeText(hour: hour, minute: minute, locale: locale, calendar: calendar)
        return CronScheduleDescription(
            recurrence: recurrence,
            sentence: String(localized: "\(recurrence) at \(time)")
        )
    }

    private static func intervalRecurrence(
        minuteField: String,
        hourField: String,
        dayOfMonthField: String,
        dayOfWeekField: String,
        locale: Locale
    ) -> String? {
        guard dayOfMonthField == "*", dayOfWeekField == "*" else { return nil }

        if hourField == "*" {
            if minuteField == "*" { return String(localized: "Every minute") }
            guard let step = stepValue(minuteField, in: 1...59) else { return nil }
            guard step > 1 else { return String(localized: "Every minute") }
            return String(localized: "Every \(durationText(minutes: step, locale: locale))")
        }

        guard minuteField == "0", let step = stepValue(hourField, in: 1...23) else { return nil }
        guard step > 1 else { return nil }
        return String(localized: "Every \(durationText(hours: step, locale: locale))")
    }

    private static func calendarRecurrence(
        dayOfMonthField: String,
        dayOfWeekField: String,
        locale: Locale
    ) -> String? {
        if dayOfMonthField == "*" {
            if dayOfWeekField == "*" { return String(localized: "Daily") }

            guard let days = dayOfWeekSet(dayOfWeekField) else { return nil }
            if days == [1, 2, 3, 4, 5] { return String(localized: "Weekdays") }
            if days == [0, 6] { return String(localized: "Weekends") }
            guard days.count == 1, let day = days.first else { return nil }
            return String(localized: "Weekly on \(weekdayName(day, locale: locale))")
        }

        guard dayOfWeekField == "*",
              let day = fixedValue(dayOfMonthField, in: 1...31),
              let ordinal = ordinalText(day, locale: locale)
        else { return nil }

        return String(localized: "Monthly on the \(ordinal)")
    }

    private static func fixedValue(_ field: String, in range: ClosedRange<Int>) -> Int? {
        guard let value = Int(field), range.contains(value) else { return nil }
        return value
    }

    private static func stepValue(_ field: String, in range: ClosedRange<Int>) -> Int? {
        guard field.hasPrefix("*/") else { return nil }
        guard let step = Int(field.dropFirst(2)), range.contains(step) else { return nil }
        return step
    }

    private static func dayOfWeekSet(_ field: String) -> Set<Int>? {
        func normalized(_ token: String) -> Int? {
            guard let value = Int(token), (0...7).contains(value) else { return nil }
            return value % 7
        }

        if field.contains("-") {
            let bounds = field.split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2,
                  let lower = Int(bounds[0]), let upper = Int(bounds[1]),
                  (0...7).contains(lower), (0...7).contains(upper),
                  lower < upper
            else { return nil }
            return Set((lower...upper).map { $0 % 7 })
        }

        let tokens = field.split(separator: ",", omittingEmptySubsequences: false)
        guard !tokens.isEmpty else { return nil }

        var days: Set<Int> = []
        for token in tokens {
            guard let day = normalized(String(token)) else { return nil }
            days.insert(day)
        }
        return days
    }

    private static func timeText(hour: Int, minute: Int, locale: Locale, calendar: Calendar) -> String {
        var components = DateComponents()
        components.year = 2001
        components.month = 1
        components.day = 1
        components.hour = hour
        components.minute = minute

        guard let date = calendar.date(from: components) else {
            return String(format: "%02d:%02d", hour, minute)
        }

        let style = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
        return style.format(date)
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

    private static func durationText(minutes: Int, locale: Locale) -> String {
        Duration.seconds(minutes * 60)
            .formatted(.units(allowed: [.minutes], width: .wide).locale(locale))
    }

    private static func durationText(hours: Int, locale: Locale) -> String {
        Duration.seconds(hours * 3600)
            .formatted(.units(allowed: [.hours], width: .wide).locale(locale))
    }

    private static func weekdayName(_ day: Int, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let symbols = formatter.standaloneWeekdaySymbols ?? []
        guard symbols.indices.contains(day) else { return "\(day)" }
        return symbols[day]
    }

    private static func ordinalText(_ value: Int, locale: Locale) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: value))
    }
}
