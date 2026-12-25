import XCTest
@testable import HermesMobile

final class APIClientUpdatesApplyTests: APIClientTestCase {
    func testApplyResultsMapToAnOutcomeAndAMessage() throws {
        let cases: [(json: String, outcome: UpdatesApplyResponse.Outcome, message: String)] = [
            (#"{"ok": false, "message": "Wait for the response to finish.", "restart_blocked": true, "active_streams": 1}"#,
             .restartBlocked, "Wait for the response to finish."),
            (#"{"ok": false, "message": "  Update already in progress  "}"#, .failed, "Update already in progress"),
            (#"{"ok": false, "message": "   "}"#, .failed, "fallback"),
            (#"{"ok": true, "message": "Updated", "restart_scheduled": true}"#, .applying, "Updated"),
            (#"{"future_key": "ignored"}"#, .failed, "fallback")
        ]

        for (json, outcome, message) in cases {
            let response = try decodeApply(json)
            XCTAssertEqual(response.outcome, outcome, json)
            XCTAssertEqual(response.displayMessage(default: "fallback"), message, json)
        }
    }

    private func decodeApply(_ json: String) throws -> UpdatesApplyResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UpdatesApplyResponse.self, from: Data(json.utf8))
    }
}
