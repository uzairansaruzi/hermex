import Foundation
import HealthKit

struct HealthKitStore: DeviceHealth {
    private let store = HKHealthStore()

    var permission: DevicePermission { HKHealthStore.isHealthDataAvailable() ? .granted : .refused }
    func requestPermission() async -> Bool { permission == .granted }

    func needsPermission(toRead: Set<DeviceHealthMetric>, toLog: Set<DeviceHealthMetric>) async -> Bool {
        guard !toRead.isEmpty || !toLog.isEmpty else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: Self.types(toLog), read: Self.types(toRead))) == .shouldRequest
    }

    func requestPermission(toRead: Set<DeviceHealthMetric>, toLog: Set<DeviceHealthMetric>) async -> Bool {
        var toRead = toRead, toLog = toLog
        for metric in toLog.subtracting(toRead) where await !needsPermission(toRead: [metric], toLog: []) { toRead.insert(metric) }
        for metric in toRead.intersection(DeviceHealthMetric.loggable).subtracting(toLog)
        where await !needsPermission(toRead: [], toLog: [metric]) { toLog.insert(metric) }
        do {
            try await store.requestAuthorization(toShare: Self.types(toLog), read: Self.types(toRead))
            return true
        } catch {
            return false
        }
    }

    func readableSince(_ metric: DeviceHealthMetric) async -> Date? {
        guard #available(iOS 27.0, *) else { return nil }
        return try? await store.earliestAuthorizedSampleDate(for: metric.types).values.max()
    }

    func refusesLogging(_ metric: DeviceHealthMetric) async -> Bool {
        guard metric.types.contains(where: { store.authorizationStatus(for: $0) == .sharingDenied }) else { return false }
        return await !needsPermission(toRead: [], toLog: [metric])
    }

    func figures(for quantity: DeviceHealthQuantity, in range: DeviceHealthRange) async throws -> DeviceHealthFigures? {
        let samples = HKSamplePredicate.quantitySample(type: quantity.type, predicate: Self.starting(in: range))
        let options: HKStatisticsOptions = quantity.isSummed ? .cumulativeSum : [.discreteAverage, .discreteMin, .discreteMax, .mostRecent]
        return try await readable {
            guard let whole = try await HKStatisticsQueryDescriptor(predicate: samples, options: options).result(for: store) else { return nil }
            let parts = try await HKStatisticsCollectionQueryDescriptor(
                predicate: samples, options: quantity.isSummed ? .cumulativeSum : .discreteAverage,
                anchorDate: range.anchor, intervalComponents: range.interval.step).result(for: store)
            var series = [Double?](repeating: nil, count: range.buckets.count)
            for part in parts.statistics() {
                guard let bucket = range.bucket(of: part.startDate) else { continue }
                series[bucket] = quantity.value(quantity.isSummed ? part.sumQuantity() : part.averageQuantity())
            }
            guard series.contains(where: { $0 != nil }) else { return nil }
            let latest = quantity.value(whole.mostRecentQuantity()).flatMap { value in
                whole.mostRecentQuantityDateInterval().map { DeviceHealthFigures.Reading(value: value, date: $0.end) }
            }
            return DeviceHealthFigures(total: quantity.value(whole.sumQuantity()), average: quantity.value(whole.averageQuantity()),
                                       minimum: quantity.value(whole.minimumQuantity()), maximum: quantity.value(whole.maximumQuantity()),
                                       latest: latest, series: series)
        } ?? nil
    }

    func sleep(from start: Date, to end: Date) async throws -> [DeviceSleepSample] {
        let predicate = HKSamplePredicate.categorySample(type: HKCategoryType(.sleepAnalysis),
                                                         predicate: HKQuery.predicateForSamples(withStart: start, end: end))
        return try await readable {
            try await HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)
                .map { DeviceSleepSample(stage: .init($0.value), interval: DateInterval(start: $0.startDate, end: $0.endDate),
                                         source: $0.sourceRevision.source.bundleIdentifier) }
        } ?? []
    }

    func mindfulSessions(in range: DeviceHealthRange) async throws -> [DateInterval] {
        let predicate = HKSamplePredicate.categorySample(type: HKCategoryType(.mindfulSession),
                                                         predicate: HKQuery.predicateForSamples(withStart: range.start, end: range.end))
        return try await readable {
            try await HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)
                .map { DateInterval(start: $0.startDate, end: $0.endDate) }
        } ?? []
    }

    func workouts(in range: DeviceHealthRange, limit: Int) async throws -> [DeviceWorkout] {
        try await readable {
            let found = try await HKSampleQueryDescriptor(predicates: [.workout(Self.starting(in: range))],
                                                          sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
                                                          limit: limit).result(for: store)
            var workouts: [DeviceWorkout] = []
            for workout in found { workouts.append(DeviceWorkout(workout, effort: try await effort(of: workout))) }
            return workouts
        } ?? []
    }

    func log(_ entries: [DeviceHealthEntry], at date: Date, food: String?) async throws {
        try await store.save(entries.map { entry in
            guard let quantity = entry.metric.quantities.first else {
                return HKCategorySample(type: HKCategoryType(.mindfulSession), value: HKCategoryValue.notApplicable.rawValue,
                                        start: date.addingTimeInterval(-entry.value * 60), end: date)
            }
            let metadata = entry.metric.isNutrition ? food.map { [HKMetadataKeyFoodType: $0] } : nil
            return HKQuantitySample(type: quantity.type, quantity: quantity.quantity(entry.value), start: date, end: date, metadata: metadata)
        })
    }

    private func effort(of workout: HKWorkout) async throws -> Double? {
        let related = HKQuery.predicateForWorkoutEffortSamplesRelated(workout: workout, activity: nil)
        for id in [HKQuantityTypeIdentifier.workoutEffortScore, .estimatedWorkoutEffortScore] {
            let predicate = HKSamplePredicate.quantitySample(type: HKQuantityType(id), predicate: related)
            let score = try await readable {
                try await HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [], limit: 1).result(for: store).first
            } ?? nil
            if let score { return score.quantity.doubleValue(for: .appleEffortScore()) }
        }
        return nil
    }

    private func readable<Found>(_ read: () async throws -> Found) async throws -> Found? {
        do { return try await read() } catch let error as HKError {
            switch error.code {
            case .errorNoData, .errorAuthorizationNotDetermined, .errorAuthorizationDenied: return nil
            case .errorDatabaseInaccessible: throw DeviceHealthError.locked
            default: throw error
            }
        }
    }

    private static func types(_ metrics: Set<DeviceHealthMetric>) -> Set<HKSampleType> { metrics.reduce(into: []) { $0.formUnion($1.types) } }

    private static func starting(in range: DeviceHealthRange) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: .strictStartDate)
    }
}

private extension DeviceSleepSample.Stage {
    init(_ value: Int) {
        self = switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .inBed: .inBed
        case .awake: .awake
        case .asleepCore: .core
        case .asleepDeep: .deep
        case .asleepREM: .rem
        default: .unspecified
        }
    }
}

private extension DeviceWorkout {
    init(_ workout: HKWorkout, effort: Double?) {
        let metadata = workout.metadata ?? [:]
        func measure(_ key: String, _ unit: HKUnit, scale: Double = 1) -> BotJSON? {
            (metadata[key] as? HKQuantity).flatMap { $0.is(compatibleWith: unit) ? .number($0.doubleValue(for: unit) * scale) : nil }
        }
        var details: [String: BotJSON] = [:]
        details["effort_score"] = effort.map(BotJSON.number)
        details["elevation_ascended_m"] = measure(HKMetadataKeyElevationAscended, .meter())
        details["elevation_descended_m"] = measure(HKMetadataKeyElevationDescended, .meter())
        details["weather_temperature_c"] = measure(HKMetadataKeyWeatherTemperature, .degreeCelsius())
        details["weather_humidity_percent"] = measure(HKMetadataKeyWeatherHumidity, .percent(), scale: 100)
        details["indoor"] = (metadata[HKMetadataKeyIndoorWorkout] as? Bool).map(BotJSON.bool)
        self.init(activity: Activity(type: workout.workoutActivityType.name, interval: DateInterval(start: workout.startDate, end: workout.endDate),
                                     duration: workout.duration, statistics: Statistic.all(in: workout.allStatistics)),
                  source: workout.sourceRevision.source.name, details: details,
                  laps: (workout.workoutEvents ?? []).filter { $0.type == .lap }.map(\.dateInterval),
                  parts: workout.workoutActivities.map { part in
                      Activity(type: part.workoutConfiguration.activityType.name,
                               interval: DateInterval(start: part.startDate, end: part.endDate ?? workout.endDate),
                               duration: part.duration, statistics: Statistic.all(in: part.allStatistics))
                  })
    }
}

private extension DeviceWorkout.Statistic {
    static let distances: [(String, HKQuantityTypeIdentifier)] = [
        ("walking_running_distance", .distanceWalkingRunning), ("cycling_distance", .distanceCycling),
        ("swimming_distance", .distanceSwimming), ("wheelchair_distance", .distanceWheelchair),
        ("downhill_snow_sports_distance", .distanceDownhillSnowSports), ("cross_country_skiing_distance", .distanceCrossCountrySkiing),
        ("paddle_sports_distance", .distancePaddleSports), ("rowing_distance", .distanceRowing),
        ("skating_sports_distance", .distanceSkatingSports)
    ]

    static let known: [(name: String, alsoNeeds: DeviceHealthMetric?, quantity: DeviceHealthQuantity)] =
        distances.map { ($0, nil, .summed($1, .meterUnit(with: .kilo), "km")) } + [
            ("active_energy", nil, .summed(.activeEnergyBurned, .kilocalorie(), "kcal")),
            ("resting_energy", nil, .summed(.basalEnergyBurned, .kilocalorie(), "kcal")),
            ("steps", .steps, .summed(.stepCount, .count(), "count")),
            ("swimming_strokes", nil, .summed(.swimmingStrokeCount, .count(), "count")),
            ("heart_rate", .heartRate, .measured(.heartRate, .perMinute, "bpm")),
            ("running_speed", nil, .measured(.runningSpeed, HKUnit(from: "km/hr"), "km/h")),
            ("running_power", nil, .measured(.runningPower, .watt(), "W")),
            ("running_stride_length", nil, .measured(.runningStrideLength, .meter(), "m")),
            ("running_ground_contact_time", nil, .measured(.runningGroundContactTime, .secondUnit(with: .milli), "ms")),
            ("running_vertical_oscillation", nil, .measured(.runningVerticalOscillation, .meterUnit(with: .centi), "cm")),
            ("cycling_speed", nil, .measured(.cyclingSpeed, HKUnit(from: "km/hr"), "km/h")),
            ("cycling_power", nil, .measured(.cyclingPower, .watt(), "W")),
            ("cycling_cadence", nil, .measured(.cyclingCadence, .perMinute, "rpm"))
        ]

    static func all(in statistics: [HKQuantityType: HKStatistics]) -> [Self] {
        known.compactMap { name, alsoNeeds, quantity in
            guard let found = statistics[quantity.type] else { return nil }
            var values: [String: BotJSON] = [:]
            if quantity.isSummed {
                values["total"] = quantity.value(found.sumQuantity()).map(BotJSON.number)
            } else {
                values["average"] = quantity.value(found.averageQuantity()).map(BotJSON.number)
                values["minimum"] = quantity.value(found.minimumQuantity()).map(BotJSON.number)
                values["maximum"] = quantity.value(found.maximumQuantity()).map(BotJSON.number)
            }
            guard !values.isEmpty else { return nil }
            values["unit"] = .string(quantity.unitName)
            return Self(name: name, alsoNeeds: alsoNeeds, values: values)
        }
    }
}

private extension HKWorkoutActivityType {
    var name: String {
        switch self {
        case .americanFootball: "american_football"
        case .archery: "archery"
        case .australianFootball: "australian_football"
        case .badminton: "badminton"
        case .barre: "barre"
        case .baseball: "baseball"
        case .basketball: "basketball"
        case .bowling: "bowling"
        case .boxing: "boxing"
        case .cardioDance, .dance, .danceInspiredTraining: "dance"
        case .climbing: "climbing"
        case .cooldown: "cooldown"
        case .coreTraining: "core_training"
        case .cricket: "cricket"
        case .crossCountrySkiing: "cross_country_skiing"
        case .crossTraining: "cross_training"
        case .curling: "curling"
        case .cycling: "cycling"
        case .discSports: "disc_sports"
        case .downhillSkiing: "downhill_skiing"
        case .elliptical: "elliptical"
        case .equestrianSports: "equestrian_sports"
        case .fencing: "fencing"
        case .fishing: "fishing"
        case .fitnessGaming: "fitness_gaming"
        case .flexibility: "flexibility"
        case .functionalStrengthTraining: "functional_strength_training"
        case .golf: "golf"
        case .gymnastics: "gymnastics"
        case .handCycling: "hand_cycling"
        case .handball: "handball"
        case .highIntensityIntervalTraining: "high_intensity_interval_training"
        case .hiking: "hiking"
        case .hockey: "hockey"
        case .hunting: "hunting"
        case .jumpRope: "jump_rope"
        case .kickboxing: "kickboxing"
        case .lacrosse: "lacrosse"
        case .martialArts: "martial_arts"
        case .mindAndBody: "mind_and_body"
        case .mixedCardio, .mixedMetabolicCardioTraining: "mixed_cardio"
        case .paddleSports: "paddle_sports"
        case .pickleball: "pickleball"
        case .pilates: "pilates"
        case .play: "play"
        case .preparationAndRecovery: "preparation_and_recovery"
        case .racquetball: "racquetball"
        case .rowing: "rowing"
        case .rugby: "rugby"
        case .running: "running"
        case .sailing: "sailing"
        case .skatingSports: "skating_sports"
        case .snowboarding: "snowboarding"
        case .snowSports: "snow_sports"
        case .soccer: "soccer"
        case .socialDance: "social_dance"
        case .softball: "softball"
        case .squash: "squash"
        case .stairClimbing: "stair_climbing"
        case .stairs: "stairs"
        case .stepTraining: "step_training"
        case .surfingSports: "surfing_sports"
        case .swimBikeRun: "swim_bike_run"
        case .swimming: "swimming"
        case .tableTennis: "table_tennis"
        case .taiChi: "tai_chi"
        case .tennis: "tennis"
        case .trackAndField: "track_and_field"
        case .traditionalStrengthTraining: "traditional_strength_training"
        case .transition: "transition"
        case .underwaterDiving: "underwater_diving"
        case .volleyball: "volleyball"
        case .walking: "walking"
        case .waterFitness: "water_fitness"
        case .waterPolo: "water_polo"
        case .waterSports: "water_sports"
        case .wheelchairRunPace: "wheelchair_run_pace"
        case .wheelchairWalkPace: "wheelchair_walk_pace"
        case .wrestling: "wrestling"
        case .yoga: "yoga"
        default: "other"
        }
    }
}
