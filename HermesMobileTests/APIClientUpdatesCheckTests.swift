import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientUpdatesCheckTests: APIClientTestCase {
    func testForcedCheckOutcomeIsUpToDateWhenBehindIsZeroOrNull() throws {
        let zero = try decodeUpdatesCheck("""
        { "webui": { "name": "webui", "behind": 0 } }
        """)
        XCTAssertEqual(zero.forcedCheckOutcome, .upToDate)

        let null = try decodeUpdatesCheck("""
        { "webui": { "name": "webui", "behind": null } }
        """)
        XCTAssertEqual(null.forcedCheckOutcome, .upToDate)
    }

    func testForcedCheckOutcomeIsErrorOnFailureStaleOrMissingWebUI() throws {
        let errored = try decodeUpdatesCheck("""
        { "webui": { "name": "webui", "behind": 0, "error": "fetch failed" } }
        """)
        XCTAssertEqual(errored.forcedCheckOutcome, .error)

        let stale = try decodeUpdatesCheck("""
        { "webui": { "name": "webui", "behind": 5, "stale_check": true } }
        """)
        XCTAssertEqual(stale.forcedCheckOutcome, .error)

        let missing = try decodeUpdatesCheck("""
        { "checked_at": 1770000000 }
        """)
        XCTAssertEqual(missing.forcedCheckOutcome, .error)
    }

    func testDisabledPayloadDegradesToUnavailable() throws {
        let response = try decodeUpdatesCheck("""
        { "disabled": true }
        """)

        XCTAssertEqual(response.disabled, true)
        XCTAssertNil(response.webui)
        XCTAssertEqual(response.forcedCheckOutcome, .disabled)
    }

    private func decodeUpdatesCheck(_ json: String) throws -> UpdatesCheckResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UpdatesCheckResponse.self, from: Data(json.utf8))
    }
}
