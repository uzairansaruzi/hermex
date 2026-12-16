import XCTest
@testable import HermesMobile

final class BotFilePathSearchTests: XCTestCase {
    func testPanelSearchesEveryFolderOnlyForANameOfTwoOrMoreCharacters() {
        XCTAssertEqual(["", ".", "s", "src/Ch", "View"].map(BotFilePathSearch.panelWord(for:)),
                       ["@./", ".", "s", "src/Ch", "@file:View"])
        XCTAssertEqual(["", "View"].map(BotFilePathSearch.listingWord(for:)), [".", "View"])
    }

    func testPlainAndDirectiveCompletionsShareOneRowPerPath() {
        let reply = BotJSON.object(["items": .array([
            .object(["text": .string("src/"), "display": .string("src/"), "meta": .string("dir")]),
            .object(["text": .string("README.md"), "display": .string("README.md"), "meta": .string("")]),
            .object(["text": .string("@file:research/notes.md"), "display": .string("notes.md"), "meta": .string("research")]),
            .object(["text": .string("@folder:src/"), "display": .string("src/"), "meta": .string("dir")]),
            .object(["text": .string("@folder:docs/"), "display": .string("docs/"), "meta": .string("dir")]),
            .object(["text": .string(".env"), "display": .string(".env"), "meta": .string("")])
        ])])

        let matches = BotFilePathSearch.matches(from: reply)

        XCTAssertEqual(matches.map(\.path), ["src", "README.md", "research/notes.md", "docs", ".env"])
        XCTAssertEqual(matches.map(\.isDirectory), [true, false, false, true, false])
        XCTAssertEqual(matches[0].name, "src")
        XCTAssertEqual(matches[0].parentPath, "")
        XCTAssertEqual(matches[2].name, "notes.md")
        XCTAssertEqual(matches[2].parentPath, "research")
    }

    func testUnnameableEntriesAreDropped() {
        let reply = BotJSON.object(["items": .array([
            .object(["text": .string("@diff"), "display": .string("@diff"), "meta": .string("git diff")]),
            .object(["text": .string("@url:https://example.com"), "display": .string("example"), "meta": .string("")]),
            .object(["text": .string("my notes.md"), "display": .string("my notes.md"), "meta": .string("")]),
            .object(["text": .string("../secrets"), "display": .string(".."), "meta": .string("")]),
            .object(["text": .string("/etc/hosts"), "display": .string("hosts"), "meta": .string("")]),
            .object(["text": .string("@file:"), "display": .string(""), "meta": .string("")])
        ])])

        XCTAssertTrue(BotFilePathSearch.matches(from: reply).isEmpty)
        XCTAssertTrue(BotFilePathSearch.matches(from: .object(["items": .null])).isEmpty)
    }
}

@MainActor
final class ComposerFilePathSearchLoadTests: XCTestCase {
    func testFoldingKeepsResultsForTheVisiblePicker() async {
        let search = ComposerFilePathSearch()
        let gate = QueryGate()
        func showPicker(_ started: XCTestExpectation) -> Task<Void, Never> {
            Task { @MainActor in
                started.fulfill()
                await search.search("") { _ in
                    await gate.wait()
                    return [Self.match("Route.swift")]
                }
            }
        }

        let started = expectation(description: "the visible picker is loading")
        let visible = showPicker(started)
        await fulfillment(of: [started], timeout: 2)

        let overlapping = expectation(description: "the other layout shows the same query")
        let leaving = showPicker(overlapping)
        await fulfillment(of: [overlapping], timeout: 2)
        leaving.cancel()
        gate.open()
        await leaving.value
        await visible.value

        XCTAssertEqual(search.matches.map(\.path), ["Route.swift"])
        XCTAssertFalse(search.isLoading)
    }

    func testLateReplyNeverOverwritesANewerQuery() async {
        let search = ComposerFilePathSearch()
        let gate = QueryGate()
        let started = expectation(description: "slow query started")

        let slow = Task { @MainActor in
            await search.search("slow") { _ in
                started.fulfill()
                await gate.wait()
                return [Self.match("slow.md")]
            }
        }
        await fulfillment(of: [started], timeout: 2)

        await search.search("fast") { _ in [Self.match("fast.md")] }
        XCTAssertEqual(search.matches.map(\.path), ["fast.md"])

        gate.open()
        await slow.value
        XCTAssertEqual(search.matches.map(\.path), ["fast.md"])
        XCTAssertFalse(search.isLoading)
    }

    func testANewerQueryDropsThePreviousRowsImmediately() async {
        let search = ComposerFilePathSearch()
        await search.search("first") { _ in [Self.match("first.md")] }
        XCTAssertEqual(search.matches.map(\.path), ["first.md"])

        let gate = QueryGate()
        let started = expectation(description: "second query started")
        let second = Task { @MainActor in
            await search.search("second") { _ in
                started.fulfill()
                await gate.wait()
                return [Self.match("second.md")]
            }
        }
        await fulfillment(of: [started], timeout: 2)

        XCTAssertTrue(search.matches.isEmpty, "A previous query's rows must not stay selectable")
        XCTAssertTrue(search.isLoading)

        gate.open()
        await second.value
        XCTAssertEqual(search.matches.map(\.path), ["second.md"])
    }

    func testResetDropsAReplyStillInFlight() async {
        let search = ComposerFilePathSearch()
        let gate = QueryGate()
        let started = expectation(description: "query started")

        let query = Task { @MainActor in
            await search.search("late") { _ in
                started.fulfill()
                await gate.wait()
                return [Self.match("late.md")]
            }
        }
        await fulfillment(of: [started], timeout: 2)

        search.reset()
        gate.open()
        await query.value

        XCTAssertTrue(search.matches.isEmpty)
        XCTAssertFalse(search.isLoading)
    }

    private static func match(_ path: String) -> ComposerFilePathSearch.Match {
        ComposerFilePathSearch.Match(path: path, name: path, parentPath: "", isDirectory: false)
    }
}

@MainActor
final class QueryGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

final class BotAtPanelSectionTests: XCTestCase {
    func testRosterRendersAboveFiles() {
        let sections = BotAtPanelSection.sections(
            botCompletions: [bot("research")],
            fileMatches: [match("src/App.swift")],
            isLoadingFiles: false
        )

        XCTAssertEqual(sections.count, 2)
        guard case .bots(let bots) = sections[0] else { return XCTFail("Files rendered above the roster") }
        guard case .files(let files) = sections[1] else { return XCTFail("Files section missing") }
        XCTAssertEqual(bots.map(\.tag), ["research"])
        XCTAssertEqual(files.map(\.path), ["src/App.swift"])
    }

    func testLoadingShowsTheFilesHeadingWithNoRowsYet() {
        let sections = BotAtPanelSection.sections(
            botCompletions: [],
            fileMatches: [],
            isLoadingFiles: true
        )

        XCTAssertEqual(sections.count, 1)
        guard case .files(let files) = sections[0] else { return XCTFail("A loading files section expected") }
        XCTAssertTrue(files.isEmpty)
    }

    func testRoomMentionsStayMemberOnly() throws {
        let room = try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 1)))

        XCTAssertTrue(BotRoomMentions.completions(room: room, query: "src/Ch").isEmpty)
        XCTAssertFalse(BotRoomMentions.completions(room: room, query: "").isEmpty)
    }

    func testPathShapedQueriesNeverOfferBots() {
        let profile = BotProfile(.object(["name": .string("research")]))!
        let mentions = BotMentions(roster: [profile], excluding: "dev")

        XCTAssertTrue(mentions.completions(query: "src/Ch").isEmpty)
        XCTAssertEqual(mentions.completions(query: "res").map(\.tag), ["research"])
    }

    private func bot(_ tag: String) -> BotMentions.Completion {
        BotMentions.Completion(
            profile: BotProfile(.object(["name": .string(tag)]))!,
            tag: tag
        )
    }

    private func match(_ path: String) -> ComposerFilePathSearch.Match {
        ComposerFilePathSearch.Match(path: path, name: path, parentPath: "", isDirectory: false)
    }
}
