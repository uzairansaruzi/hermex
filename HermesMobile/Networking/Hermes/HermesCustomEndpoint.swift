import Foundation

struct HermesCustomEndpoint: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let address: String
    let model: String
    let models: [String]
    let apiMode: String?
    let discoversModels: Bool
    let hasKey: Bool
    let isDefault: Bool
    let canRemove: Bool

    init?(_ row: BotJSON) {
        guard let id = row["id"].text, !id.isEmpty else { return nil }
        self.id = id
        name = row["name"].text.flatMap { $0.isEmpty ? nil : $0 } ?? id
        address = row["base_url"].text ?? ""
        model = row["model"].text ?? ""
        models = (row["models"].list ?? []).compactMap(\.text)
        apiMode = row["api_mode"].text
        discoversModels = row["discover_models"].flag != false
        hasKey = row["has_api_key"].flag == true
        isDefault = row["is_current"].flag == true
        canRemove = row["source"].text != "direct-config"
    }

    static func free(_ base: String, separator: String, taken: Set<String>) -> String {
        guard taken.contains(base.lowercased()) else { return base }
        return (2...).lazy.map { "\(base)\(separator)\($0)" }.first { !taken.contains($0.lowercased()) } ?? base
    }

    static func slug(_ name: String) -> String {
        let slug = name.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_")).lowercased()
        return slug.isEmpty ? "custom" : slug
    }
}

struct HermesCustomEndpointCheck: Equatable, Sendable {
    let models: [String]
    let details: BotJSON
    let resolvedAddress: String?
    let problem: String?
}

struct HermesCustomEndpointDraft: Equatable, Sendable {
    var id: String?
    var name: String
    let address: String
    let model: String
    let models: [String]
    let modelDetails: BotJSON
    let key: String?
    let discoversModels: Bool
    let makesDefault: Bool

    var body: [String: BotJSON] {
        var body: [String: BotJSON] = [
            "name": .string(name), "base_url": .string(address), "model": .string(model),
            "discover_models": .bool(discoversModels), "make_default": .bool(makesDefault)
        ]
        if let id { body["id"] = .string(id) }
        if let key { body["api_key"] = .string(key) }
        if !models.isEmpty { body["models"] = .array(models.map(BotJSON.string)) }
        if modelDetails.list != nil { body["model_details"] = modelDetails }
        return body
    }
}
