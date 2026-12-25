import Foundation

protocol SkillsDataClient: Sendable {
    func skills() async throws -> SkillsResponse
    func skillContent(name: String, file: String?) async throws -> SkillDetailResponse
    func toggleSkill(name: String, enabled: Bool) async throws -> UnreadReply
}

extension APIClient: SkillsDataClient {
    func skills() async throws -> SkillsResponse {
        try await send(endpoint: .skills, method: "GET")
    }

    func skillContent(name: String, file: String? = nil) async throws -> SkillDetailResponse {
        try await send(endpoint: .skillContent(name: name, file: file), method: "GET")
    }

    func toggleSkill(name: String, enabled: Bool) async throws -> UnreadReply {
        try await send(
            endpoint: .toggleSkill,
            method: "POST",
            body: ToggleSkillRequest(name: name, enabled: enabled)
        )
    }
}
