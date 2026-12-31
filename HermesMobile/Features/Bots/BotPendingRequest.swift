import Foundation

enum BotPendingRequest: Equatable {
    case approval(BotApprovalRequest)
    case question(BotQuestionRequest)
    case credential(BotCredentialRequest)
    case desktopTask(BotDesktopTaskRequest)
    case connection(BotConnectionOperation)

    var requestID: String {
        switch self {
        case .approval(let request): return request.requestID
        case .question(let request): return request.requestID
        case .credential(let request): return request.requestID
        case .desktopTask(let request): return request.requestID
        case .connection(let operation): return operation.opID
        }
    }
}

struct BotServerRequest: Equatable {
    let id: String
    let method: String
    let sessionID: String
    let pending: BotPendingRequest?
    let promptGeneration: Int?

    init?(_ frame: BotJSON) {
        guard let id = frame["id"].text, !id.isEmpty,
              let method = frame["method"].text, !method.isEmpty,
              var params = frame["params"].fields,
              let sessionID = params["session_id"]?.text, !sessionID.isEmpty else { return nil }
        self.id = id
        self.method = method
        self.sessionID = sessionID
        promptGeneration = params["execution_generation"]?.integer
        if method == "approval" {
            pending = BotApprovalRequest(.object(params)).map(BotPendingRequest.approval)
        } else if method == "clarify" {
            params["request_id"] = .string(id)
            pending = BotQuestionRequest(.object(params)).map(BotPendingRequest.question)
        } else if let kind = BotCredentialRequest.Kind(rawValue: method) {
            pending = .credential(BotCredentialRequest(
                kind: kind, requestID: id,
                envVar: params["env_var"]?.text?.nonEmpty, prompt: params["prompt"]?.text?.nonEmpty,
                displayName: params["display_name"]?.text?.nonEmpty, origin: params["origin"]?.text?.nonEmpty,
                site: params["site"]?.text?.nonEmpty, hint: params["hint"]?.text?.nonEmpty
            ))
        } else if let kind = BotDesktopTaskRequest.Kind(rawValue: method) {
            pending = .desktopTask(BotDesktopTaskRequest(kind: kind, requestID: id))
        } else {
            pending = nil
        }
    }
}

struct BotPromptDeadline: Equatable {
    enum TimeLeft: Equatable {
        case minutes(Int)
        case underOneMinute
        case underThirtySeconds
    }

    private static let clockTolerance: TimeInterval = 2
    private static let boundaryTolerance: TimeInterval = 0.01
    private static let windowTolerance: TimeInterval = 1
    private static let longestHostWait: TimeInterval = 31_536_000

    let endsAt: Date

    init?(_ params: BotJSON, receivedAt: Date) {
        guard let opened = params["created_at"].number, let ends = params["deadline_at"].number,
              opened.isFinite, ends.isFinite, opened > 0, ends > opened,
              ["command", nil].contains(params["approval_kind"].text), params["optional"].flag != true else { return nil }
        let window = ends - opened
        guard window <= Self.longestHostWait + Self.windowTolerance else { return nil }
        if let timeout = params["timeout_s"].number, abs(timeout - window) > Self.windowTolerance { return nil }
        let remaining = params["remaining_s"].number ?? window
        guard remaining >= 0, remaining <= window + Self.windowTolerance,
              receivedAt.timeIntervalSince1970 >= ends - remaining - Self.clockTolerance else { return nil }
        endsAt = Date(timeIntervalSince1970: ends)
    }

    func timeLeft(at now: Date) -> TimeLeft? {
        let seconds = secondsLeft(at: now)
        guard seconds > 0 else { return nil }
        if seconds >= 60 { return .minutes(Int(seconds / 60)) }
        return seconds >= 30 ? .underOneMinute : .underThirtySeconds
    }

    func nextChange(after now: Date) -> Date? {
        switch timeLeft(at: now) {
        case .minutes(let minutes): return endsAt.addingTimeInterval(-60 * Double(minutes))
        case .underOneMinute: return endsAt.addingTimeInterval(-30)
        case .underThirtySeconds: return endsAt
        case nil: return nil
        }
    }

    private func secondsLeft(at now: Date) -> TimeInterval {
        endsAt.timeIntervalSince(now) - Self.boundaryTolerance
    }
}

struct BotApprovalRequest: Equatable {
    enum Choice: String, Equatable, CaseIterable {
        case once, session, always, deny
    }

    enum Target: Equatable {
        enum FolderAccess: String { case read, readWrite = "read_write" }

        case folder(path: String, access: FolderAccess?)
        case site(String)

        var name: String {
            switch self {
            case .folder(let path, _): return path
            case .site(let name): return name
            }
        }
    }

    struct ScheduleBatch: Equatable {
        struct Job: Equatable, Identifiable {
            let index: Int
            let name: String
            let summary: String

            var id: Int { index }
        }

        let jobs: [Job]
        let note: String?

        init?(_ json: BotJSON, description: String?) {
            if json == .null { return nil }
            let rows = json.list
            let repeated = Dictionary(grouping: (rows ?? []).compactMap { $0["index"].integer }, by: { $0 }).filter { $1.count > 1 }
            jobs = (rows ?? []).compactMap(Job.init).filter { repeated[$0.index] == nil }
            if let rows, rows.count == jobs.count, let last = jobs.last, let description,
               let listed = description.range(of: "\n\(last.index). \(last.summary)", options: .backwards) {
                note = String(description[listed.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            } else {
                note = description
            }
        }
    }

    let requestID: String
    let command: String?
    let consequence: String?
    let workingDirectory: String?
    let choices: [Choice]
    let patternKeys: [String]
    let toolName: String?
    let target: Target?
    let risk: String?
    let schedule: ScheduleBatch?
    let review: ApprovalReview?

    var scopeLine: AttributedString? {
        guard target == nil else { return nil }
        return ApprovalScope.line(
            keys: patternKeys, description: consequence, command: command, toolName: toolName,
            host: .hermes(offersSession: choices.contains(.session), offersAlways: choices.contains(.always))
        )
    }

    init?(_ json: BotJSON) {
        guard let id = json["request_id"].text, !id.isEmpty else { return nil }
        requestID = id
        command = json["command"].text?.nonEmpty
        consequence = json["description"].text?.nonEmpty
        workingDirectory = json["cwd"].text?.nonEmpty
        let keys = (json["pattern_keys"].list ?? []).compactMap { $0.text?.nonEmpty }
        patternKeys = keys.isEmpty ? json["pattern_key"].text?.nonEmpty.map { [$0] } ?? [] : keys
        toolName = json["tool_name"].text?.nonEmpty
        target = Self.target(json)
        risk = target == nil ? nil : json["risk"].text?.nonEmpty
        schedule = ScheduleBatch(json["jobs"], description: consequence)
        review = target == nil && schedule == nil ? ApprovalReview(json) : nil
        let offered: [Choice]
        let present = json.fields?["choices"]
        if let present, present.list == nil {
            offered = [.deny]
        } else if let list = present?.list {
            let known = list.compactMap { $0.text.flatMap(Choice.init(rawValue:)) }
            if known.isEmpty { offered = [.deny] }
            else { offered = known.contains(.deny) ? known : known + [.deny] }
        } else {
            var rebuilt: [Choice] = [.once]
            if json["smart_denied"].flag != true, json["allow_session"].flag != false {
                rebuilt.append(.session)
                if json["allow_permanent"].flag != false { rebuilt.append(.always) }
            }
            offered = rebuilt + [.deny]
        }
        choices = target == nil ? offered : offered.filter { $0 != .session }
    }

    private static func target(_ json: BotJSON) -> Target? {
        switch json["kind"].text {
        case "access":
            guard let path = verbatim(json["path"]) else { return nil }
            return .folder(path: path, access: json["access"].text.flatMap(Target.FolderAccess.init(rawValue:)))
        case "network":
            guard let host = verbatim(json["host"]) else { return nil }
            return .site(verbatim(json["label"]) ?? host)
        default:
            return nil
        }
    }

    private static func verbatim(_ json: BotJSON) -> String? {
        json.text?.nonEmpty == nil ? nil : json.text
    }
}

extension BotApprovalRequest.ScheduleBatch.Job {
    init?(_ json: BotJSON) {
        guard let index = json["index"].integer, index > 0 else { return nil }
        let name = json["name"].text?.nonEmpty, summary = json["summary"].text?.nonEmpty
        guard let title = name ?? summary else { return nil }
        self.init(index: index, name: title, summary: summary ?? "")
    }

    var details: String? {
        let quoted = "\"\(name)\" "
        let text = summary.hasPrefix(quoted) ? String(summary.dropFirst(quoted.count)) : summary
        return text == name ? nil : text.nonEmpty
    }
}

struct BotScheduleSelection: Equatable {
    let batch: BotApprovalRequest.ScheduleBatch
    var kept: Set<Int>

    init(_ batch: BotApprovalRequest.ScheduleBatch) {
        self.batch = batch
        kept = Set(batch.jobs.map(\.index))
    }

    mutating func toggle(_ index: Int) {
        guard batch.jobs.contains(where: { $0.index == index }) else { return }
        kept.formSymmetricDifference([index])
    }
}

struct BotQuestionRequest: Equatable {
    struct Choice: Identifiable, Equatable {
        static let recommendedSuffix = "(Recommended)"

        let id: Int
        let wireLabel: String
        let label: String
        let isRecommended: Bool

        init(id: Int, wireLabel: String) {
            self.id = id
            self.wireLabel = wireLabel
            let trimmed = wireLabel.trimmingCharacters(in: .whitespaces)
            isRecommended = trimmed.lowercased().hasSuffix(Self.recommendedSuffix.lowercased())
            label = isRecommended
                ? String(trimmed.dropLast(Self.recommendedSuffix.count)).trimmingCharacters(in: .whitespaces)
                : trimmed
        }
    }

    struct Question: Identifiable, Equatable {
        let wireID: String?
        let prompt: String
        let choices: [Choice]
        let allowsMultipleChoices: Bool
        let lockedAnswer: String?

        var id: String { wireID ?? "" }
        var isAnswered: Bool { lockedAnswer != nil }
    }

    let requestID: String
    let questions: [Question]

    var isBatch: Bool { questions.first?.wireID != nil }
    var unansweredCount: Int { questions.filter { !$0.isAnswered }.count }

    init?(_ json: BotJSON) {
        guard let id = json["request_id"].text, !id.isEmpty else { return nil }
        let locked = json["answers"]
        if let rows = json["questions"].list, !rows.isEmpty {
            let parsed: [Question] = rows.compactMap { row in
                guard let qid = row["qid"].text ?? row["id"].text, !qid.isEmpty,
                      let prompt = row["question"].text?.nonEmpty else { return nil }
                return Question(
                    wireID: qid, prompt: prompt, choices: Self.choices(row["choices"]),
                    allowsMultipleChoices: row["multi_select"].flag == true,
                    lockedAnswer: locked[qid].text
                )
            }
            guard !parsed.isEmpty else { return nil }
            requestID = id
            questions = parsed
            return
        }
        guard let prompt = json["question"].text?.nonEmpty else { return nil }
        requestID = id
        questions = [Question(
            wireID: nil, prompt: prompt, choices: Self.choices(json["choices"]),
            allowsMultipleChoices: json["multi_select"].flag == true, lockedAnswer: nil
        )]
    }

    private static func choices(_ json: BotJSON) -> [Choice] {
        (json.list ?? []).enumerated().compactMap { index, row in
            guard let label = row.text?.nonEmpty else { return nil }
            return Choice(id: index, wireLabel: label)
        }
    }
}

struct BotCredentialRequest: Equatable {
    enum Kind: String, Equatable, CaseIterable {
        case sudo, secret
        case vaultUnlock = "vault.unlock_prompt"
        case vaultSaveLogin = "vault.save_login"
        case vaultCode = "vault.code"

        var skipConsequence: String {
            switch self {
            case .sudo: return String(localized: "Skip to let the command fail instead.")
            case .secret: return String(localized: "Skip to continue without it.")
            case .vaultUnlock: return String(localized: "Skip to continue without unlocking it.")
            case .vaultSaveLogin: return String(localized: "Skip to continue without saving a login.")
            case .vaultCode: return String(localized: "Skip to continue without the code.")
            }
        }
    }

    let kind: Kind
    let requestID: String
    let envVar: String?
    let prompt: String?
    var displayName: String? = nil
    var origin: String? = nil
    var site: String? = nil
    var hint: String? = nil

    var title: String {
        switch kind {
        case .sudo: return String(localized: "Administrator password needed")
        case .secret: return String(localized: "Secret needed")
        case .vaultUnlock:
            guard let displayName else { return String(localized: "Unlock password manager") }
            return String(localized: "Unlock \(displayName)")
        case .vaultSaveLogin:
            guard let site else { return String(localized: "Save a login?") }
            return String(localized: "Save a login for \(site)?")
        case .vaultCode:
            guard let site else { return String(localized: "Verification code") }
            return String(localized: "Verification code for \(site)")
        }
    }

    var detail: String? {
        switch kind {
        case .sudo:
            return String(localized: "A command on this Mac needs an administrator password to run.")
        case .secret:
            return prompt ?? String(localized: "Hermes needs a secret value to carry on.")
        case .vaultCode:
            return hint
        case .vaultUnlock, .vaultSaveLogin:
            return nil
        }
    }

    var handling: String? {
        switch kind {
        case .sudo:
            return String(localized: "Sent to the host to run this command. Hermex never saves it.")
        case .secret:
            guard let envVar else {
                return String(localized: "Saved on the host. Hermex never saves it.")
            }
            return String(localized: "Saved on the host as \(envVar). Hermex never saves it.")
        case .vaultUnlock, .vaultSaveLogin, .vaultCode:
            return nil
        }
    }

    static func saveLoginValue(identifier: String, password: String) -> String? {
        let identifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, !password.isEmpty,
              let data = try? JSONEncoder().encode(["identifier": identifier, "password": password]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

struct BotDesktopTaskRequest: Equatable {
    enum Kind: String, Equatable, CaseIterable {
        case tour
        case terminalRead = "terminal.read"
        case windowRead = "window.read"
        case previewRead = "preview.read"
        case previewAct = "preview.act"

        var title: String {
            switch self {
            case .terminalRead: return String(localized: "Hermes is reading a terminal on the Mac.")
            case .windowRead: return String(localized: "Hermes is reading a window on the Mac.")
            case .previewRead: return String(localized: "Hermes is reading the preview pane on the Mac.")
            case .previewAct: return String(localized: "Hermes is using the preview pane on the Mac.")
            case .tour: return String(localized: "Hermes is running a tour in Hermes Desktop.")
            }
        }
    }

    let kind: Kind
    let requestID: String
}

struct BotConnectionOperation: Equatable {
    struct EnvField: Equatable, Identifiable {
        let name: String
        let isRequired: Bool
        let isSecret: Bool
        let defaultValue: String?
        let prompt: String?

        var id: String { name }

        func value(in values: [String: String]) -> String {
            values[name] ?? defaultValue ?? ""
        }

        init?(_ json: BotJSON) {
            guard let name = json["name"].text?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
            self.name = name
            isRequired = json["required"].flag ?? true
            isSecret = json["secret"].flag ?? true
            defaultValue = isSecret ? nil : json["default"].text?.nonEmpty
            prompt = json["prompt"].text?.nonEmpty
        }
    }

    struct Target: Equatable, Identifiable {
        enum Kind: String { case connector, mcp }
        enum Action: String { case authorize, connect, enable, install, reconnect }
        enum State: String {
            case pending, initiated, connected, skipped, failed, expired, unavailable
            case notConnected = "not_connected"
        }

        let name: String
        let kind: Kind?
        let action: Action?
        let state: State?
        let detail: String?
        let instructions: String?
        let discoveryError: String?
        let connectURL: URL?
        let requiredEnv: [EnvField]

        var id: String { name }

        init?(_ json: BotJSON) {
            guard let name = json["name"].text?.nonEmpty else { return nil }
            self.name = name
            kind = json["kind"].text.flatMap(Kind.init(rawValue:))
            action = json["action"].text.flatMap(Action.init(rawValue:))
            state = json["state"].text.flatMap(State.init(rawValue:))
            detail = json["detail"].text?.nonEmpty
            instructions = json["instructions"].text?.nonEmpty
            discoveryError = json["discovery_error"].text?.nonEmpty
            connectURL = json["connect_url"].text.flatMap(URL.init(string:))
            requiredEnv = (json["required_env"].list ?? []).compactMap(EnvField.init)
        }

        var canSkip: Bool {
            guard kind != nil, action != nil, let state else { return false }
            return [.pending, .initiated, .failed, .expired].contains(state)
        }

        var linkToOpen: URL? {
            guard kind == .connector, action != nil, state == .pending || state == .initiated,
                  let connectURL, connectURL.scheme?.lowercased() == "https" else { return nil }
            return connectURL
        }

        var finishesOnTheMac: Bool {
            guard kind == .mcp, action == .authorize || connectURL != nil, let state else { return false }
            return [.pending, .initiated, .failed].contains(state)
        }

        var canConnect: Bool {
            kind == .mcp && (action == .enable || action == .install) && connectURL == nil
                && (state == .pending || state == .failed)
        }

        func env(from values: [String: String]) -> [String: String] {
            requiredEnv.reduce(into: [:]) { env, field in
                let value = field.value(in: values).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { env[field.name] = value }
            }
        }

        func accepts(_ env: [String: String]) -> Bool {
            guard canConnect else { return false }
            let declared = Set(requiredEnv.map(\.name))
            return Set(env.keys).isSubset(of: declared) && !env.values.contains(where: \.isEmpty)
                && requiredEnv.allSatisfy { !$0.isRequired || env[$0.name] != nil }
        }
    }

    enum Answer: Equatable {
        case connect(target: String, env: [String: String])
        case skip(target: String)
        case continueWithout

        func isOffered(by operation: BotConnectionOperation) -> Bool {
            switch self {
            case .continueWithout: return true
            case .skip(let name): return operation.targets.first { $0.name == name }?.canSkip == true
            case .connect(let name, let env):
                return operation.targets.first { $0.name == name }?.accepts(env) == true
            }
        }

        var result: BotJSON {
            switch self {
            case .connect(let name, let env):
                var row: [String: BotJSON] = ["name": .string(name), "status": .string("approved")]
                if !env.isEmpty { row["env"] = .object(env.mapValues(BotJSON.string)) }
                return .object(["targets": .array([.object(row)])])
            case .skip(let name):
                return .object(["targets": .array([.object(["name": .string(name), "status": .string("skipped")])])])
            case .continueWithout:
                return .object(["settled_by": .string("continue")])
            }
        }
    }

    let opID: String
    let seq: Int
    let deadline: Date
    let isSettled: Bool
    let targets: [Target]

    init?(_ json: BotJSON) {
        guard let opID = json["op_id"].text, !opID.isEmpty, let seq = json["seq"].integer,
              let deadline = json["deadline_at"].number, deadline.isFinite, deadline > 0 else { return nil }
        var seen = Set<String>()
        let targets = (json["targets"].list ?? []).compactMap(Target.init).filter { seen.insert($0.name).inserted }
        guard !targets.isEmpty else { return nil }
        self.opID = opID
        self.seq = seq
        self.deadline = Date(timeIntervalSince1970: deadline)
        isSettled = json["settled"].flag == true
        self.targets = targets
    }

    func applying(_ frame: BotConnectionOperation) -> BotConnectionOperation {
        frame.opID == opID && frame.seq > seq ? frame : self
    }

    static func minutesLeft(until deadline: Date, now: Date) -> Int {
        max(1, Int((deadline.timeIntervalSince(now) / 60).rounded(.up)))
    }
}

struct BotQuestionAnswer: Equatable {
    let questionID: String?
    let text: String

    init(questionID: String?, selections: [String]) {
        self.questionID = questionID
        let data = try? JSONSerialization.data(withJSONObject: selections)
        text = data.map { String(decoding: $0, as: UTF8.self) } ?? selections.joined(separator: ", ")
    }

    init(questionID: String?, text: String) {
        self.questionID = questionID
        self.text = text
    }
}

struct BotRequestResolution: Equatable {
    enum Outcome: Equatable {
        case answered
        case alreadyResolved
        case uncertain
    }

    let requestID: String
    let outcome: Outcome

    var blocksFurtherAnswers: Bool { outcome != .uncertain }

    var message: String {
        switch outcome {
        case .answered, .alreadyResolved: return String(localized: "This request was already answered or has expired.")
        case .uncertain: return String(localized: "Answer outcome unknown. Check Hermes Desktop before answering again.")
        }
    }
}

struct BotRequestWithdrawal: Equatable {
    struct Envelope: Equatable {
        let id: String
        let method: String
    }

    enum Family: Equatable {
        case approval, question
        case other

        init?(method: String) {
            switch method {
            case "approval": self = .approval
            case "clarify": self = .question
            case "tour", "terminal.read", "window.read", "preview.read", "preview.act": return nil
            default: self = .other
            }
        }
    }

    enum Reason: Equatable {
        case timeout
        case stopped
        case shutdown
        case other

        init?(_ wire: String?) {
            switch wire?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" {
            case "", "resolved": return nil
            case "timeout": self = .timeout
            case "interrupted", "session_closed": self = .stopped
            case "shutdown": self = .shutdown
            default: self = .other
            }
        }
    }

    let family: Family
    let reason: Reason

    init(family: Family, reason: Reason) {
        self.family = family
        self.reason = reason
    }

    init?(method: String, reason: String?) {
        guard let family = Family(method: method), let reason = Reason(reason) else { return nil }
        self.init(family: family, reason: reason)
    }

    var message: String {
        switch (family, reason) {
        case (.approval, .timeout): return String(localized: "Approval timed out, so it didn't run.")
        case (.approval, .stopped): return String(localized: "Approval withdrawn because the work stopped.")
        case (.approval, .shutdown): return String(localized: "Approval withdrawn because Hermes shut down.")
        case (.approval, .other): return String(localized: "Approval withdrawn.")
        case (.question, .timeout): return String(localized: "Question timed out. Hermes carried on without an answer.")
        case (.question, .stopped): return String(localized: "Question withdrawn because the work stopped.")
        case (.question, .shutdown): return String(localized: "Question withdrawn because Hermes shut down.")
        case (.question, .other): return String(localized: "Question withdrawn.")
        case (.other, .timeout): return String(localized: "Request timed out. Hermes carried on without it.")
        case (.other, .stopped): return String(localized: "Request withdrawn because the work stopped.")
        case (.other, .shutdown): return String(localized: "Request withdrawn because Hermes shut down.")
        case (.other, .other): return String(localized: "Request withdrawn.")
        }
    }

    var systemImage: String { reason == .timeout ? "clock" : "stop.circle" }
    var allowsAskingAgain: Bool { family == .approval && reason == .timeout }
}
