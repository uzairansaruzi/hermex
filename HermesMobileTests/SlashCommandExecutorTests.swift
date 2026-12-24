import XCTest
@testable import HermesMobile

final class SlashCommandExecutorTests: XCTestCase {
    func testParseBranchWithTitle() {
        let parsed = SlashCommandExecutor.parse("/branch Planning Copy")
        XCTAssertEqual(parsed?.command?.name, "branch")
        XCTAssertEqual(parsed?.name, "branch")
        XCTAssertEqual(parsed?.args, "Planning Copy")

        let alias = SlashCommandExecutor.parse("/fork Planning Copy")
        XCTAssertEqual(alias?.command?.name, "fork")
        XCTAssertEqual(alias?.command?.handler, .serverSide(.branch))
        XCTAssertEqual(alias?.name, "fork")
        XCTAssertEqual(alias?.args, "Planning Copy")
    }

    func testParseBusyInputCommands() {
        XCTAssertEqual(SlashCommandExecutor.parse("/btw explain this")?.command?.handler, .serverSide(.btw))
        XCTAssertEqual(SlashCommandExecutor.parse("/bg audit this")?.command?.handler, .serverSide(.background))
    }

    func testEmptyArgsHandlingTrimsWhitespace() {
        let parsed = SlashCommandExecutor.parse("  /model   ")
        XCTAssertEqual(parsed?.command?.name, "model")
        XCTAssertEqual(parsed?.args, "")
    }

    func testNonSlashTextReturnsNil() {
        XCTAssertNil(SlashCommandExecutor.parse("hello"))
    }
}
