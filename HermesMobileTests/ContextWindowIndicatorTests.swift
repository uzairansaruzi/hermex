import XCTest
@testable import HermesMobile

final class ContextWindowIndicatorTests: XCTestCase {
    func testPromptCacheTimelineStepsOncePerMinuteUntilCold() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let clock = PromptCacheClock(warmUntil: start.addingTimeInterval(125))
        let entries = Array(sequence(first: start) { clock.nextChange(after: $0) })
        XCTAssertEqual(entries.map(clock.state(at:)),
                       [.live(minutesLeft: 2), .live(minutesLeft: 1), .live(minutesLeft: 0), .cold])
        XCTAssertEqual(entries.last.map { clock.state(at: $0.addingTimeInterval(-0.1)) }, .cold,
                       "the last tick still reads cold when it wakes slightly early")
    }

    func testPresentationBecomesInteractiveWhenPercentageLoads() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 100_000,
            thresholdTokens: nil,
            lastPromptTokens: 25_000,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )
        let presentation = ContextWindowIndicatorPresentation(snapshot: snapshot)

        XCTAssertTrue(presentation.isInteractive)
        XCTAssertEqual(presentation.percentage, 0.25)
    }

    func testCompactIndicatorWithValidData() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 128_000,
            thresholdTokens: 100_000,
            lastPromptTokens: 57_600,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertEqual(ContextWindowFormatter.compactIndicator(from: snapshot), "45% context")
    }

    func testCompactIndicatorWithInputTokensFallback() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 128_000,
            thresholdTokens: nil,
            lastPromptTokens: nil,
            inputTokens: 12_800,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertEqual(ContextWindowFormatter.compactIndicator(from: snapshot), "10% context")
    }

    func testReplacingTokensUsedUpdatesLastPromptTokensForIndicator() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 128_000,
            thresholdTokens: nil,
            lastPromptTokens: 30_100,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        let updated = snapshot.replacingTokensUsed(10_347)

        XCTAssertEqual(updated.lastPromptTokens, 10_347)
        XCTAssertEqual(ContextWindowFormatter.compactIndicator(from: updated), "8% context")
    }

    func testCompactIndicatorReturnsNilWhenContextLengthZero() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 0,
            thresholdTokens: nil,
            lastPromptTokens: 1_000,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertNil(ContextWindowFormatter.compactIndicator(from: snapshot))
    }

    func testOutOfRangeTokenCountsHaveNoCompactPercentage() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 1,
            thresholdTokens: nil,
            lastPromptTokens: .max,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertNil(ContextWindowFormatter.compactIndicator(from: snapshot))
    }

    func testTokensLabelFormatsK() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 128_000,
            thresholdTokens: nil,
            lastPromptTokens: 12_345,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertEqual(ContextWindowFormatter.tokensLabel(from: snapshot), "12.3K / 128.0K")
    }

    func testTokensLabelFormatsM() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 2_000_000,
            thresholdTokens: nil,
            lastPromptTokens: 1_500_000,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertEqual(ContextWindowFormatter.tokensLabel(from: snapshot), "1.5M / 2.0M")
    }

    func testTokensLabelHidesNegativeUsage() {
        let snapshot = ContextWindowSnapshot(
            contextLength: 128_000,
            thresholdTokens: nil,
            lastPromptTokens: -1,
            inputTokens: nil,
            outputTokens: nil,
            estimatedCost: nil
        )

        XCTAssertEqual(ContextWindowFormatter.tokensLabel(from: snapshot), String(localized: "Unavailable"))
    }
}
