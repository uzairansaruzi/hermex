import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceRegistryViewModel {
    private(set) var workspaces: [WorkspaceRoot] = []
    private(set) var isLoading = false
    private(set) var isMutating = false
    private(set) var errorMessage: String?

    private(set) var managementUnavailable = false

    private(set) var didMutateRegistry = false

    private(set) var pendingRemoval: WorkspaceRoot?

    private let client: APIClient

    init(server: URL) {
        client = APIClient(baseURL: server)
    }

    init(client: APIClient) {
        self.client = client
    }

    var rows: [WorkspaceRoot] {
        workspaces.filter { $0.path?.isEmpty == false }
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await client.workspaces()
            workspaces = response.workspaces ?? []
        } catch {
            record(error)
        }
    }

    func loadSuggestions(prefix: String) async -> [String] {
        (try? await client.workspaceSuggestions(prefix: prefix))?.suggestions ?? []
    }

    @discardableResult
    func addWorkspace(path: String, name: String?, create: Bool) async -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return false }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)

        return await performMutation {
            try await self.client.addWorkspace(
                path: trimmedPath,
                name: trimmedName?.isEmpty == false ? trimmedName : nil,
                create: create ? true : nil
            )
        }
    }

    @discardableResult
    func renameWorkspace(path: String, to name: String) async -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !trimmedName.isEmpty else { return false }

        return await performMutation {
            try await self.client.renameWorkspace(path: path, name: trimmedName)
        }
    }

    func requestRemoval(of workspace: WorkspaceRoot) {
        pendingRemoval = workspace
    }

    func cancelPendingRemoval() {
        pendingRemoval = nil
    }

    @discardableResult
    func confirmRemoval(of workspace: WorkspaceRoot) async -> Bool {
        pendingRemoval = nil
        guard let path = workspace.path, !path.isEmpty else { return false }

        return await performMutation {
            try await self.client.removeWorkspace(path: path)
        }
    }

    @discardableResult
    func moveWorkspaces(fromOffsets source: IndexSet, toOffset destination: Int) async -> Bool {
        guard !isMutating else { return false }
        let originalRows = rows
        var reorderedRows = originalRows
        reorderedRows.move(fromOffsets: source, toOffset: destination)
        guard reorderedRows != originalRows else { return true }

        let hiddenEntries = workspaces.filter { !($0.path?.isEmpty == false) }
        workspaces = reorderedRows + hiddenEntries

        let paths = reorderedRows.compactMap { workspace -> String? in
            guard let path = workspace.path, !path.isEmpty else { return nil }
            return path
        }
        guard !paths.isEmpty else { return false }

        let succeeded = await performMutation {
            try await self.client.reorderWorkspaces(paths: paths)
        }
        if !succeeded {
            let failureMessage = errorMessage
            await load()
            if errorMessage == nil {
                errorMessage = failureMessage
            }
        }
        return succeeded
    }

    private func performMutation(
        _ operation: () async throws -> WorkspaceMutationResponse
    ) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }

        do {
            let response = try await operation()
            guard response.ok != false else { throw WorkspaceMutationRejection(serverMessage: response.error) }
            didMutateRegistry = true
            if let updated = response.workspaces {
                workspaces = updated
            } else {
                await load()
            }
            return true
        } catch {
            record(error)
            return false
        }
    }

    private func record(_ error: Error) {
        errorMessage = error.localizedDescription
        if case APIError.http(let statusCode, _) = error, statusCode == 404 {
            managementUnavailable = true
        }
    }
}
