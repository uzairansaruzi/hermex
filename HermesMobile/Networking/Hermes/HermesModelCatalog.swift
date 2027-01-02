import Foundation

struct HermesModelCatalog {
    static let effortLevels = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    let groups: [ModelCatalogGroup]
    let active: ModelCatalogOption?
    let capabilities: [ModelFavoriteKey: BotJSON]

    init(_ payload: BotJSON) {
        var seenProviders = Set<String>()
        var capabilities: [ModelFavoriteKey: BotJSON] = [:]
        var aliased: [ModelFavoriteKey: BotJSON] = [:]
        groups = (payload["providers"].list ?? []).compactMap { row in
            guard let provider = row["slug"].text, !provider.isEmpty,
                  seenProviders.insert(provider).inserted else { return nil }
            var seenModels = Set<String>()
            let unavailable = Set((row["unavailable_models"].list ?? []).compactMap(\.text))
            let options = (row["models"].list ?? []).compactMap { value -> ModelCatalogOption? in
                guard row["authenticated"].flag != false, let id = value.text, !id.isEmpty,
                      !unavailable.contains(id), seenModels.insert(id).inserted else { return nil }
                let option = ModelCatalogOption(id: id, displayName: id, providerID: provider)
                capabilities[option.favoriteKey] = row["capabilities"][id]
                for alias in (row["aliases"].list ?? []).compactMap(\.text) {
                    let key = ModelFavoriteKey(modelID: id, providerID: alias)
                    if aliased[key] == nil { aliased[key] = row["capabilities"][id] }
                }
                return option
            }
            guard !options.isEmpty else { return nil }
            return ModelCatalogGroup(id: provider, name: row["name"].text ?? row["label"].text ?? provider,
                                     providerID: provider, models: options)
        }
        self.capabilities = capabilities.merging(aliased) { listed, _ in listed }
        if let id = payload["model"].text, !id.isEmpty {
            active = ModelCatalogOption(id: id, displayName: id, providerID: payload["provider"].text)
        } else { active = nil }
    }

    static func sessionModelValue(_ option: ModelCatalogOption) -> String? {
        func safe(_ value: String) -> Bool {
            !value.isEmpty && !value.contains(where: { $0.isWhitespace })
                && !value.contains("--") && !value.contains(where: { "‒–—―".contains($0) })
        }
        guard safe(option.id), let provider = option.providerID, safe(provider) else { return nil }
        return "\(option.id) --provider \(provider) --session"
    }
}

struct HermesFallbackEntry: Identifiable, Equatable, Sendable {
    let id: Int
    let model: String?
    let provider: String?
    let isManual: Bool
    let saved: BotJSON?

    fileprivate init(id: Int, row: BotJSON, keepsSaved: Bool, known: Set<String>? = nil) {
        func name(_ key: String) -> String? { row[key].routeName.flatMap { known?.contains($0) == false ? nil : $0 } }
        self.id = id
        model = name("model")
        provider = name("provider")
        isManual = row.fields.map { Set($0.keys) } != ["provider", "model"] || model == nil || provider == nil
        saved = keepsSaved ? row : nil
    }

    init?(id: Int, option: ModelCatalogOption) {
        guard let provider = option.providerID else { return nil }
        self.init(id: id, row: .object(["provider": .string(provider), "model": .string(option.id)]), keepsSaved: true)
        if isManual { return nil }
    }

    func names(_ option: ModelCatalogOption) -> Bool {
        saved?.endpoint.isEmpty != false && option.matchesSelection(modelID: model, providerID: provider)
    }

    static func list(_ value: BotJSON, keepsSaved: Bool, known: Set<String>? = nil) -> [HermesFallbackEntry] {
        let rows = value.list ?? (value.isBlankFallback ? [] : [value])
        return rows.enumerated().map { HermesFallbackEntry(id: $0.offset, row: $0.element, keepsSaved: keepsSaved, known: known) }
    }
}

struct HermesModelRouting: Equatable, Sendable {
    enum Edit: Equatable, Sendable {
        case fallbacks([BotJSON])
        case delegatedModel(id: String, provider: String)
        case inheritDelegatedModel
        case delegatedFallbacks(off: Bool)

        var config: [String: BotJSON] {
            switch self {
            case .fallbacks(let list): ["fallback_providers": .array(list)]
            case .delegatedModel(let id, let provider): Self.delegation(["model": .string(id), "provider": .string(provider)])
            case .inheritDelegatedModel: Self.delegation(["model": .string(""), "provider": .string("")])
            case .delegatedFallbacks(let off): Self.delegation(["fallback_providers": off ? .array([]) : .null])
            }
        }

        var concernsFallbacks: Bool { if case .fallbacks = self { true } else { false } }

        private static func delegation(_ fields: [String: BotJSON]) -> [String: BotJSON] { ["delegation": .object(fields)] }
    }

    struct Delegation: Equatable, Sendable {
        enum Fallbacks: Equatable, Sendable {
            case inherited, off, own([HermesFallbackEntry])
        }

        let model: String?
        let provider: String?
        let fallbacks: Fallbacks
        let isCustom: Bool
        let hasEndpoint: Bool

        fileprivate static let withheld = Delegation(.bool(false))

        var isSeparate: Bool { model != nil || provider != nil || hasEndpoint }

        fileprivate init(_ value: BotJSON) {
            model = value["model"].routeName
            provider = value["provider"].routeName
            let isReadable = (value == .null || value.fields != nil)
                && ["model", "provider"].allSatisfy { value[$0].isBlankText || value[$0].routeName != nil }
                && (value["backend"].isBlankText || value["backend"].text != nil)
                && value["profile"].isBlankText && value["fallback_providers"].isUsableChain
            isCustom = !isReadable || value["backend"].filledText.map { $0.lowercased() != "default" } ?? false
            hasEndpoint = ["base_url", "api_key", "api", "key_env", "api_key_env", "api_mode"].contains {
                ![.null, .string("")].contains(value[$0])
            }
            fallbacks = switch value["fallback_providers"] {
            case .null: .inherited
            case .array([]): .off
            case let list: .own(HermesFallbackEntry.list(list, keepsSaved: false))
            }
        }

        fileprivate func runs(like other: Delegation, allowingHiddenNames: Bool = false) -> Bool {
            func agrees(_ name: String?, _ active: String?) -> Bool { name == active || allowingHiddenNames && name == nil }
            let sameFallbacks = switch (fallbacks, other.fallbacks) {
            case (.inherited, .inherited), (.off, .off): true
            case (.own(let mine), .own(let theirs)):
                mine.count == theirs.count && zip(mine, theirs).allSatisfy {
                    agrees($0.model, $1.model) && agrees($0.provider, $1.provider)
                }
            default: false
            }
            return sameFallbacks && model == other.model && provider == other.provider
                && hasEndpoint == other.hasEndpoint && isCustom == other.isCustom
        }
    }

    let fallbacks: [HermesFallbackEntry]
    let canEditFallbacks: Bool
    let delegation: Delegation
    let canEditDelegation: Bool

    init(saved: [String: BotJSON], effective: [String: BotJSON]) {
        let isSavedCopy = BotJSON.object(saved).isSavedForm(of: .object(effective))
        let list = saved["fallback_providers"] ?? .null
        let rows = Self.chain(saved), activeRows = Self.chain(effective)
        let entries = HermesFallbackEntry.list(.array(rows), keepsSaved: false)
        let active = HermesFallbackEntry.list(.array(activeRows), keepsSaved: false)
        let isActive = entries.map { [$0.provider, $0.model] } == active.map { [$0.provider, $0.model] }
        canEditFallbacks = isSavedCopy && isActive && rows.map(\.endpoint) == activeRows.map(\.endpoint)
            && (saved["fallback_model"] ?? .null).isBlankFallback
            && (list == .null || list.list?.allSatisfy(\.isSafeFallback) == true)
        let known = Set(entries.flatMap { [$0.model, $0.provider].compactMap { $0 } })
        fallbacks = canEditFallbacks ? HermesFallbackEntry.list(.array(rows), keepsSaved: true)
            : isActive || ["fallback_providers", "fallback_model"].contains { saved[$0]?.namesPlaceholder == true } ? entries
            : HermesFallbackEntry.list(.array(activeRows), keepsSaved: false, known: known)

        let savedBlock = saved["delegation"] ?? .null, activeBlock = effective["delegation"] ?? .null
        let savedDelegation = Delegation(savedBlock)
        let activeDelegation = Delegation(activeBlock)
        let runsAsSaved = savedDelegation.runs(like: activeDelegation)
        delegation = savedDelegation.runs(like: activeDelegation, allowingHiddenNames: true) ? savedDelegation : .withheld
        canEditDelegation = isSavedCopy && runsAsSaved && !savedDelegation.isCustom && !savedDelegation.hasEndpoint
            && Self.endpoints(savedBlock) == Self.endpoints(activeBlock)
            && ![savedBlock, activeBlock].contains { $0["request_overrides"].carriesCredential }
    }

    func canApply(_ edit: Edit) -> Bool {
        switch edit {
        case .fallbacks(let list): canEditFallbacks && list.allSatisfy(\.isSafeFallback)
        case .delegatedModel(let id, let provider):
            canEditDelegation && BotJSON.string(id).routeName == id && BotJSON.string(provider).routeName == provider
        case .inheritDelegatedModel: canEditDelegation
        case .delegatedFallbacks: if case .own = delegation.fallbacks { false } else { canEditDelegation }
        }
    }

    func matches(_ base: HermesModelRouting, for edit: Edit) -> Bool {
        if case .fallbacks = edit { fallbacks == base.fallbacks } else { delegation == base.delegation }
    }

    func holds(_ edit: Edit) -> Bool {
        guard canApply(edit) else { return false }
        return switch edit {
        case .fallbacks(let list): fallbacks.compactMap(\.saved) == list
        case .delegatedModel(let id, let provider): delegation.model == id && delegation.provider == provider
        case .inheritDelegatedModel: !delegation.isSeparate
        case .delegatedFallbacks(let off): delegation.fallbacks == (off ? .off : .inherited)
        }
    }

    private static func endpoints(_ delegation: BotJSON) -> [String] {
        (delegation["fallback_providers"].list ?? []).map(\.endpoint)
    }

    private static func chain(_ config: [String: BotJSON]) -> [BotJSON] {
        func rows(_ key: String) -> [BotJSON] {
            let value = config[key] ?? .null
            return value.list ?? (value.isBlankFallback ? [] : [value])
        }
        let current = rows("fallback_providers")
        let older = rows("fallback_model").filter { row in
            !current.contains { $0.route == row.route }
        }
        return current + older
    }
}

@MainActor struct HermesModelRoutingClient {
    let http: HermesConnection

    func read(profile: String) async throws -> HermesModelRouting {
        guard profile.lowercased() != "current" else { throw BotFailure.unsupported }
        async let saved = config(profile: profile, includeDefaults: false)
        async let effective = config(profile: profile, includeDefaults: true)
        return try await HermesModelRouting(saved: saved, effective: effective)
    }

    func save(_ edit: HermesModelRouting.Edit, profile: String, validateDispatch: @escaping @MainActor () throws -> Void) async throws {
        _ = try HermesConnection.accepted(try await http.answer(.setModelRouting(edit, profile: profile),
                                                                validateDispatch: validateDispatch))
    }

    private func config(profile: String, includeDefaults: Bool) async throws -> [String: BotJSON] {
        guard let fields = try await http.json(.config(profile: profile, includeDefaults: includeDefaults)).fields else {
            throw BotFailure.unsupported
        }
        return fields
    }
}

private extension JSONValue {
    var filledText: String? {
        text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    func isSavedForm(of effective: JSONValue) -> Bool {
        if let mine = fields, let theirs = effective.fields {
            return theirs.contains { key, value in mine[key]?.isSavedForm(of: value) ?? true }
        }
        if let mine = list, let theirs = effective.list {
            return zip(mine, theirs).contains { $0.isSavedForm(of: $1) }
        }
        return text?.contains("${") == true && effective.text?.contains("${") == false
    }

    var isBlankText: Bool { self == .null || text != nil && filledText == nil }

    var isBlankFallback: Bool { isBlankText || self == .array([]) || self == .object([:]) }

    var routeName: String? {
        filledText.flatMap { name in
            Self.isMasked(name) || Self.looksSecret(name) || name.contains("://") || name.contains("${") ? nil : name
        }
    }

    var namesPlaceholder: Bool {
        (list ?? [self]).contains { row in ["model", "provider"].contains { row[$0].text?.contains("${") == true } }
    }

    var isSafeFallback: Bool {
        canReturnToHost && ["model", "provider"].allSatisfy { self[$0].routeName != nil }
    }

    var isUsableChain: Bool {
        guard self != .null else { return true }
        return list?.allSatisfy { row in ["model", "provider"].allSatisfy { row[$0].filledText != nil } } == true
    }

    var endpoint: String {
        String((self["base_url"].filledText ?? "").reversed().drop { $0 == "/" }.reversed())
    }

    var route: [String] {
        ["provider", "model"].map { self[$0].filledText?.lowercased() ?? "" } + [endpoint.lowercased()]
    }

    var carriesCredential: Bool {
        if let fields {
            return fields.contains { key, value in
                key != "prompt_cache_key" && (Self.namesHeaders(key) || Self.namesSecret(key)) && !value.isBlankFallback
                    || value.carriesCredential
            }
        }
        return list?.contains(where: \.carriesCredential) ?? !canReturnToHost
    }

    var canReturnToHost: Bool {
        switch self {
        case .object(let fields): fields.allSatisfy { key, value in
            if Self.namesHeaders(key) { value.fields?.values.allSatisfy(\.isSecretReference) ?? value.isSecretReference }
            else if Self.namesSecret(key) { value.isSecretReference }
            else { value.canReturnToHost }
        }
        case .array(let values): values.allSatisfy(\.canReturnToHost)
        case .string(let text): !Self.isMasked(text) && !Self.looksSecret(text) && !Self.isCredentialURL(text)
        case .number(let number): abs(number) < 9_007_199_254_740_992
        case .bool, .null: true
        }
    }

    private var isSecretReference: Bool {
        switch self {
        case .null, .string(""), .bool: true
        case .string(let text): text.wholeMatch(of: /(?:[A-Za-z]+ )?\$\{[A-Za-z_][A-Za-z0-9_]*\}/) != nil
        case .array(let values): values.allSatisfy(\.isSecretReference)
        case .object, .number: false
        }
    }

    private static func namesHeaders(_ key: String) -> Bool { key.lowercased().hasSuffix("headers") }

    private static func namesSecret(_ key: String) -> Bool {
        let key = key.lowercased().filter(\.isLetter)
        return key == "api" || ["key", "token", "secret", "password", "passwd", "authorization", "bearer", "jwt", "cookie",
                                "credential", "credentials"].contains(where: key.hasSuffix)
    }

    private static func isMasked(_ text: String) -> Bool {
        ["***", "...", "…"].contains(where: text.contains) || text.contains(/(?:^|[^A-Za-z])redacted/.ignoresCase())
    }

    private static func looksSecret(_ text: String) -> Bool {
        text.contains(/(?:^|[^A-Za-z0-9])(?:sk-|ctx7sk-|gh[oprsu]_|github_pat_|xapp-|xox[abprs]-|AIza|GOCSPX-|ya29\.|AQ\.|1\/\/0|pplx-|fal_|fc-|bb_live_|gAAAA|AKIA|[rs]k_|SG\.|hf_|r8_|npm_|pypi-|do[op]_v1_|am_|tvly-|eyJ|exa_|gsk_|syt_|retaindb_|hsk-|mem0_|brv_|ntn_|fpk_|gl[a-z]{2,5}-|GR1348941|gl(?:sa|c)_|pk-lf-)[A-Za-z0-9_.\-]*?[A-Za-z0-9]{10}/.ignoresCase())
            || text.contains(/(?:^|[^A-Za-z0-9])(?:xai-|fw[\-_])[A-Za-z0-9]{30}/.ignoresCase())
            || text.contains(/(?:^|[^A-Za-z0-9])[A-Fa-f0-9]{32}/)
    }

    private static func isCredentialURL(_ text: String) -> Bool {
        guard text.contains("://") else { return false }
        guard let parts = URLComponents(string: text.replacing(/\$\{[A-Za-z_][A-Za-z0-9_]*\}/, with: "x")) else { return true }
        return parts.user != nil || parts.password != nil || parts.query != nil
    }
}
