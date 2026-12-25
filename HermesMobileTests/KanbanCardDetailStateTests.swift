import XCTest
@testable import HermesMobile

@MainActor
final class KanbanCardDetailStateTests: XCTestCase {
    func testBlankAndDefinitiveFailureNeverBlindlyRetry() async {
        let client = makeClient(
            details: [.success(.baseline)],
            commentResult: .failure(APIError.http(statusCode: 400, body: #"{"error":"body is required"}"#))
        )
        let state = makeState(client: client)
        await state.load()

        state.commentDraft = "  \n "
        await state.submitComment(allowsMutation: true)
        XCTAssertEqual(state.commentSubmission, .validationFailed)
        XCTAssertEqual(client.comment.count, 0)

        state.commentDraft = "Retry only when asked"
        await state.submitComment(allowsMutation: true)
        XCTAssertEqual(state.commentSubmission, .failed)
        XCTAssertEqual(client.comment.count, 1)
    }

    func testMissingCommentEndpointDisablesCommentsWithoutTreatingCardAsMissing() async {
        let client = makeClient(
            details: [.success(.baseline)],
            commentResult: .failure(APIError.http(
                statusCode: 404,
                body: #"{"error":"Unknown Kanban endpoint; refresh the client"}"#
            ))
        )
        var unavailable: [KanbanWriteCapability] = []
        let state = KanbanCardDetailState(
            cardID: "CARD-1",
            board: "main",
            client: client,
            onCapabilityUnavailable: { unavailable.append($0) }
        )

        await state.load()
        state.commentDraft = "Hello"
        await state.submitComment(allowsMutation: true)

        XCTAssertEqual(state.loadState, .loaded)
        XCTAssertEqual(state.commentSubmission, .failed)
        XCTAssertEqual(unavailable, [.comments])
        XCTAssertEqual(client.boards.count, 0)
    }

    func testAmbiguousCommentOutcomeReconcilesPresentAbsentAndUncertain() async {
        let network = APIError.network(underlying: URLError(.networkConnectionLost))

        let presentClient = makeClient(
            details: [.success(.baseline), .success(.withComment)],
            commentResult: .failure(network)
        )
        let present = makeState(client: presentClient)
        await present.load()
        present.commentDraft = "Ready for review"
        await present.submitComment(allowsMutation: true)
        XCTAssertEqual(present.commentSubmission, .succeeded)
        XCTAssertEqual(present.commentDraft, "")

        let absentClient = makeClient(
            details: [.success(.baseline), .success(.baseline)],
            commentResult: .failure(network)
        )
        let absent = makeState(client: absentClient)
        await absent.load()
        absent.commentDraft = "Ready for review"
        await absent.submitComment(allowsMutation: true)
        XCTAssertEqual(absent.commentSubmission, .failed)
        XCTAssertEqual(absent.commentDraft, "Ready for review")

        let uncertainClient = makeClient(
            details: [.success(.baseline), .failure(network), .success(.withComment)],
            commentResult: .failure(network)
        )
        let uncertain = makeState(client: uncertainClient)
        await uncertain.load()
        uncertain.commentDraft = "Ready for review"
        await uncertain.submitComment(allowsMutation: true)
        XCTAssertEqual(uncertain.commentSubmission, .outcomeUncertain)
        XCTAssertFalse(uncertain.canSubmitDraft)
        await uncertain.submitComment(allowsMutation: true)
        XCTAssertEqual(uncertainClient.comment.count, 1)
        uncertain.commentDraft = "One more point"
        await uncertain.refresh()
        XCTAssertEqual(uncertain.commentSubmission, .succeeded)
        XCTAssertEqual(uncertain.commentDraft, "One more point")
        XCTAssertTrue(uncertain.canSubmitDraft)
    }

    func testCancelledCommentDoesNotSpawnOutcomeOrMissingEntityReads() async {
        let client = makeClient(
            details: [.success(.baseline)],
            commentResult: .failure(APIError.network(underlying: URLError(.cancelled)))
        )
        let state = makeState(client: client)
        await state.load()
        state.commentDraft = "Do not reconcile after cancellation"

        await state.submitComment(allowsMutation: true)

        XCTAssertEqual(state.commentSubmission, .submitting)
        XCTAssertEqual(client.detail.count, 1)
        XCTAssertEqual(client.boards.count, 0)
    }

    func testLiveReconciliationKeepsDetailOpenAndAppliesRemoteStatus() async {
        let client = makeClient(details: [.success(.baseline), .success(.done)])
        let state = makeState(client: client)

        await state.load()
        await state.reconcile(revision: 1)

        XCTAssertEqual(state.loadState, .loaded)
        XCTAssertEqual(state.detail?.card?.status?.rawValue, "done")
    }

    func testRefreshStartedBeforeCommentCannotReplaceNewerDetail() async throws {
        let client = makeClient(details: [.success(.baseline), .success(.baseline), .success(.withComment)])
        let staleRead = client.detail.hold(call: 2)
        let state = makeState(client: client)
        await state.load()

        let staleRefresh = Task { await state.reconcile(revision: 1) }
        await fulfillment(of: [staleRead], timeout: 5)
        state.commentDraft = "Ready for review"
        await state.submitComment(allowsMutation: true)
        client.detail.release(call: 2)
        await staleRefresh.value

        XCTAssertEqual(state.commentSubmission, .succeeded)
        XCTAssertEqual(state.detail?.comments?.last?.body, "Ready for review")
        XCTAssertEqual(state.detail?.card?.status?.rawValue, "done")
    }

    func testStaleMissingEntityCheckCannotReplaceNewerSuccessfulDetail() async throws {
        let client = makeClient(details: [.failure(APIError.http(statusCode: 404, body: nil)), .success(.baseline)], boards: .other)
        let boardRead = client.boards.hold(call: 1)
        let state = makeState(client: client)

        let missingLoad = Task { await state.load() }
        await fulfillment(of: [boardRead], timeout: 5)
        await state.refresh()
        XCTAssertEqual(state.loadState, .loaded)

        client.boards.release(call: 1)
        await missingLoad.value

        XCTAssertEqual(state.loadState, .loaded)
        XCTAssertEqual(state.detail?.card?.cardID, "CARD-1")
    }

    func testMissingCardAndBoardUseReconciledExplanatoryStates() async {
        let notFound = APIError.http(statusCode: 404, body: #"{"error":"not found"}"#)
        let missingCardClient = makeClient(
            details: [.failure(notFound)],
            boards: .main
        )
        let missingCard = makeState(client: missingCardClient)
        await missingCard.load()
        XCTAssertEqual(missingCard.loadState, .missingCard)

        let missingBoardClient = makeClient(
            details: [.failure(notFound)],
            boards: .other
        )
        let missingBoard = makeState(client: missingBoardClient)
        await missingBoard.load()
        XCTAssertEqual(missingBoard.loadState, .missingBoard)
    }

    func testWorkerLogDistinguishesAbsentTruncatedAndFailed() async {
        let absentClient = makeClient(logResult: .success(.absent))
        let absent = makeState(client: absentClient)
        await absent.loadWorkerLog()
        XCTAssertEqual(absent.workerLogState, .absent)

        let truncatedClient = makeClient(logResult: .success(.truncatedFixture))
        let truncated = makeState(client: truncatedClient)
        await truncated.loadWorkerLog()
        guard case let .loaded(log) = truncated.workerLogState else {
            return XCTFail("Expected loaded log")
        }
        XCTAssertEqual(log.truncated, true)

        let failedClient = makeClient(
            logResult: .failure(APIError.network(underlying: URLError(.notConnectedToInternet)))
        )
        let failed = makeState(client: failedClient)
        await failed.loadWorkerLog()
        XCTAssertEqual(failed.workerLogState, .failed)
    }

    private func makeClient(
        details: [Result<KanbanCardDetailEnvelope, Error>] = [],
        boards: KanbanBoardsResponse = .main,
        commentResult: Result<KanbanAddCommentResponse, Error> = .success(.accepted),
        logResult: Result<KanbanWorkerLog, Error> = .success(.absent)
    ) -> KanbanFake {
        let client = KanbanFake()
        client.detail.replies(details)
        client.boards.replies([.success(boards)])
        client.comment.replies([commentResult])
        client.log.replies([logResult])
        return client
    }

    private func makeState(client: any KanbanDataClient) -> KanbanCardDetailState {
        KanbanCardDetailState(cardID: "CARD-1", board: "main", client: client)
    }
}

private extension KanbanCardDetailEnvelope {
    static let baseline: Self = decodeDetail(
        #"{"task":{"id":"CARD-1","title":"One","status":"ready"},"comments":[],"events":[],"links":{"parents":[],"children":[]},"runs":[],"read_only":false}"#
    )
    static let withComment: Self = decodeDetail(
        #"{"task":{"id":"CARD-1","title":"One","status":"done"},"comments":[{"id":1,"body":"Ready for review"}],"events":[],"links":{"parents":[],"children":[]},"runs":[],"read_only":false}"#
    )
    static let done: Self = decodeDetail(
        #"{"task":{"id":"CARD-1","title":"One","status":"done"},"comments":[],"read_only":false}"#
    )
    static let otherServer: Self = decodeDetail(
        #"{"task":{"id":"CARD-2","title":"Two","status":"ready"},"comments":[],"read_only":false}"#
    )
}

private extension KanbanBoardsResponse {
    static let main: Self = kanbanDecode(#"{"boards":[{"slug":"main"}],"current":"main","read_only":false}"#)
    static let other: Self = kanbanDecode(#"{"boards":[{"slug":"other"}],"current":"other","read_only":false}"#)
}

private extension KanbanAddCommentResponse {
    static let accepted: Self = kanbanDecode(#"{"ok":true,"comment_id":1,"read_only":false}"#)
}

private extension KanbanWorkerLog {
    static let absent: Self = kanbanDecode(#"{"task_id":"CARD-1","exists":false,"size_bytes":0,"content":"","truncated":false}"#)
    static let truncatedFixture: Self = kanbanDecode(#"{"task_id":"CARD-1","exists":true,"size_bytes":70000,"content":"tail","truncated":true}"#)
}

private func decodeDetail(_ json: String) -> KanbanCardDetailEnvelope {
    kanbanDecode(json)
}
