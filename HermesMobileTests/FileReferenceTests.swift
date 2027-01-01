import XCTest
@testable import HermesMobile

final class FileReferenceTests: XCTestCase {
    private let root = "/Users/hermes/projects/app"

    private func parse(_ destination: String, root: String? = nil) -> FileReference? {
        FileReference.parse(destination, workspaceRoot: root ?? self.root)
    }

    func testFileURLWithGitHubStyleFragment() {
        XCTAssertEqual(
            parse("file:///Users/hermes/projects/app/README.md#L8C2"),
            FileReference(path: "README.md", line: 8, column: 2)
        )
        XCTAssertEqual(parse("file:///Users/hermes/projects/app/README.md#l8"), FileReference(path: "README.md", line: 8, column: nil))
    }

    func testSandboxLinkIsItsAbsolutePath() {
        XCTAssertEqual(
            parse("sandbox:/Users/hermes/projects/app/out/report.html"),
            FileReference(path: "out/report.html", line: nil, column: nil)
        )
    }

    func testDotRelativePaths() {
        XCTAssertEqual(parse("./Package.swift"), FileReference(path: "Package.swift", line: nil, column: nil))
        XCTAssertEqual(parse("./Sources/../Tests/AppTests.swift:2"), FileReference(path: "Tests/AppTests.swift", line: 2, column: nil))
    }

    func testTildeExpandsToTheHomeTheWorkspaceSitsIn() {
        XCTAssertEqual(parse("~/projects/app/docs/guide.md"), FileReference(path: "docs/guide.md", line: nil, column: nil))
        XCTAssertEqual(
            parse("~/app/main.py", root: "/home/hermes/app"),
            FileReference(path: "main.py", line: nil, column: nil)
        )
    }

    func testPercentEncodedAndQueryDestinations() {
        XCTAssertEqual(parse("./docs/release%20notes.md?x=1#L3"), FileReference(path: "docs/release notes.md", line: 3, column: nil))
        XCTAssertEqual(parse("<file:///Users/hermes/projects/app/a%20b.txt>"), FileReference(path: "a b.txt", line: nil, column: nil))
    }

    func testWorkspaceRootToleratesTrailingSlashAndWhitespace() {
        XCTAssertEqual(parse("./a.swift", root: " /Users/hermes/projects/app/ "), FileReference(path: "a.swift", line: nil, column: nil))
    }

    func testSurvivesTheURLRoundTripTheTranscriptRendererApplies() throws {
        let cases: [(destination: String, expected: FileReference)] = [
            ("./docs/release notes.md:3", FileReference(path: "docs/release notes.md", line: 3, column: nil)),
            ("~/projects/app/docs/guide.md#L4C2", FileReference(path: "docs/guide.md", line: 4, column: 2)),
            ("/Users/hermes/projects/app/Sources/Main.swift:40:7", FileReference(path: "Sources/Main.swift", line: 40, column: 7)),
            ("file:///Users/hermes/projects/app/a%20b.txt#L9", FileReference(path: "a b.txt", line: 9, column: nil)),
            ("file:///Users/hermes/projects/app/Sources/ChatView.swift:12:3", FileReference(path: "Sources/ChatView.swift", line: 12, column: 3)),
        ]
        for (destination, expected) in cases {
            let url = try XCTUnwrap(URL(string: destination), destination)
            XCTAssertEqual(parse(url.absoluteString), expected, destination)
        }
        XCTAssertEqual(FileReference(path: "Sources/ChatView.swift", line: 12, column: 3).label, "ChatView.swift:12:3")
    }

    func testRejectsTraversalOutOfTheWorkspace() {
        XCTAssertNil(parse("../secrets.env"))
        XCTAssertNil(parse("./src/../../other/file.swift"))
        XCTAssertNil(parse("file:///Users/hermes/projects/app/../app2/file.swift"))
        XCTAssertNil(parse("/Users/hermes/projects/app-other/file.swift"))
        XCTAssertNil(parse("~/other/file.swift"))
    }

    func testAFolderWithAnotherUnicodeSpellingIsOutsideTheWorkspace() throws {
        let composed = "/srv/caf\u{e9}", decomposed = "/srv/cafe\u{301}"
        for (root, other) in [(composed, decomposed), (decomposed, composed)] {
            for isFileURL in [false, true] {
                func link(_ path: String) throws -> String {
                    guard isFileURL else { return path }
                    return "file://" + (try XCTUnwrap(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)))
                }
                let own = try link(root + "/ridge.html"), outside = try link(other + "/ridge.html")
                XCTAssertEqual(parse(own, root: root)?.path, "ridge.html")
                XCTAssertNil(parse(outside, root: root))
                XCTAssertEqual(FileReference.resolvedLocalFile(own, workspaceRoot: root)?.isInWorkspace, true)
                let file = try XCTUnwrap(FileReference.resolvedLocalFile(outside, workspaceRoot: root))
                XCTAssertFalse(file.isInWorkspace)
                XCTAssertEqual(Array(file.absolute.utf8), Array((other + "/ridge.html").utf8))
            }
        }
    }

    func testRejectsTheWorkspaceItselfAndTheFilesystemRoot() {
        XCTAssertNil(parse("/Users/hermes/projects/app"))
        XCTAssertNil(parse("./"))
        XCTAssertNil(parse("/"))
    }

    func testNestedMarkdownLinksCanNameAWorkspaceDocumentWithoutADotPrefix() throws {
        let url = try XCTUnwrap(URL(string: "Maps/Trail notes.md#L5"))
        XCTAssertEqual(parse(url.absoluteString), FileReference(path: "Maps/Trail notes.md", line: 5, column: nil))
        XCTAssertNil(parse("Maps/%2e%2e/%2e%2e/notes.md"))
        XCTAssertNil(parse("example.org/maps/notes.md"))
        XCTAssertNil(parse("//example.org/maps/notes.md"))
    }

    func testWorkspaceMentionsPreserveTheDraftAndCannotInsertAnotherInstruction() throws {
        let mention = try XCTUnwrap(WorkspaceFileMention(path: "Maps/Legend.json"))
        let draft = mention.appending(to: "Compare this")
        XCTAssertEqual(ComposerChipTokenizer.fileReferenceCandidates(in: draft), ["Maps/Legend.json"])
        XCTAssertTrue(draft.hasPrefix("Compare this "))
        XCTAssertNil(WorkspaceFileMention(path: "Maps/notes.md\n@private"))
        XCTAssertNil(WorkspaceFileMention(path: "Maps/../outside.txt"))
        XCTAssertNil(WorkspaceFileMention(path: "diff.patch"))
        XCTAssertNil(WorkspaceFileMention(path: "staged/notes.md"))
        XCTAssertNil(WorkspaceFileMention(path: "Maps/notes-@diff.patch"))
        XCTAssertNotNil(WorkspaceFileMention(path: "diffs/notes.md"))
        XCTAssertNotNil(WorkspaceFileMention(path: "Maps/sam@staged.example.md"))
    }

    func testPickedPathsNeverCarryAHostDirective() {
        let paths = ["diff.txt", "staged/old.md", "./diff/new.md", "git:3", "notes-@diff.patch", "demo-@staged.md",
                     "cafe\u{301}@diff.md", "copy-@file:a.txt", "me@diff.md", "icons/@diff.svg", "logo@2x.png", "diffs/notes.md"]
        let reply = BotJSON.object(["items": .array(paths.map { .object(["text": .string($0)]) })])

        XCTAssertEqual(BotFilePathSearch.matches(from: reply).map(\.path),
                       ["./diff.txt", "./staged/old.md", "./diff/new.md", "./git:3",
                        "me@diff.md", "icons/@diff.svg", "logo@2x.png", "diffs/notes.md"])
        XCTAssertEqual(BotFilePathSearch.matches(from: reply, browsing: true).map(\.path), paths)
        XCTAssertNil(WorkspaceFileMention(path: "notes-@diff.patch"))
    }

    func testRejectsWebAndAmbiguousRelativeLinks() {
        XCTAssertNil(parse("https://example.com/Users/hermes/projects/app/a.swift"))
        XCTAssertNil(parse("mailto:hermes@example.com"))
        XCTAssertNil(parse("Sources/Main.swift:12"))
        XCTAssertNil(parse("README.md"))
    }

    func testRejectsTildeWhenTheWorkspaceIsNotUnderAHome() {
        XCTAssertNil(parse("~/app/a.swift", root: "/srv/app"))
    }

    func testRejectsWithoutAWorkspaceRoot() {
        XCTAssertNil(parse("./a.swift", root: ""))
        XCTAssertNil(FileReference.parse("./a.swift", workspaceRoot: nil))
        XCTAssertNil(parse("./a.swift", root: "relative/root"))
    }
}
