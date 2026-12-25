import Foundation

struct TaskConfigurationField: Identifiable, Equatable {
    let title: String
    let value: String
    let detail: String?

    var id: String { title }

    init(title: String, value: String, detail: String? = nil) {
        self.title = title
        self.value = value
        self.detail = detail
    }
}

extension TaskConfigurationField {
    static func fields(for job: CronJob) -> [TaskConfigurationField] {
        var fields: [TaskConfigurationField] = []

        let schedule = job.scheduleDescription?.sentence
            ?? job.scheduleText
            ?? String(localized: "Not available")
        fields.append(
            TaskConfigurationField(
                title: String(localized: "Schedule"),
                value: schedule,
                detail: job.editableScheduleText.flatMap { $0 == schedule ? nil : $0 }
            )
        )

        let delivery = job.deliver?.nonEmpty ?? "local"
        fields.append(
            TaskConfigurationField(
                title: String(localized: "Deliver"),
                value: delivery == "local" ? String(localized: "Local") : delivery
            )
        )

        if let model = job.model?.nonEmpty {
            fields.append(TaskConfigurationField(title: String(localized: "Model"), value: model))
        }

        if let provider = job.provider?.nonEmpty {
            fields.append(TaskConfigurationField(title: String(localized: "Provider"), value: provider))
        }

        if let profile = job.profileLabel {
            fields.append(TaskConfigurationField(title: String(localized: "Profile"), value: profile))
        }

        let skills = (job.skills ?? []).compactMap(\.nonEmpty)
        if !skills.isEmpty {
            fields.append(
                TaskConfigurationField(
                    title: String(localized: "Skills"),
                    value: skills.joined(separator: ", ")
                )
            )
        }

        if let toastNotifications = job.toastNotifications {
            fields.append(
                TaskConfigurationField(
                    title: String(localized: "Notifications"),
                    value: toastNotifications ? String(localized: "On") : String(localized: "Off")
                )
            )
        }

        return fields
    }
}
