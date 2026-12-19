import Foundation
import Observation

struct MemoryReview {
    let server: String
    let changes: [EditChange<Int>]
    private let draft: String

    init(title: String, loaded: String, draft: String, server: String, usesEntries: Bool) {
        self.server = server
        self.draft = draft
        func same(_ first: String, _ second: String) -> Bool {
            usesEntries ? MemoryCanonicalizer.canonical(first) == MemoryCanonicalizer.canonical(second) : first == second
        }
        func display(_ text: String) -> String {
            guard usesEntries else { return text }
            return MemoryCanonicalizer.entries(in: text).enumerated()
                .map { ($0.offset + 1).formatted() + ". " + $0.element }.joined(separator: "\n\n")
        }
        guard !same(server, draft) else {
            changes = []
            return
        }
        let suggested: EditSource? = same(draft, loaded) ? .server : same(server, loaded) ? .draft : nil
        changes = [EditChange(id: 0, label: title, server: display(server), draft: display(draft), suggested: suggested)]
    }

    func content(keepingDraft indices: Set<Int>) -> String {
        indices.contains(0) ? draft : server
    }
}

@MainActor
@Observable
final class MemoryViewModel {
    private(set) var memoryText: String?
    private(set) var userText: String?
    private(set) var soulText: String?
    private(set) var memoryMtime: Date?
    private(set) var userMtime: Date?
    private(set) var soulMtime: Date?
    private(set) var projectContextText: String?
    private(set) var projectContextName: String?
    private(set) var projectContextWorkspace: String?
    private(set) var projectContextMtime: Date?
    private(set) var isProjectContextShadowed = false
    private(set) var isExternalNotesEnabled: Bool?
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    private(set) var actionErrorMessage: String?
    private(set) var lastError: Error?
    private(set) var hiddenSections: Set<MemorySection> = []
    private(set) var characterLimits: [MemorySection: Int] = [:]
    private(set) var readOnlySections: Set<MemorySection> = []
    private(set) var conflictedSection: MemorySection?
    private(set) var isReloading = false
    private var activeLoad = UUID()
    var isBusy: Bool { isLoading || isSaving || isReloading }

    let features: MemoryFeatures
    private let client: any MemoryDataClient

    init(server: URL, client: (any MemoryDataClient)? = nil) {
        let client: any MemoryDataClient = client ?? APIClient(baseURL: server)
        self.client = client
        features = client.memoryFeatures
    }

    func load() async {
        guard !isSaving, !isReloading, !Task.isCancelled else { return }
        let request = UUID()
        activeLoad = request
        isLoading = true
        errorMessage = nil
        lastError = nil
        defer { if activeLoad == request { isLoading = false } }

        do {
            let response = try await client.memory()
            guard activeLoad == request, !Task.isCancelled else { return }
            apply(response)
        } catch {
            guard activeLoad == request, !Task.isCancelled else { return }
            lastError = error
            errorMessage = error.localizedDescription
        }
    }

    func clearActionError() {
        actionErrorMessage = nil
        conflictedSection = nil
    }

    var visibleSections: [MemorySection] {
        MemorySection.allCases.filter { !hiddenSections.contains($0) }
    }

    func characterLimit(for section: MemorySection) -> Int? {
        characterLimits[section]
    }

    func isReadOnly(_ section: MemorySection) -> Bool {
        hiddenSections.contains(section) || readOnlySections.contains(section)
    }

    var showsProjectContext: Bool {
        guard let text = projectContextText else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var projectContextDetail: String? {
        let parts = [projectContextName, projectContextWorkspace]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    func content(for section: MemorySection) -> String {
        switch section {
        case .memory:
            return memoryText ?? ""
        case .user:
            return userText ?? ""
        case .soul:
            return soulText ?? ""
        }
    }

    func modifiedAt(for section: MemorySection) -> Date? {
        switch section {
        case .memory:
            return memoryMtime
        case .user:
            return userMtime
        case .soul:
            return soulMtime
        }
    }

    func save(section: MemorySection, content: String, loaded: String? = nil) async -> Bool {
        guard !isBusy, !isReadOnly(section), !Task.isCancelled else { return false }
        if let limit = characterLimit(for: section), MemoryCharacterCount(draft: content, limit: limit).isOver {
            actionErrorMessage = String(localized: "Over the host's limit. Shorten to save.")
            return false
        }
        isSaving = true
        actionErrorMessage = nil
        lastError = nil
        conflictedSection = nil
        defer { isSaving = false }

        do {
            let writeResponse = try await client.saveMemory(
                section: section, content: content, loaded: loaded ?? self.content(for: section)
            )
            guard !Task.isCancelled else { return false }
            guard writeResponse.ok != false else {
                actionErrorMessage = writeResponse.error ?? String(localized: "Could not save memory.")
                return false
            }

            let refreshed = try await client.memory()
            guard !Task.isCancelled else { return false }
            apply(refreshed)
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if error is MemoryConflict {
                conflictedSection = section
                return false
            }
            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func reload(_ section: MemorySection) async -> String? {
        guard !isBusy, !Task.isCancelled else { return nil }
        isReloading = true
        actionErrorMessage = nil
        lastError = nil
        defer { isReloading = false }

        do {
            let response = try await client.memory()
            guard !Task.isCancelled else { return nil }
            apply(response)
            conflictedSection = nil
            return isReadOnly(section) ? nil : content(for: section)
        } catch {
            guard !Task.isCancelled else { return nil }
            lastError = error
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func apply(_ response: MemoryResponse) {
        memoryText = response.memory
        userText = response.user
        soulText = response.soul
        memoryMtime = response.memoryMtime.map { Date(timeIntervalSince1970: $0) }
        userMtime = response.userMtime.map { Date(timeIntervalSince1970: $0) }
        soulMtime = response.soulMtime.map { Date(timeIntervalSince1970: $0) }
        projectContextText = response.projectContext
        projectContextName = response.projectContextName
        projectContextWorkspace = response.projectContextWorkspace
        projectContextMtime = response.projectContextMtime.map { Date(timeIntervalSince1970: $0) }
        isProjectContextShadowed = response.projectContextShadowed ?? false
        isExternalNotesEnabled = response.externalNotesEnabled
        hiddenSections = response.hiddenSections
        characterLimits = response.characterLimits
        readOnlySections = response.readOnlySections
        hasLoaded = true
    }
}
