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

        func percentage(contextLength: Int, inputTokens: Int) -> Double? {
            ContextWindowIndicatorPresentation(snapshot: ContextWindowSnapshot(
                contextLength: contextLength,
                thresholdTokens: nil,
                lastPromptTokens: nil,
                inputTokens: inputTokens,
                outputTokens: nil,
                estimatedCost: nil
            )).percentage
        }
        XCTAssertEqual(percentage(contextLength: 128_000, inputTokens: 12_800), 0.1)
        XCTAssertNil(percentage(contextLength: 0, inputTokens: 1_000))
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
