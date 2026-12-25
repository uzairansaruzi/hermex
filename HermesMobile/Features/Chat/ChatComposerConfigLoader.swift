import Foundation

struct ChatComposerConfigState: Equatable, Sendable {
    var currentWorkspace: String?
    var currentModel: String?
    var currentModelProvider: String?
    var currentProfile: String?
    var selectedProfileName: String?
    var selectedReasoningEffort: String?
    var supportedReasoningEfforts: [String]?
    var supportsReasoningEffort: Bool?
    var modelCatalogGroups: [ModelCatalogGroup] = []
    var agentCommands: [AgentCommand] = []
    var workspaceRoots: [WorkspaceRoot] = []
    var workspaceSuggestions: [String] = []
    var profileOptions: [ProfileSummary] = []
    var isSingleProfileMode = false
}

struct ChatComposerConfigLoadResult: Sendable {
    let state: ChatComposerConfigState
    let configurationError: Error?
}

struct ChatComposerConfigLoader {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    func loadConfiguration(from initialState: ChatComposerConfigState) async -> ChatComposerConfigLoadResult {
        var state = initialState
        var configurationError: Error?

        do {
            try await resolveProfile(into: &state)
        } catch {
            configurationError = error
        }

        async let agentCommands = loadAgentCommands()
        if configurationError == nil {
            async let workspaceResponse = client.workspaces()
            do {
                try await loadModelAndReasoning(into: &state)
                applyWorkspaces(try await workspaceResponse, to: &state)
            } catch {
                configurationError = error
            }
        }
        state.agentCommands = await agentCommands

        return ChatComposerConfigLoadResult(
            state: state,
            configurationError: configurationError
        )
    }

    private func resolveProfile(into state: inout ChatComposerConfigState) async throws {
        let profilesResponse = try await client.profiles()
        state.profileOptions = profilesResponse.profiles ?? []
        state.isSingleProfileMode = profilesResponse.singleProfileMode ?? false
        state.selectedProfileName = state.currentProfile?.nonEmpty
            ?? profilesResponse.active?.nonEmpty
            ?? profilesResponse.effectiveDefaultProfileName

        guard let sessionProfile = state.currentProfile?.nonEmpty,
              profilesResponse.active?.nonEmpty != sessionProfile
        else { return }

        let switchResponse = try await client.switchProfile(name: sessionProfile)
        state.profileOptions = switchResponse.profiles ?? state.profileOptions
        state.selectedProfileName = switchResponse.active?.nonEmpty ?? sessionProfile
        state.currentProfile = state.selectedProfileName

        if state.currentWorkspace == nil {
            state.currentWorkspace = switchResponse.defaultWorkspace?.nonEmpty
        }

        if state.currentModel == nil {
            state.currentModel = switchResponse.defaultModel?.nonEmpty
        }
    }

    private func loadModelAndReasoning(into state: inout ChatComposerConfigState) async throws {
        let selectedProfile = Self.profileSummary(
            matching: state.selectedProfileName,
            in: state.profileOptions
        )
        if state.currentModel == nil {
            state.currentModel = selectedProfile?.model?.nonEmpty
        }

        let modelsResponse = try await client.models()
        state.modelCatalogGroups = modelsResponse.catalogGroups
        if state.currentModel == nil {
            state.currentModel = modelsResponse.defaultModel
        }
        if state.currentModelProvider?.nonEmpty == nil {
            state.currentModelProvider = selectedProfile?.provider?.nonEmpty
                ?? Self.uniqueProvider(for: state.currentModel, in: state.modelCatalogGroups)
        }

        let reasoningResponse = try await client.reasoning(
            model: state.currentModel?.nonEmpty,
            provider: state.currentModelProvider?.nonEmpty
        )
        state.selectedReasoningEffort = reasoningResponse.effectiveEffort
        state.supportedReasoningEfforts = reasoningResponse.normalizedSupportedEfforts
        state.supportsReasoningEffort = reasoningResponse.supportsReasoningEffort
    }

    private func applyWorkspaces(
        _ workspaceResponse: WorkspacesResponse,
        to state: inout ChatComposerConfigState
    ) {
        state.workspaceRoots = workspaceResponse.workspaces ?? []
        if state.currentWorkspace == nil {
            state.currentWorkspace = workspaceResponse.last ?? state.workspaceRoots.compactMap(\.path).first
        }
        state.workspaceSuggestions = state.workspaceRoots.compactMap(\.path)
    }

    private func loadAgentCommands() async -> [AgentCommand] {
        (try? await client.commands())?.commands ?? []
    }

    private static func profileSummary(
        matching profileName: String?,
        in profileOptions: [ProfileSummary]
    ) -> ProfileSummary? {
        guard let profileName = profileName?.nonEmpty else { return nil }
        return profileOptions.first { $0.normalizedName == profileName }
    }

    private static func uniqueProvider(
        for modelID: String?,
        in groups: [ModelCatalogGroup]
    ) -> String? {
        guard let modelID = modelID?.nonEmpty else { return nil }
        let providers = Set(
            groups
                .flatMap(\.allModels)
                .filter { $0.id == modelID }
                .compactMap { $0.providerID?.nonEmpty }
        )
        return providers.count == 1 ? providers.first : nil
    }
}
