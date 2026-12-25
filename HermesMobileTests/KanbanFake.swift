import XCTest
@testable import HermesMobile

@MainActor
final class KanbanScript<Request, Reply> {
    var reply: (Request, Int) throws -> Reply
    private(set) var requests: [Request] = []
    private var calls = CallCount()
    private var answered = CallCount()
    private var holds: [Int: XCTestExpectation] = [:]
    private var held: [Int: CheckedContinuation<Void, Never>] = [:]

    init(_ reply: @escaping (Request, Int) throws -> Reply = { _, _ in throw KanbanFake.Unscripted() }) {
        self.reply = reply
    }

    var count: Int { requests.count }

    func replies(_ results: [Result<Reply, Error>]) {
        guard !results.isEmpty else { return }
        reply = { _, call in try results[min(call, results.count) - 1].get() }
    }

    func calls(reaching count: Int) -> XCTestExpectation { calls.expectation(reaching: count) }
    func releases(reaching count: Int) -> XCTestExpectation { answered.expectation(reaching: count) }

    @discardableResult
    func hold(call: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "call \(call) is held")
        holds[call] = expectation
        return expectation
    }

    func release(call: Int) { held.removeValue(forKey: call)?.resume() }

    func answer(_ request: Request) async throws -> Reply {
        requests.append(request)
        let call = count
        let result = Result { try reply(request, call) }
        calls.record()
        if let hold = holds[call] {
            await withCheckedContinuation {
                held[call] = $0
                hold.fulfill()
            }
            answered.record()
        }
        return try result.get()
    }
}

@MainActor
final class KanbanFake: KanbanDataClient {
    struct Unscripted: Error {}

    nonisolated let backend: KanbanBackend

    let configuration = KanbanScript<Void, KanbanConfiguration> { _, _ in
        kanbanDecode(#"{"columns":["triage","todo","ready","running","blocked","done"],"read_only":false}"#)
    }
    let boards = KanbanScript<Void, KanbanBoardsResponse> { _, _ in
        kanbanDecode(#"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#)
    }
    let board = KanbanScript<KanbanBoardRequest, KanbanBoardSnapshot>()
    let stats = KanbanScript<String, KanbanStats> { _, _ in kanbanDecode("{}") }
    let assignees = KanbanScript<String, KanbanAssigneeHistory> { _, _ in kanbanDecode("{}") }
    let events = KanbanScript<KanbanEventsRequest, KanbanEventsEnvelope>()
    let createBoard = KanbanScript<KanbanCreateBoardRequest, KanbanBoardMutationEnvelope>()
    let editBoard = KanbanScript<KanbanEditBoardRequest, KanbanBoardMutationEnvelope>()
    let archiveBoard = KanbanScript<KanbanBoardMutationRequest, KanbanBoardMutationEnvelope>()
    let makeBoardActive = KanbanScript<KanbanBoardMutationRequest, KanbanBoardMutationEnvelope>()
    let dispatch = KanbanScript<KanbanDispatchRequest, KanbanDispatchResult>()
    let detail = KanbanScript<KanbanCardDetailRequest, KanbanCardDetailEnvelope>()
    let log = KanbanScript<KanbanWorkerLogRequest, KanbanWorkerLog>()
    let comment = KanbanScript<KanbanAddCommentRequest, KanbanAddCommentResponse>()
    let createCard = KanbanScript<KanbanCreateCardRequest, KanbanCardMutationEnvelope>()
    let bulk = KanbanScript<KanbanBulkActionRequest, KanbanBulkActionEnvelope>()
    let editCard = KanbanScript<KanbanEditCardRequest, KanbanCardMutationEnvelope>()
    let status = KanbanScript<KanbanCardStatusRequest, KanbanCardMutationEnvelope>()
    let block = KanbanScript<KanbanCardActionRequest, KanbanCardMutationEnvelope>()
    let unblock = KanbanScript<KanbanCardActionRequest, KanbanCardMutationEnvelope>()
    let link = KanbanScript<KanbanDependencyMutationRequest, KanbanDependencyMutationEnvelope>()
    let unlink = KanbanScript<KanbanDependencyMutationRequest, KanbanDependencyMutationEnvelope>()
    let reclaim = KanbanScript<String, KanbanWorkerStopResult>()
    let terminate = KanbanScript<Int, KanbanWorkerStopResult>()
    let models = KanbanScript<Void, [ModelCatalogGroup]>()

    init(backend: KanbanBackend = .webui) { self.backend = backend }

    func kanbanConfiguration() async throws -> KanbanConfiguration { try await configuration.answer(()) }
    func kanbanBoards() async throws -> KanbanBoardsResponse { try await boards.answer(()) }
    func createKanbanBoard(_ request: KanbanCreateBoardRequest) async throws -> KanbanBoardMutationEnvelope { try await createBoard.answer(request) }
    func editKanbanBoard(_ request: KanbanEditBoardRequest) async throws -> KanbanBoardMutationEnvelope { try await editBoard.answer(request) }
    func archiveKanbanBoard(_ request: KanbanBoardMutationRequest) async throws -> KanbanBoardMutationEnvelope { try await archiveBoard.answer(request) }
    func makeKanbanBoardActive(_ request: KanbanBoardMutationRequest) async throws -> KanbanBoardMutationEnvelope { try await makeBoardActive.answer(request) }
    func dispatchKanban(_ request: KanbanDispatchRequest) async throws -> KanbanDispatchResult { try await dispatch.answer(request) }
    func kanbanBoard(_ request: KanbanBoardRequest) async throws -> KanbanBoardSnapshot { try await board.answer(request) }
    func kanbanStats(board: String) async throws -> KanbanStats { try await stats.answer(board) }
    func kanbanAssignees(board: String) async throws -> KanbanAssigneeHistory { try await assignees.answer(board) }
    func kanbanEvents(_ request: KanbanEventsRequest) async throws -> KanbanEventsEnvelope { try await events.answer(request) }
    func kanbanCardDetail(_ request: KanbanCardDetailRequest) async throws -> KanbanCardDetailEnvelope { try await detail.answer(request) }
    func kanbanWorkerLog(_ request: KanbanWorkerLogRequest) async throws -> KanbanWorkerLog { try await log.answer(request) }
    func addKanbanComment(_ request: KanbanAddCommentRequest) async throws -> KanbanAddCommentResponse { try await comment.answer(request) }
    func createKanbanCard(_ request: KanbanCreateCardRequest) async throws -> KanbanCardMutationEnvelope { try await createCard.answer(request) }
    func performKanbanBulkAction(_ request: KanbanBulkActionRequest) async throws -> KanbanBulkActionEnvelope { try await bulk.answer(request) }
    func editKanbanCard(_ request: KanbanEditCardRequest) async throws -> KanbanCardMutationEnvelope { try await editCard.answer(request) }
    func setKanbanCardStatus(_ request: KanbanCardStatusRequest) async throws -> KanbanCardMutationEnvelope { try await status.answer(request) }
    func blockKanbanCard(_ request: KanbanCardActionRequest) async throws -> KanbanCardMutationEnvelope { try await block.answer(request) }
    func unblockKanbanCard(_ request: KanbanCardActionRequest) async throws -> KanbanCardMutationEnvelope { try await unblock.answer(request) }
    func addKanbanDependency(_ request: KanbanDependencyMutationRequest) async throws -> KanbanDependencyMutationEnvelope { try await link.answer(request) }
    func removeKanbanDependency(_ request: KanbanDependencyMutationRequest) async throws -> KanbanDependencyMutationEnvelope { try await unlink.answer(request) }
    func reclaimKanbanCard(cardID: String, board: String) async throws -> KanbanWorkerStopResult { try await reclaim.answer(cardID) }
    func terminateKanbanRun(runID: Int, board: String) async throws -> KanbanWorkerStopResult { try await terminate.answer(runID) }
    func kanbanModelOptions() async throws -> [ModelCatalogGroup] { try await models.answer(()) }
}

func kanbanDecode<T: Decodable>(_ json: String) -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try! decoder.decode(T.self, from: Data(json.utf8))
}
