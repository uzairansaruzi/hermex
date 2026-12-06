import Foundation
import Observation

@MainActor
@Observable
final class SkillsViewModel {
    private(set) var skills: [SkillSummary] = []
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    private(set) var lastError: Error?
    private(set) var togglingSkillNames: Set<String> = []
    private(set) var toggleErrorMessage: String?

    private var readsSent = 0
    private var newestReadShown = 0

    let client: any SkillsDataClient

    init(client: any SkillsDataClient) {
        self.client = client
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        lastError = nil
        defer { isLoading = false }

        let read = beginRead()
        do {
            show(try await client.skills(), from: read)
        } catch {
            guard read > newestReadShown else { return }
            lastError = error
            errorMessage = error.localizedDescription
        }
    }

    func refresh() async {
        let read = beginRead()
        guard let response = try? await client.skills(), show(response, from: read) else { return }
        errorMessage = nil
    }

    private func beginRead() -> Int {
        readsSent += 1
        return readsSent
    }

    @discardableResult
    private func show(_ response: SkillsResponse, from read: Int) -> Bool {
        guard read > newestReadShown else { return false }
        newestReadShown = read
        skills = response.skills ?? []
        return true
    }

    var groupedSkills: [(category: String, skills: [SkillSummary])] {
        Self.groupedSkills(for: skills)
    }

    func filteredGroupedSkills(searchText: String) -> [(category: String, skills: [SkillSummary])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groupedSkills }

        let filtered = skills.filter { skill in
            let name = skill.name?.localizedCaseInsensitiveContains(query) ?? false
            let description = skill.description?.localizedCaseInsensitiveContains(query) ?? false
            let category = skill.category?.localizedCaseInsensitiveContains(query) ?? false
            let tags = skill.tags?.contains { $0.localizedCaseInsensitiveContains(query) } ?? false
            return name || description || category || tags
        }

        guard !filtered.isEmpty else { return [] }

        return Self.groupedSkills(for: filtered)
    }

    func setSkill(_ skill: SkillSummary, enabled: Bool) async {
        guard let name = skill.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
        guard togglingSkillNames.insert(name).inserted else { return }

        lastError = nil
        toggleErrorMessage = nil
        updateSkill(named: name, disabled: !enabled)
        newestReadShown = readsSent
        defer { togglingSkillNames.remove(name) }

        do {
            _ = try await client.toggleSkill(name: name, enabled: enabled)
            newestReadShown = readsSent
            await load()
        } catch {
            updateSkill(named: name, disabled: enabled)
            lastError = error
            toggleErrorMessage = error.localizedDescription
        }
    }

    func clearToggleError() {
        toggleErrorMessage = nil
    }

    static func groupedSkills(for skills: [SkillSummary]) -> [(category: String, skills: [SkillSummary])] {
        let grouped = Dictionary(grouping: skills, by: categoryName(for:))
        return grouped
            .sorted {
                $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending
            }
            .map { (category: $0.key, skills: sortedSkills($0.value)) }
    }

    private static func categoryName(for skill: SkillSummary) -> String {
        let category = skill.category?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let category, !category.isEmpty else {
            return String(localized: "Uncategorized")
        }
        return category
    }

    private static func sortedSkills(_ skills: [SkillSummary]) -> [SkillSummary] {
        skills.sorted { lhs, rhs in
            displayName(for: lhs).localizedCaseInsensitiveCompare(displayName(for: rhs)) == .orderedAscending
        }
    }

    private static func displayName(for skill: SkillSummary) -> String {
        let name = skill.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else {
            return String(localized: "Unnamed Skill")
        }
        return name
    }

    private func updateSkill(named name: String, disabled: Bool) {
        skills = skills.map { skill in
            guard skill.name?.trimmingCharacters(in: .whitespacesAndNewlines) == name else { return skill }
            return SkillSummary(
                name: skill.name,
                category: skill.category,
                description: skill.description,
                path: skill.path,
                disabled: disabled,
                tags: skill.tags,
                relatedSkills: skill.relatedSkills
            )
        }
    }
}
