import XCTest
@testable import HermesMobile

final class SlashCommandExecutorTests: XCTestCase {
    func testParseSplitsACommandFromItsArguments() {
        let rows: [(text: String, name: String, action: SlashCommandAction, args: String)] = [
            ("/branch Planning Copy", "branch", .branch, "Planning Copy"),
            ("/fork Planning Copy", "fork", .branch, "Planning Copy"),
            ("/btw explain this", "btw", .btw, "explain this"),
            ("/bg audit this", "bg", .background, "audit this"),
            ("  /model   ", "model", .model, "")
        ]
        for row in rows {
            let parsed = SlashCommandExecutor.parse(row.text)
            XCTAssertEqual(parsed?.command?.name, row.name, row.text)
            XCTAssertEqual(parsed?.command?.action, row.action, row.text)
            XCTAssertEqual(parsed?.commandName, row.name, row.text)
            XCTAssertEqual(parsed?.argQuery, row.args, row.text)
        }
        XCTAssertNil(SlashCommandExecutor.parse("hello"))
    }
}
