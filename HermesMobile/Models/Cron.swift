import Foundation

struct CronJobsResponse: Decodable, Equatable {
    let jobs: [CronJob]?
}

struct CronMutationResponse: Decodable, Equatable {
    let ok: Bool?
    let job: CronJob?
    let error: String?
    var warning: String?

    enum CodingKeys: String, CodingKey {
        case ok, job, error
    }
}

struct CronStatusResponse: Decodable, Equatable {
    let jobId: String?
    let running: Bool?
    let elapsed: Double?
    let runningJobs: [String: Double]?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case jobId
        case running
        case elapsed
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try container.decodeIfPresent(String.self, forKey: .jobId)
        elapsed = try container.decodeFlexibleDoubleIfPresent(forKey: .elapsed)
        error = try container.decodeIfPresent(String.self, forKey: .error)

        running = (try? container.decodeIfPresent(Bool.self, forKey: .running)) ?? nil
        runningJobs = (try? container.decodeIfPresent([String: Double].self, forKey: .running)) ?? nil
    }
}

struct CronJob: Decodable, Equatable, Identifiable {
    var id: String {
        jobId ?? name ?? ""
    }

    let jobId: String?
    let name: String?
    let prompt: String?
    let schedule: CronSchedule?
    let scheduleDisplay: String?
    let enabled: Bool?
    let state: String?
    let nextRunAt: CronDateValue?
    let lastRunAt: CronDateValue?
    let lastStatus: String?
    let lastError: String?
    let lastDeliveryError: String?
    let repeatInfo: CronRepeat?
    let deliver: String?
    let skills: [String]?
    let model: String?
    let provider: String?
    let profile: String?
    let toastNotifications: Bool?
    let fireClaim: CronFireClaim?
    let latestExecutionStatus: String?
    let latestExecutionError: String?
    let liveExecution: CronLiveExecution
    let catchUp: Bool?
    let schedulerHeartbeatAge: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case jobId
        case name
        case prompt
        case schedule
        case scheduleDisplay
        case enabled
        case state
        case nextRunAt
        case lastRunAt
        case lastStatus
        case lastError
        case lastDeliveryError
        case repeatInfo = "repeat"
        case deliver
        case skills
        case model
        case provider
        case profile
        case toastNotifications
        case fireClaim
        case latestExecution
        case liveExecution
        case catchUp
        case schedulerHeartbeatAge = "schedulerHeartbeatAgeS"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobId = container.decodeLossyStringIfPresent(forKey: .id)
            ?? container.decodeLossyStringIfPresent(forKey: .jobId)
        name = container.decodeLossyStringIfPresent(forKey: .name)
        prompt = container.decodeLossyStringIfPresent(forKey: .prompt)
        schedule = (try? container.decodeIfPresent(CronSchedule.self, forKey: .schedule)) ?? nil
        scheduleDisplay = container.decodeLossyStringIfPresent(forKey: .scheduleDisplay)
        enabled = container.decodeLossyBoolIfPresent(forKey: .enabled)
        state = container.decodeLossyStringIfPresent(forKey: .state)
        nextRunAt = (try? container.decodeIfPresent(CronDateValue.self, forKey: .nextRunAt)) ?? nil
        lastRunAt = (try? container.decodeIfPresent(CronDateValue.self, forKey: .lastRunAt)) ?? nil
        lastStatus = container.decodeLossyStringIfPresent(forKey: .lastStatus)
        lastError = container.decodeLossyStringIfPresent(forKey: .lastError)
        lastDeliveryError = container.decodeLossyStringIfPresent(forKey: .lastDeliveryError)
        repeatInfo = (try? container.decodeIfPresent(CronRepeat.self, forKey: .repeatInfo)) ?? nil
        deliver = container.decodeLossyStringIfPresent(forKey: .deliver)
        skills = (try? container.decodeIfPresent([String].self, forKey: .skills)) ?? nil
        model = container.decodeLossyStringIfPresent(forKey: .model)
        provider = container.decodeLossyStringIfPresent(forKey: .provider)
        profile = container.decodeLossyStringIfPresent(forKey: .profile)
        toastNotifications = container.decodeLossyBoolIfPresent(forKey: .toastNotifications)
        fireClaim = (try? container.decodeIfPresent(CronFireClaim.self, forKey: .fireClaim)) ?? nil
        let latestExecution = (try? container.decodeIfPresent(CronExecution.self, forKey: .latestExecution)) ?? nil
        latestExecutionStatus = latestExecution?.status
        latestExecutionError = latestExecution?.error
        if !container.contains(.liveExecution) {
            liveExecution = .unreported
        } else {
            liveExecution = (try? container.decodeNil(forKey: .liveExecution)) == false ? .inFlight : .idle
        }
        catchUp = container.decodeLossyBoolIfPresent(forKey: .catchUp)
        schedulerHeartbeatAge = (try? container.decodeFlexibleDoubleIfPresent(forKey: .schedulerHeartbeatAge)) ?? nil
    }

    var profileLabel: String? {
        guard let profile = profile?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty else { return nil }
        return profile == "default" ? String(localized: "Default") : profile
    }

    var displayName: String {
        if let name, !name.isEmpty {
            return name
        }

        if let scheduleText, !scheduleText.isEmpty {
            return scheduleText
        }

        return String(localized: "Untitled Task")
    }

    var scheduleText: String? {
        scheduleDisplay ?? schedule?.displayText
    }

    var editableScheduleText: String? {
        schedule?.expression ?? schedule?.expr ?? schedule?.runAt ?? schedule?.every ?? scheduleDisplay
    }

    var status: CronJobStatus {
        if isRecurring,
           repeatInfo?.times == nil,
           enabled == false,
           state == "completed",
           nextRunAt == nil {
            return .needsAttention
        }

        if isRecurring,
           nextRunAt == nil,
           state == "error" || lastStatus == "error" {
            return .needsAttention
        }

        if state == "paused" {
            return .paused
        }

        if enabled == false {
            return .off
        }

        if lastStatus == "error" {
            return .error
        }

        return .active
    }

    private var isRecurring: Bool {
        schedule?.kind == "cron" || schedule?.kind == "interval"
    }
}

struct CronSchedule: Decodable, Equatable {
    let kind: String?
    let expression: String?
    let expr: String?
    let runAt: String?
    let every: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case expression
        case expr
        case runAt
        case every
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let value = try? container.decode(String.self) {
            kind = nil
            expression = value
            expr = nil
            runAt = nil
            every = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.decodeLossyStringIfPresent(forKey: .kind)
        expression = container.decodeLossyStringIfPresent(forKey: .expression)
        expr = container.decodeLossyStringIfPresent(forKey: .expr)
        runAt = container.decodeLossyStringIfPresent(forKey: .runAt)
        every = container.decodeLossyStringIfPresent(forKey: .every)
    }

    var displayText: String? {
        expression ?? expr ?? runAt ?? every ?? kind
    }
}

struct CronRepeat: Decodable, Equatable {
    let times: Int?
    let completed: Int?
}

struct CronFireClaim: Decodable, Equatable {
    let at: Date?

    enum CodingKeys: String, CodingKey { case at }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = ((try? container.decodeIfPresent(CronDateValue.self, forKey: .at)) ?? nil)?.date
    }
}

enum CronLiveExecution: Equatable {
    case unreported, idle, inFlight
}

enum CronMissedRuns: Hashable, CaseIterable, Identifiable {
    case serverDefault, runOnce, skip

    var id: Self { self }

    init(catchUp: Bool?) {
        switch catchUp {
        case true?: self = .runOnce
        case false?: self = .skip
        case nil: self = .serverDefault
        }
    }

    var catchUp: Bool? {
        switch self {
        case .serverDefault: nil
        case .runOnce: true
        case .skip: false
        }
    }

    var label: String {
        switch self {
        case .serverDefault: String(localized: "Server default")
        case .runOnce: String(localized: "Run once when back")
        case .skip: String(localized: "Skip")
        }
    }
}

struct CronCancelResponse: Decodable, Equatable {
    let cancelled: Bool
    let detail: String?

    enum CodingKeys: String, CodingKey { case cancelled, detail }

    init(cancelled: Bool, detail: String?) {
        self.cancelled = cancelled
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cancelled = container.decodeLossyBoolIfPresent(forKey: .cancelled) ?? false
        detail = container.decodeLossyStringIfPresent(forKey: .detail)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct CronExecution: Decodable {
    let status: String?
    let error: String?

    enum CodingKeys: String, CodingKey { case status, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = container.decodeLossyStringIfPresent(forKey: .status)
        error = container.decodeLossyStringIfPresent(forKey: .error)
    }
}

struct CronOutputResponse: Decodable, Equatable {
    let jobId: String?
    let outputs: [CronOutputItem]?

    enum CodingKeys: String, CodingKey {
        case jobId
        case outputs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try container.decodeIfPresent(String.self, forKey: .jobId)
        outputs = (try? container.decodeIfPresent([CronOutputItem].self, forKey: .outputs)) ?? nil
    }
}

struct CronOutputItem: Decodable, Equatable, Identifiable {
    var id: String { filename ?? UUID().uuidString }

    let filename: String?
    let content: String?

    enum CodingKeys: String, CodingKey {
        case filename
        case content
    }

    init(filename: String?, content: String?) {
        self.filename = filename
        self.content = content
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filename = try container.decodeIfPresent(String.self, forKey: .filename)
        content = try container.decodeIfPresent(String.self, forKey: .content)
    }
}

struct CronDeliveryOptionsResponse: Decodable, Equatable {
    let platforms: [CronDeliveryOption]?

    enum CodingKeys: String, CodingKey {
        case platforms
    }

    init(platforms: [CronDeliveryOption]?) {
        self.platforms = platforms
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        platforms = (try? container.decodeIfPresent([CronDeliveryOption].self, forKey: .platforms)) ?? nil
    }
}

struct CronDeliveryOption: Decodable, Equatable, Identifiable {
    var id: String { value ?? label ?? UUID().uuidString }

    let value: String?
    let label: String?

    enum CodingKeys: String, CodingKey {
        case value
        case label
    }

    init(value: String?, label: String?) {
        self.value = value
        self.label = label
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = container.decodeLossyStringIfPresent(forKey: .value)
        label = container.decodeLossyStringIfPresent(forKey: .label)
    }
}

struct CronDeliverPickerOption: Equatable, Identifiable {
    let value: String
    let label: String
    let isCustom: Bool

    var id: String { value }
}

enum CronDeliverPicker {
    static func options(
        serverOptions: [CronDeliveryOption]?,
        currentValue: String,
        initialValue: String? = nil
    ) -> [CronDeliverPickerOption]? {
        var seenValues = Set<String>()
        let valid: [CronDeliverPickerOption] = (serverOptions ?? []).compactMap { option in
            guard let value = option.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  seenValues.insert(value).inserted else {
                return nil
            }

            let label = option.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            return CronDeliverPickerOption(
                value: value,
                label: (label?.isEmpty == false ? label : nil) ?? value,
                isCustom: false
            )
        }

        guard !valid.isEmpty else {
            return nil
        }

        let current = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else {
            return nil
        }

        var options = valid
        var knownValues = Set(valid.map(\.value))
        let initial = initialValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !initial.isEmpty, knownValues.insert(initial).inserted {
            options.append(CronDeliverPickerOption(value: initial, label: initial, isCustom: true))
        }
        if knownValues.insert(current).inserted {
            options.append(CronDeliverPickerOption(value: current, label: current, isCustom: true))
        }
        return options
    }
}

enum CronJobStatus: Equatable {
    case active
    case paused
    case off
    case error
    case needsAttention

    var label: String {
        switch self {
        case .active:
            return String(localized: "Active")
        case .paused:
            return String(localized: "Paused")
        case .off:
            return String(localized: "Off")
        case .error:
            return String(localized: "Error")
        case .needsAttention:
            return String(localized: "Needs Attention")
        }
    }
}

struct CronJobEditorDraft: Equatable {
    var name: String
    var prompt: String
    var schedule: String
    var deliver: String
    var skillsText: String
    var model: String
    var provider: String
    var profile: String
    var toastNotifications: Bool
    var missedRuns: CronMissedRuns

    init(
        name: String = "",
        prompt: String = "",
        schedule: String = "",
        deliver: String = "local",
        skillsText: String = "",
        model: String = "",
        provider: String = "",
        profile: String = "",
        toastNotifications: Bool = true,
        missedRuns: CronMissedRuns = .serverDefault
    ) {
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.deliver = deliver
        self.skillsText = skillsText
        self.model = model
        self.provider = provider
        self.profile = profile
        self.toastNotifications = toastNotifications
        self.missedRuns = missedRuns
    }

    init(job: CronJob) {
        self.init(
            name: job.name ?? "",
            prompt: job.prompt ?? "",
            schedule: job.editableScheduleText ?? "",
            deliver: job.deliver ?? "local",
            skillsText: job.skills?.joined(separator: ", ") ?? "",
            model: job.model ?? "",
            provider: job.provider ?? "",
            profile: job.profile ?? "",
            toastNotifications: job.toastNotifications ?? true,
            missedRuns: CronMissedRuns(catchUp: job.catchUp)
        )
    }

    var trimmedName: String? {
        Self.nonEmpty(name)
    }

    var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedSchedule: String {
        schedule.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedDeliver: String? {
        Self.nonEmpty(deliver)
    }

    var trimmedModel: String? {
        Self.nonEmpty(model)
    }

    var trimmedProvider: String? {
        Self.nonEmpty(provider)
    }

    var trimmedProfile: String? {
        Self.nonEmpty(profile)
    }

    var skills: [String] {
        skillsText
            .split { character in
                character == "," || character == "\n"
            }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var validationMessage: String? {
        if trimmedPrompt.isEmpty {
            return String(localized: "Prompt is required.")
        }

        if trimmedSchedule.isEmpty {
            return String(localized: "Schedule is required.")
        }

        return nil
    }

    mutating func applyModelSelection(_ option: ModelCatalogOption?) {
        model = option?.id ?? ""
        provider = option?.providerID ?? ""
    }

    mutating func applyProfileSelection(_ profileName: String?) {
        profile = profileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    mutating func applySkillSelection(_ names: [String]) {
        skillsText = names.joined(separator: ", ")
    }

    mutating func keepChoices(madeBefore earlier: CronJobEditorDraft, offeredTargets: [String]?,
                              offeredSkills: [String]?) {
        if let offeredTargets, deliver == earlier.deliver {
            let kept = deliver.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { offeredTargets.contains(String($0.prefix { $0 != ":" })) }
            deliver = kept.isEmpty ? "local" : kept.joined(separator: ",")
        }
        if let offeredSkills {
            applySkillSelection(skills.filter { offeredSkills.contains($0) || !earlier.skills.contains($0) })
        }
    }

    static func togglingSkill(_ name: String, in selection: [String]) -> [String] {
        guard let index = selection.firstIndex(of: name) else { return selection + [name] }

        var next = selection
        next.remove(at: index)
        return next
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct CronDateValue: Decodable, Equatable {
    let date: Date

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let timestamp = try? container.decode(Double.self) {
            date = Date(timeIntervalSince1970: timestamp)
            return
        }

        let stringValue = try container.decode(String.self)
        if let timestamp = Double(stringValue) {
            date = Date(timeIntervalSince1970: timestamp)
            return
        }

        if let parsed = Self.isoDate(from: stringValue) {
            date = parsed
            return
        }

        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unsupported cron date value"
        )
    }

    var formatted: String {
        Self.displayFormatter.string(from: date)
    }

    static func isoDate(from value: String) -> Date? {
        isoFormatter.date(from: value) ?? fractionalISOFormatter.date(from: value)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

extension KeyedDecodingContainer {
    func decodeFlexibleDoubleIfPresent(forKey key: Key) throws -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(value)
        }

        if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            return Double(stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return nil
    }
}
