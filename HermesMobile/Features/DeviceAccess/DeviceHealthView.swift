import SwiftUI

struct DeviceHealthSections: View {
    let model: DeviceAccessModel
    @State private var isLogging = false

    var body: some View {
        Section {
            Picker("Health", selection: $isLogging) {
                Text("Reading").tag(false)
                Text("Logging").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        if isLogging, !model.refusedLogging.isEmpty {
            Section {
                Text("Some categories are off for Hermex in Health")
                if let url = URL(string: "x-apple-health://") { Link("Open Health", destination: url) }
            }
        }
        ForEach(DeviceHealthMetric.Group.allCases, id: \.self) { group in
            let metrics = isLogging ? group.metrics.filter(DeviceHealthMetric.loggable.contains) : group.metrics
            if !metrics.isEmpty { section(group.title, metrics) }
        }
    }

    private func section(_ title: String, _ metrics: [DeviceHealthMetric]) -> some View {
        Section {
            ForEach(metrics, id: \.self) { metric in
                let toggle = toggle([metric])
                Toggle(metric.title, isOn: Binding(get: { toggle.isOn(in: model.share) }, set: { model.set(toggle, to: $0) }))
                    .disabled(isLogging && model.refusedLogging.contains(metric) && !toggle.isOn(in: model.share))
            }
        } header: {
            let available = Set(metrics).subtracting(isLogging ? model.refusedLogging : [])
            let all = toggle(available)
            let isOn = all.isOn(in: model.share)
            HStack {
                Text(verbatim: title)
                Spacer()
                if metrics.count > 1, !available.isEmpty {
                    Button(isOn ? "Turn Off All" : "Turn On All") { model.set(isOn ? toggle(Set(metrics)) : all, to: !isOn) }
                        .font(AppFont.footnote())
                        .textCase(nil)
                        .accessibilityHint(Text(verbatim: title))
                }
            }
        }
    }

    private func toggle(_ metrics: Set<DeviceHealthMetric>) -> DeviceAccessToggle { isLogging ? .logHealth(metrics) : .readHealth(metrics) }
}

private extension DeviceHealthMetric.Group {
    var title: String {
        switch self {
        case .activity: String(localized: "Activity")
        case .heart: String(localized: "Heart")
        case .vitals: String(localized: "Vitals")
        case .sleepAndMind: String(localized: "Sleep and Mindfulness")
        case .body: String(localized: "Body Measurements")
        case .nutrition: String(localized: "Nutrition")
        }
    }
}

private extension DeviceHealthMetric {
    var title: LocalizedStringKey {
        switch self {
        case .steps: "Steps"
        case .workouts: "Workouts"
        case .walkingRunningDistance: "Walking + Running Distance"
        case .cyclingDistance: "Cycling Distance"
        case .flightsClimbed: "Flights Climbed"
        case .activeEnergy: "Active Energy"
        case .restingEnergy: "Resting Energy"
        case .exerciseMinutes: "Exercise Minutes"
        case .standMinutes: "Stand Minutes"
        case .heartRate: "Heart Rate"
        case .restingHeartRate: "Resting Heart Rate"
        case .walkingHeartRate: "Walking Heart Rate Average"
        case .heartRateVariability: "Heart Rate Variability"
        case .vo2Max: "Cardio Fitness"
        case .bloodPressure: "Blood Pressure"
        case .respiratoryRate: "Respiratory Rate"
        case .bloodOxygen: "Blood Oxygen"
        case .bloodGlucose: "Blood Glucose"
        case .wristTemperature: "Wrist Temperature"
        case .sleep: "Sleep"
        case .mindfulMinutes: "Mindful Minutes"
        case .weight: "Weight"
        case .bodyFat: "Body Fat Percentage"
        case .leanBodyMass: "Lean Body Mass"
        case .bodyMassIndex: "Body Mass Index"
        case .height: "Height"
        case .dietaryEnergy: "Dietary Energy"
        case .protein: "Protein"
        case .carbohydrates: "Carbohydrates"
        case .fat: "Total Fat"
        case .sugar: "Dietary Sugar"
        case .fiber: "Fiber"
        case .sodium: "Sodium"
        case .caffeine: "Caffeine"
        case .water: "Water"
        }
    }
}
