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
    let runningJobs: [String: Double]?

    enum CodingKeys: String, CodingKey {
        case running
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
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
    let lastRunSilent: Bool?
    let repeatInfo: CronRepeat?
    let deliver: String?
    let skills: [String]?
    let model: String?
    let provider: String?
    let profile: String?
    let toastNotifications: Bool?
    let fireClaim: CronFireClaim?
    private(set) var latestExecution: CronExecution?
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
        case lastRunSilent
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
        lastRunSilent = container.decodeLossyBoolIfPresent(forKey: .lastRunSilent)
        repeatInfo = (try? container.decodeIfPresent(CronRepeat.self, forKey: .repeatInfo)) ?? nil
        deliver = container.decodeLossyStringIfPresent(forKey: .deliver)
        skills = (try? container.decodeIfPresent([String].self, forKey: .skills)) ?? nil
        model = container.decodeLossyStringIfPresent(forKey: .model)
        provider = container.decodeLossyStringIfPresent(forKey: .provider)
        profile = container.decodeLossyStringIfPresent(forKey: .profile)
        toastNotifications = container.decodeLossyBoolIfPresent(forKey: .toastNotifications)
        fireClaim = (try? container.decodeIfPresent(CronFireClaim.self, forKey: .fireClaim)) ?? nil
        latestExecution = (try? container.decodeIfPresent(CronExecution.self, forKey: .latestExecution)) ?? nil
        if !container.contains(.liveExecution) {
            liveExecution = .unreported
        } else {
            liveExecution = (try? container.decodeNil(forKey: .liveExecution)) == false ? .inFlight : .idle
        }
        catchUp = container.decodeLossyBoolIfPresent(forKey: .catchUp)
        schedulerHeartbeatAge = container.decodeLossyDoubleIfPresent(forKey: .schedulerHeartbeatAge)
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
        scheduleDisplay ?? schedule?.expr ?? schedule?.runAt
    }

    var editableScheduleText: String? {
        schedule?.expr ?? schedule?.runAt ?? scheduleDisplay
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
    let expr: String?
    let runAt: String?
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
        case .serverDefault: String(localized: "Server Default")
        case .runOnce: String(localized: "Run once when back")
        case .skip: String(localized: "Skip")
        }
    }
}

struct CronCancelResponse: Decodable, Equatable {
    let cancelled: Bool
    let detail: String?

    enum CodingKeys: String, CodingKey { case cancelled, detail }
}

extension CronJob {
    static let missingID = "unknown"

    func keepingExecution(of earlier: CronJob) -> CronJob {
        guard latestExecution == nil, lastRunAt == earlier.lastRunAt else { return self }
        var job = self
        job.latestExecution = earlier.latestExecution
        return job
    }
}

extension CronCancelResponse {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cancelled = container.decodeLossyBoolIfPresent(forKey: .cancelled) ?? false
        detail = container.decodeLossyStringIfPresent(forKey: .detail)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CronExecution: Decodable, Equatable {
    let id: String?
    let status: String?
    let error: String?
    let claimedAt: Date?
    let finishedAt: Date?

    enum CodingKeys: String, CodingKey { case id, status, error, claimedAt, finishedAt }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let date = { (key: CodingKeys) in
            ((try? container.decodeIfPresent(CronDateValue.self, forKey: key)) ?? nil)?.date
        }
        id = container.decodeLossyStringIfPresent(forKey: .id)
        status = container.decodeLossyStringIfPresent(forKey: .status)
        error = container.decodeLossyStringIfPresent(forKey: .error)
        claimedAt = date(.claimedAt)
        finishedAt = date(.finishedAt)
    }

    func spans(_ date: Date) -> Bool {
        guard let claimedAt, let finishedAt else { return false }
        return claimedAt.timeIntervalSince1970.rounded(.down) <= date.timeIntervalSince1970 && date <= finishedAt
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
    var name = ""
    var prompt = ""
    var schedule = ""
    var deliver = "local"
    var skills: [String] = []
    var model = ""
    var provider = ""
    var profile = ""
    var toastNotifications = true
    var missedRuns = CronMissedRuns.serverDefault

    var trimmedName: String? {
        name.nonEmpty
    }

    var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedSchedule: String {
        schedule.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedDeliver: String? {
        deliver.nonEmpty
    }

    var trimmedModel: String? {
        model.nonEmpty
    }

    var trimmedProvider: String? {
        provider.nonEmpty
    }

    var trimmedProfile: String? {
        profile.nonEmpty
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

    mutating func keepChoices(madeBefore earlier: CronJobEditorDraft, offeredTargets: [String]?,
                              offeredSkills: [String]?) {
        if let offeredTargets, deliver == earlier.deliver {
            let kept = deliver.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { offeredTargets.contains(String($0.prefix { $0 != ":" })) }
            deliver = kept.isEmpty ? "local" : kept.joined(separator: ",")
        }
        if let offeredSkills {
            skills = skills.filter { offeredSkills.contains($0) || !earlier.skills.contains($0) }
        }
    }

    static func togglingSkill(_ name: String, in selection: [String]) -> [String] {
        guard let index = selection.firstIndex(of: name) else { return selection + [name] }

        var next = selection
        next.remove(at: index)
        return next
    }
}

extension CronJobEditorDraft {
    init(job: CronJob) {
        self.init(
            name: job.name ?? "",
            prompt: job.prompt ?? "",
            schedule: job.editableScheduleText ?? "",
            deliver: job.deliver ?? "local",
            skills: job.skills ?? [],
            model: job.model ?? "",
            provider: job.provider ?? "",
            profile: job.profile ?? "",
            toastNotifications: job.toastNotifications ?? true,
            missedRuns: CronMissedRuns(catchUp: job.catchUp)
        )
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
}
