import XCTest
@testable import HermesMobile

final class ToolCallImageTests: XCTestCase {
    func testAStoredVisionAnalyzeRowShowsTheImageItLookedAt() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/HermesAgent/turn-vision-tool-frames.json")
        guard let data = try? Data(contentsOf: file) else {
            throw XCTSkip("The source tree is not present (physical device or remote runner).")
        }
        let rows = try XCTUnwrap(try JSONDecoder().decode(BotJSON.self, from: data)["rows"].list)
        let projected = HermesTranscriptProjection.project(rows, root: "stored")
        let toolCall = try XCTUnwrap(projected.toolCallGroups.first?.toolCalls.first)

        XCTAssertNil(toolCall.imagePath)
        XCTAssertEqual(ToolCallImage.reference(for: toolCall)?.rawReference, "/fixture/workspace/shot.png")
    }

    func testReadingASourceFileShowsNoImage() {
        let toolCall = ToolCall(name: "read_file", preview: "print(1)", args: ["path": .string("/srv/app/main.py")],
                                isCompleted: true)

        XCTAssertNil(ToolCallImage.reference(for: toolCall))
    }

    func testAFailedCallShowsNoImage() {
        let toolCall = ToolCall(name: "vision_analyze", preview: #"{"success": false, "error": "unreadable"}"#,
                                args: ["image_url": .string("/srv/shot.png")], isError: true, isCompleted: true,
                                imagePath: "/srv/shot.png")

        XCTAssertNil(ToolCallImage.reference(for: toolCall))
    }
}
