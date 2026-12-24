import HealthKit

enum DeviceHealthMetric: String, Codable, CaseIterable, Sendable {
    case steps, workouts
    case walkingRunningDistance = "walking_running_distance", cyclingDistance = "cycling_distance"
    case flightsClimbed = "flights_climbed", activeEnergy = "active_energy", restingEnergy = "resting_energy"
    case exerciseMinutes = "exercise_minutes", standMinutes = "stand_minutes"
    case heartRate = "heart_rate", restingHeartRate = "resting_heart_rate", walkingHeartRate = "walking_heart_rate"
    case heartRateVariability = "heart_rate_variability", vo2Max = "vo2_max", bloodPressure = "blood_pressure"
    case respiratoryRate = "respiratory_rate", bloodOxygen = "blood_oxygen", bloodGlucose = "blood_glucose"
    case wristTemperature = "wrist_temperature"
    case sleep, mindfulMinutes = "mindful_minutes"
    case weight, bodyFat = "body_fat", leanBodyMass = "lean_body_mass", bodyMassIndex = "body_mass_index", height
    case dietaryEnergy = "dietary_energy", protein, carbohydrates, fat, sugar, fiber, sodium, caffeine, water

    enum Group: CaseIterable {
        case activity, heart, vitals, sleepAndMind, body, nutrition

        var metrics: [DeviceHealthMetric] {
            switch self {
            case .activity: [.steps, .walkingRunningDistance, .cyclingDistance, .flightsClimbed, .activeEnergy, .restingEnergy,
                             .exerciseMinutes, .standMinutes, .workouts]
            case .heart: [.heartRate, .restingHeartRate, .walkingHeartRate, .heartRateVariability, .vo2Max, .bloodPressure]
            case .vitals: [.respiratoryRate, .bloodOxygen, .bloodGlucose, .wristTemperature]
            case .sleepAndMind: [.sleep, .mindfulMinutes]
            case .body: [.weight, .bodyFat, .leanBodyMass, .bodyMassIndex, .height]
            case .nutrition: [.water, .caffeine, .dietaryEnergy, .protein, .carbohydrates, .fat, .sugar, .fiber, .sodium]
            }
        }
    }

    static let loggable: Set<Self> = Set(Group.nutrition.metrics + [.weight, .bodyFat, .mindfulMinutes])

    var isNutrition: Bool { Group.nutrition.metrics.contains(self) }

    var quantities: [DeviceHealthQuantity] {
        switch self {
        case .steps: [.summed(.stepCount, .count(), "count")]
        case .walkingRunningDistance: [.summed(.distanceWalkingRunning, .meterUnit(with: .kilo), "km")]
        case .cyclingDistance: [.summed(.distanceCycling, .meterUnit(with: .kilo), "km")]
        case .flightsClimbed: [.summed(.flightsClimbed, .count(), "count")]
        case .activeEnergy: [.summed(.activeEnergyBurned, .kilocalorie(), "kcal")]
        case .restingEnergy: [.summed(.basalEnergyBurned, .kilocalorie(), "kcal")]
        case .exerciseMinutes: [.summed(.appleExerciseTime, .minute(), "min")]
        case .standMinutes: [.summed(.appleStandTime, .minute(), "min")]
        case .heartRate: [.measured(.heartRate, .perMinute, "bpm")]
        case .restingHeartRate: [.measured(.restingHeartRate, .perMinute, "bpm")]
        case .walkingHeartRate: [.measured(.walkingHeartRateAverage, .perMinute, "bpm")]
        case .heartRateVariability: [.measured(.heartRateVariabilitySDNN, .secondUnit(with: .milli), "ms")]
        case .vo2Max: [.measured(.vo2Max, HKUnit(from: "ml/kg*min"), "mL/kg/min")]
        case .bloodPressure: [.measured(.bloodPressureSystolic, .millimeterOfMercury(), "mmHg", name: "systolic"),
                              .measured(.bloodPressureDiastolic, .millimeterOfMercury(), "mmHg", name: "diastolic")]
        case .respiratoryRate: [.measured(.respiratoryRate, .perMinute, "breaths/min")]
        case .bloodOxygen: [.measured(.oxygenSaturation, .percent(), "%", scale: 100)]
        case .bloodGlucose: [.measured(.bloodGlucose, HKUnit(from: "mg/dL"), "mg/dL")]
        case .wristTemperature: [.measured(.appleSleepingWristTemperature, .degreeCelsius(), "°C")]
        case .weight: [.measured(.bodyMass, .gramUnit(with: .kilo), "kg")]
        case .bodyFat: [.measured(.bodyFatPercentage, .percent(), "%", scale: 100)]
        case .leanBodyMass: [.measured(.leanBodyMass, .gramUnit(with: .kilo), "kg")]
        case .bodyMassIndex: [.measured(.bodyMassIndex, .count(), "kg/m²")]
        case .height: [.measured(.height, .meterUnit(with: .centi), "cm")]
        case .dietaryEnergy: [.summed(.dietaryEnergyConsumed, .kilocalorie(), "kcal")]
        case .protein: [.summed(.dietaryProtein, .gram(), "g")]
        case .carbohydrates: [.summed(.dietaryCarbohydrates, .gram(), "g")]
        case .fat: [.summed(.dietaryFatTotal, .gram(), "g")]
        case .sugar: [.summed(.dietarySugar, .gram(), "g")]
        case .fiber: [.summed(.dietaryFiber, .gram(), "g")]
        case .sodium: [.summed(.dietarySodium, .gramUnit(with: .milli), "mg")]
        case .caffeine: [.summed(.dietaryCaffeine, .gramUnit(with: .milli), "mg")]
        case .water: [.summed(.dietaryWater, .literUnit(with: .milli), "mL")]
        case .sleep, .mindfulMinutes, .workouts: []
        }
    }

    var types: Set<HKSampleType> {
        switch self {
        case .sleep: [HKCategoryType(.sleepAnalysis)]
        case .mindfulMinutes: [HKCategoryType(.mindfulSession)]
        case .workouts: [.workoutType(), HKQuantityType(.workoutEffortScore), HKQuantityType(.estimatedWorkoutEffortScore)]
        default: Set(quantities.map(\.type))
        }
    }
}

struct DeviceHealthQuantity: Sendable {
    let type: HKQuantityType
    let unit: HKUnit
    let unitName: String
    let isSummed: Bool
    var scale = 1.0
    var name: String?

    static func summed(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ unitName: String) -> Self {
        .init(type: HKQuantityType(id), unit: unit, unitName: unitName, isSummed: true)
    }

    static func measured(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ unitName: String, scale: Double = 1, name: String? = nil) -> Self {
        .init(type: HKQuantityType(id), unit: unit, unitName: unitName, isSummed: false, scale: scale, name: name)
    }

    func value(_ quantity: HKQuantity?) -> Double? { quantity.map { $0.doubleValue(for: unit) * scale } }
    func quantity(_ value: Double) -> HKQuantity { HKQuantity(unit: unit, doubleValue: value / scale) }
}

extension HKUnit {
    static var perMinute: HKUnit { .count().unitDivided(by: .minute()) }
}
