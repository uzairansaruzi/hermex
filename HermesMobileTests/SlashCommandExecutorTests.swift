import XCTest
@testable import HermesMobile

final class SlashCommandExecutorTests: XCTestCase {
    func testParseBranchWithTitle() {
        let parsed = SlashCommandExecutor.parse("/branch Planning Copy")
        XCTAssertEqual(parsed?.command?.name, "branch")
        XCTAssertEqual(parsed?.commandName, "branch")
        XCTAssertEqual(parsed?.argQuery, "Planning Copy")

        let alias = SlashCommandExecutor.parse("/fork Planning Copy")
        XCTAssertEqual(alias?.command?.name, "fork")
        XCTAssertEqual(alias?.command?.action, .branch)
        XCTAssertEqual(alias?.commandName, "fork")
        XCTAssertEqual(alias?.argQuery, "Planning Copy")
    }

    func testParseBusyInputCommands() {
        XCTAssertEqual(SlashCommandExecutor.parse("/btw explain this")?.command?.action, .btw)
        XCTAssertEqual(SlashCommandExecutor.parse("/bg audit this")?.command?.action, .background)
    }

    func testEmptyArgsHandlingTrimsWhitespace() {
        let parsed = SlashCommandExecutor.parse("  /model   ")
        XCTAssertEqual(parsed?.command?.name, "model")
        XCTAssertEqual(parsed?.argQuery, "")
    }

    func testNonSlashTextReturnsNil() {
        XCTAssertNil(SlashCommandExecutor.parse("hello"))
    }
}
