import Foundation

struct ProviderQuotaResponse: Decodable, Equatable, Sendable {
    let displayName: String?
    let status: String?
    let quota: ProviderQuotaCredits?
    let accountLimits: ProviderAccountLimits?

    enum CodingKeys: String, CodingKey {
        case displayName
        case status
        case quota
        case accountLimits
    }

    init(
        displayName: String? = nil,
        status: String? = nil,
        quota: ProviderQuotaCredits? = nil,
        accountLimits: ProviderAccountLimits? = nil
    ) {
        self.displayName = displayName
        self.status = status
        self.quota = quota
        self.accountLimits = accountLimits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayName = container.decodeLossyStringIfPresent(forKey: .displayName)
        status = container.decodeLossyStringIfPresent(forKey: .status)
        quota = (try? container.decodeIfPresent(ProviderQuotaCredits.self, forKey: .quota)) ?? nil
        accountLimits = (try? container.decodeIfPresent(ProviderAccountLimits.self, forKey: .accountLimits)) ?? nil
    }
}

struct ProviderQuotaCredits: Decodable, Equatable, Sendable {
    let limitRemaining: Double?
    let usage: Double?
    let limit: Double?

    enum CodingKeys: String, CodingKey {
        case limitRemaining
        case usage
        case limit
    }

    init(limitRemaining: Double? = nil, usage: Double? = nil, limit: Double? = nil) {
        self.limitRemaining = limitRemaining
        self.usage = usage
        self.limit = limit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limitRemaining = container.decodeLossyDoubleIfPresent(forKey: .limitRemaining)
        usage = container.decodeLossyDoubleIfPresent(forKey: .usage)
        limit = container.decodeLossyDoubleIfPresent(forKey: .limit)
    }
}

struct ProviderAccountLimits: Decodable, Equatable, Sendable {
    let plan: String?
    let available: Bool?
    let fetchedAt: String?
    let windows: [ProviderQuotaWindow]?

    enum CodingKeys: String, CodingKey {
        case plan
        case available
        case fetchedAt
        case windows
    }

    init(
        plan: String? = nil,
        available: Bool? = nil,
        fetchedAt: String? = nil,
        windows: [ProviderQuotaWindow]? = nil
    ) {
        self.plan = plan
        self.available = available
        self.fetchedAt = fetchedAt
        self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plan = container.decodeLossyStringIfPresent(forKey: .plan)
        available = container.decodeLossyBoolIfPresent(forKey: .available)
        fetchedAt = container.decodeLossyStringIfPresent(forKey: .fetchedAt)
        windows = (try? container.decodeIfPresent([ProviderQuotaWindow].self, forKey: .windows)) ?? nil
    }
}

struct ProviderQuotaWindow: Decodable, Equatable, Sendable {
    let label: String?
    let remainingPercent: Double?
    let resetAt: String?

    enum CodingKeys: String, CodingKey {
        case label
        case remainingPercent
        case resetAt
    }

    init(
        label: String? = nil,
        remainingPercent: Double? = nil,
        resetAt: String? = nil
    ) {
        self.label = label
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = container.decodeLossyStringIfPresent(forKey: .label)
        remainingPercent = container.decodeLossyDoubleIfPresent(forKey: .remainingPercent)
        resetAt = container.decodeLossyStringIfPresent(forKey: .resetAt)
    }
}

extension APIClient {
    func providerQuota(provider: String, refresh: Bool = false) async throws -> ProviderQuotaResponse {
        try await send(endpoint: .providerQuota(provider: provider, refresh: refresh), method: "GET")
    }
}
