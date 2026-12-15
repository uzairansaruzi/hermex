import XCTest
@testable import HermesMobile

final class ToolCallGroupSummaryTests: XCTestCase {
    func testSuccessfulWritesCountDistinctPathsAcrossCalls() {
        let summary = summary(of: [
            call("patch", args: ["path": .string("Sources/App.swift")]),
            call("patch", args: ["path": .string("Sources/App.swift")]),
            call("write_file", args: ["paths": .array([.string("Sources/App.swift"), .string("README.md")])]),
            call(
                "mcp__filesystem__write_file",
                preview: "Successfully wrote to /tmp/a.txt",
                args: ["path": .string("/tmp/a.txt"), "content": .string("hello")],
                isError: false
            ),
            call(
                "mcp__filesystem__write_file",
                preview: "Successfully wrote to /tmp/ENOENT.md",
                args: ["path": .string("/tmp/ENOENT.md"), "content": .string("# ENOENT\n")],
                isError: false
            )
        ])

        XCTAssertEqual(summary.parts, [.changedFiles(4)])
        XCTAssertEqual(summary.otherActionCount, 0)
    }

    func testUnsuccessfulAndPathlessWritesNeverClaimChangedFiles() {
        let summary = summary(of: [
            call("patch", args: ["path": .string("A.swift")], isError: true),
            call("patch", args: ["path": .string("B.swift")], isCompleted: false),
            call("write_file", args: nil),
            call("patch", preview: #"{"success": true, "no_change": true}"#, args: ["path": .string("C.swift")]),
            call("patch", preview: "Could not find match for old_string in D.swift", args: ["path": .string("D.swift")]),
            call(
                "patch",
                preview: "Found 2 matches for old_string. Provide more context to make it unique, or use replace_all=True. Matches:\n  L1: foo\n  L2: foo",
                args: ["path": .string("E.swift"), "old_string": .string("foo"), "new_string": .string("bar")],
                isError: false
            ),
            call(
                "write_file",
                preview: "Refusing to overwrite /workspace/a.txt: /workspace/a.txt exists but this task has not seen its full current content (never read, only patched, or only a redacted/partial view). Read the file — every page of it, if it needs offset/limit — or use patch for a targeted edit; a stale conversation copy must not overwrite the current disk content. The file was NOT modified. Reload the current contents with read_file (every page, for a file that needs offset/limit), merge the requested change, then call write_file again. For small edits, prefer patch so existing unrelated changes are preserved.",
                args: ["path": .string("/workspace/a.txt"), "content": .string("replacement\n")],
                isError: false
            ),
            call(
                "patch",
                preview: String(String.UnicodeScalarView(
                    ("Found 400 matches for old_string. Matches:\n" + String(repeating: "  L1: foo\n", count: 400)).unicodeScalars.prefix(4_000)
                )),
                args: ["path": .string("F.swift"), "old_string": .string("foo"), "new_string": .string("bar")],
                isError: false
            ),
            call("patch", preview: "old_string and new_string required", args: ["path": .string("G.swift")], isError: false),
            call("patch", preview: "Unknown mode: x", args: ["path": .string("H.swift"), "mode": .string("x")], isError: false),
            call("mcp__filesystem__edit_file", preview: "Error: ENOENT: no such file", args: ["path": .string("/tmp/I.md")], isError: false)
        ])

        XCTAssertEqual(summary.parts, [])
        XCTAssertEqual(summary.otherActionCount, 11)
        XCTAssertEqual(summary.failedCount, 1)
    }

    func testCollapsedToolsKeepAFailureVisibleThroughTheRetry() {
        let command = ["command": JSONValue.string("swift test")]
        let read = call("read_file", args: ["path": .string("Tests.swift")])
        let failed = call("terminal", args: command, isError: true)
        let retry = call("terminal", args: command, isCompleted: false)
        let live = ToolCallGroup(anchorMessageID: "reply", toolCalls: [read, failed, retry])
        let rows = ToolActivityRows(group: live, isLive: true)
        XCTAssertEqual(rows.visible(expanded: false).map(\.toolCall), [failed, retry])
        XCTAssertEqual(rows.visible(expanded: true).map(\.toolCall), live.toolCalls)

        let passed = call("terminal", args: command, isError: false)
        let recovered = summary(of: [read, failed, passed])
        XCTAssertEqual(recovered.failedCount, 1)
        XCTAssertNil(recovered.finalFailedCall)
        XCTAssertEqual(recovered.parts, [.commands(1), .readFiles(1)])
    }

    func testKeepsTwoLeadingKindsByPriorityAndCountsTheRestAsOther() {
        let summary = summary(of: [
            call("read_file", args: ["path": .string("A.swift")]),
            call("search_files", args: ["pattern": .string("retry")]),
            call("terminal", args: ["command": .string("make")]),
            call("web_search", args: ["query": .string("cron syntax")]),
            call("terminal", args: ["command": .string("make test")]),
            call("skill_view", args: ["name": .string("triage")])
        ])

        XCTAssertEqual(summary.parts, [.commands(2), .searches(2)])
        XCTAssertEqual(summary.otherActionCount, 2)
    }

    func testReadsNameFilesOnlyWhenEveryReadHasAKnownPath() {
        let known = summary(of: [
            call("read_file", args: ["path": .string("A.swift")]),
            call("read_file", args: ["path": .string("A.swift")])
        ])
        XCTAssertEqual(known.parts, [.readFiles(1)])

        let unknown = summary(of: [
            call("read_file", args: ["path": .string("A.swift")]),
            call("read_file", args: nil)
        ])
        XCTAssertEqual(unknown.parts, [.readActions(2)])
    }

    private func summary(of toolCalls: [ToolCall]) -> ToolCallGroupSummary {
        ToolCallGroupSummary(entries: ToolCallSummaryFormatter.entries(for: toolCalls, isLive: false))
    }

    private func call(
        _ name: String,
        preview: String? = nil,
        args: [String: JSONValue]?,
        isError: Bool? = nil,
        isCompleted: Bool = true
    ) -> ToolCall {
        ToolCall(name: name, preview: preview, args: args, isError: isError, isCompleted: isCompleted)
    }
}
