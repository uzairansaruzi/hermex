import XCTest
@testable import HermesMobile

@MainActor final class HermesSessionLookupTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://hermes.example")!,
                                           username: "user", password: "secret")

    private func link(_ key: String, profile: String?) -> HermesSessionDestination {
        HermesSessionDestination(server: server, profile: profile, key: key)
    }

    private func row(_ id: String, _ profile: String, title: String? = "Plan", parent: String? = nil,
                     endReason: String? = nil, hidden: Bool = false, archived: Bool = false, delegatedFrom: String? = nil) -> BotJSON {
        .object(["id": .string(id), "source": .string("tui"), "title": title.map(BotJSON.string) ?? .null,
                 "parent_session_id": parent.map(BotJSON.string) ?? .null, "end_reason": endReason.map(BotJSON.string) ?? .null,
                 "hidden": .bool(hidden), "archived": .bool(archived), "profile": .string(profile),
                 "is_default_profile": .bool(profile == "default"),
                 "model_config": delegatedFrom.map { BotJSON.string(#"{"_delegate_from": "\#($0)"}"#) } ?? .null])
    }

    private func found(_ outcome: HermesSessionLookup.Outcome, file: StaticString = #filePath, line: UInt = #line) throws -> SessionSummary {
        guard case .found(let session) = outcome else {
            return try XCTUnwrap(nil, "Expected a session, got \(outcome)", file: file, line: line)
        }
        return session
    }

    func testANamedProfileReadsOnlyThatProfile() async throws {
        let wire = LookupWire()
        wire.rows = ["research": ["abc": row("abc", "research")], "default": ["abc": row("abc", "default")]]

        let session = try found(try await HermesSessionLookup.resolve(link("abc", profile: "research"), on: wire))

        XCTAssertEqual(session.sessionId, "abc")
        XCTAssertEqual(session.profile, "research")
        XCTAssertEqual(wire.reads, ["research/abc"])
        XCTAssertEqual(wire.methods, [], "A named Profile needs no Profile list")
    }

    func testAnEmptyProfileReadsTheHostsDefaultProfile() async throws {
        let wire = LookupWire()
        wire.profiles = [("research", false), ("main", true)]
        wire.rows = ["main": ["abc": row("abc", "main")]]

        let session = try found(try await HermesSessionLookup.resolve(link("abc", profile: ""), on: wire))

        XCTAssertEqual(session.profile, "main")
        XCTAssertEqual(wire.methods, ["profiles.list"])
        XCTAssertEqual(wire.reads, ["main/abc"])
    }

    func testAMissingProfileOpensTheOneProfileThatHasTheSession() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false), ("triage", false)]
        wire.rows = ["triage": ["abc": row("abc", "triage")]]

        let session = try found(try await HermesSessionLookup.resolve(link("abc", profile: nil), on: wire))

        XCTAssertEqual(session.profile, "triage")
        XCTAssertEqual(Set(wire.reads), ["default/abc", "research/abc", "triage/abc"])
    }

    func testAMissingProfileWithNoMatchIsGone() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false)]

        let outcome = try await HermesSessionLookup.resolve(link("abc", profile: nil), on: wire)

        XCTAssertEqual(outcome, .gone)
    }

    func testAMissingProfileWithTwoMatchesIsAmbiguous() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false), ("triage", false)]
        wire.rows = ["default": ["abc": row("abc", "default")], "triage": ["abc": row("abc", "triage")]]

        let outcome = try await HermesSessionLookup.resolve(link("abc", profile: nil), on: wire)

        XCTAssertEqual(outcome, .ambiguous)
    }

    func testAPrefixMatchIsNoMatch() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false)]
        wire.rows = ["research": ["abc": row("abcdef", "research")], "default": ["abc": row("abc", "default")]]

        let named = try await HermesSessionLookup.resolve(link("abc", profile: "research"), on: wire)
        let probed = try found(try await HermesSessionLookup.resolve(link("abc", profile: nil), on: wire))

        XCTAssertEqual(named, .gone)
        XCTAssertEqual(probed.profile, "default", "Only the exact match counts, so the probe is not ambiguous")
    }

    func testACompressedSessionIsIdentifiedUnderItsLineageRoot() async throws {
        let wire = LookupWire()
        wire.rows = ["research": [
            "tip": row("tip", "research", title: nil, parent: "middle"),
            "middle": row("middle", "research", title: nil, parent: "root", endReason: "compression"),
            "root": row("root", "research", title: "Planning", parent: "forked-from", endReason: "compression"),
            "forked-from": row("forked-from", "research", endReason: "user_exit")
        ]]

        let session = try found(try await HermesSessionLookup.resolve(link("tip", profile: "research"), on: wire))
        let chat = try XCTUnwrap(session.hermesChat(on: server, connection: connection, listedIn: "research"))

        XCTAssertEqual(session.hermes?.lineageRoot, "root")
        XCTAssertEqual(session.title, "Planning", "An untitled tip shows its root's title, as the list does")
        XCTAssertEqual(chat.target, .session(profile: "research", key: "tip"))
        XCTAssertEqual(chat.lineageRoot, "root")
        XCTAssertEqual(chat.parentKey, "middle")
        XCTAssertEqual(wire.reads, ["research/tip", "research/middle", "research/root", "research/forked-from"])
    }

    func testTheLineageWalkIdentifiesOnlyARootItReaches() async throws {
        func resolve(rotations: Int) async throws -> (SessionSummary, LookupWire) {
            let wire = LookupWire()
            var rows = ["s0": row("s0", "research", parent: "s1")]
            for hop in 1...rotations {
                rows["s\(hop)"] = row("s\(hop)", "research", parent: hop == rotations ? nil : "s\(hop + 1)", endReason: "compression")
            }
            wire.rows = ["research": rows]
            return (try found(try await HermesSessionLookup.resolve(link("s0", profile: "research"), on: wire)), wire)
        }

        let (reached, _) = try await resolve(rotations: 8)
        XCTAssertEqual(reached.hermes?.lineageRoot, "s8")
        let (unfinished, wire) = try await resolve(rotations: 12)
        XCTAssertEqual(unfinished.hermes?.lineageRoot, "s0", "A walk stopped by the limit names no root")
        XCTAssertEqual(wire.reads.count, 10, "The tip, eight parents, and the ninth that proves the limit was hit")
    }

    func testABotChatOpensInItsBot() async throws {
        let wire = LookupWire()
        wire.rows = ["inbox-triage": ["abc": row("abc", "inbox-triage", title: HermesCall.botChatTitle, hidden: true)]]

        let session = try found(try await HermesSessionLookup.resolve(link("abc", profile: "inbox-triage"), on: wire))

        XCTAssertEqual(session.hermesBot(on: server, connectionID: connection.id),
                       BotDestination(server: server, connectionID: connection.id, profile: "inbox-triage"))
    }

    func testARoomSessionNeverOpens() async throws {
        let wire = LookupWire()
        wire.rows = ["default": ["abc": row("abc", "default", title: "Group: room-7", hidden: true)]]

        let outcome = try await HermesSessionLookup.resolve(link("abc", profile: "default"), on: wire)

        XCTAssertEqual(outcome, .room)
    }

    func testASubagentLinkOpensItsParent() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false)]
        wire.rows = ["research": [
            "child": row("child", "research", title: "Subtask", parent: "parent"),
            "parent": row("parent", "research", title: "Planning", parent: "grandparent"),
            "orphan": row("orphan", "research", title: "Subtask", parent: "deleted"),
            "solo": row("solo", "research", title: "Solo")
        ]]
        func resolve(_ key: String) async throws -> HermesSessionLookup.Outcome {
            try await HermesSessionLookup.resolve(
                HermesSessionDestination(server: server, profile: nil, key: key, opensParent: true), on: wire)
        }

        let parent = try found(try await resolve("child"))
        XCTAssertEqual(parent.sessionId, "parent")
        XCTAssertEqual(parent.title, "Planning")
        XCTAssertEqual(parent.profile, "research")
        let solo = try found(try await resolve("solo"))
        XCTAssertEqual(solo.sessionId, "solo")
        let gone = try await resolve("orphan")
        XCTAssertEqual(gone, .gone)
    }

    private func references(on wire: LookupWire, current: String = "now") -> HermesSessionReferences {
        HermesSessionReferences(server: server, profile: "research", wire: wire, searchDelay: .zero, currentKeys: { [current] })
    }

    func testReferencesTitleOnlyThisProfilesSessionsAndSeparateNamesakes() async throws {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "a", title: "Route cache", cwd: "/work/trail-app"),
                        HermesSessionRow(id: "b", title: "Route cache", cwd: "/work/map-tiles")]
        wire.rows = ["research": ["old": row("old", "research", title: "Archived plan")],
                     "default": ["secret": row("secret", "default", title: "Private")]]
        let references = references(on: wire)
        let written = ["a", "old", "gone"].map { HermesSessionReference(profile: nil, key: $0) }
            + [HermesSessionReference(profile: "default", key: "secret")]

        await references.resolve(written)?.value

        let entries = written.map { references.catalog.entry(for: $0) }
        XCTAssertEqual(entries.map { $0?.isAvailable }, [true, true, false, false])
        XCTAssertEqual(entries[0]?.label, "Route cache · trail-app")
        XCTAssertEqual(entries[1]?.label, "Archived plan")
        XCTAssertEqual(wire.reads, ["research/old", "research/gone"], "Listed Sessions and other Profiles need no read")
    }

    func testRowsOwnedByAnotherProfileNeverReachAReferenceOrThePicker() async throws {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "listed", title: "Route secret", profile: "default"),
                        HermesSessionRow(id: "mine", title: "Route plan", profile: "")]
        wire.found = [.init(row: HermesSessionRow(id: "searched", title: "Route secret", profile: "default"))]
        wire.rows = ["research": ["listed": row("listed", "default", title: "Route secret"),
                                  "odd": .object(["id": .string("odd"), "title": .string("Route secret"), "profile": .number(42)]),
                                  "child": row("child", "research", title: nil, parent: "parent"),
                                  "parent": row("parent", "default", title: "Route secret", endReason: "compression")]]
        let references = references(on: wire)
        let bare = ["listed", "odd", "child", "mine"].map { HermesSessionReference(profile: nil, key: $0) }

        await references.resolve(bare)?.value
        await references.search("route")

        XCTAssertEqual(bare.map { references.catalog.entry(for: $0)?.isAvailable }, [false, false, true, true])
        XCTAssertFalse(references.catalog.entries.values.contains { $0.spokenLabel.contains("secret") })
        XCTAssertEqual(references.matches(for: "route").map(\.key), ["mine"])
        let opened = try await references.lookUp(bare[0])
        XCTAssertNil(opened)
    }

    func testALookupCancelledWhileReadingChangesNothing() async {
        let wire = LookupWire()
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "gone")
        let open = Task { try await references.lookUp(reference) }
        wire.onRead = { open.cancel() }

        let result = await open.result

        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertNil(references.catalog.entry(for: reference))
    }

    func testNamesakesWithTheSameFolderAndTimeShowTheirIDs() async {
        let wire = LookupWire()
        wire.recents = ["a1", "b2"].map { HermesSessionRow(id: $0, title: "Route cache", lastActive: 1_000, cwd: "/work/trail-app") }
        let references = references(on: wire)

        await references.search("route")
        let offered = references.matches(for: "route")
        let chosen = offered.map { references.reference(to: $0) }.map { references.catalog.entry(for: $0)?.label }

        XCTAssertEqual(Set(offered.map(\.subtitle)).count, 2)
        XCTAssertEqual(Set(offered.map(\.spokenLabel)).count, 2)
        XCTAssertEqual(Set(chosen.compactMap { $0 }).count, 2)
    }

    func testAReferenceFollowsARenameWhenOpened() async throws {
        let wire = LookupWire()
        wire.rows = ["research": ["a": row("a", "research", title: "Before")]]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: "research", key: "a")
        await references.resolve([reference])?.value
        wire.rows = ["research": ["a": row("a", "research", title: "After")]]

        let opened = try await references.lookUp(reference)

        XCTAssertEqual(opened?.sessionId, "a")
        XCTAssertEqual(references.catalog.entry(for: reference)?.label, "After")
    }

    func testAListLoadedBeforeARenameOrDeletionNeverBringsTheOldSessionBack() async throws {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "a", title: "Route old")]
        wire.rows = ["research": ["a": row("a", "research", title: "Route new")]]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        await references.resolve([reference])?.value

        _ = try await references.lookUp(reference)
        await references.search("route")
        XCTAssertEqual(references.matches(for: "route").map(\.title), ["Route new"])
        XCTAssertEqual(references.catalog.entry(for: reference)?.label, "Route new")

        wire.rows = [:]
        _ = try await references.lookUp(reference)
        XCTAssertEqual(references.matches(for: "route"), [], "A shown suggestion goes once its Session is gone")
    }

    func testASearchAnsweredAfterADeletionDoesNotOfferTheSession() async {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "a", title: "Route plan"), HermesSessionRow(id: "b", title: "Route map")]
        wire.found = [.init(row: HermesSessionRow(id: "a", title: "Route plan"))]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        wire.onSearch = { _ = try? await references.lookUp(reference) }

        await references.search("route")

        XCTAssertEqual(references.matches(for: "route").map(\.key), ["b"])
        XCTAssertEqual(references.catalog.entry(for: reference)?.isAvailable, false)
    }

    func testOpeningAReferenceWithdrawsArchivedSuggestionsAndKeepsOtherKeys() async throws {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "tip", title: "Route plan", lineageRootID: "root"),
                        HermesSessionRow(id: "a", title: "Route map"),
                        HermesSessionRow(id: "end", title: "Route end", lineageRootID: "start"),
                        HermesSessionRow(id: "s", title: "Route search")]
        wire.found = [.init(row: HermesSessionRow(id: "s", title: "Route search", archived: true))]
        wire.rows = ["research": ["root": row("root", "research", title: "Route start", endReason: "compression"),
                                  "a": row("a", "research", title: "Route map", archived: true),
                                  "start": row("start", "research", endReason: "compression", archived: true),
                                  "middle": row("middle", "research", parent: "start", endReason: "compression", archived: true)]]
        let references = references(on: wire)
        let archived = HermesSessionReference(profile: nil, key: "a")
        await references.search("route")
        XCTAssertEqual(references.matches(for: "route").map(\.key), ["tip", "a", "end"], "A search that finds one archived withdraws it")

        _ = try await references.lookUp(HermesSessionReference(profile: nil, key: "root"))
        _ = try await references.lookUp(HermesSessionReference(profile: nil, key: "middle"))
        _ = try await references.lookUp(archived)

        XCTAssertEqual(references.matches(for: "route").map(\.key), ["tip"])
        XCTAssertEqual(references.catalog.entry(for: archived)?.isAvailable, true)
    }

    func testASearchFindingAnArchivedSessionDuringItsReadLeavesTheReferenceAvailable() async {
        let wire = LookupWire()
        wire.recents = []
        wire.found = [.init(row: HermesSessionRow(id: "a", title: "Route plan", archived: true))]
        wire.rows = ["research": ["a": row("a", "research", title: "Route plan", archived: true)]]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        wire.onRead = { await references.search("route") }

        await references.resolve([reference])?.value

        XCTAssertEqual(references.catalog.entry(for: reference)?.isAvailable, true)
        XCTAssertEqual(references.matches(for: "route"), [])
    }

    func testAReconnectNeverTitlesANewReferenceFromTheOldList() async {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "a", title: "Route old")]
        wire.rows = ["research": ["a": row("a", "research", title: "Route new")]]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        references.resolve([], connectionEpoch: 1)
        await references.search("")
        wire.recents = []

        await references.resolve([reference], connectionEpoch: 2)?.value

        XCTAssertEqual(references.catalog.entry(for: reference)?.label, "Route new")
    }

    func testAListAnsweredAfterALookupKeepsTheNewTitle() async {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "a", title: "Route old")]
        wire.rows = ["research": ["a": row("a", "research", title: "Route new")]]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        wire.onPage = { _ = try? await references.lookUp(reference) }

        await references.search("route")

        XCTAssertEqual(references.matches(for: "route").map(\.title), ["Route new"])
        XCTAssertEqual(references.catalog.entry(for: reference)?.label, "Route new")
    }

    func testAReadLostToAReconnectIsAskedAgainOnTheNewConnection() async {
        let wire = LookupWire()
        wire.rows = ["research": ["a": row("a", "research")]]
        wire.failures = ["research": BotFailure.stale]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        wire.onRead = {
            guard wire.reads.count == 1 else { return wire.failures = [:] }
            references.resolve([], connectionEpoch: 2)
        }

        await references.resolve([reference], connectionEpoch: 1)?.value

        XCTAssertEqual(references.catalog.entry(for: reference)?.isAvailable, true)
    }

    func testAReconnectNeverRestoresASessionDeletedAfterAnEarlierFailedRead() async throws {
        let wire = LookupWire()
        wire.failures = ["research": BotFailure.transport]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        await references.resolve([reference], connectionEpoch: 1)?.value
        wire.failures = [:]
        wire.rows = ["research": ["a": row("a", "research")]]
        await references.resolve([reference], connectionEpoch: 1)?.value
        wire.rows = [:]
        _ = try await references.lookUp(reference)

        await references.resolve([], connectionEpoch: 2)?.value

        XCTAssertEqual(references.catalog.entry(for: reference)?.isAvailable, false)
    }

    func testMessageHitsAreConfirmedWithinALimitThatNeverCostsATitleHit() async throws {
        let wire = LookupWire()
        wire.recents = []
        let hits = ["older", "h1", "h2", "h3", "h4", "late"].map {
            #"{"session_id": "\#($0)", "title": "Offline \#($0)", "role": "user", "snippet": "offline", "profile": "research"}"#
        }
        let body = #"{"session_id": "body", "title": "Colors", "role": "user", "snippet": "offline", "profile": "research"}"#
        let titled = #"{"session_id": "titled", "title": "Going offline", "role": null, "profile": "research"}"#
        wire.found = try JSONDecoder().decode(
            HermesSessionSearch.self, from: Data("{\"results\": [\(([body] + hits + [titled]).joined(separator: ","))]}".utf8)
        ).results
        wire.rows = ["research": ["older": row("older", "research"), "late": row("late", "research"),
                                  "h1": row("h1", "research", hidden: true), "h2": row("h2", "research", hidden: true),
                                  "h3": row("h3", "research", hidden: true), "h4": row("h4", "research", archived: true)]]
        let references = references(on: wire)

        await references.search("off")

        XCTAssertEqual(references.matches(for: "off").map(\.key), ["older", "titled"])
        XCTAssertEqual(wire.reads.count, 5)
    }

    func testAFailedReadLeavesAReferenceUndecidedAndIsTriedAgain() async {
        let wire = LookupWire()
        wire.rows = ["research": ["a": row("a", "research")]]
        wire.failures = ["research": BotFailure.transport]
        let references = references(on: wire)
        let reference = HermesSessionReference(profile: nil, key: "a")
        await references.resolve([reference])?.value
        XCTAssertNil(references.catalog.entry(for: reference))

        wire.failures = [:]
        await references.resolve([], connectionEpoch: 2)?.value
        XCTAssertEqual(references.catalog.entry(for: reference)?.isAvailable, true)
    }

    func testThePickerOffersMatchingTitlesButNotThisChatArchivedOrHiddenSessions() async {
        let wire = LookupWire()
        wire.recents = [HermesSessionRow(id: "tip", title: "Offline now", lineageRootID: "now"),
                        HermesSessionRow(id: "a", title: "Offline cache", cwd: "/work/trail-app"),
                        HermesSessionRow(id: "c", title: "Colors")]
        wire.found = [HermesSessionRow(id: "a", title: "Offline cache"),
                      HermesSessionRow(id: "b", title: "Going offline"),
                      HermesSessionRow(id: "d", title: "Mentions it in a message"),
                      HermesSessionRow(id: "e", title: "Offline archive", archived: true),
                      HermesSessionRow(id: "f", title: "Offline hidden", hidden: true)].map { .init(row: $0) }
        let references = references(on: wire)

        await references.search("")
        XCTAssertEqual(references.matches(for: "").map(\.key), ["a"])
        await references.search("off")
        XCTAssertEqual(references.matches(for: "off").map(\.key), ["a", "b"])
        XCTAssertEqual(references.matches(for: "off").first?.workspace, "trail-app")
        XCTAssertEqual(references.matches(for: "offl").count, 0, "Another query's matches never show")
    }

    func testThePickerSkipsIDsThatCannotBeOpenedOrSentSafely() async {
        let wire = LookupWire()
        let ids = ["report-@staged", "note-@diff.patch", "a`b", "my notes", "20261110_090000-ab"]
        wire.recents = ids.map { HermesSessionRow(id: $0, title: "Route") }
        let references = references(on: wire)

        await references.search("route")

        XCTAssertEqual(references.matches(for: "route").map(\.key), ["20261110_090000-ab"])
    }

    func testACompressedSubagentLinkOpensItsDelegator() async throws {
        let wire = LookupWire()
        wire.rows = ["research": [
            "c1": row("c1", "research", title: nil, parent: "c0", delegatedFrom: "p"),
            "c0": row("c0", "research", title: "Subtask", parent: "p", endReason: "compression", delegatedFrom: "p"),
            "p": row("p", "research", title: "Planning", parent: "start", endReason: "compression"),
            "start": row("start", "research", endReason: "user_exit"),
            "old-c1": row("old-c1", "research", title: nil, parent: "old-c0"),
            "old-c0": row("old-c0", "research", title: "Subtask", parent: "old-p", endReason: "compression"),
            "old-p": row("old-p", "research", title: "Planning"),
            "kid": row("kid", "research", title: "Subtask", parent: "p"),
            "root-kid": row("root-kid", "research", title: "Subtask", parent: "lone"),
            "lone": row("lone", "research", title: "Planning", endReason: "compression")
        ]]
        func resolve(_ key: String) async throws -> HermesSessionLookup.Outcome {
            try await HermesSessionLookup.resolve(
                HermesSessionDestination(server: server, profile: "research", key: key, opensParent: true), on: wire)
        }

        let delegator = try found(try await resolve("c1"))
        XCTAssertEqual(delegator.sessionId, "p")
        XCTAssertEqual(delegator.title, "Planning")
        let unmarkedSegment = try await resolve("old-c1")
        XCTAssertEqual(unmarkedSegment, .gone)
        let compressedDelegator = try await resolve("kid")
        XCTAssertEqual(compressedDelegator, .gone, "Never climbs past a delegator that compressed")
        let compressedRootDelegator = try await resolve("root-kid")
        XCTAssertEqual(compressedRootDelegator, .gone, "Never falls back to the child")
    }

    func testASubagentPastTheLineageLimitOpensItsDelegatorOnlyWhenMarked() async throws {
        func chain(marked: Bool) -> [String: BotJSON] {
            var rows = ["p": row("p", "research", title: "Planning"),
                        "c9": row("c9", "research", title: nil, parent: "c8", delegatedFrom: marked ? "p" : nil)]
            for segment in 0...8 {
                rows["c\(segment)"] = row("c\(segment)", "research", title: nil, parent: segment == 0 ? "p" : "c\(segment - 1)",
                                          endReason: "compression", delegatedFrom: marked ? "p" : nil)
            }
            return rows
        }
        func resolve(_ wire: LookupWire) async throws -> HermesSessionLookup.Outcome {
            try await HermesSessionLookup.resolve(
                HermesSessionDestination(server: server, profile: "research", key: "c9", opensParent: true), on: wire)
        }
        let marked = LookupWire()
        marked.rows = ["research": chain(marked: true)]
        let unmarked = LookupWire()
        unmarked.rows = ["research": chain(marked: false)]

        let delegator = try found(try await resolve(marked))
        XCTAssertEqual(delegator.sessionId, "p")
        XCTAssertEqual(marked.reads, ["research/c9", "research/p"], "The mark names the delegator; no segment is walked")
        let exhausted = try await resolve(unmarked)
        XCTAssertEqual(exhausted, .gone)
    }

    func testAProbeThatFailsOpensNothing() async throws {
        let wire = LookupWire()
        wire.profiles = [("default", true), ("research", false)]
        wire.rows = ["default": ["abc": row("abc", "default")]]
        wire.failures = ["research": BotFailure.rejected(503)]

        await XCTAssertThrowsErrorAsync(try await HermesSessionLookup.resolve(link("abc", profile: nil), on: wire), BotFailure.rejected(503))
    }

    func testAnEmptyProfileWithoutADefaultOpensNothing() async throws {
        let wire = LookupWire()
        wire.profiles = [("research", false)]
        wire.rows = ["research": ["abc": row("abc", "research")]]

        do {
            let outcome = try await HermesSessionLookup.resolve(link("abc", profile: ""), on: wire)
            XCTFail("Expected a failure, got \(outcome)")
        } catch {
            XCTAssertEqual(wire.reads, [])
        }
    }
}

@MainActor private final class LookupWire: BotTestWire {
    var profiles: [(name: String, isDefault: Bool)] = []
    var rows: [String: [String: BotJSON]] = [:]
    var failures: [String: Error] = [:]
    var recents: [HermesSessionRow]?
    var onRead: (() async -> Void)?
    var onSearch: (() async -> Void)?
    var onPage: (() async -> Void)?
    var found: [HermesSessionSearchResult] = []
    private(set) var reads: [String] = []

    override func sessionPage(profile: String, offset: Int, limit: Int, archived: Bool, scheduled: Bool) async throws -> HermesSessionPage {
        guard let recents else { throw BotFailure.transport }
        await onPage?()
        return HermesSessionPage(rows: recents)
    }

    override func searchSessions(query: String, profile: String, limit: Int, scheduled: Bool) async throws -> [HermesSessionSearchResult] {
        await onSearch?()
        return found
    }

    override func reply(_ method: String, _ params: [String: BotJSON]) async throws -> BotJSON {
        guard method == "profiles.list", params["include_sessions"] == .bool(false) else { throw BotFailure.unsupported }
        return .object(["profiles": .array(profiles.map { .object(["name": .string($0.name), "is_default": .bool($0.isDefault)]) })])
    }

    override func sessionRow(key: String, profile: String) async throws -> BotJSON? {
        reads.append("\(profile)/\(key)")
        await onRead?()
        if let failure = failures[profile] { throw failure }
        return rows[profile]?[key]
    }
}
