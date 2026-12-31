import SwiftUI
import XCTest
@testable import HermesMobile

final class ChatOutputsTests: XCTestCase {
    private let root = "/home/agent/trails"

    func testNewestReplyWinsOverEarlierWriteAndKeepsItsChatAnchor() async throws {
        let messages = [
            ChatMessage(role: "assistant", content: "Saved.", timestamp: nil, messageId: "first"),
            ChatMessage(role: "assistant", content: "![Chart](Charts/chart.png)\n[Data](./Tables/data.csv#L2)",
                        timestamp: nil, messageId: "second"),
            ChatMessage(role: "assistant", content: "MEDIA:Reports/report.html", timestamp: nil, messageId: "last")
        ]
        let group = ToolCallGroup(anchorMessageID: "first", toolCalls: [
            ToolCall(name: "patch", preview: nil, args: ["path": .string("Notes/route.txt")], isCompleted: true),
            ToolCall(name: "write_file", preview: nil, args: ["path": .string("\(root)/Reports/report.html")], isCompleted: true),
            ToolCall(name: "image_generate", preview: #"{"success":true,"image_path":"/tmp/sunset.png"}"#, args: nil, isCompleted: true)
        ])

        let outputs = try await ChatOutputs.build(messages: ChatViewModel.transcriptMessages(from: messages),
                                                  toolGroups: [group], workspaceRoot: root)

        XCTAssertEqual(outputs.files.map(\.displayPath), ["Reports/report.html", "Tables/data.csv", "Notes/route.txt"])
        XCTAssertEqual(outputs.files.map(\.anchorID), ["last", "second", "first"])
        XCTAssertNil(outputs.files.first?.toolRenderID)
        XCTAssertEqual(outputs.files.last?.toolRenderID, group.transcriptRenderID(for: group.toolCalls[0]))
        XCTAssertEqual(outputs.images.map(\.displayPath), ["Charts/chart.png", "sunset.png"])
        XCTAssertEqual(outputs.images.first?.reference.rawReference, "\(root)/Charts/chart.png")
    }

    @MainActor
    func testShowInChatReachesTheToolCallThatWroteTheFile() async throws {
        let calls = (0..<21).map { ToolCall(name: "write_file", preview: nil, args: ["path": .string("notes-\($0).txt")], isCompleted: true) }
        let group = ToolCallGroup(anchorMessageID: "first", toolCalls: calls)
        let target = group.transcriptRenderID(for: calls[10])
        let reached = expectation(description: "The chat scrolled to the tool call")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.rootViewController = UIHostingController(rootView: ScrollViewReader { proxy in
            ScrollView {
                ToolActivityGroupView(group: group).padding(.vertical, 2_000)
            }
            .environment(\.revealedToolRenderID, target)
            .onScrollGeometryChange(for: Bool.self) {
                let groupHeight = $0.contentSize.height - 4_000
                let depth = $0.contentOffset.y + $0.contentInsets.top - 2_000
                return groupHeight > 0 && (0.4 * groupHeight...0.6 * groupHeight).contains(depth)
            } action: { _, showsMiddleCall in
                if showsMiddleCall { reached.fulfill() }
            }
            .task { proxy.scrollTo(target, anchor: .top) }
        })
        window.makeKeyAndVisible()

        await fulfillment(of: [reached], timeout: 5)
    }

    func testInterruptedTurnKeepsACompletedWriteAfterItsEmptyReplyDisappears() async throws {
        let messages = [
            ChatMessage(role: "user", content: "Save my notes", timestamp: nil, messageId: "prompt"),
            ChatMessage(role: "assistant", content: "", timestamp: nil, messageId: "interrupted")
        ]
        let calls = [
            ToolCall(name: "write_file", preview: nil, args: ["path": .string("notes.txt")], isCompleted: true),
            ToolCall(name: "write_file", preview: nil, args: ["path": .string("unfinished.txt")])
        ]
        let segment = LiveActivitySegment(id: "writes", kind: .tools, range: calls.indices)
        let outputs = try await ChatOutputs.build(
            messages: ChatViewModel.transcriptMessages(from: messages), toolGroups: [], workspaceRoot: root,
            liveTools: .init(anchorID: "interrupted", calls: calls, segments: [segment])
        )

        let item = try XCTUnwrap(outputs.item(at: "\(root)/notes.txt"))
        XCTAssertNil(item.anchorID)
        let looseGroup = ToolCallGroup(id: segment.id, anchorMessageID: nil, toolCalls: calls)
        XCTAssertEqual(item.toolRenderID, looseGroup.transcriptRenderID(for: calls[0]))
    }

    func testExcludesFailedWritesInputsAndWebLinks() async throws {
        let path: [String: JSONValue] = ["path": .string("notes.txt")]
        let calls = [
            ToolCall(name: "write_file", preview: nil, args: path, isError: true, isCompleted: true),
            ToolCall(name: "patch", preview: #"{"success":false,"error":"Denied"}"#, args: path, isCompleted: true),
            ToolCall(name: "edit_file", preview: "File not found", args: path, isCompleted: true),
            ToolCall(name: "edit_file", preview: nil, args: path),
            ToolCall(name: "read_file", preview: nil, args: path, isCompleted: true),
            ToolCall(name: "vision_analyze", preview: nil, args: ["image_url": .string("/tmp/input.jpg")],
                     isCompleted: true, imagePath: "/tmp/input.jpg")
        ]
        let messages = [
            ChatMessage(role: "user", content: "MEDIA:input.png", timestamp: nil, messageId: "question"),
            ChatMessage(role: "assistant", content: "MEDIA:https://example.org/map.png [Web](https://example.org/file.pdf) `[Example](./test.md)`",
                        timestamp: nil, messageId: "reply")
        ]

        let outputs = try await ChatOutputs.build(messages: ChatViewModel.transcriptMessages(from: messages),
                                                  toolGroups: [.init(anchorMessageID: "reply", toolCalls: calls)], workspaceRoot: root)

        XCTAssertTrue(outputs.images.isEmpty)
        XCTAssertTrue(outputs.files.isEmpty)
    }

    func testVisibleHistoryPageContributesItsOwnOutputsWithoutReplacingANewerWrite() async throws {
        let live = ChatMessage(role: "assistant", content: "[Map](./map.png)", timestamp: nil, messageId: "latest")
        let older = ChatMessage(role: "assistant", content: "[Map](./map.png)", timestamp: nil, messageId: "earlier")
        let write = ToolCall(name: "write_file", preview: nil, args: ["path": .string("packing-list.txt")], isCompleted: true)
        let group = ToolCallGroup(anchorMessageID: "earlier", toolCalls: [write])
        let page = ChatOutputs.Page(id: ObjectIdentifier(self), rows: ChatViewModel.transcriptMessages(from: [older]),
                                    toolGroups: [group])
        let outputs = try await ChatOutputs.build(messages: ChatViewModel.transcriptMessages(from: [live]),
                                                  toolGroups: [], workspaceRoot: root, page: page)

        XCTAssertEqual(outputs.images.map(\.anchorID), ["latest"])
        XCTAssertNil(outputs.images.first?.pageID)
        let file = try XCTUnwrap(outputs.files.first)
        XCTAssertEqual(file.displayPath, "packing-list.txt")
        XCTAssertEqual(file.pageID, page.id)
        XCTAssertEqual(file.toolRenderID, group.transcriptRenderID(for: write))
    }

    func testMultiFileWritesIncludeEachChangedPathOnce() async throws {
        let calls = [
            ToolCall(name: "write_file", preview: nil, args: ["file_path": .string("route.txt")], isCompleted: true),
            ToolCall(name: "patch", preview: #"{"resolved_path":"/home/agent/trails/map.png"}"#, args: [
                "paths": .array([.string("map.png"), .string("trails.txt")]),
                "edits": .array([.object(["path": .string("notes.txt")]), .object(["path": .string("trails.txt")])])
            ], isCompleted: true)
        ]
        let outputs = try await ChatOutputs.build(messages: [], toolGroups: [.init(anchorMessageID: nil, toolCalls: calls)],
                                                  workspaceRoot: root)
        XCTAssertEqual(outputs.images.map(\.displayPath), ["map.png"])
        XCTAssertEqual(outputs.files.map(\.displayPath), ["trails.txt", "notes.txt", "route.txt"])
    }

    func testResolvedPathsKeepDistinctFilesWithoutDisclosingHostFolders() async throws {
        let message = ChatMessage(role: "assistant", content: "[Report](./Reports/day%20one.pdf)",
                                  timestamp: nil, messageId: "reply")
        let write = ToolCall(name: "write_file", preview: #"{"resolved_path":"/home/agent/trails-private/day one.pdf"}"#,
                             args: ["path": .string("Reports/day one.pdf")], isCompleted: true)
        let ambiguous = ToolCall(name: "write_file", preview: nil, args: ["path": .string("other.txt ")], isCompleted: true)
        let outputs = try await ChatOutputs.build(messages: ChatViewModel.transcriptMessages(from: [message]),
                                                  toolGroups: [.init(anchorMessageID: "reply", toolCalls: [write, ambiguous])],
                                                  workspaceRoot: root)

        XCTAssertEqual(outputs.files.map(\.displayPath), ["Reports/day one.pdf", "day one.pdf"])
        XCTAssertEqual(outputs.files.last?.reference.rawReference, "/home/agent/trails-private/day one.pdf")
    }

    func testOnlyFilesInsideTheWorkspaceCanBeMentioned() async throws {
        let message = ChatMessage(role: "assistant", content: """
        MEDIA:reports/ridge.html
        MEDIA:/tmp/climb.png
        [Notes](./reports/Ridge%20notes.html)
        """, timestamp: nil, messageId: "reply")
        let outputs = try await ChatOutputs.build(messages: ChatViewModel.transcriptMessages(from: [message]),
                                                  toolGroups: [], workspaceRoot: root)

        XCTAssertEqual(outputs.files.map(\.name), ["ridge.html", "Ridge notes.html"])
        XCTAssertEqual(outputs.files.map(\.mention?.path), ["reports/ridge.html", nil])
        let outside = try XCTUnwrap(outputs.images.first)
        XCTAssertEqual(outside.displayPath, "climb.png")
        XCTAssertNil(outside.mention)
    }
}
