import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientInsightsTests: APIClientTestCase {
    func testInsightsDecodesModelsAndActivityBreakdowns() async throws {
        let client = makeClient { request in
            apiTestJSONResponse("""
            {
              "models": [
                {
                  "model": "gpt-5.5",
                  "sessions": 3,
                  "input_tokens": 1200,
                  "output_tokens": 450,
                  "total_tokens": 1650,
                  "cost": 0.0323,
                  "cache_hit_percent": 87.5,
                  "cache_read_tokens": 900,
                  "session_share": 100,
                  "token_share": 100,
                  "cost_share": 100
                }
              ],
              "daily_tokens": [
                {
                  "date": "2026-05-21",
                  "input_tokens": 1200,
                  "output_tokens": 450,
                  "sessions": 3,
                  "cost": 0.0323
                }
              ],
              "activity_by_day": [
                { "day": "Thu", "sessions": 3 }
              ],
              "activity_by_hour": [
                { "hour": 14, "sessions": 3 }
              ]
            }
            """, for: request)
        }

        let response = try await client.insights(days: 30)

        XCTAssertEqual(response.models?.first?.model, "gpt-5.5")
        XCTAssertEqual(try XCTUnwrap(response.models?.first?.cacheHitPercent), 87.5, accuracy: 0.0001)
        XCTAssertEqual(response.models?.first?.costShare, 100)
        XCTAssertEqual(response.dailyTokens?.first?.date, "2026-05-21")
        XCTAssertEqual(response.activityByDay?.first?.day, "Thu")
        XCTAssertEqual(response.activityByHour?.first?.hour, 14)
    }

    func testInsightsResponseToleratesMissingArraysAndLossyCounts() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let response = try decoder.decode(
            InsightsResponse.self,
            from: Data("""
            {
              "period_days": "30",
              "total_sessions": "4",
              "total_cost": "$1.25",
              "models": "not an array",
              "daily_tokens": null,
              "activity_by_day": { "unexpected": true }
            }
            """.utf8)
        )

        XCTAssertEqual(response.periodDays, 30)
        XCTAssertEqual(response.totalSessions, 4)
        XCTAssertEqual(try XCTUnwrap(response.totalCost), 1.25, accuracy: 0.0001)
        XCTAssertNil(response.totalCacheReadTokens)
        XCTAssertNil(response.totalCacheHitPercent)
        XCTAssertNil(response.models)
        XCTAssertNil(response.dailyTokens)
        XCTAssertNil(response.activityByDay)
        XCTAssertNil(response.activityByHour)
    }
}
