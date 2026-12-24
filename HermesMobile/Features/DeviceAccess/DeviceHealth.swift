import Foundation

struct DeviceHealthRange: Equatable, Sendable {
    enum Interval: String, Sendable {
        case hour, day, week, month

        var longestDays: Double {
            switch self {
            case .hour: 4
            case .day: 92
            case .week, .month: 731
            }
        }

        var component: Calendar.Component {
            switch self {
            case .hour: .hour
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            }
        }

        var step: DateComponents {
            switch self {
            case .hour: DateComponents(hour: 1)
            case .day: DateComponents(day: 1)
            case .week: DateComponents(day: 7)
            case .month: DateComponents(month: 1)
            }
        }
    }

    let start: Date
    let end: Date
    let interval: Interval
    let anchor: Date
    let buckets: [DateInterval]

    init?(start: Date, end: Date, interval: Interval, calendar: Calendar) {
        guard start < end, end.timeIntervalSince(start) <= interval.longestDays * 86_400 + 3_600,
              let first = calendar.dateInterval(of: interval.component, for: start) else { return nil }
        var buckets: [DateInterval] = [], next = first
        while next.start < end {
            buckets.append(DateInterval(start: max(next.start, start), end: min(next.end, end)))
            guard let following = calendar.dateInterval(of: interval.component, for: next.end), following.start > next.start else { return nil }
            next = following
        }
        self.start = start
        self.end = end
        self.interval = interval
        anchor = first.start
        self.buckets = buckets
    }

    func contains(_ date: Date) -> Bool { date >= start && date < end }

    func bucket(of date: Date) -> Int? { buckets.lastIndex { $0.start <= date } ?? buckets.indices.first }
}

struct DeviceHealthFigures: Equatable, Sendable {
    struct Reading: Equatable, Sendable {
        let value: Double
        let date: Date
    }

    var total: Double?
    var average: Double?
    var minimum: Double?
    var maximum: Double?
    var latest: Reading?
    var series: [Double?]
}

struct DeviceSleepSample: Equatable, Sendable {
    enum Stage: Sendable { case inBed, awake, core, deep, rem, unspecified }

    let stage: Stage
    let interval: DateInterval
    let source: String
}

struct DeviceHealthEntry: Equatable, Sendable {
    let metric: DeviceHealthMetric
    let value: Double
}

struct DeviceWorkout: Sendable {
    struct Statistic: Sendable {
        let name: String
        var alsoNeeds: DeviceHealthMetric?
        let values: [String: BotJSON]
    }

    struct Activity: Sendable {
        let type: String
        let interval: DateInterval
        let duration: TimeInterval
        let statistics: [Statistic]
    }

    let activity: Activity
    let source: String
    let details: [String: BotJSON]
    let laps: [DateInterval]
    let parts: [Activity]

    var paused: TimeInterval { max(0, activity.interval.duration - activity.duration) }
}

enum DeviceHealthError: Error { case locked }

protocol DeviceHealth: DeviceSource {
    func needsPermission(toRead: Set<DeviceHealthMetric>, toLog: Set<DeviceHealthMetric>) async -> Bool
    func requestPermission(toRead: Set<DeviceHealthMetric>, toLog: Set<DeviceHealthMetric>) async -> Bool
    func readableSince(_ metric: DeviceHealthMetric) async -> Date?
    func refusesLogging(_ metric: DeviceHealthMetric) async -> Bool
    func figures(for quantity: DeviceHealthQuantity, in range: DeviceHealthRange) async throws -> DeviceHealthFigures?
    func sleep(from start: Date, to end: Date) async throws -> [DeviceSleepSample]
    func mindfulSessions(in range: DeviceHealthRange) async throws -> [DateInterval]
    func workouts(in range: DeviceHealthRange, limit: Int) async throws -> [DeviceWorkout]
    func log(_ entries: [DeviceHealthEntry], at date: Date, food: String?) async throws
}

struct DeviceNight: Equatable, Sendable {
    let interval: DateInterval
    let inBed: TimeInterval
    let asleep: TimeInterval
    let awake: TimeInterval
    let core: TimeInterval
    let deep: TimeInterval
    let rem: TimeInterval

    private static let longestBreak: TimeInterval = 2 * 3_600

    static func nights(of samples: [DeviceSleepSample]) -> [DeviceNight] {
        var nights: [[DeviceSleepSample]] = [], end = Date.distantPast
        for sample in samples.sorted(by: { $0.interval.start < $1.interval.start }) {
            if nights.isEmpty || sample.interval.start.timeIntervalSince(end) > longestBreak { nights.append([]) }
            nights[nights.count - 1].append(sample)
            end = max(end, sample.interval.end)
        }
        return nights.compactMap(DeviceNight.init)
    }

    private init?(_ samples: [DeviceSleepSample]) {
        guard let start = samples.map(\.interval.start).min(), let end = samples.map(\.interval.end).max() else { return nil }
        func duration(_ stages: Set<DeviceSleepSample.Stage>, _ samples: [DeviceSleepSample]) -> TimeInterval {
            samples.filter { stages.contains($0.stage) }.map(\.interval).coveredDuration
        }
        let asleepStages: Set<DeviceSleepSample.Stage> = [.core, .deep, .rem, .unspecified]
        let bySource = Dictionary(grouping: samples, by: \.source).map { source, samples in
            (samples: samples, rank: (duration(asleepStages, samples), duration([.core, .deep, .rem], samples), source))
        }
        let best = bySource.max { $0.rank < $1.rank }?.samples ?? samples
        interval = DateInterval(start: start, end: end)
        inBed = duration(asleepStages.union([.inBed, .awake]), samples)
        asleep = duration(asleepStages, best)
        awake = duration([.awake], best)
        core = duration([.core], best)
        deep = duration([.deep], best)
        rem = duration([.rem], best)
    }
}

struct DeviceHealthAnswers: Sendable {
    private static let mostWorkouts = 60
    private static let mostParts = 20
    private static let mostNights = 92
    private static let longestWorkouts = 50_000

    let health: any DeviceHealth
    let share: DeviceAccessShare
    var calendar = Self.deviceCalendar
    var now = Date()

    private static var deviceCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    func summary(_ arguments: BotJSON) async -> DeviceAccessAnswer {
        guard let start = arguments["start"].text.flatMap(DeviceTime.instant), let end = arguments["end"].text.flatMap(DeviceTime.instant), start < end else {
            return .failed("start and end must be ISO 8601 dates and times with a timezone, and end must be after start.")
        }
        let fallback: DeviceHealthRange.Interval = end.timeIntervalSince(start) <= 92 * 86_400 + 3_600 ? .day : .week
        let interval = arguments["interval"].text.map(DeviceHealthRange.Interval.init) ?? fallback
        guard let interval, let range = DeviceHealthRange(start: start, end: end, interval: interval, calendar: calendar) else {
            return .failed("That range is too long. hour covers up to 4 days, day up to 92 days, week and month up to two years.")
        }
        let asked = arguments["metrics"].list.map { Set($0.compactMap(\.text).compactMap(DeviceHealthMetric.init)) }
        let metrics = share.healthMetrics.intersection(asked ?? share.healthMetrics)
        guard !metrics.isEmpty else { return .unavailable("None of these Health categories are shared with this agent.") }
        do {
            var data = try await sections(metrics, in: range)
            let measured = data["metrics"]?.fields?.values.contains(.null) == true
            if measured || data.values.contains(.null) {
                data["note"] = .string("null means there is no data, or the user does not let Hermex read that category in Health. iOS does not say which.")
            }
            let limits = await limits(metrics, in: range)
            if !limits.isEmpty { data["readable_since"] = .object(limits) }
            data["time_zone"] = .string(calendar.timeZone.identifier)
            data["interval"] = .string(interval.rawValue)
            data["buckets"] = .array(range.buckets.map { .object(["start": time($0.start), "end": time($0.end)]) })
            return .succeeded(data)
        } catch DeviceHealthError.locked {
            return .unavailable("Health data cannot be read while the device is locked. Ask the user to unlock it.")
        } catch {
            return .failed("iOS could not read Health: \(error.localizedDescription)")
        }
    }

    func log(_ arguments: BotJSON) async -> PreparedWrite {
        var date = now
        if arguments["date"] != .null {
            guard let named = arguments["date"].text.flatMap(DeviceTime.instant) else { return .refused(.failed("date must be an ISO 8601 date and time with a timezone.")) }
            date = named
        }
        guard date <= now.addingTimeInterval(60), date >= now.addingTimeInterval(-366 * 86_400) else {
            return .refused(.failed("date must be within the last year and not in the future."))
        }
        var entries: [DeviceHealthEntry] = []
        for row in arguments["entries"].list ?? [] {
            guard let metric = row["metric"].text.flatMap(DeviceHealthMetric.init), share.loggedHealthMetrics.contains(metric) else {
                return .refused(.unavailable("Logging one of these Health categories is not shared with this agent."))
            }
            guard let value = row["value"].number, value > 0, value <= metric.largestEntry else {
                return .refused(.failed("\(metric.rawValue) needs a value above 0\(metric.largestEntry.isFinite ? " and at most \(Int(metric.largestEntry))" : "")."))
            }
            guard await !health.refusesLogging(metric) else {
                return .refused(.unavailable("The user does not let Hermex log \(metric.rawValue) in Health."))
            }
            entries.append(.init(metric: metric, value: value))
        }
        guard !entries.isEmpty else { return .refused(.failed("Name at least one entry to log.")) }
        let food = arguments["food"].text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .ready { [entries, date] in
            do {
                try await health.log(entries, at: date, food: food?.isEmpty == false ? food : nil)
                return .succeeded(["date": time(date), "logged": .array(entries.map {
                    .object(["metric": .string($0.metric.rawValue), "value": .number($0.value), "unit": .string($0.metric.logUnit)])
                })])
            } catch {
                return .failed("iOS could not save to Health: \(error.localizedDescription)")
            }
        }
    }

    private func limits(_ metrics: Set<DeviceHealthMetric>, in range: DeviceHealthRange) async -> [String: BotJSON] {
        var limits: [String: BotJSON] = [:]
        for metric in metrics {
            if let date = await health.readableSince(metric), date > range.start { limits[metric.rawValue] = time(date) }
        }
        return limits
    }

    private func sections(_ metrics: Set<DeviceHealthMetric>, in range: DeviceHealthRange) async throws -> [String: BotJSON] {
        try await withThrowingTaskGroup(of: (DeviceHealthMetric, BotJSON).self) { group in
            for metric in metrics { group.addTask { (metric, try await answer(metric, in: range)) } }
            var data: [String: BotJSON] = [:], measured: [String: BotJSON] = [:]
            for try await (metric, answer) in group {
                switch metric {
                case .sleep, .workouts: data[metric.rawValue] = answer
                case .mindfulMinutes: data["mindfulness"] = answer
                default: measured[metric.rawValue] = answer
                }
            }
            if !measured.isEmpty { data["metrics"] = .object(measured) }
            return data
        }
    }

    private func answer(_ metric: DeviceHealthMetric, in range: DeviceHealthRange) async throws -> BotJSON {
        switch metric {
        case .sleep: return try await sleep(in: range)
        case .mindfulMinutes: return try await mindfulness(in: range)
        case .workouts: return try await workouts(in: range)
        default:
            var parts: [String: BotJSON] = [:]
            for quantity in metric.quantities {
                guard let figures = try await health.figures(for: quantity, in: range) else { return .null }
                guard let name = quantity.name else { return json(figures, quantity) }
                parts[name] = json(figures, quantity)
            }
            return .object(parts)
        }
    }

    private func json(_ figures: DeviceHealthFigures, _ quantity: DeviceHealthQuantity) -> BotJSON {
        var fields: [String: BotJSON] = ["unit": .string(quantity.unitName), "series": .array(figures.series.map(number))]
        if quantity.isSummed {
            fields["total"] = number(figures.total)
        } else {
            fields["average"] = number(figures.average)
            fields["minimum"] = number(figures.minimum)
            fields["maximum"] = number(figures.maximum)
            fields["latest"] = figures.latest.map { .object(["value": number($0.value), "date": time($0.date)]) } ?? .null
        }
        return .object(fields)
    }

    private func sleep(in range: DeviceHealthRange) async throws -> BotJSON {
        let samples = try await health.sleep(from: range.start.addingTimeInterval(-86_400), to: range.end.addingTimeInterval(86_400))
        let nights = DeviceNight.nights(of: samples).filter { range.contains($0.interval.end) }
        guard !nights.isEmpty else { return .null }
        func hours(_ nights: [DeviceNight]) -> [String: BotJSON] {
            func sum(_ part: (DeviceNight) -> TimeInterval) -> BotJSON {
                let total = nights.reduce(0) { $0 + part($1) }
                return total > 0 ? number(total / 3_600) : .null
            }
            return ["asleep_hours": sum(\.asleep), "in_bed_hours": sum(\.inBed), "awake_hours": sum(\.awake),
                    "core_hours": sum(\.core), "deep_hours": sum(\.deep), "rem_hours": sum(\.rem)]
        }
        var fields = hours(nights)
        let byBucket = Dictionary(grouping: nights) { range.bucket(of: $0.interval.end) ?? 0 }
        fields["series"] = .array(range.buckets.indices.map { byBucket[$0].flatMap { hours($0)["asleep_hours"] } ?? .null })
        fields["nights_total"] = .number(Double(nights.count))
        fields["nights"] = .array(nights.suffix(Self.mostNights).map { night in
            .object(hours([night]).merging(["start": time(night.interval.start), "end": time(night.interval.end)]) { $1 })
        })
        return .object(fields)
    }

    private func mindfulness(in range: DeviceHealthRange) async throws -> BotJSON {
        let sessions = try await health.mindfulSessions(in: range)
        guard !sessions.isEmpty else { return .null }
        func minutes(in part: DateInterval) -> Double { sessions.compactMap { $0.intersection(with: part) }.coveredDuration / 60 }
        return .object(["sessions": .number(Double(sessions.count)),
                        "total_minutes": number(minutes(in: DateInterval(start: range.start, end: range.end))),
                        "series": .array(range.buckets.map(minutes).map { $0 > 0 ? number($0) : .null })])
    }

    private func workouts(in range: DeviceHealthRange) async throws -> BotJSON {
        let found = try await health.workouts(in: range, limit: Self.mostWorkouts)
        guard !found.isEmpty else { return .null }
        var listed: [BotJSON] = [], length = 0
        for workout in found {
            let next = json(workout)
            length += next.escapedLength
            guard listed.isEmpty || length <= Self.longestWorkouts else { break }
            listed.append(next)
        }
        return .array(listed)
    }

    private func json(_ workout: DeviceWorkout) -> BotJSON {
        var fields = json(workout.activity)
        fields["source"] = .string(String(workout.source.prefix(100)))
        for (name, value) in workout.details { fields[name] = value.rounded }
        if workout.laps.count > 0 {
            fields["laps"] = .array(workout.laps.prefix(50).map { .object(["start": time($0.start), "duration_minutes": number($0.duration / 60)]) })
        }
        if workout.paused > 0 { fields["paused_minutes"] = number(workout.paused / 60) }
        if workout.parts.count > 1 { fields["activities"] = .array(workout.parts.prefix(Self.mostParts).map { .object(json($0)) }) }
        return .object(fields)
    }

    private func json(_ activity: DeviceWorkout.Activity) -> [String: BotJSON] {
        let statistics = activity.statistics.filter { $0.alsoNeeds.map(share.healthMetrics.contains) ?? true }
        return ["activity_type": .string(activity.type), "start": time(activity.interval.start), "end": time(activity.interval.end),
                "duration_minutes": number(activity.duration / 60),
                "statistics": .object(Dictionary(statistics.map { ($0.name, .object($0.values.mapValues(\.rounded))) }) { first, _ in first })]
    }

    private func time(_ date: Date) -> BotJSON { .string(DeviceTime.string(date, in: calendar.timeZone)) }
    private func number(_ value: Double?) -> BotJSON { value.map { BotJSON.number($0).rounded } ?? .null }
}

private extension DeviceHealthMetric {
    var largestEntry: Double {
        switch self {
        case .bodyFat: 100
        case .mindfulMinutes: 1_440
        default: .infinity
        }
    }

    var logUnit: String { quantities.first?.unitName ?? "min" }
}

private extension [DateInterval] {
    var coveredDuration: TimeInterval {
        var total: TimeInterval = 0, covered = Date.distantPast
        for interval in sorted(by: { $0.start < $1.start }) {
            total += Swift.max(0, interval.end.timeIntervalSince(Swift.max(interval.start, covered)))
            covered = Swift.max(covered, interval.end)
        }
        return total
    }
}

private extension BotJSON {
    var rounded: BotJSON {
        guard case .number(let value) = self else { return self }
        return .number((value * 100).rounded() / 100)
    }
}
