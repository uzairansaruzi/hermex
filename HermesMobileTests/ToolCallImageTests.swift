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
        XCTAssertEqual(reference(for: toolCall)?.rawReference, "/fixture/workspace/shot.png")
    }

    func testAStoredComputerUseRowShowsItsShareableScreenshot() {
        let path = "/home/user/.hermes/cache/computer_use/computer_use_0123456789abcdef0123456789abcdef.png"
        let content = BotJSON.array([
            .object(["type": .string("text"),
                     "text": .string("capture mode=som 1280x800\n3 interactable element(s):\n  (shareable screenshot saved to \(path))")]),
            .object(["type": .string("image_url"), "image_url": .object(["url": .string("data:image/png;base64,AAAA")])])
        ])
        let toolCall = ToolCall(name: "computer_use", preview: content.toolResultPreview,
                                args: ["action": .string("capture")], isCompleted: true)

        XCTAssertEqual(reference(for: toolCall)?.rawReference, path)
    }

    func testReadingASourceFileShowsNoImage() {
        let toolCall = ToolCall(name: "read_file", preview: "print(1)", args: ["path": .string("/srv/app/main.py")],
                                isCompleted: true)

        XCTAssertNil(reference(for: toolCall))
    }

    func testAFailedCallShowsNoImage() {
        let toolCall = ToolCall(name: "vision_analyze", preview: #"{"success": false, "error": "unreadable"}"#,
                                args: ["image_url": .string("/srv/shot.png")], isError: true, isCompleted: true,
                                imagePath: "/srv/shot.png")

        XCTAssertNil(reference(for: toolCall))
    }

    private func reference(for toolCall: ToolCall) -> TranscriptMediaReference? {
        guard let row = ToolCallSummaryFormatter.row(for: toolCall, isLive: false) else { return nil }
        return ToolCallImage.reference(for: toolCall, status: row.status)
    }
}
