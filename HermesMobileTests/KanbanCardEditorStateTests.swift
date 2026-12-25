import XCTest
@testable import HermesMobile

@MainActor
final class KanbanCardEditorStateTests: XCTestCase {
    func testValidationBlocksBlankTitleInvalidPriorityRuntimeWorkspaceAndPrerequisite() async {
        let client = makeClient()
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
        XCTAssertEqual(client.createCard.count, 0)
    }

    func testReadyUnassignedRequiresConfirmationAndOfflineGateBlocksWrite() async {
        let client = makeClient(createResults: [.success(.createdReady)])
        let state = makeCreateState(client: client)
        state.title = "Ready work"
        state.status = "ready"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .idle)
        XCTAssertEqual(client.createCard.count, 0)

        await state.save(allowsMutation: false, readyUnassignedConfirmed: true)
        XCTAssertEqual(state.submission, .failed)
        XCTAssertEqual(client.createCard.count, 0)

        state.dismissError()
        await state.save(allowsMutation: true, readyUnassignedConfirmed: true)
        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-153"))
        XCTAssertEqual(client.createCard.count, 1)
    }

    func testRetryReusesOriginalIdempotencyKey() async {
        let client = makeClient(createResults: [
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
        XCTAssertEqual(client.createCard.requests.map(\.idempotencyKey), ["fixed-intent", "fixed-intent"])
    }

    func testMissingCreateEndpointReportsOnlyCreateCapabilityUnavailable() async {
        let client = makeClient(createResults: [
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

        let presentClient = makeClient(
            createResults: [.failure(lost)],
            boardResults: [.success(.withCreatedTriage)]
        )
        let present = makeCreateState(client: presentClient)
        present.title = "Retry me"
        await present.save(allowsMutation: true)
        XCTAssertEqual(present.submission, .succeeded(cardID: "CARD-153"))
        XCTAssertEqual(presentClient.createCard.count, 1)

        let absentClient = makeClient(
            createResults: [.failure(lost)],
            boardResults: [.success(.empty)]
        )
        let absent = makeCreateState(client: absentClient)
        absent.title = "Retry me"
        await absent.save(allowsMutation: true)
        XCTAssertEqual(absent.submission, .failed)
        XCTAssertEqual(absentClient.createCard.count, 1)

        let uncertainClient = makeClient(
            createResults: [.failure(lost)],
            boardResults: [.failure(lost)]
        )
        let uncertain = makeCreateState(client: uncertainClient)
        uncertain.title = "Retry me"
        await uncertain.save(allowsMutation: true)
        XCTAssertEqual(uncertain.submission, .outcomeUncertain)
        XCTAssertEqual(uncertainClient.createCard.count, 1)
    }

    func testEditConflictPreservesDraftAndOffersReloadOrOverwrite() async {
        let client = makeClient(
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
        XCTAssertEqual(client.editCard.count, 0)

        state.reloadServerVersion(keepingDraft: [.title])
        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        XCTAssertEqual(client.editCard.count, 1)

        let reloadClient = makeClient(detailResults: [.success(.remoteChangedPrerequisite)])
        let reload = makeEditState(client: reloadClient)
        reload.title = "Discard me"
        await reload.save(allowsMutation: true)
        reload.reloadServerVersion()
        XCTAssertEqual(reload.submission, .idle)
        XCTAssertEqual(reload.title, "Changed remotely")
        XCTAssertEqual(reload.prerequisiteID, "CARD-2")
        XCTAssertFalse(reload.hasChanges)
    }

    func testReviewKeepsIndependentEditsAndStopsOnAnotherServerChange() async {
        let client = makeClient(detailResults: [.success(.remoteChanged), .success(.remoteChangedRunning)])
        let state = makeEditState(client: client)
        state.body = "Revised description"
        await state.save(allowsMutation: true)

        state.reloadServerVersion(keepingDraft: Set(state.reviewChanges.filter { $0.suggested == .draft }.map(\.id)))
        XCTAssertEqual(state.title, "Changed remotely")
        XCTAssertEqual(state.body, "Revised description")
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .conflict)
        XCTAssertEqual(client.editCard.count, 0)
    }

    func testCardBecomingReadOnlyDuringEditingKeepsTheDraftAndStopsSave() async {
        let locked: KanbanCardDetailEnvelope = kanbanDecode(#"{"read_only":true,"task":{"id":"CARD-1","status":"ready"}}"#)
        let client = makeClient(detailResults: [.success(locked)])
        let state = makeEditState(client: client)
        state.title = "New title"
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .failed)
        XCTAssertEqual(state.title, "New title")
        XCTAssertEqual(client.editCard.count, 0)
    }

    func testPreflightReadFailureIsNotReportedAsUncertainWrite() async {
        let client = makeClient(detailResults: [
            .failure(APIError.network(underlying: URLError(.notConnectedToInternet)))
        ])
        let state = makeEditState(client: client)
        state.title = "Draft"

        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .failed)
        XCTAssertEqual(client.editCard.count, 0)
    }

    func testConflictOverwriteAcceptsServerStatusWhenDraftDidNotChangeStatus() async {
        let client = makeClient(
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
        XCTAssertNil(client.editCard.requests.last?.status)
    }

    func testAmbiguousEditReconcilesToTheCanonicalResult() async {
        let lost = APIError.network(underlying: URLError(.cancelled))
        let client = makeClient(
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
        XCTAssertEqual(client.editCard.requests.last?.title, "Edited")
        XCTAssertEqual(client.editCard.requests.last?.status, nil)
    }

    func testSaveIsSerializedWhilePreflightIsInFlight() async throws {
        let client = makeClient(editResults: [.success(.edited)], detailResults: [.success(.baseline)])
        let firstRead = client.detail.hold(call: 1)
        let state = KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .baseline
        )
        state.title = "Edited"

        let staleSave = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [firstRead], timeout: 5)
        await state.save(allowsMutation: true)
        client.detail.release(call: 1)
        await staleSave.value
        await state.save(allowsMutation: true)

        XCTAssertEqual(state.submission, .succeeded(cardID: "CARD-1"))
        XCTAssertEqual(client.editCard.count, 1)
    }

    func testClosingTheEditorDuringPreflightPreventsThePendingWrite() async {
        let client = makeClient(editResults: [.success(.edited)], detailResults: [.success(.baseline)])
        let firstRead = client.detail.hold(call: 1)
        let state = KanbanCardEditorState(mode: .edit(cardID: "CARD-1"), board: "main", client: client, card: .baseline)
        state.title = "Edited"
        let save = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [firstRead], timeout: 5)

        save.cancel()
        client.detail.release(call: 1)
        await save.value

        XCTAssertEqual(client.editCard.count, 0)
    }

    func testDraftInvalidatedDuringPreflightFailsValidationWithoutWriting() async throws {
        let client = makeClient(editResults: [.success(.edited)], detailResults: [.success(.baseline)])
        let firstRead = client.detail.hold(call: 1)
        let state = KanbanCardEditorState(
            mode: .edit(cardID: "CARD-1"),
            board: "main",
            client: client,
            card: .baseline
        )
        state.title = "Edited"

        let save = Task { await state.save(allowsMutation: true) }
        await fulfillment(of: [firstRead], timeout: 5)
        state.priorityText = "5.5"
        client.detail.release(call: 1)
        await save.value

        XCTAssertEqual(state.submission, .validationFailed(.priority))
        XCTAssertEqual(client.editCard.count, 0)
    }

    func testACardArchivedDuringEditingDropsTheDraftsOverrides() async {
        let archived: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Original","status":"archived"}}"#)
        let client = makeClient(detailResults: [.success(archived)], backend: .hermes)
        let state = KanbanCardEditorState(mode: .edit(cardID: "CARD-1"), board: "main", client: client, card: .overridden)
        state.thinking = "high"

        await state.save(allowsMutation: true)
        XCTAssertEqual(state.submission, .conflict)
        state.reloadServerVersion(keepingDraft: Set(state.reviewChanges.filter { $0.suggested == .draft }.map(\.id)))

        XCTAssertNil(state.thinking)
        XCTAssertNil(state.modelOverride)
        XCTAssertFalse(state.hasChanges)
    }

    private func makeClient(
        createResults: [Result<KanbanCardMutationEnvelope, Error>] = [],
        editResults: [Result<KanbanCardMutationEnvelope, Error>] = [],
        detailResults: [Result<KanbanCardDetailEnvelope, Error>] = [],
        boardResults: [Result<KanbanBoardSnapshot, Error>] = [],
        backend: KanbanBackend = .webui
    ) -> KanbanFake {
        let client = KanbanFake(backend: backend)
        client.createCard.replies(createResults)
        client.editCard.replies(editResults)
        client.detail.replies(detailResults)
        client.board.replies(boardResults)
        return client
    }

    private func makeCreateState(
        client: KanbanFake,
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

    private func makeEditState(client: KanbanFake) -> KanbanCardEditorState {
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

private extension KanbanCard {
    static let baseline: KanbanCard = kanbanDecode(#"{"id":"CARD-1","title":"Original","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}"#)
    static let overridden: KanbanCard = kanbanDecode(#"{"id":"CARD-1","title":"Original","status":"ready","model_override":"claude-opus-5-5","provider_override":"anthropic","reasoning_effort":"none"}"#)
    static let prerequisite: KanbanCard = kanbanDecode(#"{"id":"CARD-0","title":"First","status":"done"}"#)
}

private extension KanbanCardDetailEnvelope {
    static let baseline: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Original","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let remoteChanged: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let edited: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Edited","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let remoteChangedRunning: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let remoteChangedPrerequisite: KanbanCardDetailEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Changed remotely","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"links":{"parents":["CARD-2"]}}"#)
}

private extension KanbanCardMutationEnvelope {
    static let edited: KanbanCardMutationEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"Edited","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900}}"#)
    static let createdTriage: KanbanCardMutationEnvelope = kanbanDecode(#"{"task":{"id":"CARD-153","title":"Retry me","status":"triage","priority":0,"workspace_kind":"scratch"},"read_only":false}"#)
    static let createdReady: KanbanCardMutationEnvelope = kanbanDecode(#"{"task":{"id":"CARD-153","title":"Ready work","status":"ready","priority":0,"workspace_kind":"scratch"},"read_only":false}"#)
    static let overwritten: KanbanCardMutationEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"My local draft","body":"Body","status":"ready","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"read_only":false}"#)
    static let overwrittenRunning: KanbanCardMutationEnvelope = kanbanDecode(#"{"task":{"id":"CARD-1","title":"My local draft","body":"Body","status":"running","priority":0,"assignee":"builder","tenant":"mobile","workspace_kind":"worktree","workspace_path":"/workspace","skills":["swift"],"max_runtime_seconds":900},"read_only":false}"#)
}

private extension KanbanBoardSnapshot {
    static let empty: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"columns":[{"name":"triage","tasks":[]}],"read_only":false}"#)
    static let withCreatedTriage: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"columns":[{"name":"triage","tasks":[{"id":"CARD-153","title":"Retry me","status":"triage","priority":0,"workspace_kind":"scratch"}]}],"read_only":false}"#)
}
