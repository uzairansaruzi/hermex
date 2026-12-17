import XCTest
@testable import HermesMobile

@MainActor
final class KanbanCardEditorStateTests: XCTestCase {
    func testValidationBlocksBlankTitleInvalidPriorityRuntimeWorkspaceAndPrerequisite() async {
        let client = CardEditorClient()
        let state = makeCreateState(client: client)

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .validationFailed(.title))

        state.title = "Valid"
        state.priorityText = "1.5"
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .validationFailed(.priority))

        state.priorityText = "0"
        state.workspaceKind = "worktree"
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .validationFailed(.workspacePath))

        state.workspacePath = "/workspace"
        state.maximumRuntimeText = "0"
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .validationFailed(.maximumRuntime))

        state.maximumRuntimeText = "60"
        state.prerequisiteID = String(repeating: "x", count: 256)
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .validationFailed(.prerequisite))
        let callCount = await client.createCallCount
        XCTAssertEqual(callCount, 0)
    }

    func testReadyUnassignedRequiresConfirmationAndOfflineGateBlocksWrite() async {
        let client = CardEditorClient(createResults: [.success(.createdReady)])
        let state = makeCreateState(client: client)
        state.title = "Ready work"
        state.status = "ready"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .idle)
        var callCount = await client.createCallCount
        XCTAssertEqual(callCount, 0)

        await state.save(allowsMutation: false, readyUnassignedConfirmed: true)
        XCTAssertEqual(state.submission, .failed)
        callCount = await client.createCallCount
        XCTAssertEqual(callCount, 0)

        state.dismissError()
        await state.save(allowsMutation: true, readyUnassignedConfirmed: true)
        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-153"))
        callCount = await client.createCallCount
        XCTAssertEqual(callCount, 1)
    }

    func testRetryReusesOriginalIdempotencyKey() async {
        let client = CardEditorClient(createResults: [
            .failure(APIError.http(statusCode: 400, body: nil)),
            .success(.createdTriage)
        ])
        let state = makeCreateState(client: client, idempotencyKey: "fixed-intent")
        state.title = "Retry me"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .failed)
        state.dismissError()
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-153"))
        let keys = await client.idempotencyKeys
        XCTAssertEqual(keys, ["fixed-intent", "fixed-intent"])
    }

    func testMissingCreateEndpointReportsOnlyCreateCapabilityUnavailable() async {
        let client = CardEditorClient(createResults: [
            .failure(APIError.http(
                statusCode: 404,
                body: #"{"error":"Unknown Kanban endpoint; refresh the client"}"#
            ))
        ])
        var unavailable: [KanbanWriteCapability] = []
        let state = KanbanCardEditorState(
            mode: .create,
            board: "main",
            client: client,
            onCapabilityUnavailable: { unavailable.append($0) }
        )
        state.title = "Release evidence"

        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .failed)
        XCTAssertEqual(unavailable, [.createCard])
    }

    func testAmbiguousCreateReconcilesPresentAbsentAndUncertainWithoutBlindRetry() async {
        let lost = APIError.network(underlying: URLError(.networkConnectionLost))

        let presentClient = CardEditorClient(
            createResults: [.failure(lost)],
            boardResults: [.success(.withCreatedTriage)]
        )
        let present = makeCreateState(client: presentClient)
        present.title = "Retry me"
        await present.save(allowsMutation: true)
        XCTAssertEqual(present.submission, .succeeded(cardID: "CARD-153"))
        let presentCalls = await presentClient.createCallCount
        XCTAssertEqual(presentCalls, 1)

        let absentClient = CardEditorClient(
            createResults: [.failure(lost)],
            boardResults: [.success(.empty)]
        )
        let absent = makeCreateState(client: absentClient)
        absent.title = "Retry me"
        await absent.save(allowsMutation: true)
        XCTAssertEqual(absent.submission, .failed)
        let absentCalls = await absentClient.createCallCount
        XCTAssertEqual(absentCalls, 1)

        let uncertainClient = CardEditorClient(
            createResults: [.failure(lost)],
            boardResults: [.failure(lost)]
        )
        let uncertain = makeCreateState(client: uncertainClient)
        uncertain.title = "Retry me"
        await uncertain.save(allowsMutation: true)
        XCTAssertEqual(uncertain.submission, .outcomeUncertain)
        let uncertainCalls = await uncertainClient.createCallCount
        XCTAssertEqual(uncertainCalls, 1)
    }

    func testEditConflictPreservesDraftAndOffersReloadOrOverwrite() async {
        let client = CardEditorClient(
            editResults: [.success(.overwritten)],
            detailResults: [.success(.remoteChanged), .success(.remoteChanged)]
        )
        let state = makeEditState(client: client)
        state.title = "My local draft"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .conflict)
        XCTAssertEqual(state.title, "My local draft")
        XCTAssertTrue(state.hasChanges)
        XCTAssertEqual(state.remoteCard?.title, "Changed remotely")
        var editCalls = await client.editCallCount
        XCTAssertEqual(editCalls, 0)

        state.reloadServerVersion(keepingDraft: [.title])
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        editCalls = await client.editCallCount
        XCTAssertEqual(editCalls, 1)

        let reloadClient = CardEditorClient(detailResults: [.success(.remoteChanged)])
        let reload = makeEditState(client: reloadClient)
        reload.title = "Discard me"
        await reload.save(allowsMutation: true)
        reload.reloadServerVersion()
        XCTAssertEqual(reload.submission, .idle)
        XCTAssertEqual(reload.title, "Changed remotely")
        XCTAssertFalse(reload.hasChanges)
    }

    func testReviewKeepsIndependentEditsAndStopsOnAnotherServerChange() async {
        let client = CardEditorClient(detailResults: [.success(.remoteChanged), .success(.remoteChangedRunning)])
        let state = makeEditState(client: client)
        state.body = "Revised description"
        await state.save(allowsMutation: true)

        state.reloadServerVersion(keepingDraft: Set(state.reviewChanges.filter { $0.suggested == .draft }.map(\.id)))
        XCTAssertEqual(state.title, "Changed remotely")
        XCTAssertEqual(state.body, "Revised description")
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .conflict)
        let writes = await client.editCallCount
        XCTAssertEqual(writes, 0)
    }

    func testCardBecomingReadOnlyDuringEditingKeepsTheDraftAndStopsSave() async {
        let locked: KanbanCardDetailEnvelope = decode(#"{"read_only":true,"task":{"id":"CARD-1","status":"ready"}}"#)
        let client = CardEditorClient(detailResults: [.success(locked)])
        let state = makeEditState(client: client)
        state.title = "New title"
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .failed)
        XCTAssertEqual(state.title, "New title")
        let writes = await client.editCallCount
        XCTAssertEqual(writes, 0)
    }

    func testPreflightReadFailureIsNotReportedAsUncertainWrite() async {
        let client = CardEditorClient(detailResults: [
            .failure(APIError.network(underlying: URLError(.notConnectedToInternet)))
        ])
        let state = makeEditState(client: client)
        state.title = "Draft"

        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .failed)
        let calls = await client.editCallCount
        XCTAssertEqual(calls, 0)
    }

    func testConflictOverwriteAcceptsServerStatusWhenDraftDidNotChangeStatus() async {
        let client = CardEditorClient(
            editResults: [.success(.overwrittenRunning)],
            detailResults: [.success(.remoteChangedRunning), .success(.remoteChangedRunning)]
        )
        let state = makeEditState(client: client)
        state.title = "My local draft"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .conflict)
        XCTAssertEqual(state.remoteCard?.status?.rawValue, "running")
        state.reloadServerVersion(keepingDraft: Set(state.reviewChanges.filter { $0.suggested == .draft }.map(\.id)))
        XCTAssertEqual(state.status, "running")
        XCTAssertFalse(state.needsRunningExitConfirmation)
        state.status = "triage"
        XCTAssertTrue(state.needsRunningExitConfirmation)
        state.status = "running"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        let request = await client.lastEditRequest
        XCTAssertNil(request?.status)
    }

    func testAmbiguousEditReconcilesToTheCanonicalResult() async {
        let lost = APIError.network(underlying: URLError(.cancelled))
        let client = CardEditorClient(
            editResults: [.failure(lost)],
            detailResults: [.success(.baseline), .success(.edited)]
        )
        let state = makeEditState(client: client)
        state.title = "Edited"
        state.workspaceKind = "scratch"
        state.workspacePath = ""
        state.skillsText = "changed"
        state.maximumRuntimeText = "1"
        state.prerequisiteID = "OTHER"

        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        let request = await client.lastEditRequest
        XCTAssertEqual(request?.title, "Edited")
        XCTAssertEqual(request?.status, nil)
    }

    func testEditingRunningCardDoesNotMoveItUnlessUserChoosesDestination() async {
        let client = CardEditorClient(
            editResults: [.success(.runningEdited)],
            detailResults: [.success(.runningBaseline)]
        )
        let state = KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .runningBaseline
        )
        state.title = "Edited while running"

        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        let request = await client.lastEditRequest
        XCTAssertNil(request?.status)
    }

    func testSaveIsSerializedWhilePreflightIsInFlight() async throws {
        let client = StaleEditorClient()
        let state = KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .baseline
        )
        state.title = "Edited"

        let staleSave = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [client.firstReadStarted], timeout: 5)
        await state.save(allowsMutation: true)
        await client.finishFirstRead(with: .baseline)
        await staleSave.value
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        let calls = await client.editCallCount
        XCTAssertEqual(calls, 1)
    }

    func testClosingTheEditorDuringPreflightPreventsThePendingWrite() async {
        let client = StaleEditorClient()
        let state = KanbanCardEditorState(mode: .edit(cardID: "CARD-1"), board: "main", client: client, card: .baseline)
        state.title = "Edited"
        let save = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [client.firstReadStarted], timeout: 5)

        save.cancel()
        await client.finishFirstRead(with: .baseline)
        await save.value

        let calls = await client.editCallCount
        XCTAssertEqual(calls, 0)
    }

    func testDraftInvalidatedDuringPreflightFailsValidationWithoutWriting() async throws {
        let client = StaleEditorClient()
        let state = KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .baseline
        )
        state.title = "Edited"

        let save = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [client.firstReadStarted], timeout: 5)
        state.priorityText = "5.5"
        await client.finishFirstRead(with: .baseline)
        await save.value

        XCTAssertEqual(state.submission, .validationFailed(.priority))
        let calls = await client.editCallCount
        XCTAssertEqual(calls, 0)
    }

    func testReloadServerVersionRefreshesDisplayedCreateOnlyPrerequisite() async {
        let client = CardEditorClient(detailResults: [.success(.remoteChangedPrerequisite)])
        let state = makeEditState(client: client)
        state.title = "Local draft"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .conflict)
        state.reloadServerVersion()

        XCTAssertEqual(state.prerequisiteID, "CARD-2")
        XCTAssertEqual(state.title, "Changed remotely")
    }

    func testACardArchivedDuringEditingDropsTheDraftsOverrides() async {
        let archived: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Original","status":"archived"}}"#)
        let client = CardEditorClient(detailResults: [.success(archived)], backend: .hermes)
        let state = KanbanCardEditorState(mode: .edit(cardID: "CARD-1"), board: "main", client: client, card: .overridden)
        state.thinking = "high"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .conflict)
        state.reloadServerVersion(keepingDraft: Set(state.reviewChanges.filter { $0.suggested == .draft }.map(\.id)))

        XCTAssertNil(state.thinking)
        XCTAssertNil(state.modelOverride)
        XCTAssertFalse(state.hasChanges)
    }

    func testACardsOverridesSeedTheEditor() {
        let state = KanbanCardEditorState(mode: .edit(cardID: "CARD-1"), board: "main", client: CardEditorClient(),
                                          card: .overridden)

        XCTAssertEqual(state.modelOverride?.favoriteKey, ModelFavoriteKey(modelID: "claude-opus-5-5", providerID: "anthropic"))
        XCTAssertEqual(state.thinking, "none")
    }

    func testAWebUIBackendOffersNoModelSection() async {
        let state = makeEditState(client: CardEditorClient())

        await state.loadModelOptions()

        XCTAssertFalse(state.offersModelOverrides)
    }

    private func makeCreateState(
        client: CardEditorClient,
        idempotencyKey: String = "intent"
    ) -> KanbanCardEditorState {
        KanbanCardEditorState(
            mode: .create,
            board: "main",
            client: client,
            prerequisiteOptions: [.prerequisite],
            idempotencyKey: idempotencyKey
        )
    }

    private func makeEditState(client: CardEditorClient) -> KanbanCardEditorState {
        KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .baseline,
            prerequisiteID: "CARD-0",
            prerequisiteOptions: [.prerequisite]
        )
    }
}

private actor CardEditorClient: KanbanDataClient {
    private var createResults: [Result<KanbanCardMutationEnvelope, Error>]
    private var editResults: [Result<KanbanCardMutationEnvelope, Error>]
    private var detailResults: [Result<KanbanCardDetailEnvelope, Error>]
    private var boardResults: [Result<KanbanBoardSnapshot, Error>]
    nonisolated let backend: KanbanBackend
    private(set) var idempotencyKeys: [String] = []
    private(set) var createCallCount = 0
    private(set) var editCallCount = 0
    private(set) var lastEditRequest: KanbanEditCardRequest?

    init(
        createResults: [Result<KanbanCardMutationEnvelope, Error>] = [],
        editResults: [Result<KanbanCardMutationEnvelope, Error>] = [],
        detailResults: [Result<KanbanCardDetailEnvelope, Error>] = [],
        boardResults: [Result<KanbanBoardSnapshot, Error>] = [],
        backend: KanbanBackend = .webui
    ) {
        self.backend = backend
        self.createResults = createResults
        self.editResults = editResults
        self.detailResults = detailResults
        self.boardResults = boardResults
    }

    func kanbanConfiguration() -> KanbanConfiguration { decode(#"{"columns":["triage","todo","ready"],"read_only":false}"#) }
    func kanbanBoards() -> KanbanBoardsResponse { decode(#"{"boards":[{"slug":"main"}],"current":"main","read_only":false}"#) }
    func kanbanStats(board: String) -> KanbanStats { decode(#"{"total":0}"#) }
    func kanbanAssignees(board: String) -> KanbanAssigneeHistory { decode(#"{"assignees":[]}"#) }
    func kanbanEvents(_ request: KanbanEventsRequest) -> KanbanEventsEnvelope { decode(#"{"events":[],"cursor":0}"#) }

    func kanbanBoard(_ request: KanbanBoardRequest) throws -> KanbanBoardSnapshot {
        try boardResults.removeFirst().get()
    }

    func kanbanCardDetail(_ request: KanbanCardDetailRequest) throws -> KanbanCardDetailEnvelope {
        try detailResults.removeFirst().get()
    }

    func createKanbanCard(_ request: KanbanCreateCardRequest) throws -> KanbanCardMutationEnvelope {
        createCallCount += 1
        idempotencyKeys.append(request.idempotencyKey)
        return try createResults.removeFirst().get()
    }

    func editKanbanCard(_ request: KanbanEditCardRequest) throws -> KanbanCardMutationEnvelope {
        editCallCount += 1
        lastEditRequest = request
        return try editResults.removeFirst().get()
    }
}

private actor StaleEditorClient: KanbanDataClient {
    private var detailCallCount = 0
    private var firstContinuation: CheckedContinuation<KanbanCardDetailEnvelope, Never>?
    private(set) var editCallCount = 0

    nonisolated let firstReadStarted = XCTestExpectation(description: "the first detail read is held")

    func finishFirstRead(with detail: KanbanCardDetailEnvelope) {
        firstContinuation?.resume(returning: detail)
        firstContinuation = nil
    }

    func kanbanConfiguration() -> KanbanConfiguration { decode(#"{"columns":["triage","todo","ready"],"read_only":false}"#) }
    func kanbanBoards() -> KanbanBoardsResponse { decode(#"{"boards":[{"slug":"main"}],"current":"main","read_only":false}"#) }
    func kanbanBoard(_ request: KanbanBoardRequest) -> KanbanBoardSnapshot { .empty }
    func kanbanStats(board: String) -> KanbanStats { decode(#"{"total":0}"#) }
    func kanbanAssignees(board: String) -> KanbanAssigneeHistory { decode(#"{"assignees":[]}"#) }
    func kanbanEvents(_ request: KanbanEventsRequest) -> KanbanEventsEnvelope { decode(#"{"events":[],"cursor":0}"#) }

    func kanbanCardDetail(_ request: KanbanCardDetailRequest) async -> KanbanCardDetailEnvelope {
        detailCallCount += 1
        if detailCallCount == 1 {
            return await withCheckedContinuation {
                firstContinuation = $0
                firstReadStarted.fulfill()
            }
        }
        return .baseline
    }

    func editKanbanCard(_ request: KanbanEditCardRequest) -> KanbanCardMutationEnvelope {
        editCallCount += 1
        return decode(#"{"task":{"id":"CARD-1","title":"Edited","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    }
}

private extension KanbanCard {
    static let baseline: KanbanCard = decode(#"{"id":"CARD-1","title":"Original","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}"#)
    static let overridden: KanbanCard = decode(#"{"id":"CARD-1","title":"Original","status":"ready","model_override":"claude-opus-5-5","provider_override":"anthropic","reasoning_effort":"none"}"#)
    static let prerequisite: KanbanCard = decode(#"{"id":"CARD-0","title":"First","status":"done"}"#)
    static let runningBaseline: KanbanCard = decode(#"{"id":"CARD-1","title":"Original","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"scratch"}"#)
}

private extension KanbanCardDetailEnvelope {
    static let baseline: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Original","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let remoteChanged: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let edited: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Edited","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let runningBaseline: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Original","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"scratch"}}"#)
    static let remoteChangedRunning: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let remoteChangedPrerequisite: KanbanCardDetailEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"links":{"parents":["CARD-2"]}}"#)
}

private extension KanbanCardMutationEnvelope {
    static let createdTriage: KanbanCardMutationEnvelope = decode(#"{"task":{"id":"CARD-153","title":"Retry me","status":"triage","priority":0,"workspace_kind":"scratch"},"read_only":false}"#)
    static let createdReady: KanbanCardMutationEnvelope = decode(#"{"task":{"id":"CARD-153","title":"Ready work","status":"ready","priority":0,"workspace_kind":"scratch"},"read_only":false}"#)
    static let overwritten: KanbanCardMutationEnvelope = decode(#"{"task":{"id":"CARD-1","title":"My local draft","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"read_only":false}"#)
    static let runningEdited: KanbanCardMutationEnvelope = decode(#"{"task":{"id":"CARD-1","title":"Edited while running","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"scratch"},"read_only":false}"#)
    static let overwrittenRunning: KanbanCardMutationEnvelope = decode(#"{"task":{"id":"CARD-1","title":"My local draft","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"read_only":false}"#)
}

private extension KanbanBoardSnapshot {
    static let empty: KanbanBoardSnapshot = decode(#"{"changed":true,"columns":[{"name":"triage","tasks":[]}],"read_only":false}"#)
    static let withCreatedTriage: KanbanBoardSnapshot = decode(#"{"changed":true,"columns":[{"name":"triage","tasks":[{"id":"CARD-153","title":"Retry me","status":"triage","priority":0,"workspace_kind":"scratch"}]}],"read_only":false}"#)
}

private func decode<T: Decodable>(_ json: String) -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try! decoder.decode(T.self, from: Data(json.utf8))
}
