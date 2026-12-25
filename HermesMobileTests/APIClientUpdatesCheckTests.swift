import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientUpdatesCheckTests: APIClientTestCase {
    func testCheckResultsMapToTheForcedOutcome() throws {
        let cases: [(json: String, outcome: UpdatesCheckResponse.ForcedCheckOutcome)] = [
            (#"{"webui": {"name": "webui", "behind": 3}}"#, .updateAvailable(behind: 3)),
            (#"{"webui": {"name": "webui", "behind": 0}}"#, .upToDate),
            (#"{"webui": {"name": "webui", "behind": null}}"#, .upToDate),
            (#"{"disabled": true}"#, .disabled),
            (#"{"webui": {"name": "webui", "behind": 0, "error": "fetch failed"}}"#, .error),
            (#"{"webui": {"name": "webui", "behind": 5, "stale_check": true}}"#, .error),
            (#"{"checked_at": 1770000000}"#, .error)
        ]

        for (json, outcome) in cases {
            XCTAssertEqual(try decodeUpdatesCheck(json).forcedCheckOutcome, outcome, json)
        }
    }

    private func decodeUpdatesCheck(_ json: String) throws -> UpdatesCheckResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UpdatesCheckResponse.self, from: Data(json.utf8))
    }
}
