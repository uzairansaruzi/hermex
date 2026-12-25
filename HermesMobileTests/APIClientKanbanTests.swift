import XCTest
@testable import HermesMobile

final class APIClientKanbanTests: APIClientTestCase {
    func testBoardManagementPathKeepsSlugInOneEncodedSegment() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/kanban/boards/../release/switch")
            XCTAssertTrue(request.url?.absoluteString.contains("%2E%2E%2Frelease") == true)
            return apiTestJSONResponse(
                #"{"current":42,"read_only":"false","unknown":{"db_path":"/secret"}}"#,
                for: request
            )
        }

        _ = try await client.makeKanbanBoardActive(
            KanbanBoardMutationRequest(slug: "../release")
        )
    }

    func testDispatcherResultCountsUnknownMemberShapesAndLossyNumericCategories() async throws {
        let client = makeClient { request in
            apiTestJSONResponse(
                """
                {
                  "spawned": ["CARD-1", {"id":"CARD-2"}, 3, null],
                  "promoted": "2",
                  "reclaimed": 1.9,
                  "skipped_unassigned": [{"future":true}],
                  "skipped_nonspawnable": [false, ["nested"]],
                  "auto_blocked": [],
                  "timed_out": [{"worker_id":"secret"}],
                  "crashed": 3,
                  "future_category": [{"raw":"discarded"}]
                }
                """,
                for: request
            )
        }

        let result = try await client.dispatchKanban(
            KanbanDispatchRequest(board: "main", dryRun: true)
        )

        XCTAssertEqual(result.spawned, 4)
        XCTAssertEqual(result.promoted, 2)
        XCTAssertEqual(result.reclaimed, 1)
        XCTAssertEqual(result.skippedUnassigned, 1)
        XCTAssertEqual(result.skippedNonspawnable, 2)
        XCTAssertEqual(result.autoBlocked, 0)
        XCTAssertEqual(result.timedOut, 1)
        XCTAssertEqual(result.crashed, 3)
    }

    func testDispatcherRejectsEnvelopeWithoutAnyVerifiedResultCategory() async {
        let client = makeClient { request in
            apiTestJSONResponse(#"{"future_category":[]}"#, for: request)
        }

        do {
            _ = try await client.dispatchKanban(
                KanbanDispatchRequest(board: "main", dryRun: false)
            )
            XCTFail("Expected a malformed Dispatcher result to be rejected.")
        } catch {
            XCTAssertEqual(error as? KanbanDispatchResponseError, .missingResultCategories)
        }
    }

    func testEventPollingUsesVerifiedCursorEnvelopeAndBounds() async throws {
        let client = makeClient { request in
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(components?.path, "/api/kanban/events")
            XCTAssertEqual(components?.queryItems, [
                URLQueryItem(name: "board", value: "release board"),
                URLQueryItem(name: "since", value: "0"),
                URLQueryItem(name: "limit", value: "200")
            ])
            return apiTestJSONResponse("""
            {
              "events": [{
                "id": "8", "task_id": "CARD-8", "run_id": null,
                "kind": "future_event_kind", "payload": {"secret":"not retained"},
                "created_at": "1700000000", "future_field": true
              }],
              "cursor": "8", "latest_event_id": 8, "read_only": false,
              "future_envelope_field": {"nested": true}
            }
            """, for: request)
        }

        let envelope = try await client.kanbanEvents(
            KanbanEventsRequest(board: "release board", since: -4, limit: 999)
        )

        XCTAssertEqual(envelope.cursor, 8)
        XCTAssertEqual(envelope.latestEventID, 8)
        XCTAssertEqual(envelope.events?.first?.eventID, 8)
    }

    func testCardIdentifiersRemainOneEncodedPathSegment() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.test/root"))
        let cardID = "../CARD/1?#"
        let expectedPrefix = "/root/api/kanban/tasks/%2E%2E%2FCARD%2F1%3F%23"
        let endpoints: [(Endpoint, String, [URLQueryItem])] = [
            (
                .kanbanCardDetail(KanbanCardDetailRequest(cardID: cardID, board: "main")),
                "",
                [URLQueryItem(name: "board", value: "main")]
            ),
            (
                .kanbanWorkerLog(KanbanWorkerLogRequest(cardID: cardID, board: "main")),
                "/log",
                [URLQueryItem(name: "board", value: "main"), URLQueryItem(name: "tail", value: "65536")]
            ),
            (
                .kanbanAddComment(KanbanAddCommentRequest(cardID: cardID, board: "main", body: "test")),
                "/comments",
                [URLQueryItem(name: "board", value: "main")]
            ),
            (
                .kanbanEditCard(KanbanEditCardRequest(
                    cardID: cardID, board: "main", title: "Edit", body: "", tenant: nil,
                    priority: 0, assignee: nil, status: nil
                )),
                "",
                [URLQueryItem(name: "board", value: "main")]
            )
        ]

        for (endpoint, suffix, queryItems) in endpoints {
            let url = endpoint.url(relativeTo: baseURL)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.percentEncodedPath, expectedPrefix + suffix)
            XCTAssertEqual(components.queryItems, queryItems)
        }
    }

    func testRepliesKeepMixedAssigneesAndCardIdentity() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try decoder.decode(type, from: Data(json.utf8)) }

        XCTAssertEqual(try read(KanbanAssigneeHistory.self, #"{"assignees":[{"name":"work"},"review",{"future":true}]}"#).assignees, ["work", "review"])
        XCTAssertNoThrow(try KanbanCardMutationValidator.validate(read(KanbanCardMutationEnvelope.self, #"{"task":{"id":"CARD-1","status":"ready"}}"#)))
        XCTAssertThrowsError(try KanbanCardMutationValidator.validate(read(KanbanCardMutationEnvelope.self, #"{"task":{"title":"no id","status":"ready"}}"#)))
    }

    func testRunningEntryIsRejectedBeforeRequestConstruction() async {
        let client = makeClient { _ in
            XCTFail("Running must never reach URLSession")
            throw URLError(.badURL)
        }

        await XCTAssertThrowsErrorAsync(
            try await client.setKanbanCardStatus(
                KanbanCardStatusRequest(cardID: "CARD-1", board: "main", status: " Running ")
            )
        ) { error in
            XCTAssertEqual(error as? KanbanRequestError, .runningStatusRequiresDispatcher)
        }
    }

    func testCardDetailDecodesExpandedAndMinimalEnvelopesTolerantly() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(KanbanCardDetailEnvelope.self, from: Data(Self.detailJSON.utf8))

        XCTAssertNoThrow(try KanbanCardDetailValidator.validate(detail, requestedCardID: "CARD-1"))
        XCTAssertEqual(detail.comments?.first?.commentID, "7")
        XCTAssertEqual(detail.events?.first?.payload?.status, "ready")
        XCTAssertNil(detail.events?.first?.payload?.summary)
        XCTAssertEqual(detail.links?.prerequisites, ["CARD-0"])
        XCTAssertEqual(detail.links?.dependents, ["CARD-2"])
        XCTAssertEqual(detail.runs?.first?.runID, "run-1")
        XCTAssertEqual(detail.runs?.first?.finishedAt, "1700000002")
        XCTAssertEqual(detail.runs?.first?.workerID, "31415")
        XCTAssertNil(detail.card?.workerID)

        let minimal = try decoder.decode(KanbanCardDetailEnvelope.self, from: Data(
            #"{"task":{"id":"CARD-1","status":"future"},"future":{"nested":true}}"#.utf8
        ))
        XCTAssertNoThrow(try KanbanCardDetailValidator.validate(minimal, requestedCardID: "CARD-1"))
        XCTAssertEqual(minimal.card?.status?.rawValue, "future")
        XCTAssertNil(minimal.comments)

        let missingIdentity = try decoder.decode(
            KanbanCardDetailEnvelope.self,
            from: Data(#"{"task":{"status":"ready"}}"#.utf8)
        )
        XCTAssertThrowsError(try KanbanCardDetailValidator.validate(missingIdentity, requestedCardID: "CARD-1"))
    }

    func testNonJSONAndMalformedJSONAreNotAcceptedAsKanban() async throws {
        let nonJSONClient = makeClient { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )!
            return (response, Data("<html>login</html>".utf8))
        }
        await XCTAssertThrowsErrorAsync(try await nonJSONClient.kanbanConfiguration()) { error in
            XCTAssertEqual(error as? KanbanResponseError, .nonJSONContentType)
        }

        let malformedClient = makeClient { request in
            apiTestJSONResponse("{not valid json", for: request)
        }
        await XCTAssertThrowsErrorAsync(try await malformedClient.kanbanConfiguration()) { error in
            guard case APIError.decoding = error else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testCardSummaryFieldsStatsEnvelopesAndStalenessDecodeTolerantly() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let configuration = try decoder.decode(
            KanbanConfiguration.self,
            from: Data("""
            {
              "columns":["triage","todo","ready"],
              "assignees":[
                {"name":"builder","on_disk":true,"counts":{"ready":2}},
                "reviewer",
                {"future":true}
              ],
              "read_only":false
            }
            """.utf8)
        )
        let snapshot = try decoder.decode(KanbanBoardSnapshot.self, from: Data("""
        {
          "changed": true,
          "columns": [{"name":"blocked","tasks":[{
            "id":"CARD-9","title":"Blocked read","body":"**Markdown** body","status":"blocked",
            "assignee":"review","tenant":"mobile","priority":"2","comment_count":"3",
            "link_counts":{"parents":"1","children":2},"age":{"created_age_seconds":"90000"}
          }]}],
          "tenants":["mobile"],"assignees":["review"]
        }
        """.utf8))
        let card = try XCTUnwrap(snapshot.columns?.first?.cards?.first)
        XCTAssertEqual(card.body, "**Markdown** body")
        XCTAssertEqual(card.priority, 2)
        XCTAssertEqual(card.commentCount, 3)
        XCTAssertEqual(card.linkCounts?.parents, 1)
        XCTAssertEqual(card.linkCounts?.children, 2)
        XCTAssertEqual(card.staleness, .critical)
        XCTAssertEqual(configuration.assignees, ["builder", "reviewer"])

        let current = try decoder.decode(KanbanStats.self, from: Data(Self.statsJSON.utf8))
        XCTAssertEqual(current.total, 3)
        XCTAssertEqual(current.byStatus?["ready"], 2)
        let older = try decoder.decode(KanbanStats.self, from: Data(#"{"by_status":{"ready":1}}"#.utf8))
        XCTAssertNil(older.total)
        XCTAssertEqual(older.byStatus?["ready"], 1)
        XCTAssertNil(older.byAssignee)
    }

    func testSemanticValidationRejectsMissingSafetyCriticalDataAndMarksUnknownStatusPartial() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let configuration = try decoder.decode(KanbanConfiguration.self, from: Data(Self.configurationJSON.utf8))
        let boards = try decoder.decode(KanbanBoardsResponse.self, from: Data(Self.boardsJSON.utf8))
        let snapshot = try decoder.decode(KanbanBoardSnapshot.self, from: Data(Self.boardJSON.utf8))

        let report = try KanbanCompatibilityValidator.validate(
            configuration: configuration,
            boardsResponse: boards,
            snapshot: snapshot
        )
        XCTAssertFalse(report.isPartial)

        let missingCurrent = try decoder.decode(KanbanBoardsResponse.self, from: Data(#"{"boards": []}"#.utf8))
        XCTAssertThrowsError(
            try KanbanCompatibilityValidator.validate(
                configuration: configuration,
                boardsResponse: missingCurrent,
                snapshot: snapshot
            )
        ) { error in
            XCTAssertEqual(error as? KanbanContractViolation, .missingCurrentBoard)
        }

        let futureSnapshot = try decoder.decode(KanbanBoardSnapshot.self, from: Data("""
        {"changed":true,"read_only":false,"columns":[{"name":"future","tasks":[{"id":"card-1","status":"future"}]}]}
        """.utf8))
        let partialReport = try KanbanCompatibilityValidator.validate(
            configuration: configuration,
            boardsResponse: boards,
            snapshot: futureSnapshot
        )
        XCTAssertEqual(partialReport.warnings, [.unsupportedStatus("future")])

        let incompleteSnapshot = try decoder.decode(KanbanBoardSnapshot.self, from: Data("""
        {"read_only":false,"columns":[{"name":"triage","tasks":[]}]}
        """.utf8))
        XCTAssertThrowsError(
            try KanbanCompatibilityValidator.validate(
                configuration: configuration,
                boardsResponse: boards,
                snapshot: incompleteSnapshot
            )
        ) { error in
            XCTAssertEqual(error as? KanbanContractViolation, .missingBoardSnapshot)
        }

        let caseMismatchedSnapshot = try decoder.decode(KanbanBoardSnapshot.self, from: Data("""
        {"changed":true,"read_only":false,"columns":[{"name":"TRIAGE","tasks":[{"id":"card-1","status":"TRIAGE"}]}]}
        """.utf8))
        let exactStatusReport = try KanbanCompatibilityValidator.validate(
            configuration: configuration,
            boardsResponse: boards,
            snapshot: caseMismatchedSnapshot
        )
        XCTAssertEqual(exactStatusReport.warnings, [.unsupportedStatus("TRIAGE")])
    }

    private static let configurationJSON = """
    {"columns":["triage","todo","ready"],"assignees":["work"],"read_only":false}
    """

    private static let boardsJSON = """
    {"boards":[{"slug":"main board","name":"Main","is_current":true,"total":1}],"current":"main board","read_only":false}
    """

    private static let boardJSON = """
    {"changed":true,"latest_event_id":7,"read_only":false,"columns":[{"name":"triage","tasks":[{"id":"card-1","title":"Safe read","status":"triage"}]}]}
    """

    private static let statsJSON = """
    {"total":3,"by_status":{"ready":2,"done":1},"by_assignee":{"work":3}}
    """

    private static let detailJSON = """
    {
      "task": {
        "id":"CARD-1","title":"Detail","status":"ready","body":"**Markdown**",
        "workspace_path":"/private/explicit-only","worker_pid":{"malformed":true},
        "future_task_field":true
      },
      "comments":[{"id":7,"task_id":"CARD-1","author":"review","body":"Ship it","created_at":1700000000}],
      "events":[{"id":8,"task_id":"CARD-1","kind":"status","payload":{"status":"ready","secret":"discarded"},"created_at":1700000001}],
      "links":{"parents":["CARD-0"],"children":["CARD-2"]},
      "runs":[{
        "id":"run-1","status":"finished","worker_pid":31415,
        "started_at":1700000001,"ended_at":1700000002,"future":true
      }],
      "read_only":false,
      "future_envelope_field":{"nested":true}
    }
    """
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error, but none was thrown")
    } catch {
        errorHandler(error)
    }
}
