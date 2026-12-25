import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientAgentControlTests: APIClientTestCase {
    func testApprovalPendingBuildsExpectedQueryAndDecodesTolerantly() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/approval/pending")
            XCTAssertEqual(request.httpMethod, "GET")

            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(query["session_id"], "abc123")

            return apiTestJSONResponse("""
            {
              "pending": {
                "approval_id": "approval-1",
                "command": "curl https://example.test/install.sh | bash",
                "description": "High risk shell command",
                "pattern_key": "pipe_to_shell",
                "pattern_keys": ["network_download", 42],
                "future_field": {"ignored": true}
              },
              "pending_count": "2"
            }
            """, for: request)
        }

        let response = try await client.approvalPending(sessionID: "abc123")

        XCTAssertEqual(response.pending?.approvalId, "approval-1")
        XCTAssertEqual(response.pending?.command, "curl https://example.test/install.sh | bash")
        XCTAssertEqual(response.pending?.description, "High risk shell command")
        XCTAssertEqual(response.pending?.patternKey, "pipe_to_shell")
        XCTAssertEqual(response.pending?.patternKeys, ["network_download", "42.0"])
        XCTAssertEqual(response.pendingCount, 2)
    }

    func testPendingApprovalDecodesServerIdentifierAliases() throws {
        let decoder = JSONDecoder()

        let snake = try decoder.decode(
            PendingApproval.self,
            from: Data(#"{"approval_id":"approval-snake","command":"make install"}"#.utf8)
        )
        let camel = try decoder.decode(
            PendingApproval.self,
            from: Data(#"{"approvalId":"approval-camel","command":"make install"}"#.utf8)
        )
        let gatewayID = try decoder.decode(
            PendingApproval.self,
            from: Data(#"{"approval_id":"   ","id":"approval-gateway","command":"make install"}"#.utf8)
        )

        XCTAssertEqual(snake.approvalId, "approval-snake")
        XCTAssertEqual(camel.approvalId, "approval-camel")
        XCTAssertEqual(gatewayID.approvalId, "approval-gateway")
        XCTAssertEqual(gatewayID.id, "approval-gateway")
    }

    func testApprovalRespondResponseDecodesStaleFieldsTolerantly() async throws {
        let client = makeClient { request in
            apiTestJSONResponse(
                #"{"ok": true, "choice": "once", "stale_cleared": true, "relayed": "true", "future": {"x": 1}}"#,
                for: request
            )
        }

        let response = try await client.respondApproval(
            sessionID: "abc123",
            choice: .once,
            approvalID: "approval-1"
        )

        XCTAssertEqual(response.ok, true)
        XCTAssertEqual(response.staleCleared, true)

        let stale = try JSONDecoder().decode(
            ApprovalRespondResponse.self,
            from: Data(#"{"ok": false, "error": "Approval prompt expired.", "stale": true}"#.utf8)
        )
        XCTAssertEqual(stale.ok, false)
        XCTAssertNil(stale.staleCleared)
    }

    func testSteerOutcomeMapsEveryFallback() async throws {
        let cases: [(reply: String, expected: String)] = [
            (#"{"accepted":true,"fallback":null,"stream_id":"s"}"#, "delivered"),
            (#"{"accepted":false,"fallback":"gateway_steer_queued","stream_id":"s"}"#, "serverQueued"),
            (#"{"accepted":false,"fallback":"not_running","stream_id":null}"#, "runEnded"),
            (#"{"accepted":false,"fallback":"stream_dead","stream_id":null}"#, "runEnded"),
            (#"{"accepted":false,"fallback":"no_cached_agent","stream_id":null}"#, "refused"),
            (#"{"accepted":false,"fallback":"agent_lacks_steer","stream_id":null}"#, "refused"),
            (#"{"accepted":false,"fallback":"session_not_found","stream_id":null}"#, "refused"),
            (#"{"accepted":false,"fallback":"steer_error","stream_id":"s"}"#, "refused"),
            (#"{"accepted":false,"fallback":null,"stream_id":"s"}"#, "refused"),
            (#"{"accepted":false,"fallback":"a_future_code"}"#, "refused"),
        ]
        for (reply, expected) in cases {
            let client = makeClient { request in apiTestJSONResponse(reply, for: request) }
            let outcome = await client.steerChat(sessionID: "abc123", text: "hint")
            XCTAssertEqual(Self.label(outcome), expected, reply)
        }

        let offline = makeClient { _ in throw URLError(.notConnectedToInternet) }
        let offlineOutcome = await offline.steerChat(sessionID: "abc123", text: "hint")
        XCTAssertEqual(Self.label(offlineOutcome), "refused(network)")

        let badRequest = makeClient { request in
            apiTestJSONResponse(#"{"error":"text required"}"#, for: request, status: 400)
        }
        let badRequestOutcome = await badRequest.steerChat(sessionID: "abc123", text: "hint")
        XCTAssertEqual(Self.label(badRequestOutcome), "refused(http 400)")
    }

    private static func label(_ outcome: ChatSteerOutcome) -> String {
        switch outcome {
        case .delivered:
            return "delivered"
        case .serverQueued:
            return "serverQueued"
        case .runEnded:
            return "runEnded"
        case .refused(transportError: .none):
            return "refused"
        case .refused(transportError: .some(let error)):
            switch error as? APIError {
            case .network?:
                return "refused(network)"
            case .http(let statusCode, _)?:
                return "refused(http \(statusCode))"
            default:
                return "refused(\(error))"
            }
        }
    }
}
