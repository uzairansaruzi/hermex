import Foundation

struct CronRunHistoryResponse: Decodable, Equatable {
    let runs: [CronRunHistoryItem]
    let total: Int?

    enum CodingKeys: String, CodingKey {
        case runs
        case total
    }

    init(runs: [CronRunHistoryItem], total: Int?) {
        self.runs = runs
        self.total = total
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.decodeLossyIntIfPresent(forKey: .total)
        runs = container.decodeRowsIfPresent(forKey: .runs) ?? []
    }
}

struct CronRunHistoryItem: Decodable, Equatable, Identifiable {
    var id: String { filename }

    var filename: String
    let size: Int?
    let modified: Date?
    var startedAt: Date?
    var isRunning = false
    var scriptOutput: String?
    var recordedOutcome: CronRunOutcome?
    var executionID: String?
    var evidence: Set<String> = []
    var isLedgerRow = false
    let usage: CronRunUsage

    var date: Date? { startedAt ?? modified }

    var isScriptOutputCut: Bool {
        guard let scriptOutput, scriptOutput.hasSuffix("…") else { return false }
        return (179...180).contains(scriptOutput.unicodeScalars.count)
    }

    enum CodingKeys: String, CodingKey {
        case filename
        case size
        case modified
        case usage
    }

    init(filename: String, size: Int? = nil, modified: Date? = nil, usage: CronRunUsage = CronRunUsage()) {
        self.filename = filename
        self.size = size
        self.modified = modified
        self.usage = usage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        guard let filename = container.decodeLossyStringIfPresent(forKey: .filename),
              !filename.isEmpty
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .filename,
                in: container,
                debugDescription: "Cron run is missing a filename"
            )
        }

        self.filename = filename
        size = container.decodeLossyIntIfPresent(forKey: .size)
        modified = container.decodeLossyDoubleIfPresent(forKey: .modified)
            .flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
        usage = ((try? container.decodeIfPresent(CronRunUsage.self, forKey: .usage)) ?? nil) ?? CronRunUsage()
    }
}

struct CronRunUsage: Decodable, Equatable {
    let model: String?
    let estimatedCostUsd: Double?
    let durationSeconds: Double?
    let totalTokens: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case estimatedCostUsd
        case durationSeconds
        case totalTokens
    }

    init(
        model: String? = nil,
        estimatedCostUsd: Double? = nil,
        durationSeconds: Double? = nil,
        totalTokens: Int? = nil
    ) {
        self.model = model
        self.estimatedCostUsd = estimatedCostUsd
        self.durationSeconds = durationSeconds
        self.totalTokens = totalTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = container.decodeLossyStringIfPresent(forKey: .model)
        estimatedCostUsd = container.decodeLossyDoubleIfPresent(forKey: .estimatedCostUsd)
        durationSeconds = container.decodeLossyDoubleIfPresent(forKey: .durationSeconds)
        totalTokens = container.decodeLossyIntIfPresent(forKey: .totalTokens)
    }
}

struct CronRunDetailResponse: Decodable, Equatable {
    let content: String?
    let snippet: String?

    enum CodingKeys: String, CodingKey {
        case content
        case snippet
    }

    init(content: String?, snippet: String?) {
        self.content = content
        self.snippet = snippet
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try? container.decodeIfPresent(String.self, forKey: .content)
        snippet = try? container.decodeIfPresent(String.self, forKey: .snippet)
    }
}

enum CronRunEvidence {
    static func row(_ id: String) -> String { "row:\(id)" }
    static func execution(_ id: String) -> String { "execution:\(id)" }
    static func ran(_ date: Date?) -> String? { milliseconds(date).map { "ran:\($0)" } }
    static func finished(_ date: Date?) -> String? { milliseconds(date).map { "finished:\($0)" } }

    private static func milliseconds(_ date: Date?) -> Int64? {
        guard let seconds = date?.timeIntervalSince1970, seconds > 0, seconds < 1e11 else { return nil }
        return Int64((seconds * 1000 + 0.0005).rounded(.down))
    }
}

enum TaskFailure: Equatable {
    case run(String?)
    case delivery(String?)

    var reason: String? {
        switch self {
        case .run(let reason), .delivery(let reason): reason
        }
    }
}

enum CronRunOutcome: Equatable {
    case running, completed
    case failed(String?)
    case deliveryFailed(String?)
    case stopped(String?)
    case missed(String?)

    init(_ failure: TaskFailure) {
        switch failure {
        case .run(let reason): self = .failed(reason)
        case .delivery(let reason): self = .deliveryFailed(reason)
        }
    }

    var failure: TaskFailure? {
        switch self {
        case .failed(let reason): .run(reason)
        case .deliveryFailed(let reason): .delivery(reason)
        case .running, .completed, .stopped, .missed: nil
        }
    }

    init?(hostTitle: String?) {
        guard let hostTitle, let separator = hostTitle.range(of: " · ") else { return nil }
        let reason = String(hostTitle[separator.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let given = reason.isEmpty ? nil : reason
        switch hostTitle[..<separator.lowerBound] {
        case "COMPLETED": self = .completed
        case "FAILED": self = .failed(given)
        case "CANCELLED": self = .stopped(given)
        case "MISSED": self = .missed(given)
        default: return nil
        }
    }
}
