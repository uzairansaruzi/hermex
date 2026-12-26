import XCTest
@testable import HermesMobile

@MainActor
final class KanbanFeatureStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearSavedKanbanBoards()
    }

    func testBrowsedBoardIsRestoredForTheSameServerAndIsolatedFromOthers() async {
        let defaults = makeIsolatedDefaults()
        let firstServer = URL(string: "https://first.example.test")!
        let secondServer = URL(string: "https://second.example.test")!

        let browsing = KanbanFeatureState(
            server: firstServer,
            client: makeClient(boards: [.success(KanbanFixtures.multiBoards)]),
            defaults: defaults
        )
        await browsing.load()
        await browsing.selectBoard("release")
        XCTAssertEqual(browsing.selectedBoardSlug, "release")

        let restoredClient = makeClient(boards: [.success(KanbanFixtures.multiBoards)])
        let restored = KanbanFeatureState(server: firstServer, client: restoredClient, defaults: defaults)
        await restored.load()
        XCTAssertEqual(restored.selectedBoardSlug, "release")
        XCTAssertEqual(restored.sharedActiveBoardSlug, "main")
        XCTAssertNil(restored.boardSelectionNotice)
        XCTAssertEqual(restoredClient.board.requests, [KanbanBoardRequest(board: "release")])
        XCTAssertEqual(restoredClient.stats.requests, ["release"])
        XCTAssertEqual(restoredClient.assignees.requests, ["release"])

        let otherServer = KanbanFeatureState(
            server: secondServer,
            client: makeClient(boards: [.success(KanbanFixtures.multiBoards)]),
            defaults: defaults
        )
        await otherServer.load()
        XCTAssertEqual(otherServer.selectedBoardSlug, "main")
        XCTAssertEqual(KanbanBoardPreference.savedSlug(for: firstServer, in: defaults), "release")
        XCTAssertEqual(KanbanBoardPreference.savedSlug(for: secondServer, in: defaults), "main")
    }

    func testStaleSavedBoardIsDroppedAndColdStartFallsBackToCurrentBoard() async {
        let defaults = makeIsolatedDefaults()
        let server = URL(string: "https://example.test")!
        KanbanBoardPreference.save("ghost", for: server, in: defaults)
        let client = makeClient(boards: [.success(KanbanFixtures.multiBoards)])
        let state = KanbanFeatureState(server: server, client: client, defaults: defaults)

        await state.load()

        XCTAssertEqual(state.state, .compatible)
        XCTAssertEqual(state.selectedBoardSlug, "main")
        XCTAssertNil(state.boardSelectionNotice)
        XCTAssertEqual(client.board.requests.map(\.board), ["main"])
        XCTAssertEqual(KanbanBoardPreference.savedSlug(for: server, in: defaults), "main")
    }

    private func makeClient(
        backend: KanbanBackend = .webui,
        configuration: Result<KanbanConfiguration, Error> = .success(KanbanFixtures.configuration),
        boards: [Result<KanbanBoardsResponse, Error>] = [.success(KanbanFixtures.boards)],
        board: [Result<KanbanBoardSnapshot, Error>] = [.success(mutationSnapshot())],
        dispatch: Result<KanbanDispatchResult, Error> = .success(KanbanFixtures.dispatchResult),
        status: [Result<KanbanCardMutationEnvelope, Error>] = [],
        detail: [Result<KanbanCardDetailEnvelope, Error>] = []
    ) -> KanbanFake {
        let client = KanbanFake(backend: backend)
        client.configuration.replies([configuration])
        client.boards.replies(boards)
        client.board.replies(board)
        client.createBoard.replies([.success(kanbanDecode(#"{"board":{"slug":"release"},"current":"main","read_only":false}"#))])
        client.dispatch.replies([dispatch])
        client.status.replies(status)
        client.detail.replies(detail)
        return client
    }

    private func makeArchivableClient(backend: KanbanBackend, refusingRestore: Bool = false) -> KanbanFake {
        let client = makeClient(backend: backend)
        var statuses = ["CARD-1": "ready", "CARD-2": "ready"]
        client.board.reply = { _, _ in
            let cards = statuses.filter { $0.value == "ready" }.keys.sorted()
                .map { #"{"id":"\#($0)","status":"ready"}"# }.joined(separator: ",")
            return kanbanDecode(#"{"changed":true,"read_only":false,"columns":[{"name":"triage","tasks":[]},{"name":"ready","tasks":[\#(cards)]}]}"#)
        }
        client.detail.reply = { request, _ in
            kanbanDecode(#"{"task":{"id":"\#(request.cardID)","status":"\#(statuses[request.cardID] ?? "")"}}"#)
        }
        client.status.reply = { request, _ in
            if refusingRestore, request.status != "archived" { throw APIError.http(statusCode: 409, body: nil) }
            statuses[request.cardID] = request.status
            return kanbanDecode(#"{"task":{"id":"\#(request.cardID)","status":"\#(request.status)"}}"#)
        }
        return client
    }

    private func makeBulkClient(
        board: [Result<KanbanBoardSnapshot, Error>],
        boards: [Result<KanbanBoardsResponse, Error>] = [.success(KanbanFixtures.boards)],
        bulk: [Result<KanbanWriteReply, Error>],
        detail: [String: [Result<KanbanCardDetailEnvelope, Error>]]
    ) -> KanbanFake {
        let client = makeClient(boards: boards, board: board)
        client.bulk.replies(bulk)
        var remaining = detail
        client.detail.reply = { request, _ in
            guard let next = remaining[request.cardID]?.first else { throw KanbanResponseError.nonJSONContentType }
            remaining[request.cardID]?.removeFirst()
            return try next.get()
        }
        return client
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "KanbanFeatureStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    func testCommentCapabilityUsesEnvelopePermissionAndHonorsExplicitBoardReadOnly() async {
        let writable = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient()
        )
        await writable.load()

        XCTAssertNil(writable.selectedBoard?.readOnly)
        XCTAssertTrue(writable.canAddComments)
        XCTAssertTrue(writable.canMutateCards)
        let readOnlyCard: KanbanCardDetailEnvelope = kanbanDecode(
            #"{"task":{"id":"CARD-1","status":"ready"},"read_only":true}"#
        )
        XCTAssertNil(writable.makeEditCardEditorState(detail: readOnlyCard))

        let explicitReadOnly = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(boards: [.success(KanbanFixtures.readOnlyBoard)])
        )
        await explicitReadOnly.load()
        XCTAssertEqual(explicitReadOnly.selectedBoard?.readOnly, true)
        XCTAssertFalse(explicitReadOnly.canAddComments)
        XCTAssertFalse(explicitReadOnly.canMutateCards)
    }

    func testSignInNetworkServerAndContractFailuresStayDistinct() async {
        let signedOut = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(configuration: .failure(APIError.unauthorized))
        )
        await signedOut.load()
        XCTAssertEqual(signedOut.state, .authenticationRequired)

        let network = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(configuration: .failure(APIError.network(underlying: URLError(.notConnectedToInternet))))
        )
        await network.load()
        XCTAssertEqual(network.state, .networkUnavailable)

        let server = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(configuration: .failure(APIError.http(statusCode: 503, body: nil)))
        )
        await server.load()
        XCTAssertEqual(server.state, .serverUnavailable)

        let contract = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(configuration: .failure(KanbanResponseError.nonJSONContentType))
        )
        await contract.load()
        XCTAssertEqual(contract.state, .incompatibleContract)
    }

    func testReappearingWithALoadedBoardKeepsItWithoutRequests() async {
        let client = makeClient()
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.loadIfNeeded()
        let loadedCards = state.allCards

        await state.loadIfNeeded()

        XCTAssertEqual(state.state, .compatible)
        XCTAssertEqual(state.allCards, loadedCards)
        XCTAssertEqual(client.readCounts, [1, 1, 1, 1, 1], "Returning to a loaded Board must not repeat the handshake.")
    }

    func testReappearingWithoutALoadedBoardColdLoadsAgain() async {
        let client = makeClient(configuration: .failure(CancellationError()))
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.loadIfNeeded()
        XCTAssertEqual(state.state, .idle)

        await state.loadIfNeeded()

        XCTAssertEqual(client.readCounts, [2, 0, 0, 0, 0])
    }

    func testReappearingAfterACancelledSupplementaryReadFinishesItWithoutColdLoad() async {
        let client = makeClient()
        client.stats.reply = { _, call in
            guard call == 1 else { return KanbanFixtures.stats }
            withUnsafeCurrentTask { $0?.cancel() }
            throw CancellationError()
        }
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await Task { await state.loadIfNeeded() }.value
        XCTAssertNotNil(state.snapshot)
        XCTAssertNil(state.assigneeHistory)

        await state.loadIfNeeded()

        XCTAssertNotNil(state.stats)
        XCTAssertNotNil(state.assigneeHistory)
        XCTAssertEqual(client.readCounts, [1, 1, 2, 2, 1], "Finishing the reads must keep the loaded Board instead of repeating the handshake.")
    }

    func testStatusSearchUnknownStatusAndClearFiltersUseLoadedBoardData() async {
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(board: [.success(KanbanFixtures.richSnapshot)])
        )
        await state.load()

        XCTAssertEqual(
            Array(state.availableStatuses.prefix(6)),
            ["triage", "todo", "ready", "running", "blocked", "done"]
        )
        XCTAssertFalse(state.availableStatuses.contains("scheduled"))
        XCTAssertFalse(state.availableStatuses.contains("review"))
        XCTAssertTrue(state.availableStatuses.contains("future"))
        state.selectedStatus = "ready"
        for query in ["CARD-1", "Status Focus", "markdown", "builder", "mobile"] {
            state.searchText = query
            XCTAssertEqual(state.visibleCards.map(\.cardID), ["CARD-1"], query)
        }

        state.searchText = "missing"
        XCTAssertTrue(state.visibleCards.isEmpty)
        await state.applyFilters(profile: "builder", tenant: "mobile", includeArchived: true, onlyMine: false)
        XCTAssertTrue(state.hasActiveFilters)
        await state.clearFilters()
        XCTAssertFalse(state.hasActiveFilters)
        XCTAssertEqual(state.selectedStatus, "ready")
    }

    func testFilterAndBoardTransitionsPreserveLocalPresentationState() async {
        let client = makeClient(boards: [.success(KanbanFixtures.multiBoards)], board: [.success(KanbanFixtures.richSnapshot)])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        state.selectedStatus = "running"
        state.searchText = "worker"
        state.groupByProfile = true

        await state.applyFilters(profile: "review", tenant: "ops", includeArchived: true, onlyMine: true)
        XCTAssertNil(state.selectedProfile)
        XCTAssertEqual(state.selectedTenant, "ops")
        XCTAssertTrue(state.onlyMine)
        XCTAssertTrue(state.includeArchived)
        XCTAssertEqual(client.board.requests.last, KanbanBoardRequest(
            board: "main",
            tenant: "ops",
            includeArchived: true,
            onlyMine: true
        ))

        await state.selectBoard("release")
        XCTAssertEqual(state.selectedBoardSlug, "release")
        XCTAssertEqual(state.selectedStatus, "running")
        XCTAssertEqual(state.searchText, "worker")
        XCTAssertTrue(state.groupByProfile)
        XCTAssertEqual(state.selectedTenant, "ops")
        XCTAssertTrue(state.includeArchived)
        XCTAssertTrue(state.onlyMine)
    }

    func testBoardSwitchClearsBoardScopedDataAndRevalidatesCompatibility() async {
        let client = makeClient(
            boards: [.success(KanbanFixtures.multiBoards)],
            board: [.success(KanbanFixtures.supportedSnapshot), .success(KanbanFixtures.futureSnapshot)]
        )
        let releaseRead = client.board.hold(call: 2)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        XCTAssertNotNil(state.snapshot)
        XCTAssertNotNil(state.stats)
        XCTAssertNotNil(state.assigneeHistory)

        let switchBoard = Task { await state.selectBoard("release") }
        await fulfillment(of: [releaseRead], timeout: 5)

        XCTAssertEqual(state.selectedBoardSlug, "release")
        XCTAssertNil(state.snapshot)
        XCTAssertNil(state.stats)
        XCTAssertNil(state.assigneeHistory)
        XCTAssertTrue(state.isRefreshing)
        XCTAssertTrue(state.showsBoardLoadingRow)

        client.board.release(call: 2)
        await switchBoard.value

        XCTAssertEqual(state.report?.board.slug, "release")
        XCTAssertEqual(state.report?.warnings, [.unsupportedStatus("future")])
        XCTAssertEqual(state.state, .partial)
        XCTAssertEqual(state.allCards.map(\.cardID), ["FUTURE-1"])
    }

    func testRefreshRejectsMissingChangedAndPreservesStableCards() async {
        let client = makeClient(board: [.success(KanbanFixtures.richSnapshot), .success(KanbanFixtures.missingChangedSnapshot)])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let before = state.allCards

        await state.refresh()

        XCTAssertEqual(state.allCards, before)
        XCTAssertTrue(state.refreshFailed)
    }

    func testStaleFilteredReadCannotReplaceNewerFilterResult() async {
        let client = makeClient(board: [
            .success(KanbanFixtures.richSnapshot), .success(KanbanFixtures.staleSnapshot), .success(KanbanFixtures.newSnapshot)
        ])
        let heldRead = client.board.hold(call: 2)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        let stale = Task { await state.setTenantFilter("ops") }
        await fulfillment(of: [heldRead], timeout: 5)
        await state.setProfileFilter("review")
        XCTAssertEqual(state.allCards.first?.cardID, "NEW")

        client.board.release(call: 2)
        await stale.value
        XCTAssertEqual(state.allCards.first?.cardID, "NEW")
    }

    func testFilterChangeShowsTheLoadingRowOverTheOldFilterSnapshot() async {
        let client = makeClient(board: [
            .success(KanbanFixtures.richSnapshot), .success(KanbanFixtures.staleSnapshot), .success(KanbanFixtures.newSnapshot)
        ])
        let heldRead = client.board.hold(call: 2)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        let filter = Task { await state.setTenantFilter("ops") }
        await fulfillment(of: [heldRead], timeout: 5)

        XCTAssertNotNil(state.snapshot)
        XCTAssertTrue(state.showsBoardLoadingRow)

        client.board.release(call: 2)
        await filter.value
        XCTAssertFalse(state.showsBoardLoadingRow)
    }

    func testBoardRowPresentationSeparatesLocalBrowsingFromApplicableMenuActions() {
        let rows: [(board: String, selected: String, active: String, browses: String?, actions: [KanbanBoardRowAction])] = [
            ("release", "main", "main", "release", [.edit, .makeActive, .archive]),
            ("release", "release", "release", nil, [.edit, .archive]),
            ("default", "release", "release", "default", [.edit, .makeActive])
        ]
        for row in rows {
            let presentation = KanbanBoardRowPresentation(
                board: kanbanDecode(#"{"slug":"\#(row.board)"}"#),
                selectedBoardSlug: row.selected,
                sharedActiveBoardSlug: row.active,
                canManageBoards: true
            )
            XCTAssertEqual(presentation.browseSlug, row.browses, "\(row)")
            XCTAssertEqual(presentation.actions, row.actions, "\(row)")
            XCTAssertEqual(presentation.isBrowsing, row.selected == row.board, "\(row)")
            XCTAssertEqual(presentation.isActive, row.active == row.board, "\(row)")
            XCTAssertTrue(presentation.mutationsAreEnabled, "\(row)")
        }
    }

    func testARetriedCardsAgeCountsFromItsCurrentRun() {
        let cards: [KanbanCard] = kanbanDecode("""
        [{"id":"retried","status":"running","started_at":1000,"current_run_started_at":87400,
          "age":{"created_age_seconds":90000,"started_age_seconds":86460}},
         {"id":"older-host","status":"running","started_at":1000,
          "age":{"created_age_seconds":90000,"started_age_seconds":86460}}]
        """)
        XCTAssertEqual(cards[0].ageSeconds, 60)
        XCTAssertEqual(cards[0].staleness, .none)
        XCTAssertEqual(cards[1].ageSeconds, 86460)
        XCTAssertEqual(cards[1].staleness, .critical)
    }

    func testAgeDictionaryDrivesStalenessOnHermesAndWebUI() throws {
        let snapshot: KanbanBoardSnapshot = kanbanDecode("""
        {"columns":[
          {"name":"running","tasks":[
            {"id":"hermes-running","status":"running","age":{"created_age_seconds":90000,"started_age_seconds":700,"time_to_complete_seconds":null}},
            {"id":"webui-running","status":"running","age_seconds":{"created_age_seconds":10,"started_age_seconds":3600},"age":{"created_age_seconds":10,"started_age_seconds":3600}},
            {"id":"not-started","status":"running","age":{"created_age_seconds":90000,"started_age_seconds":null}}]},
          {"name":"ready","tasks":[{"id":"hermes-ready","status":"ready","age":{"created_age_seconds":3600,"started_age_seconds":null}}]},
          {"name":"blocked","tasks":[{"id":"webui-blocked","status":"blocked","age":{"created_age_seconds":86400,"started_age_seconds":5}}]},
          {"name":"todo","tasks":[{"id":"hermes-todo","status":"todo","age":{"created_age_seconds":999999}}]}
        ]}
        """)
        let cards = snapshot.columns?.flatMap { $0.cards ?? [] } ?? []

        XCTAssertEqual(cards.map(\.staleness), [.warning, .critical, .none, .warning, .critical, .none])
        XCTAssertEqual(cards.first?.ageSeconds, 700, "a running Card shows how long it has run")
        XCTAssertEqual(cards.last?.ageSeconds, 999_999)
    }

    func testPreviewDispatchIsOptionalSingleFlightTimestampedAndBecomesStaleAfterRefresh() async {
        let completedAt = Date(timeIntervalSince1970: 1_750_000_000)
        let client = makeClient()
        let heldDispatch = client.dispatch.hold(call: 1)
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client,
            now: { completedAt }
        )
        await state.load()

        let preview = Task { await state.previewDispatch() }
        await fulfillment(of: [heldDispatch], timeout: 5)
        await state.previewDispatch()

        XCTAssertEqual(client.dispatch.count, 1)
        XCTAssertEqual(state.dispatcherAvailability, .busy)
        client.dispatch.release(call: 1)
        await preview.value

        XCTAssertEqual(state.dispatchState?.mode, .preview)
        XCTAssertEqual(state.dispatchState?.phase, .succeeded)
        XCTAssertEqual(state.dispatchState?.completedAt, completedAt)
        XCTAssertEqual(client.dispatch.requests.first?.dryRun, true)
        XCTAssertFalse(state.isPreviewStale)

        await state.refresh()

        XCTAssertTrue(state.isPreviewStale)
        XCTAssertEqual(client.dispatch.count, 1)
    }

    func testRunDispatcherJoinsBoardWideLockAndAlwaysReconcilesWithoutRequiringPreview() async {
        let client = makeClient(boards: [.success(KanbanFixtures.multiBoards)])
        let heldDispatch = client.dispatch.hold(call: 1)
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client
        )
        await state.load()

        let run = Task { await state.runDispatcher() }
        await fulfillment(of: [heldDispatch], timeout: 5)

        XCTAssertFalse(state.canMutateCards)
        XCTAssertFalse(state.canManageBoards)
        XCTAssertEqual(state.dispatcherAvailability, .busy)
        await state.previewDispatch()
        await state.selectBoard("release")
        XCTAssertEqual(client.dispatch.count, 1)
        XCTAssertEqual(state.selectedBoardSlug, "main")

        client.dispatch.release(call: 1)
        await run.value

        XCTAssertEqual(state.dispatchState?.mode, .run)
        XCTAssertEqual(state.dispatchState?.phase, .succeeded)
        XCTAssertEqual(state.dispatchState?.result?.spawned, 1)
        XCTAssertEqual(client.dispatch.requests.first?.dryRun, false)
        XCTAssertEqual(client.board.count, 2, "Run must refetch the canonical Board.")
        XCTAssertTrue(state.canMutateCards)
    }

    func testAmbiguousRunRequiresSuccessfulRefreshAndAcknowledgementBeforeManualRetry() async {
        let client = makeClient(dispatch: .failure(APIError.network(underlying: URLError(.timedOut))))
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client
        )
        await state.load()

        await state.runDispatcher()

        XCTAssertEqual(state.dispatchState?.phase, .outcomeUncertain)
        XCTAssertFalse(state.dispatchState?.canAcknowledgeUncertainOutcome == true)
        XCTAssertEqual(state.dispatcherAvailability, .outcomeUncertain)
        XCTAssertNil(state.dispatchState?.result)
        XCTAssertEqual(client.dispatch.count, 1)
        XCTAssertEqual(client.board.count, 2)

        state.dismissDispatchResult()
        XCTAssertEqual(state.dispatchState?.phase, .outcomeUncertain)
        await state.runDispatcher()
        XCTAssertEqual(client.dispatch.count, 1)

        await state.refreshUncertainDispatchOutcome()

        XCTAssertEqual(state.dispatchState?.phase, .outcomeUncertain)
        XCTAssertTrue(state.dispatchState?.canAcknowledgeUncertainOutcome == true)
        XCTAssertEqual(client.dispatch.count, 1, "A refresh must never retry Run Dispatcher.")
        XCTAssertEqual(client.board.count, 3)

        state.dismissDispatchResult()
        XCTAssertNil(state.dispatchState)

        await state.runDispatcher()

        XCTAssertEqual(client.dispatch.count, 2, "Only an acknowledged manual retry may submit again.")
        XCTAssertEqual(client.board.count, 4)
    }

    func testKnownDispatchResultResolvesAfterFailedReconciliationThenSuccessfulRefresh() async {
        let client = makeClient(board: [
            .success(mutationSnapshot()),
            .failure(APIError.http(statusCode: 503, body: nil)),
            .success(mutationSnapshot(status: "running"))
        ])
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client
        )
        await state.load()

        await state.runDispatcher()

        XCTAssertEqual(state.dispatchState?.phase, .outcomeUncertain)
        XCTAssertNotNil(state.dispatchState?.result)
        XCTAssertTrue(state.refreshFailed)
        XCTAssertEqual(state.dispatcherAvailability, .refreshFailed)

        await state.refreshUncertainDispatchOutcome()

        XCTAssertEqual(state.dispatchState?.phase, .succeeded)
        XCTAssertFalse(state.refreshFailed)
        XCTAssertEqual(client.dispatch.count, 1)
        XCTAssertEqual(client.board.count, 3)
    }

    func testDispatcherRefusalIncompatibilityPartialCapabilityAndOfflineStayDistinct() async {
        let refusalClient = makeClient(dispatch: .failure(APIError.http(statusCode: 409, body: nil)))
        let refusal = KanbanFeatureState(
            server: URL(string: "https://refusal.example.test")!,
            client: refusalClient
        )
        await refusal.load()
        await refusal.runDispatcher()
        XCTAssertEqual(refusal.dispatchState?.phase, .refused)
        XCTAssertFalse(refusal.dispatcherCapabilityIsIncompatible)

        let incompatibleClient = makeClient(dispatch: .failure(APIError.http(statusCode: 404, body: nil)))
        let incompatible = KanbanFeatureState(
            server: URL(string: "https://old.example.test")!,
            client: incompatibleClient
        )
        await incompatible.load()
        await incompatible.previewDispatch()
        XCTAssertEqual(incompatible.dispatchState?.phase, .refused)
        XCTAssertEqual(incompatible.dispatcherAvailability, .incompatible)

        let partialClient = makeClient()
        partialClient.stats.replies([.failure(KanbanResponseError.nonJSONContentType)])
        let partial = KanbanFeatureState(
            server: URL(string: "https://partial.example.test")!,
            client: partialClient
        )
        await partial.load()
        XCTAssertEqual(partial.state, .partial)
        XCTAssertEqual(partial.dispatcherAvailability, .available)

        let missingWriteCapability = makeClient(configuration: .success(kanbanDecode(
            #"{"columns":["triage","todo","ready","running","blocked","done"]}"#
        )))
        let unavailable = KanbanFeatureState(
            server: URL(string: "https://unknown.example.test")!,
            client: missingWriteCapability
        )
        await unavailable.load()
        XCTAssertEqual(unavailable.state, .partial)
        XCTAssertEqual(unavailable.dispatcherAvailability, .incompatible)

        let offlineClient = makeClient(dispatch: .failure(APIError.network(underlying: URLError(.notConnectedToInternet))))
        let offline = KanbanFeatureState(
            server: URL(string: "https://offline.example.test")!,
            client: offlineClient
        )
        await offline.load()
        await offline.previewDispatch()
        XCTAssertEqual(offline.dispatchState?.phase, .failed)
        XCTAssertEqual(offline.dispatcherAvailability, .offline)
    }

    func testRunReportsARemovedBoard() async {
        let client = makeClient(boards: [.success(KanbanFixtures.boards), .success(KanbanFixtures.releaseBoard)])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        await state.runDispatcher()

        XCTAssertEqual(state.dispatchState?.phase, .boardUnavailable)
        XCTAssertNil(state.selectedBoardSlug)
        XCTAssertNotNil(state.boardSelectionNotice)
    }

    func testObsoleteDispatchCollectionCannotOverwriteReloadedState() async {
        let client = makeClient(boards: [
            .success(KanbanFixtures.boards), .success(KanbanFixtures.releaseBoard), .success(KanbanFixtures.boards)
        ])
        let heldCollection = client.boards.hold(call: 2)
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: client
        )
        await state.load()

        let run = Task { await state.runDispatcher() }
        await fulfillment(of: [heldCollection], timeout: 5)

        await state.load()
        client.boards.release(call: 2)
        await run.value

        XCTAssertEqual(state.selectedBoardSlug, "main")
        XCTAssertEqual(state.boards.compactMap(\.slug), ["main"])
        XCTAssertNil(state.boardSelectionNotice)
        XCTAssertNil(state.dispatchState)
    }

    func testCardMutationsAreOptimisticSerializedPerCardAndConcurrentAcrossCards() async throws {
        let client = makeClient()
        client.status.reply = { request, _ in kanbanDecode(#"{"task":{"id":"\#(request.cardID)","status":"\#(request.status)"}}"#) }
        client.status.hold(call: 1)
        client.status.hold(call: 2)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let firstCard = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        let secondCard = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-2" })

        let firstWrite = Task { await state.perform(.status("ready"), on: firstCard) }
        await fulfillment(of: [client.status.calls(reaching: 1)], timeout: 5)
        XCTAssertEqual(state.allCards.first { $0.cardID == "CARD-1" }?.status?.rawValue, "ready")
        XCTAssertEqual(state.mutationState(for: "CARD-1")?.phase, .updating)

        await state.refresh()
        XCTAssertEqual(state.allCards.first { $0.cardID == "CARD-1" }?.status?.rawValue, "ready")

        let duplicateWrite = Task { await state.completeCard(firstCard) }
        let unrelatedWrite = Task { await state.perform(.status("todo"), on: secondCard) }
        await fulfillment(of: [client.status.calls(reaching: 2)], timeout: 5)
        XCTAssertEqual(client.status.requests.map(\.cardID), ["CARD-1", "CARD-2"])

        client.status.release(call: 1)
        client.status.release(call: 2)
        await firstWrite.value
        await duplicateWrite.value
        await unrelatedWrite.value

        XCTAssertEqual(state.mutationState(for: "CARD-1")?.phase, .succeeded)
        XCTAssertEqual(state.mutationState(for: "CARD-2")?.phase, .succeeded)
    }

    func testAmbiguousMutationRequiresReconciliationBeforeTryAgain() async throws {
        let network = APIError.network(underlying: URLError(.networkConnectionLost))
        let client = makeClient(
            status: [.failure(network)],
            detail: [
                .failure(network),
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"done"}}"#))
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.completeCard(card)

        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .outcomeUncertain)
        XCTAssertEqual(client.status.count, 1)
        await state.refresh()
        XCTAssertEqual(
            state.allCards.first { $0.cardID == card.cardID }?.status?.rawValue,
            "todo",
            "An ordinary refresh must preserve the recoverable Card until uncertainty is explicitly checked."
        )
        await state.checkUncertainMutation(for: card)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .succeeded)
        XCTAssertEqual(client.status.count, 1, "A result check must never repeat the write.")
    }

    func testArchiveUndoUsesFreshAuthoritativeStateAndDependencyRefusalsPersist() async throws {
        let client = makeClient(
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"archived"}}"#)),
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"todo"}}"#))
            ],
            detail: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"archived"}}"#))
            ]
        )
        client.link.replies([.failure(APIError.http(statusCode: 409, body: #"{"error":"cycle"}"#))])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.archiveCard(card)
        XCTAssertTrue(state.hasAvailableArchiveUndo)
        XCTAssertFalse(state.allCards.contains { $0.cardID == card.cardID })

        await state.undoArchive()
        XCTAssertEqual(state.allCards.first { $0.cardID == card.cardID }?.status?.rawValue, "todo")
        XCTAssertEqual(client.detail.count, 1, "Undo must read current authoritative state first.")

        let restored = try XCTUnwrap(state.allCards.first { $0.cardID == card.cardID })
        await state.addPrerequisite("CARD-2", to: restored)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .failed)
        XCTAssertEqual(client.link.count, 1)
    }

    func testUnknownStatusAndRunningDestinationCannotConstructWrites() async throws {
        let client = makeClient(board: [.success(mutationSnapshot(status: "future"))])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        XCTAssertFalse(state.canMutateCard(card))
        let detail: KanbanCardDetailEnvelope = kanbanDecode(
            #"{"task":{"id":"CARD-1","status":"future"},"read_only":false}"#
        )
        XCTAssertNil(state.makeEditCardEditorState(detail: detail))
        await state.perform(.status("running"), on: card)
        XCTAssertEqual(client.status.count, 0)
    }

    func testRunningExitRequiresExplicitConfirmationBeforeWriteConstruction() async throws {
        let client = makeClient(
            board: [.success(mutationSnapshot(status: "running"))],
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"done"}}"#))
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.completeCard(card)
        XCTAssertEqual(client.status.count, 0)

        await state.completeCard(card, confirmingRunningExit: true)
        XCTAssertEqual(client.status.count, 1)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .succeeded)
    }

    func testALostReclaimReplySettlesByWhetherTheStoppedRunStillRuns() async throws {
        for (landed, phase) in [
            (#""status":"ready""#, KanbanCardMutationPhase.succeeded),
            (#""status":"running","current_run_id":7"#, .failed),
            (#""status":"running""#, .failed),
            (#""status":"running","current_run_id":8"#, .outcomeUncertain)
        ] {
            let client = makeClient(
                backend: .hermes,
                board: [.success(mutationSnapshot(status: "running", runID: 7))],
                detail: [.success(kanbanDecode(#"{"task":{"id":"CARD-1",\#(landed)}}"#))]
            )
            client.reclaim.replies([.failure(URLError(.networkConnectionLost))])
            let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
            await state.load()
            let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

            await state.reclaimCard(card)

            XCTAssertEqual(state.mutationState(for: "CARD-1")?.phase, phase, landed)
            XCTAssertEqual(client.reclaim.count, 1, "A lost reply is checked, never sent again.")
        }
    }

    func testUncertainArchiveUndoStaysRecoverableAndChecksBeforeAnotherWrite() async throws {
        let network = APIError.network(underlying: URLError(.networkConnectionLost))
        let client = makeClient(
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .failure(network)
            ],
            detail: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .failure(network),
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"todo"}}"#))
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.archiveCard(card)
        await state.undoArchive()
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .outcomeUncertain)
        XCTAssertTrue(state.hasAvailableArchiveUndo)
        XCTAssertEqual(client.status.count, 2)

        let recoveryCard = try XCTUnwrap(state.archiveUndo?.card)
        await state.checkUncertainMutation(for: recoveryCard)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .succeeded)
        XCTAssertFalse(state.hasAvailableArchiveUndo)
        XCTAssertEqual(client.status.count, 2, "Checking an uncertain Undo must not repeat the write.")
    }

    func testSuccessfulStatusPresentationPersistsUntilFreshDetailLoads() async throws {
        let client = makeClient(
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"done"}}"#))
            ],
            detail: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"done"}}"#))
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let staleCard = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        let detailState = try XCTUnwrap(state.makeCardDetailState(cardID: "CARD-1"))

        await state.completeCard(staleCard)

        XCTAssertEqual(state.displayedCard(staleCard).status?.rawValue, "done")
        await state.refresh()
        XCTAssertEqual(
            state.allCards.first { $0.cardID == "CARD-1" }?.status?.rawValue,
            "todo",
            "A settled detail overlay must not mask a later authoritative Board refresh."
        )
        XCTAssertEqual(state.displayedCard(staleCard).status?.rawValue, "done")
        await detailState.load()
        let laterCanonical: KanbanCardDetailEnvelope = kanbanDecode(
            #"{"task":{"id":"CARD-1","status":"ready"}}"#
        )
        XCTAssertEqual(
            state.displayedCard(try XCTUnwrap(laterCanonical.card)).status?.rawValue,
            "ready",
            "A successful detail load must retire the settled status overlay."
        )
    }

    func testUndoArchiveRunsOnceAndNeverWritesToAnotherBoard() async throws {
        let client = makeClient(
            boards: [.success(KanbanFixtures.multiBoards)],
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"todo"}}"#))
            ],
            detail: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"todo"}}"#))
            ]
        )
        let heldRead = client.detail.hold(call: 1)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        await state.archiveCard(card)

        let firstTap = Task { await state.undoArchive() }
        await fulfillment(of: [heldRead], timeout: 5)
        await state.undoArchive()
        await state.selectBoard("release")
        client.detail.release(call: 1)
        await firstTap.value

        XCTAssertEqual(client.detail.count, 1)
        XCTAssertEqual(client.status.count, 1, "The restore must not reach the Board chosen meanwhile.")
        XCTAssertNil(state.mutationState(for: card.cardID))
    }

    func testUndoArchiveRestoresTheCardWhileTheBoardRefreshes() async throws {
        for backend in [KanbanBackend.hermes, .webui] {
            let client = makeArchivableClient(backend: backend)
            let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
            await state.load()
            await state.archiveCard(try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" }))
            let refreshCall = client.board.count + 1
            let heldRefresh = client.board.hold(call: refreshCall)
            let refresh = Task { await state.refresh() }
            await fulfillment(of: [heldRefresh], timeout: 5)

            await state.undoArchive()
            client.board.release(call: refreshCall)
            await refresh.value

            XCTAssertEqual(client.status.requests.map(\.status), ["archived", "ready"], "\(backend)")
            XCTAssertEqual(state.status(ofCard: "CARD-1"), "ready", "\(backend): the older refresh must not hide the Card.")
            XCTAssertFalse(state.hasAvailableArchiveUndo, "\(backend)")
        }
    }

    func testFinishingAnUndoKeepsTheOfferOfACardArchivedSince() async throws {
        for restoreFails in [false, true] {
            let client = makeArchivableClient(backend: .hermes, refusingRestore: restoreFails)
            let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
            await state.load()
            await state.archiveCard(try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" }))
            let heldRead = client.detail.hold(call: 1)
            let undo = Task { await state.undoArchive() }
            await fulfillment(of: [heldRead], timeout: 5)
            await state.archiveCard(try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-2" }))

            client.detail.release(call: 1)
            await undo.value

            XCTAssertEqual(client.status.count, 3)
            XCTAssertEqual(state.archiveUndo?.cardID, "CARD-2", "restore fails: \(restoreFails)")
            XCTAssertTrue(state.hasAvailableArchiveUndo)
        }
    }

    func testACardThatReappearsAfterAnUnclearWriteShowsItsOwnStatus() async throws {
        let client = makeClient(
            status: [.failure(APIError.network(underlying: URLError(.networkConnectionLost)))],
            detail: [.failure(APIError.http(statusCode: 404, body: nil))]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.completeCard(card)
        await state.refresh()

        XCTAssertEqual(state.allCards.first { $0.cardID == card.cardID }?.status?.rawValue, "todo")
    }

    func testUndoArchiveNotFoundDuringPrefetchClearsRecoveryOffer() async throws {
        let client = makeClient(
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#))
            ],
            detail: [.failure(APIError.http(statusCode: 404, body: nil))]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.archiveCard(card)
        await state.undoArchive()

        XCTAssertFalse(state.hasAvailableArchiveUndo)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .failed)
    }

    func testUndoArchiveNotFoundDuringUncertainCheckClearsRecoveryOffer() async throws {
        let network = APIError.network(underlying: URLError(.networkConnectionLost))
        let client = makeClient(
            status: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .failure(network)
            ],
            detail: [
                .success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"archived"}}"#)),
                .failure(network),
                .failure(APIError.http(statusCode: 404, body: nil))
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.archiveCard(card)
        await state.undoArchive()
        let recoveryCard = try XCTUnwrap(state.archiveUndo?.card)
        await state.checkUncertainMutation(for: recoveryCard)

        XCTAssertFalse(state.hasAvailableArchiveUndo)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .failed)
    }

    func testFullLoadAndBoardSwitchClearSettledMutationPresentation() async throws {
        let client = makeClient(
            boards: [.success(KanbanFixtures.multiBoards)],
            status: [.success(kanbanDecode(#"{"task":{"id":"CARD-1","status":"done"}}"#))]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        var card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        await state.completeCard(card)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .succeeded)
        await state.load()
        XCTAssertNil(state.mutationState(for: card.cardID))
        XCTAssertEqual(state.displayedCard(card).status?.rawValue, "todo")

        card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        await state.completeCard(card)
        XCTAssertEqual(state.mutationState(for: card.cardID)?.phase, .succeeded)
        await state.selectBoard("release")
        XCTAssertNil(state.mutationState(for: card.cardID))
        XCTAssertEqual(state.displayedCard(card).status?.rawValue, "todo")
    }

    func testCardSelectionSurvivesFiltersAndRefreshButNeverCrossesBoards() async throws {
        let client = makeClient(boards: [.success(KanbanFixtures.multiBoards)], board: [.success(KanbanFixtures.richSnapshot)])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let card = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })

        state.beginSelectingCards()
        state.toggleCardSelection(card)
        await state.applyFilters(profile: "builder", tenant: "mobile", includeArchived: false, onlyMine: false)
        await state.refresh()

        XCTAssertTrue(state.isSelectingCards)
        XCTAssertEqual(state.selectedCardIDs, ["CARD-1"])
        XCTAssertEqual(state.selectedCardCount, 1)

        await state.selectBoard("release")
        XCTAssertFalse(state.isSelectingCards)
        XCTAssertTrue(state.selectedCardIDs.isEmpty)
        XCTAssertNil(state.bulkActionSummary)
    }

    func testBulkAvailabilityExplainsUnknownStatusAndRejectsInvalidActions() async throws {
        let state = KanbanFeatureState(
            server: URL(string: "https://example.test")!,
            client: makeClient(board: [.success(KanbanFixtures.richSnapshot)])
        )
        await state.load()
        let unknown = try XCTUnwrap(state.allCards.first { $0.cardID == "FUTURE-1" })
        state.beginSelectingCards()
        state.toggleCardSelection(unknown)

        XCTAssertEqual(state.bulkActionsAvailability, .unknownStatus)
        XCTAssertFalse(state.canSubmitBulkAction(.changeStatus("running")))
        XCTAssertFalse(state.canSubmitBulkAction(.setPriority(101)))
        XCTAssertFalse(state.canSubmitBulkAction(.assignProfile("not-a-profile")))
    }

    func testBulkPartialResultRefetchesEveryCardAndRetryTargetsOnlyFailed() async throws {
        let client = makeBulkClient(
            board: [
                .success(bulkSnapshot(firstStatus: "todo", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "done"))
            ],
            bulk: [
                .success(kanbanDecode(
                    #"{"results":[{"id":"CARD-1","ok":true},{"id":"CARD-2","ok":false,"error":"refused"}],"read_only":false}"#
                )),
                .success(kanbanDecode(#"{"results":[{"id":"CARD-2","ok":true}],"read_only":false}"#))
            ],
            detail: [
                "CARD-1": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"done"}}"#))
                ],
                "CARD-2": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-2","title":"Second","status":"todo"}}"#)),
                    .success(kanbanDecode(#"{"task":{"id":"CARD-2","title":"Second","status":"done"}}"#))
                ]
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        state.beginSelectingCards()
        state.allCards.forEach(state.toggleCardSelection)

        await state.performBulkAction(.changeStatus("done"))

        XCTAssertEqual(state.bulkActionSummary?.succeededCount, 1)
        XCTAssertEqual(state.bulkActionSummary?.failedCount, 1)
        XCTAssertEqual(state.bulkActionSummary?.uncertainCount, 0)
        XCTAssertEqual(state.selectedCardIDs, ["CARD-2"])
        XCTAssertTrue(state.canRetryFailedBulkAction)
        let firstDetailRequests = client.detail.requests.map(\.cardID)
        XCTAssertEqual(Set(firstDetailRequests), ["CARD-1", "CARD-2"])

        await state.retryFailedBulkAction()

        XCTAssertEqual(state.bulkActionSummary?.succeededCount, 1)
        XCTAssertEqual(state.bulkActionSummary?.failedCount, 0)
        XCTAssertTrue(state.selectedCardIDs.isEmpty)
        XCTAssertFalse(state.canRetryFailedBulkAction)
        let requests = client.bulk.requests
        XCTAssertEqual(requests.map(\.cardIDs), [["CARD-1", "CARD-2"], ["CARD-2"]])
    }

    func testBulkMalformedReconciliationRemainsSelectedButCannotBlindlyRetry() async throws {
        let client = makeBulkClient(
            board: [
                .success(bulkSnapshot(firstStatus: "todo", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "todo"))
            ],
            bulk: [
                .success(kanbanDecode(#"{"results":[{"id":"CARD-1","ok":true},42],"read_only":false}"#))
            ],
            detail: [
                "CARD-1": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"done"}}"#))
                ],
                "CARD-2": [
                    .failure(KanbanResponseError.nonJSONContentType)
                ]
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        state.beginSelectingCards()
        state.allCards.forEach(state.toggleCardSelection)

        await state.performBulkAction(.changeStatus("done"))

        XCTAssertEqual(state.bulkActionSummary?.succeededCount, 1)
        XCTAssertEqual(state.bulkActionSummary?.uncertainCount, 1)
        XCTAssertEqual(state.selectedCardIDs, ["CARD-2"])
        XCTAssertFalse(state.canRetryFailedBulkAction)
        let detailRequests = client.detail.requests.map(\.cardID)
        XCTAssertEqual(Set(detailRequests), ["CARD-1", "CARD-2"])
    }

    func testBulkSubmissionLocksOtherBoardWritesThroughReconciliation() async throws {
        let client = makeBulkClient(
            board: [
                .success(bulkSnapshot(firstStatus: "todo", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "todo"))
            ],
            bulk: [
                .success(kanbanDecode(#"{"results":[{"id":"CARD-1","ok":true}],"read_only":false}"#))
            ],
            detail: [
                "CARD-1": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"done"}}"#))
                ]
            ]
        )
        let heldBulk = client.bulk.hold(call: 1)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let first = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        state.beginSelectingCards()
        state.toggleCardSelection(first)

        let submission = Task { await state.performBulkAction(.changeStatus("done")) }
        await fulfillment(of: [heldBulk], timeout: 5)

        XCTAssertEqual(state.bulkActionPhase, .submitting)
        XCTAssertEqual(state.bulkActionsAvailability, .boardBusy)
        XCTAssertFalse(state.canMutateCards)

        client.bulk.release(call: 1)
        await submission.value

        XCTAssertNil(state.bulkActionPhase)
        XCTAssertEqual(state.bulkActionSummary?.succeededCount, 1)
    }

    func testBulkTransportFailureStillReconcilesEveryCard() async {
        let client = makeBulkClient(
            board: [
                .success(bulkSnapshot(firstStatus: "todo", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "done"))
            ],
            bulk: [.failure(KanbanResponseError.nonJSONContentType)],
            detail: [
                "CARD-1": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-1","title":"First","status":"done"}}"#))
                ],
                "CARD-2": [
                    .success(kanbanDecode(#"{"task":{"id":"CARD-2","title":"Second","status":"done"}}"#))
                ]
            ]
        )
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        state.beginSelectingCards()
        state.allCards.forEach(state.toggleCardSelection)

        await state.performBulkAction(.changeStatus("done"))

        XCTAssertEqual(state.bulkActionSummary?.succeededCount, 2)
        let detailRequests = client.detail.requests.map(\.cardID)
        XCTAssertEqual(Set(detailRequests), ["CARD-1", "CARD-2"])
    }

    func testReloadAfterBrowsedBoardRemovalClearsSelectionDuringBulkSubmission() async throws {
        let client = makeBulkClient(
            board: [
                .success(bulkSnapshot(firstStatus: "todo", secondStatus: "todo")),
                .success(bulkSnapshot(firstStatus: "done", secondStatus: "done"))
            ],
            boards: [.success(KanbanFixtures.boards), .success(KanbanFixtures.releaseBoard)],
            bulk: [
                .success(kanbanDecode(#"{"results":[{"id":"CARD-1","ok":true}]}"#))
            ],
            detail: [:]
        )
        let heldBulk = client.bulk.hold(call: 1)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        let first = try XCTUnwrap(state.allCards.first { $0.cardID == "CARD-1" })
        state.beginSelectingCards()
        state.toggleCardSelection(first)

        let submission = Task { await state.performBulkAction(.changeStatus("done")) }
        await fulfillment(of: [heldBulk], timeout: 5)
        await state.load()

        XCTAssertNil(state.selectedBoardSlug)
        XCTAssertEqual(state.boardSelectionNotice?.boardName, "Main")
        XCTAssertFalse(state.isSelectingCards)
        XCTAssertTrue(state.selectedCardIDs.isEmpty)

        client.bulk.release(call: 1)
        await submission.value
        XCTAssertNil(state.bulkActionPhase)
        XCTAssertNil(state.bulkActionSummary)
    }

    func testBoardWritesSerializeAndCreationNeverChangesLocalOrSharedSelection() async throws {
        let client = makeClient(
            boards: [
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#
                )),
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main","name":"Main"},{"slug":"release","name":"Release"}],"current":"main","read_only":false}"#
                ))
            ]
        )
        let heldCreate = client.createBoard.hold(call: 1)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        let creation = Task {
            await state.createBoard(KanbanFixtures.createRelease)
        }
        await fulfillment(of: [heldCreate], timeout: 5)
        XCTAssertEqual(state.boardMutationState?.phase, .updating)

        await state.makeBoardActive(slug: "main")
        XCTAssertEqual(client.makeBoardActive.count, 0)

        client.createBoard.release(call: 1)
        await creation.value

        XCTAssertEqual(client.createBoard.count, 1)
        XCTAssertEqual(state.boardMutationState?.phase, .succeeded)
        XCTAssertEqual(state.selectedBoardSlug, "main")
        XCTAssertEqual(state.sharedActiveBoardSlug, "main")
        XCTAssertTrue(state.boards.contains { $0.slug == "release" })
    }

    func testRemoteSharedActiveChangeNeverNavigatesLocallyBrowsedBoard() async {
        let client = makeClient(boards: [
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main"},{"slug":"release"}],"current":"main","read_only":false}"#
            )),
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main"},{"slug":"release"}],"current":"release","read_only":false}"#
            ))
        ], board: [.success(KanbanFixtures.richSnapshot)])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        await state.refresh()

        XCTAssertEqual(state.sharedActiveBoardSlug, "release")
        XCTAssertEqual(state.selectedBoardSlug, "main")
        XCTAssertEqual(client.board.requests.last?.board, "main")
        XCTAssertNil(client.board.requests.last?.since, "Pull to refresh reads the whole Board")
    }

    func testRemoteArchiveReturnsToBoardSelectionAndTearsDownBoardState() async throws {
        let defaults = makeIsolatedDefaults()
        let server = URL(string: "https://example.test")!
        let client = makeClient(boards: [
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main","name":"Main"},{"slug":"release","name":"Release"}],"current":"main","read_only":false}"#
            )),
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#
            ))
        ])
        let state = KanbanFeatureState(server: server, client: client, defaults: defaults)
        await state.load()
        await state.selectBoard("release")
        XCTAssertEqual(KanbanBoardPreference.savedSlug(for: server, in: defaults), "release")
        state.beginSelectingCards()
        if let card = state.allCards.first { state.toggleCardSelection(card) }

        await state.refresh()

        XCTAssertNil(state.selectedBoardSlug)
        XCTAssertNil(state.snapshot)
        XCTAssertTrue(state.selectedCardIDs.isEmpty)
        XCTAssertEqual(state.boardSelectionNotice?.boardName, "Release")
        XCTAssertTrue(state.requiresBoardSelection)
        XCTAssertNil(KanbanBoardPreference.savedSlug(for: server, in: defaults))
    }

    func testPartialBoardContractDisablesBoardManagement() async {
        let client = makeClient(boards: [
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main","name":"Main"}],"current":"main"}"#
            ))
        ])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        XCTAssertEqual(state.state, .partial)
        XCTAssertFalse(state.canManageBoards)
        await state.createBoard(KanbanFixtures.createRelease)
        XCTAssertEqual(client.createBoard.count, 0)
    }

    func testIncompleteBoardCollectionRefreshesSelectedBoardButKeepsWritesDisabled() async {
        let client = makeClient(boards: [
            .success(kanbanDecode(
                #"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#
            )),
            .success(kanbanDecode(
                #"{"current":"main","read_only":false}"#
            ))
        ], board: [.success(mutationSnapshot()), .success(kanbanDecode(
            #"{"changed":true,"latest_event_id":12,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"REFRESHED","status":"ready"}]}]}"#
        ))])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        await state.refresh()

        XCTAssertFalse(state.isOffline)
        XCTAssertTrue(state.refreshFailed)
        XCTAssertEqual(state.allCards.map(\.cardID), ["REFRESHED"])
        XCTAssertFalse(state.canUseServerAuthoritativeActions)
        XCTAssertFalse(state.canManageBoards)
    }

    func testCancelledBoardCollectionRefreshDoesNotReportFailureOrBlockWrites() async {
        let client = makeClient()
        let heldCollection = client.boards.hold(call: 2)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        let refresh = Task { await state.refresh() }
        await fulfillment(of: [heldCollection], timeout: 5)
        refresh.cancel()
        client.boards.release(call: 2)
        await refresh.value

        XCTAssertFalse(state.refreshFailed)
        XCTAssertTrue(state.canUseServerAuthoritativeActions)
        XCTAssertEqual(client.board.count, 1)
    }

    func testAmbiguousBoardWriteChecksAuthoritativeListAndDefaultArchiveIsBlocked() async {
        let client = makeClient(
            boards: [
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"default"}],"current":"default","read_only":false}"#
                )),
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"default"},{"slug":"release"}],"current":"default","read_only":false}"#
                ))
            ]
        )
        client.createBoard.replies([.failure(APIError.network(underlying: URLError(.timedOut)))])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        await state.archiveBoard(slug: "default")
        XCTAssertEqual(client.archiveBoard.count, 0)

        await state.createBoard(KanbanFixtures.createRelease)

        XCTAssertEqual(state.boardMutationState?.phase, .succeeded)
        XCTAssertEqual(state.selectedBoardSlug, "default")
    }

    func testUncertainBoardWriteBlocksRetryUntilAnotherAuthoritativeCheck() async {
        let client = makeClient(
            boards: [
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main"},{"slug":"release"}],"current":"main","read_only":false}"#
                )),
                .failure(APIError.network(underlying: URLError(.networkConnectionLost))),
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main"},{"slug":"release"},{"slug":"planned"}],"current":"main","read_only":false}"#
                ))
            ]
        )
        client.createBoard.replies([.failure(APIError.network(underlying: URLError(.timedOut)))])
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()
        state.beginSelectingCards()
        if let card = state.allCards.first { state.toggleCardSelection(card) }

        await state.createBoard(KanbanCreateBoardRequest(
            slug: "planned",
            name: "Planned",
            description: "",
            icon: "",
            color: ""
        ))

        XCTAssertEqual(state.boardMutationState?.phase, .outcomeUncertain)
        XCTAssertFalse(state.canManageBoards)
        XCTAssertFalse(state.canAddComments)
        XCTAssertFalse(state.canMutateCards)
        XCTAssertEqual(state.bulkActionsAvailability, .boardBusy)
        await state.selectBoard("release")
        XCTAssertEqual(state.selectedBoardSlug, "main")
        await state.checkBoardMutationResult()
        XCTAssertEqual(state.boardMutationState?.phase, .succeeded)
        XCTAssertTrue(state.canManageBoards)
        XCTAssertTrue(state.canMutateCards)
    }

    func testReloadInvalidatesInFlightBoardMutationBeforeItCanApplyStaleState() async {
        let client = makeClient(
            boards: [
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main","name":"Original"}],"current":"main","read_only":false}"#
                )),
                .success(kanbanDecode(
                    #"{"boards":[{"slug":"main","name":"Reloaded"}],"current":"main","read_only":false}"#
                ))
            ]
        )
        let heldCreate = client.createBoard.hold(call: 1)
        let state = KanbanFeatureState(server: URL(string: "https://example.test")!, client: client)
        await state.load()

        let creation = Task {
            await state.createBoard(KanbanFixtures.createRelease)
        }
        await fulfillment(of: [heldCreate], timeout: 5)
        XCTAssertEqual(state.boardMutationState?.phase, .updating)

        await state.load()
        XCTAssertEqual(state.boards.first?.name, "Reloaded")
        XCTAssertNil(state.boardMutationState)

        client.createBoard.release(call: 1)
        await creation.value

        XCTAssertEqual(state.boards.first?.name, "Reloaded")
        XCTAssertNil(state.boardMutationState)
        XCTAssertEqual(client.boards.count, 2)
    }

    func testMissingBoardManagementEndpointDisablesOnlyThatCapabilityUntilReload() async {
        let missingEndpoint = APIError.http(
            statusCode: 404,
            body: #"{"error":"Unknown Kanban endpoint; refresh the client"}"#
        )
        let client = makeClient(
            boards: [
                .success(KanbanFixtures.boards),
                .success(KanbanFixtures.boards)
            ]
        )
        client.createBoard.replies([.failure(missingEndpoint)])
        let state = KanbanFeatureState(
            server: URL(string: "https://capability.example.test")!,
            client: client
        )

        await state.load()
        await state.createBoard(KanbanFixtures.createRelease)

        XCTAssertEqual(state.state, .partial)
        XCTAssertEqual(state.unavailableWriteCapabilities, [.boardManagement])
        XCTAssertFalse(state.canManageBoards)
        XCTAssertTrue(state.canCreateCards)
        XCTAssertTrue(state.canUseCardWorkflow)

        await state.load()

        XCTAssertEqual(state.state, .compatible)
        XCTAssertTrue(state.unavailableWriteCapabilities.isEmpty)
        XCTAssertTrue(state.canManageBoards)
    }

    func testCapabilityDetectionDoesNotConfuseMissingEntitiesWithMissingEndpoints() {
        XCTAssertTrue(KanbanEndpointCompatibility.isMissingCapability(
            APIError.http(statusCode: 405, body: nil)
        ))
        XCTAssertTrue(KanbanEndpointCompatibility.isMissingCapability(
            APIError.http(
                statusCode: 404,
                body: #"{"error":"Unknown Kanban endpoint; refresh the client"}"#
            )
        ))
        XCTAssertFalse(KanbanEndpointCompatibility.isMissingCapability(
            APIError.http(statusCode: 404, body: #"{"error":"task not found"}"#)
        ))
        XCTAssertFalse(KanbanEndpointCompatibility.isMissingCapability(
            APIError.http(statusCode: 404, body: nil)
        ))
    }
}

private extension KanbanFake {
    var readCounts: [Int] { [configuration.count, boards.count, board.count, stats.count, assignees.count] }
}

private func mutationSnapshot(status: String = "todo", runID: Int? = nil) -> KanbanBoardSnapshot {
    let run = runID.map { #","current_run_id":\#($0)"# } ?? ""
    return kanbanDecode("""
    {
      "changed":true,
      "read_only":false,
      "columns":[
        {"name":"triage","tasks":[{"id":"CARD-2","title":"Second","status":"triage"}]},
        {"name":"\(status)","tasks":[{"id":"CARD-1","title":"First","status":"\(status)"\(run)}]},
        {"name":"ready","tasks":[]},
        {"name":"done","tasks":[]}
      ]
    }
    """)
}

private func bulkSnapshot(firstStatus: String, secondStatus: String) -> KanbanBoardSnapshot {
    let cards = [
        ("CARD-1", "First", firstStatus),
        ("CARD-2", "Second", secondStatus)
    ]
    let todoCards = cards
        .filter { $0.2 == "todo" }
        .map { #"{"id":"\#($0.0)","title":"\#($0.1)","status":"todo"}"# }
        .joined(separator: ",")
    let doneCards = cards
        .filter { $0.2 == "done" }
        .map { #"{"id":"\#($0.0)","title":"\#($0.1)","status":"done"}"# }
        .joined(separator: ",")
    return kanbanDecode("""
    {
      "changed": true,
      "read_only": false,
      "columns": [
        {"name":"triage","tasks":[]},
        {"name":"todo","tasks":[\(todoCards)]},
        {"name":"ready","tasks":[]},
        {"name":"running","tasks":[]},
        {"name":"blocked","tasks":[]},
        {"name":"done","tasks":[\(doneCards)]}
      ]
    }
    """)
}

private enum KanbanFixtures {
    static let createRelease = KanbanCreateBoardRequest(slug: "release", name: "Release", description: "", icon: "", color: "")
    static let configuration: KanbanConfiguration = kanbanDecode(#"{"columns":["triage","todo","ready","running","blocked","done"],"read_only":false}"#)
    static let boards: KanbanBoardsResponse = kanbanDecode(#"{"boards":[{"slug":"main","name":"Main"}],"current":"main","read_only":false}"#)
    static let readOnlyBoard: KanbanBoardsResponse = kanbanDecode(#"{"boards":[{"slug":"main","name":"Main","read_only":true}],"current":"main","read_only":false}"#)
    static let multiBoards: KanbanBoardsResponse = kanbanDecode(#"{"boards":[{"slug":"main","name":"Main"},{"slug":"release","name":"Release"}],"current":"main","read_only":false}"#)
    static let supportedSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"read_only":false,"columns":[{"name":"triage","tasks":[{"id":"OLD","status":"triage"}]}]}"#)
    static let richSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"latest_event_id":11,"read_only":false,"tenants":["mobile"],"assignees":["builder"],"columns":[{"name":"triage","tasks":[]},{"name":"ready","tasks":[{"id":"CARD-1","title":"Status Focus","body":"markdown preview","status":"ready","assignee":"builder","tenant":"mobile"}]},{"name":"future","tasks":[{"id":"FUTURE-1","title":"Future","status":"future"}]}]}"#)
    static let futureSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"read_only":false,"columns":[{"name":"future","tasks":[{"id":"FUTURE-1","status":"future"}]}]}"#)
    static let missingChangedSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"latest_event_id":12,"read_only":false,"columns":[{"name":"triage","tasks":[]}]}"#)
    static let newSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"latest_event_id":13,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"NEW","title":"Newest filter","status":"ready"}]}]}"#)
    static let staleSnapshot: KanbanBoardSnapshot = kanbanDecode(#"{"changed":true,"latest_event_id":12,"read_only":false,"columns":[{"name":"ready","tasks":[{"id":"STALE","title":"Stale filter","status":"ready"}]}]}"#)
    static let stats: KanbanStats = kanbanDecode(#"{"by_status":{"triage":0}}"#)
    static let releaseBoard: KanbanBoardsResponse = kanbanDecode(#"{"boards":[{"slug":"release"}],"current":"release","read_only":false}"#)
    static let dispatchResult: KanbanDispatchResult = kanbanDecode(#"{"spawned":[{"future":"shape"}],"promoted":0,"reclaimed":0,"skipped_unassigned":[],"skipped_nonspawnable":[],"auto_blocked":[],"timed_out":[],"crashed":[]}"#)
}

extension XCTestCase {
    func clearSavedKanbanBoards() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("kanban.selectedBoard|") {
            defaults.removeObject(forKey: key)
        }
    }
}
