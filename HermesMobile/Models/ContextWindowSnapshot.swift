import Foundation

struct ContextWindowSnapshot: Decodable, Equatable {
    let contextLength: Int?
    let thresholdTokens: Int?
    let lastPromptTokens: Int?
    let inputTokens: Int?
    let outputTokens: Int?
    let estimatedCost: Double?
    let tokensPerSecond: Double?

    enum CodingKeys: String, CodingKey {
        case contextLength = "context_length"
        case thresholdTokens = "threshold_tokens"
        case lastPromptTokens = "last_prompt_tokens"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case estimatedCost = "estimated_cost"
        case tokensPerSecond = "tps"
    }

    init(
        contextLength: Int?,
        thresholdTokens: Int?,
        lastPromptTokens: Int?,
        inputTokens: Int?,
        outputTokens: Int?,
        estimatedCost: Double?,
        tokensPerSecond: Double? = nil
    ) {
        self.contextLength = contextLength
        self.thresholdTokens = thresholdTokens
        self.lastPromptTokens = lastPromptTokens
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimatedCost = estimatedCost
        self.tokensPerSecond = tokensPerSecond
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contextLength = container.decodeLossyIntIfPresent(forKey: .contextLength)
        thresholdTokens = container.decodeLossyIntIfPresent(forKey: .thresholdTokens)
        lastPromptTokens = container.decodeLossyIntIfPresent(forKey: .lastPromptTokens)
        inputTokens = container.decodeLossyIntIfPresent(forKey: .inputTokens)
        outputTokens = container.decodeLossyIntIfPresent(forKey: .outputTokens)
        estimatedCost = container.decodeLossyDoubleIfPresent(forKey: .estimatedCost)
        tokensPerSecond = container.decodeLossyDoubleIfPresent(forKey: .tokensPerSecond)
    }

    var tokensUsed: Int? {
        lastPromptTokens ?? inputTokens
    }

    var percentage: Double? {
        guard let used = tokensUsed, let total = contextLength, total > 0 else { return nil }
        return Double(used) / Double(total)
    }

    func replacingTokensUsed(_ tokens: Int?) -> ContextWindowSnapshot {
        guard let tokens else { return self }

        return ContextWindowSnapshot(
            contextLength: contextLength,
            thresholdTokens: thresholdTokens,
            lastPromptTokens: tokens,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            estimatedCost: estimatedCost,
            tokensPerSecond: tokensPerSecond
        )
    }
}

enum ContextWindowFormatter {
    static func compactIndicator(from snapshot: ContextWindowSnapshot) -> String? {
        guard let used = snapshot.tokensUsed, let total = snapshot.contextLength, total > 0 else {
            return nil
        }
        guard used >= 0, let pct = Int(exactly: (Double(used) / Double(total) * 100).rounded(.towardZero)) else { return nil }
        return String(localized: "\(pct)% context")
    }

    static func tokensLabel(from snapshot: ContextWindowSnapshot) -> String {
        guard let used = snapshot.tokensUsed, used >= 0, let total = snapshot.contextLength, total > 0 else {
            return String(localized: "Unavailable")
        }
        return "\(formatTokens(used)) / \(formatTokens(total))"
    }

    static func inputTokensLabel(from snapshot: ContextWindowSnapshot) -> String {
        guard let tokens = snapshot.inputTokens else { return String(localized: "Unavailable") }
        return formatTokens(tokens)
    }

    static func outputTokensLabel(from snapshot: ContextWindowSnapshot) -> String {
        guard let tokens = snapshot.outputTokens else { return String(localized: "Unavailable") }
        return formatTokens(tokens)
    }

    static func thresholdLabel(from snapshot: ContextWindowSnapshot) -> String {
        guard let threshold = snapshot.thresholdTokens, threshold > 0 else {
            return String(localized: "Unavailable")
        }
        return formatTokens(threshold)
    }

    static func costLabel(from snapshot: ContextWindowSnapshot) -> String {
        guard let cost = snapshot.estimatedCost else {
            return String(localized: "Unavailable")
        }
        return cost.formattedCost()
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        } else {
            return "\(count)"
        }
    }
}

extension Double {
    func formattedCost(collapsingZeroCents: Bool = false) -> String {
        if collapsingZeroCents && self == 0 {
            return "$0.00"
        }
        return String(format: "$%.4f", self)
    }
}

struct HermesContextBreakdown: Equatable {
    struct Category: Equatable, Identifiable {
        let id: String
        let label: String
        let tokens: Int
    }

    struct ContextFile: Equatable, Identifiable {
        let id: Int
        let label: String
        let tokens: Int
        let isLoaded: Bool
    }

    let categories: [Category]
    let estimatedTotal: Int
    let files: [ContextFile]
    let snapshot: ContextWindowSnapshot?
    let isEstimated: Bool

    init(reply: BotJSON) {
        categories = (reply["categories"].list ?? []).compactMap { row in
            guard let id = row["id"].text, !id.isEmpty, let tokens = row["tokens"].integer, tokens >= 0 else { return nil }
            return Category(id: id, label: row["label"].text.flatMap { $0.isEmpty ? nil : $0 } ?? id, tokens: tokens)
        }
        estimatedTotal = reply["estimated_total"].integer ?? categories.map(\.tokens).reduce(0, +)
        let fileRows = (reply["context_files"].list ?? []).filter { $0["label"].text?.isEmpty == false }
        files = fileRows.enumerated().map { index, row in
            ContextFile(id: index, label: row["label"].text ?? "", tokens: max(row["est_tokens"].integer ?? 0, 0),
                        isLoaded: row["loaded"].flag != false)
        }
        snapshot = HermesChatTurnCoordinator.contextWindow(reply)
        isEstimated = reply["context_estimated"].flag == true
    }
}
