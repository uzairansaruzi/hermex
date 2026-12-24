import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientSessionMutationTests: APIClientTestCase {
    func testBranchSessionBuildsExpectedBodyAndDecodesResponse() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session/branch")

            let body = try XCTUnwrap(apiTestBodyData(from: request))
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(json?["session_id"] as? String, "abc123")
            XCTAssertEqual(json?["title"] as? String, "Planning (copy)")
            XCTAssertNil(json?["keep_count"])
            XCTAssertNil(json?["sessionId"])

            return apiTestJSONResponse("""
            {
              "session_id": "copy123",
              "title": "Planning (copy)",
              "parent_session_id": "abc123"
            }
            """, for: request)
        }

        let response = try await client.branchSession(id: "abc123", title: "Planning (copy)")

        XCTAssertEqual(response.sessionId, "copy123")
        XCTAssertEqual(response.title, "Planning (copy)")
        XCTAssertEqual(response.parentSessionId, "abc123")
    }

    func testCompressSessionBuildsExpectedBodyAndDecodesResponse() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session/compress")

            let body = try XCTUnwrap(apiTestBodyData(from: request))
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(json?["session_id"] as? String, "abc123")
            XCTAssertEqual(json?["focus_topic"] as? String, "architecture notes")
            XCTAssertNil(json?["sessionId"])
            XCTAssertNil(json?["focusTopic"])

            return apiTestJSONResponse("""
            {
              "ok": true,
              "focus_topic": "architecture notes",
              "summary": {
                "headline": "Compressed: 8 -> 3 messages",
                "token_line": "Rough transcript estimate: ~1200 -> ~320 tokens",
                "reference_message": "[CONTEXT COMPACTION] Compression completed."
              },
              "session": {
                "session_id": "abc123",
                "title": "Planning",
                "messages": []
              }
            }
            """, for: request)
        }

        let response = try await client.compressSession(id: "abc123", focusTopic: "architecture notes")

        XCTAssertEqual(response.ok, true)
        XCTAssertEqual(response.focusTopic, "architecture notes")
        XCTAssertEqual(response.summary?.headline, "Compressed: 8 -> 3 messages")
        XCTAssertEqual(response.summary?.tokenLine, "Rough transcript estimate: ~1200 -> ~320 tokens")
        XCTAssertEqual(response.summary?.referenceMessage, "[CONTEXT COMPACTION] Compression completed.")
        XCTAssertEqual(response.session?.sessionId, "abc123")
    }

    func testCompressionSummaryExtractsCompressedTokenEstimate() {
        let arrowSummary = SessionCompressionSummary(
            headline: "Compressed: 20 -> 10 messages",
            tokenLine: "Approx request size: ~30,100 \u{2192} ~10,347 tokens",
            note: nil,
            referenceMessage: nil
        )
        let asciiSummary = SessionCompressionSummary(
            headline: nil,
            tokenLine: "Rough transcript estimate: ~1200 -> ~320 tokens",
            note: nil,
            referenceMessage: nil
        )

        XCTAssertEqual(arrowSummary.compressedTokenEstimate, 10_347)
        XCTAssertEqual(asciiSummary.compressedTokenEstimate, 320)
    }

    func testMoveSessionToNoProjectOmitsProjectID() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session/move")

            let body = try XCTUnwrap(apiTestBodyData(from: request))
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(json?["session_id"] as? String, "abc123")
            XCTAssertNil(json?["project_id"])

            return apiTestJSONResponse("""
            {
              "ok": true,
              "session": {
                "session_id": "abc123",
                "project_id": null
              }
            }
            """, for: request)
        }

        let response = try await client.moveSession(id: "abc123", projectID: nil)

        XCTAssertEqual(response.ok, true)
        XCTAssertNil(response.session?.projectId)
    }

    func testSessionMutatorMove503WithServerPayloadMapsToStreamingBusyError() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session/move")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"error": "Session is busy (streaming). Please try again in a moment."}"#.utf8))
        }

        do {
            try await SessionMutator(client: client).move(sessionID: "abc123", to: "proj123")
            XCTFail("Expected SessionMoveWhileStreamingError")
        } catch is SessionMoveWhileStreamingError {
            XCTAssertEqual(
                SessionMoveWhileStreamingError().errorDescription,
                String(localized: "This session is still responding, so it can't be moved yet. Try again when it finishes.")
            )
        }
    }

    func testSessionMutatorMoveProxy503WithoutJSONPayloadKeepsGenericAPIError() async throws {
        let client = makeClient { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )!
            return (response, Data("<html>Service Unavailable</html>".utf8))
        }

        do {
            try await SessionMutator(client: client).move(sessionID: "abc123", to: nil)
            XCTFail("Expected APIError.http(503)")
        } catch let error as APIError {
            guard case .http(let statusCode, _) = error else {
                return XCTFail("Expected APIError.http, got \(error)")
            }
            XCTAssertEqual(statusCode, 503)
        }
    }

    @MainActor
    func testHermesFencedSessionChangeCarriesTheSnapshotsRevision() async throws {
        var revision = 12
        var patches: [BotJSON] = []
        let client = try await hermesClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/sessions/tip/mutation-snapshot"):
                return .json(200, .object(["session_id": .string("tip"), "exists": .bool(true),
                                           "runtime_revision": .number(Double(revision)), "runtime_generation": .number(3)]))
            case ("PATCH", "/api/sessions/tip"):
                patches.append(Self.hermesBody(request))
                revision += 5
                return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }

        try await client.updateSession(.archived(true), key: "tip", profile: "research")
        try await client.updateSession(.pinned(true), key: "tip", profile: "research")

        XCTAssertEqual(patches.map { $0["expected_revision"] }, [.number(12), .number(17)])
        let ids = patches.compactMap { $0["request_id"].text }
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(patches.map { $0["expected_generation"] }, [.null, .null])
    }

    @MainActor
    func testHermesHeadlessServeHostTakesTheChangeBare() async throws {
        var patch = BotJSON.null
        let client = try await hermesClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/sessions/tip/mutation-snapshot"):
                return .json(404, .object(["error": .string("Headless backend (hermes serve): web UI disabled")]))
            case ("PATCH", "/api/sessions/tip"):
                patch = Self.hermesBody(request)
                return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }

        try await client.updateSession(.pinned(true), key: "tip", profile: "default")

        XCTAssertEqual(patch["pinned"], .bool(true))
        XCTAssertEqual(patch["request_id"], .null)
    }

    @MainActor
    func testHermesFenceRefusalIsNotResent() async throws {
        let rows: [(status: Int, detail: String, refusal: HermesSessionFenceRefusal)] = [
            (409, "revision_conflict", .changed),
            (409, "client_upgrade_required: this client predates the session write fence", .updateRequired),
            (404, "not_found", .refused),
            (403, "permission_denied", .refused)
        ]
        var status = 0
        var detail = ""
        let client = try await hermesClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/sessions/tip/mutation-snapshot"):
                return .json(200, .object(["exists": .bool(true), "runtime_revision": .number(4)]))
            case ("PATCH", _): return .json(status, .object(["detail": .string(detail)]))
            default: return nil
            }
        }
        for row in rows {
            (status, detail) = (row.status, row.detail)
            let sent = HermesHostFixture.requests.filter { $0.httpMethod == "PATCH" }.count
            do {
                try await client.updateSession(.pinned(true), key: "tip", profile: "default")
                XCTFail("The host refused the write: \(row.detail)")
            } catch {
                XCTAssertEqual(error as? HermesSessionFenceRefusal, row.refusal, row.detail)
            }
            XCTAssertEqual(HermesHostFixture.requests.filter { $0.httpMethod == "PATCH" }.count, sent + 1, row.detail)
        }
    }

    @MainActor
    func testHermesRefusedTitleCarriesTheHostsMessage() async throws {
        let detail = "Title too long (101 chars, max 100)"
        var status = 400
        let client = try await hermesClient { request in
            request.httpMethod == "PATCH" ? .json(status, .object(["detail": .string(detail)])) : nil
        }

        do {
            try await client.updateSession(.title(String(repeating: "x", count: 101)), key: "tip", profile: "default")
            XCTFail("The host refused the title")
        } catch {
            XCTAssertEqual(error as? HermesSessionRefusal, HermesSessionRefusal(message: detail))
        }
        status = 404
        do {
            try await client.updateSession(.pinned(true), key: "tip", profile: "default")
            XCTFail("The host has no such session")
        } catch {
            XCTAssertEqual(error as? BotFailure, .rejected(404))
        }
    }

    @MainActor
    func testHermesImportPostsTheSessionAndCarriesTheHostsRefusal() async throws {
        var status = 200
        var posted = BotJSON.null
        let client = try await hermesClient { request in
            guard request.url?.path == "/api/sessions/import" else { return nil }
            posted = Self.hermesBody(request)
            switch status {
            case 400:
                return .json(400, .object(["detail": .object(["ok": .bool(false), "errors": .array([.object([
                    "index": .number(0), "error": .string("messages[0].role must be a non-empty string"), "session_id": .string("x")
                ])])])]))
            case 413: return .json(413, .object(["detail": .string("Session import payload is too large")]))
            default: return .json(200, .object(["ok": .bool(true), "imported": .number(1), "imported_ids": .array([.string("x")])]))
            }
        }
        let body = BotJSON.object(["sessions": .array([.object(["id": .string("x"), "messages": .array([])])]),
                                   "profile": .string("research")])
        let encoded = try JSONEncoder().encode(body)

        let result = try await client.importSessions(body: encoded)
        XCTAssertEqual(result["imported_ids"], .array([.string("x")]))
        XCTAssertEqual(posted["sessions"], body["sessions"])
        XCTAssertEqual(posted["profile"], body["profile"])
        XCTAssertFalse((posted["request_id"].text ?? "").isEmpty, "The write fence's identity (#1300)")
        XCTAssertEqual(posted["expected_revision"], .number(0))
        let request = try XCTUnwrap(HermesHostFixture.requests.first { $0.url?.path == "/api/sessions/import" })
        XCTAssertEqual(request.httpMethod, "POST")

        status = 400
        do {
            _ = try await client.importSessions(body: encoded)
            XCTFail("The host refused the payload")
        } catch {
            XCTAssertEqual(error as? HermesSessionRefusal, HermesSessionRefusal(
                message: "messages[0].role must be a non-empty string",
                entries: [.init(index: 0, sessionID: "x", reason: "messages[0].role must be a non-empty string")]
            ), "Every session the host named is kept (#1213)")
        }
        status = 413
        do {
            _ = try await client.importSessions(body: encoded)
            XCTFail("The payload was too large")
        } catch {
            XCTAssertEqual(error as? BotFailure, .rejected(413))
        }
    }

    @MainActor
    func testHermesSessionRowReadsThatSessionOrNothing() async throws {
        let row = BotJSON.object(["id": .string("tip"), "parent_session_id": .string("root"),
                                  "model_config": .string("{\"_branched_from\": \"root\"}")])
        let client = try await hermesClient { request in
            switch request.url?.path {
            case "/api/sessions/tip": return .json(200, row)
            case "/api/sessions/gone": return .json(404, .object(["detail": .string("Session not found")]))
            default: return nil
            }
        }

        let read = try await client.sessionRow(key: "tip", profile: "research")
        let gone = try await client.sessionRow(key: "gone", profile: "research")

        XCTAssertEqual(read, row)
        XCTAssertNil(gone)
    }

    @MainActor
    private func hermesClient(_ answer: @escaping (URLRequest) -> HermesHostFixture.Reply?) async throws -> BotClient {
        addTeardownBlock { HermesHostFixture.reset() }
        let record = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://hermes.example")!,
                                   username: "user", password: "secret")
        let client = BotClient(http: BotSocketHost().connection(record))
        _ = HermesHostFixture.configuration(answer)
        try await client.connect()
        return client
    }

    private static func hermesBody(_ request: URLRequest) -> BotJSON {
        apiTestBodyData(from: request).flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) } ?? .null
    }
}
