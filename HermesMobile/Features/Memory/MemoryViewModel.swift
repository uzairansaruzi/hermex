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
    private(set) var response: MemoryResponse?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    private(set) var actionErrorMessage: String?
    private(set) var conflictedSection: MemorySection?
    private(set) var isReloading = false
    private var activeLoad = UUID()
    var isBusy: Bool { isLoading || isSaving || isReloading }
    var hasLoaded: Bool { response != nil }

    let supportsEntries: Bool
    private let client: any MemoryDataClient

    init(server: URL, client: (any MemoryDataClient)? = nil) {
        let client: any MemoryDataClient = client ?? APIClient(baseURL: server)
        self.client = client
        supportsEntries = client.supportsEntries
    }

    func load() async {
        guard !isSaving, !isReloading, !Task.isCancelled else { return }
        let request = UUID()
        activeLoad = request
        isLoading = true
        errorMessage = nil
        defer { if activeLoad == request { isLoading = false } }

        do {
            let response = try await client.memory()
            guard activeLoad == request, !Task.isCancelled else { return }
            self.response = response
        } catch {
            guard activeLoad == request, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func clearActionError() {
        actionErrorMessage = nil
        conflictedSection = nil
    }

    var visibleSections: [MemorySection] {
        MemorySection.allCases.filter { response?.hiddenSections.contains($0) != true }
    }

    func characterLimit(for section: MemorySection) -> Int? {
        response?.characterLimits[section]
    }

    func isReadOnly(_ section: MemorySection) -> Bool {
        guard let response else { return false }
        return response.hiddenSections.contains(section) || response.readOnlySections.contains(section)
    }

    var showsProjectContext: Bool {
        guard let text = response?.projectContext else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var projectContextDetail: String? {
        let parts = [response?.projectContextName, response?.projectContextWorkspace]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    func content(for section: MemorySection) -> String {
        switch section {
        case .memory:
            return response?.memory ?? ""
        case .user:
            return response?.user ?? ""
        case .soul:
            return response?.soul ?? ""
        }
    }

    func modifiedAt(for section: MemorySection) -> Date? {
        let seconds = switch section {
        case .memory: response?.memoryMtime
        case .user: response?.userMtime
        case .soul: response?.soulMtime
        }
        return seconds.map(Date.init(timeIntervalSince1970:))
    }

    func save(section: MemorySection, content: String, loaded: String? = nil) async -> Bool {
        guard !isBusy, !isReadOnly(section), !Task.isCancelled else { return false }
        if let limit = characterLimit(for: section), MemoryCharacterCount(draft: content, limit: limit).isOver {
            actionErrorMessage = String(localized: "Over the host's limit. Shorten to save.")
            return false
        }
        isSaving = true
        actionErrorMessage = nil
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
            response = refreshed
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if error is MemoryConflict {
                conflictedSection = section
                return false
            }
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func reload(_ section: MemorySection) async -> String? {
        guard !isBusy, !Task.isCancelled else { return nil }
        isReloading = true
        actionErrorMessage = nil
        defer { isReloading = false }

        do {
            let response = try await client.memory()
            guard !Task.isCancelled else { return nil }
            self.response = response
            conflictedSection = nil
            return isReadOnly(section) ? nil : content(for: section)
        } catch {
            guard !Task.isCancelled else { return nil }
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }
}
