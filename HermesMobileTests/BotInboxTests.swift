import XCTest
import SwiftUI
@testable import HermesMobile

@MainActor final class BotInboxTests: XCTestCase {
    private let server = URL(string: "https://one.example")!
    private var defaults: UserDefaults!
    private var suite = ""
    private var rosterRoot: URL!

    override func setUp() {
        super.setUp()
        suite = "BotInboxTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        rosterRoot = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: rosterRoot)
        super.tearDown()
    }

    func testPickingAnotherBotDropsTheLinkedConversation() throws {
        let first = try XCTUnwrap(BotProfile(.object(["name": .string("first")])))
        let second = try XCTUnwrap(BotProfile(.object(["name": .string("second")])))
        let connection = BotConnection(id: UUID(), name: "Fixture", address: server,
                                       username: "fixture", password: "fixture-only")
        let destination = BotDestination(server: server, connectionID: connection.id,
                                         profile: first.id, conversation: "first-root")
        var selection = BotInboxSelection()
        selection.open(destination, connection: connection, profiles: [first, second])
        XCTAssertEqual(selection.chat(server: server, connection: connection)?.linkedRoot, "first-root")

        selection.profile = second

        let chat = try XCTUnwrap(selection.chat(server: server, connection: connection))
        XCTAssertEqual(chat.target, .canonicalChat(profile: second.id))
        XCTAssertNil(chat.linkedRoot, "An ordinary bot pick must not carry another bot's linked root")
    }

    func testBotAndRoomPicksReplaceTheSelection() throws {
        let bot = try XCTUnwrap(BotProfile(.object(["name": .string("fixture")])))
        let room = BotRoomKey(server: server, connectionID: UUID(), roomID: "room")
        var selection = BotInboxSelection(profile: bot, conversation: "linked-root")
        selection.room = room
        XCTAssertNil(selection.profile)
        XCTAssertNil(selection.conversation)
        XCTAssertEqual(selection.room, room)
        selection.profile = bot
        XCTAssertNil(selection.room)
        XCTAssertEqual(selection.profile, bot)
    }

    func testRosterChangeRefreshesARevisedBotPhotoWithoutReopeningTheInbox() async throws {
        func photo(_ revision: Int) -> BotJSON {
            var fields = row("bot", look: ["imageKind": .string("photo")], revision: revision).fields ?? [:]
            fields["has_avatar"] = .bool(true)
            return .object(fields)
        }
        let wire = BotInboxFixtureWire(roster: [photo(1)])
        wire.avatar = botAvatarDataURL(side: 4)
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }
        XCTAssertEqual(inbox.avatars["bot"]?.size.width, 4)

        wire.roster = [photo(2)]
        wire.avatar = nil
        let attempted = expectation(description: "Requested the revised avatar")
        wire.onCall = { if $0 == "profiles.get_asset" { attempted.fulfill() } }
        wire.emit("sessions.changed")
        await fulfillment(of: [attempted], timeout: 5)
        wire.onCall = nil
        XCTAssertNil(inbox.avatars["bot"])

        wire.avatar = botAvatarDataURL(side: 16)
        wire.emit("sessions.changed")
        await settle(inbox) { $0.avatars["bot"]?.size.width == 16 }
    }

    func testNewerPhotoInChatRefreshesTheOpenInboxWithoutASessionEvent() async throws {
        func photo(_ revision: Int) -> BotJSON {
            var fields = row("bot", look: ["imageKind": .string("photo")], revision: revision).fields ?? [:]
            fields["has_avatar"] = .bool(true)
            return .object(fields)
        }
        let wire = BotInboxFixtureWire(roster: [photo(1)])
        wire.avatar = botAvatarDataURL(side: 4)
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }
        let connection = try XCTUnwrap(inbox.connection)
        wire.roster = [photo(2)]
        wire.avatar = botAvatarDataURL(side: 16)
        PushAvatarPublisher.shared.chatLoaded(wire.roster.compactMap(BotProfile.init), server: server, connectionID: connection.id)
        await settle(inbox) { $0.avatars["bot"]?.size.width == 16 }
    }

    func testSessionsChangedBurstCoalescesIntoBoundedReloads() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", lastActive: 100, preview: "old")])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.link, .live)
        XCTAssertEqual(inbox.profiles.map(\.preview), ["old"])

        wire.holdsList = true
        let parked = expectation(description: "reload parked")
        wire.onCall = { if $0 == "profiles.list" { parked.fulfill() } }
        wire.emit("sessions.changed")
        await fulfillment(of: [parked], timeout: 5)
        for _ in 0..<4 { wire.emit("sessions.changed") }

        wire.roster = [row("triage", lastActive: 200, preview: "new")]
        wire.holdsList = false
        let trailing = expectation(description: "one trailing reload")
        wire.onCall = { if $0 == "profiles.list" { trailing.fulfill() } }
        wire.release()
        await fulfillment(of: [trailing], timeout: 5)
        await settle(inbox) { $0.profiles.first?.preview == "new" }

        XCTAssertEqual(wire.listCalls, 3, "open, the parked reload and exactly one trailing reload")
        XCTAssertTrue(inbox.isUnread(inbox.profiles[0]))
    }

    func testStaleReloadAndEventsFromAReplacedWireAreDropped() async throws {
        let first = BotInboxFixtureWire(roster: [row("triage", lastActive: 100, preview: "first")])
        let second = BotInboxFixtureWire(roster: [row("triage", lastActive: 300, preview: "second")])
        let inbox = try makeInbox(wires: [first, second])
        await inbox.open()

        first.holdsList = true
        let parked = expectation(description: "reload parked")
        first.onCall = { if $0 == "profiles.list" { parked.fulfill() } }
        first.emit("sessions.changed")
        await fulfillment(of: [parked], timeout: 5)

        await inbox.open()
        XCTAssertEqual(first.closed, 1)
        XCTAssertEqual(inbox.profiles.map(\.preview), ["second"])

        first.roster = [row("triage", lastActive: 200, preview: "stale")]
        first.release()
        await Task.yield()
        first.emit("sessions.changed")
        await Task.yield()
        XCTAssertEqual(inbox.profiles.map(\.preview), ["second"])
        XCTAssertEqual(first.listCalls, 2)
        XCTAssertEqual(second.listCalls, 1)
        XCTAssertEqual(inbox.link, .live)
    }

    func testChangedCanonicalTipUpdatesPreviewAndUnreadFollowsActivity() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", lastActive: 100, preview: "before", tip: "tip-1")])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertFalse(inbox.isUnread(inbox.profiles[0]), "the first load seeds the watermark")

        wire.roster = [row("triage", lastActive: 200, preview: "after", tip: "tip-2")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.first?.preview == "after" }
        XCTAssertTrue(inbox.isUnread(inbox.profiles[0]))

        inbox.markSeen(inbox.profiles[0])
        XCTAssertFalse(inbox.isUnread(inbox.profiles[0]))
        XCTAssertEqual(BotUnreadStore(defaults: defaults).load(connectionID: inbox.connection!.id), ["triage": 200])
    }

    func testMessageSearchFindsEachBotsChatOnTheHost() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage"), row("research")])
        wire.searchResults = [
            "triage": [match("plan", title: "Plan", snippet: ">>>nimbus<<< plan", role: "user"),
                       match("triage-root", title: "Bot Chat", snippet: "the >>>nimbus<<< cluster", role: "assistant")],
            "research": [match("room", title: "Group: room-1", snippet: ">>>nimbus<<<", role: "user")]
        ]
        let inbox = try makeInbox(wires: [wire])
        let offline = try await inbox.searchBotChats("nimbus")
        XCTAssertEqual(offline, [])
        XCTAssertTrue(wire.searches.isEmpty)

        await inbox.open()
        let hits = try await inbox.searchBotChats("nimbus")

        XCTAssertEqual(hits.map(\.profileID), ["triage"])
        XCTAssertEqual(hits.first?.match?.excerpt.text, "the nimbus cluster")
        XCTAssertEqual(hits.first?.match?.excerpt.isFromUser, false)
        XCTAssertEqual(wire.searches.map(\.query), ["nimbus", "nimbus"])
        XCTAssertEqual(wire.searches.map(\.profile), ["triage", "research"])
    }

    func testMessageSearchSkipsABotChatTheBotReplaced() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", root: "chat-2", tip: "chat-2")])
        wire.searchResults = ["triage": [match("chat-1", title: "Bot Chat", snippet: "the old >>>nimbus<<<", role: "user"),
                                         match("chat-2", title: "Bot Chat", snippet: "the >>>nimbus<<< cluster", role: "assistant")]]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        let hits = try await inbox.searchBotChats("nimbus")

        XCTAssertEqual(hits.map(\.profileID), ["triage"])
        XCTAssertEqual(hits.first?.match?.conversationID, "chat-2")
        XCTAssertEqual(hits.first?.match?.excerpt.text, "the nimbus cluster")
    }

    func testMessageSearchFindsABotChatBehindFiftyOtherMatches() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.searchResults = ["triage": (0..<50).map { match("s\($0)", title: "Plan \($0)", snippet: ">>>nimbus<<<", role: "user") }
            + [match("triage-root", title: "Bot Chat", snippet: "the >>>nimbus<<< cluster", role: "assistant")]]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        let hits = try await inbox.searchBotChats("nimbus")

        XCTAssertEqual(hits.map(\.profileID), ["triage"])
        XCTAssertEqual(wire.searches.map(\.limit), [100])
    }

    func testABotChatIDMatchHasNoAuthor() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.searchResults = ["triage": [HermesSessionSearchResult(row: HermesSessionRow(id: "triage-root", title: "Bot Chat", hidden: true))]]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        let hits = try await inbox.searchBotChats("bot")

        XCTAssertEqual(hits.map(\.profileID), ["triage"])
        XCTAssertNil(hits.first?.match)
        XCTAssertNil(hits.first?.isFromUser)
    }

    func testReturningFromChatMarksTheNextRosterSeenOnce() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", lastActive: 100)])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        inbox.noteReturn(from: inbox.profiles[0])

        wire.roster = [row("triage", lastActive: 200)]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.first?.lastActive == Date(timeIntervalSince1970: 200) }
        XCTAssertFalse(inbox.isUnread(inbox.profiles[0]), "activity during the visit was on screen")

        wire.roster = [row("triage", lastActive: 300)]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.first?.lastActive == Date(timeIntervalSince1970: 300) }
        XCTAssertTrue(inbox.isUnread(inbox.profiles[0]))
    }

    func testUnreadSurvivesRelaunchAndStaysWithItsConnection() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", lastActive: 100)])
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://mac.example")!,
                                       username: "u", password: "p", hermesVersion: nil)
        try store.save(connection, server: server)
        let inbox = try makeInbox(wires: [wire], store: store)
        await inbox.open()
        wire.roster = [row("triage", lastActive: 200)]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.first?.lastActive == Date(timeIntervalSince1970: 200) }
        XCTAssertTrue(inbox.isUnread(inbox.profiles[0]))
        inbox.close()

        let relaunched = try makeInbox(wires: [BotInboxFixtureWire(roster: [row("triage", lastActive: 200)])], store: store)
        await relaunched.open()
        XCTAssertTrue(relaunched.isUnread(relaunched.profiles[0]), "the watermark outlives the process")

        let otherServer = URL(string: "https://two.example")!
        let otherStore = BotConnectionStore(keychain: InMemoryKeychainStore())
        try otherStore.save(BotConnection(id: UUID(), name: "Other", address: URL(string: "https://other.example")!,
                                          username: "u", password: "p", hermesVersion: nil), server: otherServer)
        let other = try makeInbox(wires: [BotInboxFixtureWire(roster: [row("triage", lastActive: 200)])],
                                  store: otherStore, server: otherServer)
        await other.open()
        XCTAssertFalse(other.isUnread(other.profiles[0]))
        XCTAssertEqual(BotUnreadStore(defaults: defaults).load(connectionID: connection.id), ["triage": 100])
    }

    func testEachRosterReadLeavesTheProfilesNamesForShortcuts() async throws {
        let wire = BotInboxFixtureWire(roster: [row("default"), row("triage", look: ["title": .string("Inbox Triage")], model: "gpt-6")])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        XCTAssertEqual(HermesProfileNameCache(defaults: defaults).names(for: server),
                       [.init(profile: "default", title: "Hermes"), .init(profile: "triage", title: "Inbox Triage", model: "gpt-6")])
    }

    func testMissingMetadataReadsPlainAndPinWritesUnderRevisionZero() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", look: nil, revision: nil)])
        var configured: [String: BotJSON]?
        wire.configure = { params in
            configured = params
            wire.roster = [self.row("triage", look: ["pinned": .bool(true)], revision: 1)]
            return .object(["ok": .bool(true), "applied": .object(["ui_meta": .bool(true), "ui_meta_revisions": .object(["hermes-bots": .number(1)])])])
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        let plain = inbox.profiles[0]
        XCTAssertFalse(plain.pinned); XCTAssertFalse(plain.hidden); XCTAssertEqual(plain.look, [:]); XCTAssertNil(plain.lookRevision)
        XCTAssertEqual(inbox.rows(matching: "").others.map(\.id), ["triage"])

        await inbox.setPinned(true, plain)
        XCTAssertEqual(configured?["name"], .string("triage"))
        XCTAssertEqual(configured?["ui_meta"], .object(["hermes-bots": .object(["pinned": .bool(true)])]))
        XCTAssertEqual(configured?["ui_meta_expected_revisions"], .object(["hermes-bots": .number(0)]))
        XCTAssertEqual(inbox.rows(matching: "").pinned.map(\.id), ["triage"], "the row moves only after the host applied and the roster was re-read")
        XCTAssertNil(inbox.notice)
        XCTAssertEqual(wire.listCalls, 2)
    }

    func testHideRoundTripsDesktopFieldsAndConflictShowsNoSuccess() async throws {
        let look: [String: BotJSON] = ["title": .string("Triage"), "sectionId": .string("sec-1"), "sectionName": .string("Ops"),
                                       "groups": .array([.string("ops")]),
                                       "color": .string("teal"), "pinned": .bool(true)]
        let wire = BotInboxFixtureWire(roster: [row("triage", look: look, revision: 4)])
        var configured: [String: BotJSON]?
        wire.configure = { params in
            configured = params
            wire.roster = [self.row("triage", look: look.merging(["title": .string("Renamed")]) { $1 }, revision: 5)]
            return .object(["ok": .bool(false), "applied": .object([
                "ui_meta": .bool(false),
                "ui_meta_conflicts": .object(["hermes-bots": .object(["expected": .number(4), "actual": .number(5)])]),
                "ui_meta_revisions": .object(["hermes-bots": .number(5)])])])
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        let before = inbox.profiles[0]
        XCTAssertTrue(before.pinned)

        await inbox.setHidden(true, before)
        var expected = look; expected["hidden"] = .bool(true)
        XCTAssertEqual(configured?["ui_meta"], .object(["hermes-bots": .object(expected)]), "unrelated Desktop fields ride along untouched")
        XCTAssertEqual(configured?["ui_meta_expected_revisions"], .object(["hermes-bots": .number(4)]))
        XCTAssertEqual(inbox.notice, "This bot changed in Hermes Desktop. The list was refreshed; try again.")
        XCTAssertEqual(inbox.profiles[0].name, "Renamed", "the conflict re-read the roster")
        XCTAssertFalse(inbox.profiles[0].hidden)
        XCTAssertEqual(inbox.profiles[0].lookRevision, 5)
        XCTAssertTrue(inbox.mayEdit(inbox.profiles[0]))
    }

    func testNewSectionWritesADesktopIDAndTheTrimmedNameUnderTheRowRevision() async throws {
        let look: [String: BotJSON] = ["title": .string("Triage"), "color": .string("teal"), "groups": .array([.string("ops")])]
        let wire = BotInboxFixtureWire(roster: [row("triage", look: look, revision: 3)])
        var written: [String: BotJSON]?
        wire.configure = { params in
            XCTAssertEqual(params["ui_meta_expected_revisions"], .object(["hermes-bots": .number(3)]))
            written = params["ui_meta"]?["hermes-bots"].fields
            wire.roster = [self.row("triage", look: written, revision: 4)]
            return .object(["ok": .bool(true), "applied": .object(["ui_meta": .bool(true)])])
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.sections.map(\.name), [nil])

        await inbox.moveToNewSection(inbox.profiles[0], name: "  Clients \n")
        let id = try XCTUnwrap(written?["sectionId"]?.text)
        XCTAssertNotNil(id.wholeMatch(of: #/sec-[0-9a-z]+-[0-9a-z]{5}/#), id)
        XCTAssertEqual(written, look.merging(["sectionId": .string(id), "sectionName": .string("Clients")]) { $1 },
                       "other Desktop fields come back unchanged")
        XCTAssertEqual(inbox.sections.map(\.name), ["Clients"], "the row moves once the host applied and the roster was re-read")
        XCTAssertNil(inbox.notice)
        XCTAssertTrue(BotInbox.newSectionID(now: Date(timeIntervalSince1970: 1_700_000_000.123)).hasPrefix("sec-loyw3v5n-"),
                      "the time part is epoch milliseconds in base 36, as Desktop's Date.now().toString(36)")
    }

    func testFilingOffersEverySectionAndJoinsAnExistingOneByIDOrTypedName() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("writer", revision: 2),
            row("chief", look: section("sec-leads", "Leads", ["pinned": .bool(true)])),
            row("legacy", look: section("sec-archive", "Archive", ["hidden": .bool(true)])),
            row("acme", look: section("sec-clients", "Clients"))
        ])
        var written: [[String: BotJSON]] = []
        wire.configure = { params in
            written.append(params["ui_meta"]?["hermes-bots"].fields ?? [:])
            XCTAssertEqual(params["ui_meta_expected_revisions"], .object(["hermes-bots": .number(2)]))
            return .object(["ok": .bool(true), "applied": .object(["ui_meta": .bool(true)])])
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.sectionNames.map(\.name), ["Archive", "Clients", "Leads"],
                       "a pinned-only or unrevealed hidden-only section is still a destination")
        let writer = inbox.profiles[0]

        await inbox.moveToSection(writer, try XCTUnwrap(inbox.sectionNames.first { $0.id == "sec-leads" }))
        await inbox.moveToNewSection(writer, name: " Archive ")
        await inbox.moveToNewSection(writer, name: "archive")
        XCTAssertEqual(written.count, 3)
        XCTAssertEqual(written[0], section("sec-leads", "Leads"))
        XCTAssertEqual(written[1], section("sec-archive", "Archive"), "an exactly matching name joins that section")
        XCTAssertEqual(written[2]["sectionName"], .string("archive"))
        XCTAssertNotEqual(written[2]["sectionId"], .string("sec-archive"), "only an exact match joins")

        let acme = inbox.profiles[3]
        await inbox.moveToSection(acme, try XCTUnwrap(inbox.sectionNames.first { $0.id == "sec-clients" }))
        await inbox.moveToNewSection(acme, name: "   ")
        await inbox.moveToNewSection(acme, name: "Clients")
        XCTAssertEqual(written.count, 3, "its own section and a blank name make no call")
        XCTAssertEqual(wire.calls.filter { $0.0 == "profiles.configure" }.count, 3)
    }

    func testRemoveFromSectionWritesExplicitNullsAndAConflictClaimsNoSuccess() async throws {
        let wire = BotInboxFixtureWire(roster: [row("acme", look: section("sec-clients", "Clients", ["color": .string("teal")]), revision: 6)])
        var configured: [String: BotJSON]?
        wire.configure = { params in
            configured = params
            wire.roster = [self.row("acme", look: self.section("sec-clients", "Clients", ["color": .string("red")]), revision: 7)]
            return .object(["ok": .bool(false), "applied": .object([
                "ui_meta": .bool(false),
                "ui_meta_conflicts": .object(["hermes-bots": .object(["expected": .number(6), "actual": .number(7)])])])])
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        await inbox.removeFromSection(inbox.profiles[0])
        XCTAssertEqual(configured?["ui_meta"], .object(["hermes-bots": .object([
            "color": .string("teal"), "sectionId": .null, "sectionName": .null])]))
        let encoded = String(decoding: try JSONEncoder().encode(try XCTUnwrap(configured?["ui_meta"])), as: UTF8.self)
        XCTAssertTrue(encoded.contains("\"sectionId\":null") && encoded.contains("\"sectionName\":null"), encoded)
        XCTAssertEqual(configured?["ui_meta_expected_revisions"], .object(["hermes-bots": .number(6)]))
        XCTAssertEqual(inbox.notice, "This bot changed in Hermes Desktop. The list was refreshed; try again.")
        XCTAssertEqual(inbox.sections.map(\.name), ["Clients"], "a conflict leaves the bot filed")
        XCTAssertEqual(inbox.profiles[0].lookRevision, 7)
    }

    func testHiddenBotsStayOutUntilRevealedOrSearched() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("alpha", look: ["pinned": .bool(true)], revision: 1),
            row("beta"),
            row("gamma", look: ["hidden": .bool(true)], revision: 2),
            row("gamma", preview: "duplicate row")
        ])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.profiles.map(\.id), ["alpha", "beta", "gamma"], "a repeated Profile name keeps its first row")
        XCTAssertEqual(inbox.hiddenCount, 1)

        var rows = inbox.rows(matching: "")
        XCTAssertEqual(rows.pinned.map(\.id), ["alpha"])
        XCTAssertEqual(rows.others.map(\.id), ["beta"])
        XCTAssertEqual(rows.hidden, [])

        inbox.showsHidden = true
        rows = inbox.rows(matching: "")
        XCTAssertEqual(rows.hidden.map(\.id), ["gamma"])

        inbox.showsHidden = false
        rows = inbox.rows(matching: "gam")
        XCTAssertEqual(rows.pinned, []); XCTAssertEqual(rows.others, [])
        XCTAssertEqual(rows.hidden.map(\.id), ["gamma"], "a search names hidden bots too")
    }

    func testChatsMixRoomsAndBotsByActivityWhileRespectingPinAndHiddenState() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("pinned", lastActive: 600, look: ["pinned": .bool(true)]),
            row("hidden", lastActive: 500, look: ["hidden": .bool(true)]),
            row("older", lastActive: 100),
            row("shared", lastActive: 300),
            row("undated", lastActive: nil)
        ])
        wire.rooms = [
            .object(["room_id": .string("shared"), "updated_at": .number(400)]),
            .object(["room_id": .string("middle"), "updated_at": .number(200)]),
            .object(["room_id": .string("undated")])
        ]
        let inbox = try makeInbox(wires: [wire, wire])
        await inbox.open()
        XCTAssertEqual(chatIDs(inbox), [
            "room:shared", "bot:shared", "room:middle", "bot:older", "bot:undated", "room:undated"
        ])
        XCTAssertEqual(inbox.rows(matching: "").pinned.map(\.id), ["pinned"])
        XCTAssertEqual(inbox.sections.map(\.name), [nil], "no named section leaves one headerless block, the flat list")
        inbox.showsHidden = true
        XCTAssertEqual(chatIDs(inbox).first, "bot:hidden")
        inbox.showsHidden = false
        XCTAssertFalse(chatIDs(inbox).contains("bot:hidden"))

        wire.rooms = nil
        await inbox.open()
        XCTAssertEqual(chatIDs(inbox), ["bot:shared", "bot:older", "bot:undated"])
    }

    func testNamedSectionsSortAToZWithActivityInsideAndUnfiledChatsLast() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("deploy", lastActive: 100, look: section("sec-ops", "Ops")),
            row("globex", lastActive: 200, look: section("sec-clients", "  Clients ")),
            row("acme", lastActive: 300, look: section("sec-clients", "Clients")),
            row("chief", lastActive: 900, look: section("sec-clients", "Clients", ["pinned": .bool(true)])),
            row("writer", lastActive: 400),
            row("orphan", lastActive: 500, look: ["sectionId": .string("sec-ops")]),
            row("blank", lastActive: 50, look: section("sec-ops", "   ")),
            row("deleted", lastActive: 60, look: ["sectionId": .null, "sectionName": .null])
        ])
        wire.rooms = [.object(["room_id": .string("standup"), "updated_at": .number(450)])]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()

        XCTAssertEqual(inbox.sectionNames, [.init(id: "sec-clients", name: "Clients"), .init(id: "sec-ops", name: "Ops")])
        XCTAssertEqual(inbox.sections.map(\.name), ["Clients", "Ops", nil])
        XCTAssertEqual(inbox.sections.map { $0.chats.map(\.id) }, [
            ["bot:acme", "bot:globex"],
            ["bot:deploy"],
            ["bot:orphan", "room:standup", "bot:writer", "bot:deleted", "bot:blank"]
        ])
        XCTAssertEqual(inbox.pinned.map(\.id), ["bot:chief"], "a pinned bot sits only in the tiles")
    }

    func testSectionTakesItsMembersMajorityNameAndTheFirstMemberBreaksATie() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("a", look: section("sec-1", "Old")),
            row("b", look: section("sec-1", "New")),
            row("c", look: section("sec-1", "New")),
            row("d", look: section("sec-2", "First")),
            row("e", look: section("sec-2", "Second"))
        ])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.sectionNames.map(\.name), ["First", "New"])
    }

    func testRevealedHiddenBotsStayDimmedInTheirOwnSection() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("acme", lastActive: 100, look: section("sec-clients", "Clients")),
            row("old", lastActive: 200, look: section("sec-clients", "Clients", ["hidden": .bool(true)])),
            row("legacy", lastActive: 300, look: section("sec-archive", "Archive", ["hidden": .bool(true)])),
            row("writer", lastActive: 50)
        ])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.sections.map(\.name), ["Clients", nil], "a section of only hidden bots draws nothing")
        inbox.showsHidden = true
        XCTAssertEqual(inbox.sections.map(\.name), ["Archive", "Clients", nil])
        XCTAssertEqual(inbox.sections.map { $0.chats.map(\.id) }, [["bot:legacy"], ["bot:old", "bot:acme"], ["bot:writer"]])
    }

    func testReorderOffersOnlySectionsTheListCanHead() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("acme", look: section("sec-clients", "Clients")),
            row("chief", look: section("sec-leads", "Leads", ["pinned": .bool(true)])),
            row("legacy", look: section("sec-archive", "Archive", ["hidden": .bool(true)])),
            row("vault", look: section("sec-vault", "Vault", ["pinned": .bool(true), "hidden": .bool(true)]))
        ])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(inbox.sectionNames.map(\.name), ["Archive", "Clients", "Leads", "Vault"])
        XCTAssertEqual(inbox.reorderableSectionNames.map(\.name), ["Archive", "Clients", "Vault"],
                       "a pinned-only section lives in the tiles; hidden ones can be revealed")
    }

    func testDraggingKeepsThePlacedSlotOfASectionTheSheetLeavesOut() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("a", look: section("sec-a", "Alpha")),
            row("b", look: section("sec-b", "Bravo")),
            row("c", look: section("sec-c", "Charlie", ["pinned": .bool(true)])),
            row("d", look: section("sec-d", "Delta")),
            row("e", look: section("sec-e", "Echo", ["pinned": .bool(true)]))
        ])
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        inbox.setSectionOrder(["sec-c", "sec-b"])
        XCTAssertEqual(inbox.reorderableSectionNames.map(\.id), ["sec-b", "sec-a", "sec-d"])

        inbox.placeReorderableSections(["sec-d", "sec-b", "sec-a"])
        XCTAssertEqual(inbox.sectionOrder, ["sec-c", "sec-d", "sec-b", "sec-a"],
                       "the pinned-only Charlie keeps its placed slot; the never-placed Echo stays A–Z")
        XCTAssertEqual(inbox.sectionNames.map(\.name), ["Charlie", "Delta", "Bravo", "Alpha", "Echo"])
    }

    func testPlacedSectionsKeepTheirOrderPerConnectionAndResetReturnsToAToZ() async throws {
        let roster = [
            row("a", look: section("sec-a", "Alpha")),
            row("b", look: section("sec-b", "Bravo")),
            row("c", look: section("sec-c", "Charlie"))
        ]
        let store = try connectedStore()
        let inbox = try makeInbox(wires: [BotInboxFixtureWire(roster: roster)], store: store)
        await inbox.open()
        inbox.setSectionOrder(["sec-c", "gone", "sec-a"])
        XCTAssertEqual(inbox.sectionNames.map(\.name), ["Charlie", "Alpha", "Bravo"],
                       "placed first, a missing id ignored, the unplaced rest A–Z")

        let grown = roster + [row("z", look: section("sec-0", "Aardvark"))]
        let again = try makeInbox(wires: [BotInboxFixtureWire(roster: grown)], store: store)
        await again.open()
        XCTAssertEqual(again.sectionNames.map(\.name), ["Charlie", "Alpha", "Aardvark", "Bravo"])

        let other = try makeInbox(wires: [BotInboxFixtureWire(roster: roster)])
        await other.open()
        XCTAssertEqual(other.sectionNames.map(\.name), ["Alpha", "Bravo", "Charlie"])
        let connectionID = try XCTUnwrap(inbox.connection?.id)
        XCTAssertEqual(BotSectionOrderStore(defaults: defaults).load(server: URL(string: "https://two.example")!,
                                                                    connectionID: connectionID), [])

        again.resetSectionOrder()
        XCTAssertEqual(again.sectionNames.map(\.name), ["Aardvark", "Alpha", "Bravo", "Charlie"])
        XCTAssertEqual(BotSectionOrderStore(defaults: defaults).load(server: server, connectionID: connectionID), [])
    }

    func testManualOrderHoldsThroughActivityAndPersistsPerServer() async throws {
        let pinned: [String: BotJSON] = ["pinned": .bool(true)]
        let wire = BotInboxFixtureWire(roster: [
            row("p1", lastActive: 100, look: pinned), row("p2", lastActive: 200, look: pinned),
            row("a", lastActive: 300, look: section("sec-1", "Clients")),
            row("b", lastActive: 200, look: section("sec-1", "Clients")),
            row("old", lastActive: 900, look: section("sec-1", "Clients", ["hidden": .bool(true)])),
            row("x", lastActive: 300), row("y", lastActive: 100)
        ])
        wire.active = []
        let store = try connectedStore()
        let inbox = try makeInbox(wires: [wire], store: store)
        await inbox.open()
        defer { inbox.close() }

        inbox.setChatSort(.manual)
        XCTAssertEqual(inbox.pinned.map(\.id), ["bot:p2", "bot:p1"], "Manual starts from the order on screen")
        XCTAssertEqual(chatIDs(inbox), ["bot:a", "bot:b", "bot:x", "bot:y"])

        inbox.placeChats(["bot:p1", "bot:p2"], in: BotInbox.pinnedGroup)
        inbox.placeChats(["bot:b", "bot:a"], in: "section:sec-1")
        inbox.placeChats(["bot:y", "bot:x"], in: "unfiled")
        inbox.showsHidden = true
        XCTAssertEqual(inbox.sections.first?.chats.map(\.id), ["bot:old", "bot:b", "bot:a"],
                       "a hidden bot keeps the slot the sheet left out")
        inbox.showsHidden = false

        wire.roster = [
            row("p1", lastActive: 100, look: pinned), row("p2", lastActive: 999, look: pinned),
            row("a", lastActive: 300, look: section("sec-1", "Clients")),
            row("b", lastActive: 200, look: section("sec-1", "Clients")),
            row("c", lastActive: 1000, look: section("sec-1", "Clients")),
            row("old", lastActive: 900, look: section("sec-1", "Clients", ["hidden": .bool(true)])),
            row("x", lastActive: 300), row("y", lastActive: 100), row("w", lastActive: 1000)
        ]
        wire.active = [live("a-root", "waiting")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.count == 9 && $0.liveStatuses["a"] == .waiting }
        XCTAssertEqual(inbox.pinned.map(\.id), ["bot:p1", "bot:p2"])
        XCTAssertEqual(chatIDs(inbox), ["bot:b", "bot:a", "bot:c", "bot:y", "bot:x", "bot:w"],
                       "neither a status nor a new message moves a row; new bots join the end of their group")

        wire.roster.append(row("aa", lastActive: 1100, look: section("sec-1", "Clients")))
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.count == 10 }
        XCTAssertEqual(chatIDs(inbox), ["bot:b", "bot:a", "bot:c", "bot:aa", "bot:y", "bot:x", "bot:w"],
                       "a later arrival goes after an earlier one whatever its name")

        inbox.setChatSort(.activity)
        XCTAssertEqual(inbox.pinned.map(\.id), ["bot:p2", "bot:p1"])
        XCTAssertEqual(chatIDs(inbox), ["bot:a", "bot:aa", "bot:c", "bot:b", "bot:w", "bot:x", "bot:y"])

        inbox.setChatSort(.manual)
        wire.roster.removeAll { $0["name"].text == "y" }
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.count == 9 }
        wire.roster.append(row("y", lastActive: 100))
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.count == 10 }
        XCTAssertEqual(chatIDs(inbox).suffix(3), ["bot:x", "bot:w", "bot:y"], "a bot deleted elsewhere and recreated starts at the end")
        let reopened = try makeInbox(wires: [BotInboxFixtureWire(roster: wire.roster)], store: store)
        await reopened.open()
        defer { reopened.close() }
        XCTAssertEqual(reopened.pinned.map(\.id), ["bot:p1", "bot:p2"])
        XCTAssertEqual(chatIDs(reopened), ["bot:b", "bot:a", "bot:c", "bot:aa", "bot:x", "bot:w", "bot:y"])

        let otherServer = try makeInbox(wires: [BotInboxFixtureWire(roster: wire.roster)],
                                        server: URL(string: "https://two.example")!)
        await otherServer.open()
        defer { otherServer.close() }
        XCTAssertEqual(otherServer.chatOrder.sort, .activity)
    }

    func testEqualChatTimesUseStableDistinctIdentities() async throws {
        let wire = BotInboxFixtureWire(roster: [row("z"), row("a")])
        wire.rooms = [
            .object(["room_id": .string("z"), "updated_at": .number(100)]),
            .object(["room_id": .string("a"), "updated_at": .number(100)])
        ]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        XCTAssertEqual(chatIDs(inbox), ["bot:a", "bot:z", "room:a", "room:z"])
    }

    func testRoomPinAndHideLiveOnThisPhoneAndStayWithTheirConnection() async throws {
        let wire = BotInboxFixtureWire(roster: [row("bot", lastActive: 100)])
        wire.rooms = [
            .object(["room_id": .string("standup"), "updated_at": .number(300)]),
            .object(["room_id": .string("triage"), "updated_at": .number(200)]),
            .object(["room_id": .string("old"), "updated_at": .number(50)])
        ]
        let store = try connectedStore()
        let inbox = try makeInbox(wires: [wire, wire], store: store)
        await inbox.open()
        let standup = try XCTUnwrap(inbox.rooms.first { $0.id == "standup" })
        let triage = try XCTUnwrap(inbox.rooms.first { $0.id == "triage" })

        inbox.setRoomPinned(true, standup)
        inbox.setRoomHidden(true, triage)
        XCTAssertEqual(inbox.pinned.map(\.id), ["room:standup"], "a pinned room joins the tiles")
        XCTAssertEqual(chatIDs(inbox), ["bot:bot", "room:old"], "pinned and hidden rooms leave the timeline")
        XCTAssertEqual(inbox.hiddenCount, 1)
        inbox.showsHidden = true
        XCTAssertEqual(chatIDs(inbox), ["room:triage", "bot:bot", "room:old"])
        inbox.setRoomHidden(true, standup)
        XCTAssertTrue(inbox.pinned.isEmpty)
        XCTAssertEqual(chatIDs(inbox), ["room:standup", "room:triage", "bot:bot", "room:old"])
        inbox.setRoomHidden(false, standup)
        inbox.showsHidden = false

        wire.rooms = [.object(["room_id": .string("standup"), "updated_at": .number(300)])]
        let again = try makeInbox(wires: [wire], store: store)
        await again.open()
        XCTAssertEqual(again.pinned.map(\.id), ["room:standup"])
        XCTAssertEqual(again.hiddenCount, 0)
        XCTAssertEqual(again.roomFlags, .init(pinned: ["standup"], hidden: []))

        let other = try makeInbox(wires: [wire], store: connectedStore())
        await other.open()
        XCTAssertTrue(other.pinned.isEmpty)
        XCTAssertEqual(chatIDs(other), ["room:standup", "bot:bot"])
    }

    func testRenameAndDisbandGoToTheHostAndOnlyApplyOnItsWord() async throws {
        let wire = BotInboxFixtureWire(roster: [row("bot")])
        wire.rooms = [.object(["room_id": .string("standup"), "name": .string("Standup"), "updated_at": .number(300)])]
        wire.roomMethods += ["groups.rename", "groups.disband"]
        var refused = false
        wire.roomCommand = { method, params in
            if refused { throw BotRoomFailure(code: 4090, reason: nil) }
            switch method {
            case "groups.rename":
                return .object(["room": .object(["room_id": .string("standup"), "name": params["name"] ?? .null,
                                                 "updated_at": .number(400)])])
            default:
                return .object(["tombstone": .object(["room_id": .string("standup"), "disbanded_at": .number(500)])])
            }
        }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        let room = try XCTUnwrap(inbox.rooms.first)
        XCTAssertTrue(inbox.mayRenameRoom(room))
        inbox.setRoomPinned(true, room)

        await inbox.renameRoom(room, to: "Daily")
        XCTAssertEqual(inbox.rooms.first?.name, "Daily")
        XCTAssertNil(inbox.notice)

        refused = true
        await inbox.disbandRoom(try XCTUnwrap(inbox.rooms.first))
        XCTAssertEqual(inbox.rooms.count, 1, "a refused disband keeps the room")
        XCTAssertNotNil(inbox.notice)

        refused = false
        await inbox.disbandRoom(try XCTUnwrap(inbox.rooms.first))
        XCTAssertTrue(inbox.rooms.isEmpty)
        XCTAssertTrue(inbox.pinned.isEmpty, "the disbanded room's local marks go with it")
        XCTAssertEqual(wire.calls.map(\.0).filter { $0.hasPrefix("groups.rename") || $0.hasPrefix("groups.disband") },
                       ["groups.rename", "groups.disband", "groups.disband"])
    }

    func testRoomsUnderAnotherGatewayAreReadOnlyFromTheInbox() async throws {
        let wire = BotInboxFixtureWire(roster: [row("bot")])
        wire.rooms = [.object(["room_id": .string("standup"), "authority_gateway_id": .string("other")])]
        wire.roomMethods += ["groups.rename", "groups.disband"]
        wire.roomAuthority = "mine"
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        let room = try XCTUnwrap(inbox.rooms.first)
        XCTAssertFalse(inbox.mayRenameRoom(room))
        XCTAssertFalse(inbox.mayDisbandRoom(room))
    }

    func testSocketLossKeepsTheRosterAndReconnectsQuietly() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.configure = { _ in XCTFail("no write on a dead socket"); return .null }
        let second = BotInboxFixtureWire(roster: [row("triage", preview: "back")])
        second.holdsConnect = true
        let inbox = try makeInbox(wires: [wire, second])
        await inbox.open()
        wire.onDisconnect?(BotFailure.transport)
        XCTAssertEqual(inbox.link, .disconnected)
        XCTAssertNil(inbox.errorMessage, "a lost socket is not the user's problem")
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage"])
        XCTAssertFalse(inbox.mayEdit(inbox.profiles[0]))
        await inbox.setPinned(true, inbox.profiles[0])
        wire.emit("sessions.changed")
        await Task.yield()
        XCTAssertEqual(wire.listCalls, 1)

        await settle(inbox) { $0.link == .connecting }
        XCTAssertEqual(inbox.profiles.map(\.preview), ["hi"])
        second.release()
        await settle(inbox) { $0.link == .live }
        XCTAssertEqual(inbox.profiles.map(\.preview), ["back"])
        XCTAssertNil(inbox.errorMessage)
    }

    func testALostInboxReconnectsAtOnceWhenTheNetworkReturns() async throws {
        let first = BotInboxFixtureWire(roster: [row("triage")])
        let second = BotInboxFixtureWire(roster: [row("triage", preview: "back")])
        let spare = BotInboxFixtureWire(roster: [row("triage")])
        var online = true
        let inbox = try makeInbox(wires: [first, second, spare], reconnectDelays: [.seconds(3600)], isNetworkAvailable: { online })
        await inbox.open()

        first.onDisconnect?(BotFailure.transport)
        online = false
        inbox.networkPathDidChange()
        online = true
        inbox.networkPathDidChange()
        await settle(inbox) { $0.link == .live }
        XCTAssertEqual(inbox.profiles.map(\.preview), ["back"])
        inbox.networkPathDidChange()
        await Task.yield(); await Task.yield()
        XCTAssertEqual(spare.listCalls, 0, "one reconnect")
        inbox.close()
    }

    func testTheNetworksReturnReopensNeitherAClosedNorARefusedInbox() async throws {
        let first = BotInboxFixtureWire(roster: [row("triage")])
        let second = BotInboxFixtureWire(roster: [row("triage")])
        let spare = BotInboxFixtureWire(roster: [row("triage")])
        var online = true
        let inbox = try makeInbox(wires: [first, second, spare], isNetworkAvailable: { online })
        await inbox.open()
        online = false
        first.onDisconnect?(BotFailure.transport)
        inbox.close()
        online = true
        inbox.networkPathDidChange()
        await Task.yield(); await Task.yield()
        XCTAssertEqual(second.listCalls, 0, "a closed inbox stays closed")

        await inbox.open()
        second.onDisconnect?(BotFailure.upgradeRefused(403))
        inbox.networkPathDidChange()
        await Task.yield(); await Task.yield()
        XCTAssertNotNil(inbox.errorMessage)
        XCTAssertEqual(spare.listCalls, 0, "a refusal waits for the user")
    }

    func testOnlyTheBackgroundClosesTheInboxAndTheReturnReopensItOnce() async throws {
        let first = BotInboxFixtureWire(roster: [row("triage")])
        let second = BotInboxFixtureWire(roster: [row("triage", preview: "back")])
        let spare = BotInboxFixtureWire(roster: [row("triage")])
        let inbox = try makeInbox(wires: [first, second, spare, spare, spare])
        let scene = ScenePhaseDriver(.active)
        let window = try host(BotsInboxView(server: server, inbox: inbox), phase: scene)
        defer { inbox.close(); window.isHidden = true; window.rootViewController = nil }
        await settle(inbox) { $0.link == .live }
        for phase in [ScenePhase.inactive, .active, .inactive, .active] {
            scene.phase = phase
            await settle(window)
        }
        XCTAssertEqual(inbox.link, .live, "Control Center keeps the inbox open")
        XCTAssertEqual(first.closed, 0)
        XCTAssertEqual(second.listCalls, 0, "and nothing reconnects")

        scene.phase = .background
        await settle(window)
        XCTAssertEqual(first.closed, 1, "The background closes the inbox")
        XCTAssertEqual(inbox.link, .idle)
        scene.phase = .inactive
        await settle(window)
        scene.phase = .active
        await settle(inbox) { $0.link == .live }
        XCTAssertEqual(inbox.profiles.map(\.preview), ["back"])
        XCTAssertEqual(second.listCalls, 1)
        XCTAssertEqual(spare.listCalls, 0, "The return reopens once")
    }

    func testTransientServerErrorRetriesQuietlyBehindTheSkeleton() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.connectError = BotFailure.rejected(-32603)
        let second = BotInboxFixtureWire(roster: [row("triage")])
        let inbox = try makeInbox(wires: [wire, second])
        XCTAssertTrue(inbox.isLoadingRoster, "a saved connection shows the skeleton before the first open")
        await inbox.open()
        XCTAssertEqual(inbox.link, .disconnected)
        XCTAssertNil(inbox.errorMessage, "a server-side hiccup is not the user's problem")
        XCTAssertTrue(inbox.isLoadingRoster)
        await settle(inbox) { $0.link == .live }
        XCTAssertFalse(inbox.isLoadingRoster)
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage"])
    }

    func testSignInFailuresTheUserMustFixShowTheirMessageInsteadOfRetrying() async throws {
        let failures: [BotFailure] = [.blocked, .browserSignIn, .upgradeRefused(403), .outdated("0.21.2"),
                                      .rejected(404), .notDashboard, .differentHost, .gatewayListener]
        for failure in failures {
            let wire = BotInboxFixtureWire(roster: [row("triage")])
            wire.connectError = failure
            var spare = 0
            let inbox = BotInbox(server: server, store: try connectedStore(), unread: BotUnreadStore(defaults: defaults),
                                 avatarStore: BotAvatarStore(), reloadSpacing: .zero, reconnectDelays: [.zero]) { _ in
                spare += 1; return wire
            }
            await inbox.open()
            XCTAssertEqual(inbox.link, .disconnected, "\(failure)")
            XCTAssertNotNil(inbox.errorMessage, "\(failure)")
            XCTAssertEqual(inbox.needsAddress, failure == .gatewayListener, "\(failure)")
            XCTAssertFalse(inbox.isLoadingRoster, "\(failure)")
            await Task.yield(); await Task.yield()
            XCTAssertEqual(spare, 1, "no automatic retry after \(failure)")
            inbox.close()
        }
    }

    func testAnUnreachableHostReplacesTheSkeletonWithAdviceAfterThreeTriesAndKeepsRetrying() async throws {
        let failing = (0..<3).map { _ in
            let wire = BotInboxFixtureWire(roster: [row("triage")])
            wire.connectError = URLError(.cannotConnectToHost)
            return wire
        }
        let back = BotInboxFixtureWire(roster: [row("triage")])
        back.holdsConnect = true
        let inbox = try makeInbox(wires: failing + [back])
        var adviceBeside: [String: String?] = [:]
        back.onCall = { [weak inbox] method in adviceBeside[method] = inbox?.routeAdvice }
        await inbox.open()
        XCTAssertNil(inbox.routeAdvice, "a single route failure stays quiet")
        XCTAssertTrue(inbox.isLoadingRoster)

        await settle(inbox) { $0.routeAdvice != nil }
        XCTAssertEqual(inbox.routeAdvice, "mac.example refused the connection. Check the port and that the Hermes dashboard is running.")
        XCTAssertNil(inbox.errorMessage, "the advice is not a refusal; nothing stops retrying")
        XCTAssertFalse(inbox.isLoadingRoster)

        await settle(inbox) { $0.link == .connecting }
        XCTAssertNotNil(inbox.routeAdvice)
        back.release()
        await settle(inbox) { $0.link == .live }
        XCTAssertNil(inbox.routeAdvice)
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage"])
        XCTAssertEqual(adviceBeside["groups.capabilities"], .some(nil),
                       "a reached host drops the advice before the roster shows, not once rooms load")
    }

    func testANewAddressOnTheSameConnectionStartsTheRouteAdviceOver() async throws {
        let store = try connectedStore()
        let failing = (0..<3).map { _ in
            let wire = BotInboxFixtureWire(roster: [row("triage")])
            wire.connectError = URLError(.cannotConnectToHost)
            return wire
        }
        let stale = BotInboxFixtureWire(roster: [row("triage")])
        stale.holdsConnect = true
        let newHostOnce = BotInboxFixtureWire(roster: [row("triage")])
        newHostOnce.connectError = URLError(.cannotConnectToHost)
        let newHost = BotInboxFixtureWire(roster: [row("triage")])
        newHost.holdsConnect = true
        let inbox = try makeInbox(wires: failing + [stale, newHostOnce, newHost], store: store)
        await inbox.open()
        await settle(inbox) { $0.routeAdvice != nil && $0.link == .connecting }

        let old = try XCTUnwrap(store.load(server: server))
        try store.save(BotConnection(id: old.id, name: old.name, address: URL(string: "https://tunnel.example")!,
                                     username: old.username, password: old.password, hermesVersion: nil), server: server)
        await inbox.open()
        XCTAssertNil(inbox.routeAdvice, "advice about the old host is gone, and one failure on the new one stays quiet")

        await settle(inbox) { $0.link == .connecting }
        XCTAssertNil(inbox.routeAdvice)
        newHost.release(); stale.release()
        await settle(inbox) { $0.link == .live }
        XCTAssertEqual(inbox.connection?.address.host(), "tunnel.example")
    }

    func testARejectedPasswordIsNotSentAgainUntilTheSavedSignInChanges() async throws {
        let store = try connectedStore()
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.connectError = BotFailure.rejected(401)
        var spare = 0
        let inbox = BotInbox(server: server, store: store, unread: BotUnreadStore(defaults: defaults),
                             avatarStore: BotAvatarStore(), reloadSpacing: .zero, reconnectDelays: [.zero]) { _ in
            spare += 1; return wire
        }
        await inbox.open()
        await inbox.open()
        XCTAssertEqual(spare, 1, "the unchanged, rejected record is not sent again")
        XCTAssertEqual(inbox.link, .disconnected)
        XCTAssertEqual(inbox.errorMessage, "Hermes didn't accept the username or password.")
        XCTAssertTrue(inbox.needsSignIn)

        let old = try XCTUnwrap(store.load(server: server))
        try store.save(BotConnection(id: old.id, name: old.name, address: old.address, username: old.username,
                                     password: "new", hermesVersion: nil), server: server)
        wire.connectError = nil
        await inbox.open()
        XCTAssertEqual(spare, 2, "a new password signs in")
        XCTAssertEqual(inbox.link, .live)
        XCTAssertNil(inbox.errorMessage)
        XCTAssertFalse(inbox.needsSignIn)
    }

    func testASavedSignInRetriesTheUnchangedRecord() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.connectError = BotFailure.rejected(401)
        var spare = 0
        let inbox = BotInbox(server: server, store: try connectedStore(), unread: BotUnreadStore(defaults: defaults),
                             avatarStore: BotAvatarStore(), reloadSpacing: .zero, reconnectDelays: [.zero]) { _ in
            spare += 1; return wire
        }
        await inbox.open()
        wire.connectError = nil
        inbox.signInSaved()
        await inbox.open()
        XCTAssertEqual(spare, 2)
        XCTAssertEqual(inbox.link, .live)
        XCTAssertFalse(inbox.needsSignIn)
    }

    func testAChatsRejectedPasswordIsNotSentAgainAsTheInboxReturns() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")]); wire.serverInstallID = "install-1"
        var spare = 0
        let inbox = BotInbox(server: server, store: try connectedStore(), unread: BotUnreadStore(defaults: defaults),
                             avatarStore: BotAvatarStore(), reloadSpacing: .zero, reconnectDelays: [.zero]) { _ in
            spare += 1; return wire
        }
        await inbox.open()
        let saved = try XCTUnwrap(inbox.connection)
        XCTAssertEqual(saved.installID, "install-1")
        inbox.close()

        var other = saved; other.password = "older"
        inbox.noteRejectedSignIn(other)
        XCTAssertFalse(inbox.needsSignIn, "a chat built from another sign-in says nothing about this one")

        var chat = saved; chat.installID = nil
        inbox.noteRejectedSignIn(chat)
        await inbox.open()
        XCTAssertEqual(spare, 1, "the refused password is not sent again")
        XCTAssertEqual(inbox.link, .disconnected)
        XCTAssertEqual(inbox.errorMessage, "Hermes didn't accept the username or password.")
        XCTAssertTrue(inbox.needsSignIn)
    }

    func testOtherRefusalsKeepReconnect() async throws {
        for failure in [BotFailure.notDashboard, .rejected(403), .blocked] {
            let wire = BotInboxFixtureWire(roster: [row("triage")])
            wire.connectError = failure
            var spare = 0
            let inbox = BotInbox(server: server, store: try connectedStore(), unread: BotUnreadStore(defaults: defaults),
                                 avatarStore: BotAvatarStore(), reloadSpacing: .zero, reconnectDelays: [.zero]) { _ in
                spare += 1; return wire
            }
            await inbox.open()
            XCTAssertNotNil(inbox.errorMessage, "\(failure)")
            XCTAssertFalse(inbox.needsSignIn, "\(failure)")
            await inbox.open()
            XCTAssertEqual(spare, 2, "Reconnect still tries again after \(failure)")
        }
    }

    func testTheFirstReportedInstallIDIsRecordedOnceWithoutRevertingANewerSave() async throws {
        let store = try connectedStore()
        let first = String(repeating: "a", count: 32)
        let connecting = BotInboxFixtureWire(roster: [row("triage")])
        connecting.serverInstallID = first; connecting.holdsConnect = true
        let omitting = BotInboxFixtureWire(roster: [row("triage")])
        let differing = BotInboxFixtureWire(roster: [row("triage")])
        differing.serverInstallID = String(repeating: "b", count: 32)
        let inbox = try makeInbox(wires: [connecting, omitting, differing], store: store)
        let opening = Task { await inbox.open() }
        await settle(inbox) { $0.link == .connecting }
        var edited = try XCTUnwrap(store.load(server: server)); edited.password = "newer"
        try store.save(edited, server: server)
        connecting.release()
        await opening.value
        var stored = try XCTUnwrap(store.load(server: server))
        XCTAssertEqual(stored.password, "newer", "The backfill re-reads the record instead of writing its snapshot")
        XCTAssertEqual(stored.installID, first)
        XCTAssertEqual(inbox.connection?.installID, first, "Chats and rooms opened from this inbox are pinned too")

        await inbox.open()
        stored = try XCTUnwrap(store.load(server: server))
        XCTAssertEqual(stored.installID, first, "A reply that omits the id never clears it")
        await inbox.open()
        stored = try XCTUnwrap(store.load(server: server))
        XCTAssertEqual(stored.installID, first, "The backfill writes only a record that has none")
    }

    func testLiveStatusFollowsTheRootOrTipAndTheMostUrgentMatchWins() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("a"), row("b"), row("c"), row("d"), row("e"),
            row("twin1", root: "shared-root"), row("twin2", root: "shared-root")
        ])
        wire.active = [
            live("a-tip", "working"), live("a-root", "waiting"),
            live("b-root", "starting"),
            live("c-tip", "streaming"),
            live("d-root", "idle"), live("d-tip", "resuming"), live("d-tip", "compacting"),
            .object(["status": .string("working")]),
            live("shared-root", "waiting"), live("twin1-tip", "working")
        ]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }

        XCTAssertEqual(inbox.liveStatuses, ["a": .waiting, "b": .working, "c": .working, "twin1": .working])
        XCTAssertEqual(wire.calls.filter { $0.0 == "session.active_list" }.map(\.1), [[:]], "read-only, no parameters")
        XCTAssertEqual(inbox.link, .live)
    }

    func testATipRotatedAfterTheRosterReadMatchesNoBotUntilTheNextReload() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", tip: "tip-1")])
        wire.active = [live("tip-1", "working")]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working])

        wire.active = [live("tip-2", "working")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.liveStatuses.isEmpty }

        wire.roster = [row("triage", tip: "tip-2")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.liveStatuses == ["triage": .working] }
    }

    func testAHostWithoutActiveListKeepsTodaysInboxForTheLifeOfTheSocket() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage", preview: "one")])
        let inbox = try makeInbox(wires: [wire, wire])
        await inbox.open()
        XCTAssertEqual(inbox.link, .live)
        XCTAssertNil(inbox.errorMessage); XCTAssertNil(inbox.notice)
        XCTAssertEqual(inbox.liveStatuses, [:])
        XCTAssertEqual(wire.activeCalls, 1)

        wire.roster = [row("triage", preview: "two")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.profiles.first?.preview == "two" }
        XCTAssertEqual(wire.activeCalls, 1, "method-not-found holds for this socket")

        await inbox.open()
        XCTAssertEqual(wire.activeCalls, 2, "a new socket asks again")
        inbox.close()
    }

    func testAStaleStatusReplyIsDroppedAfterANewerReload() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        wire.configure = { _ in .object(["applied": .object(["ui_meta": .bool(true)])]) }
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }

        wire.holdsActive = true
        let parked = expectation(description: "event reload's status read parked")
        wire.onCall = { if $0 == "session.active_list" { parked.fulfill() } }
        wire.emit("sessions.changed")
        await fulfillment(of: [parked], timeout: 5)

        wire.onCall = nil
        wire.holdsActive = false
        wire.active = []
        await inbox.setPinned(true, inbox.profiles[0])
        await settle(inbox) { $0.liveStatuses.isEmpty }

        wire.active = [live("triage-tip", "working")]
        let next = expectation(description: "the queued reload's status read")
        var seenAtNextRead: [String: BotLiveStatus]?
        wire.onCall = { method in
            guard method == "session.active_list", seenAtNextRead == nil else { return }
            seenAtNextRead = inbox.liveStatuses; wire.active = []; next.fulfill()
        }
        wire.emit("sessions.changed")
        wire.release()
        await fulfillment(of: [next], timeout: 5)
        XCTAssertEqual(seenAtNextRead, [:])
    }

    func testALostSocketKeepsTheLastKnownStatusesUntilTheHostAnswersAgain() async throws {
        let store = try connectedStore()
        let first = BotInboxFixtureWire(roster: [row("triage")])
        first.active = [live("triage-tip", "waiting")]
        let second = BotInboxFixtureWire(roster: [row("triage")])
        second.active = [live("triage-tip", "working")]
        second.holdsActive = true
        let third = BotInboxFixtureWire(roster: [row("triage")])
        third.active = [live("triage-tip", "waiting")]
        third.holdsConnect = true
        let inbox = try makeInbox(wires: [first, second, third], store: store, reconnectDelays: [.seconds(3600)])
        await inbox.open()

        first.onDisconnect?(BotFailure.transport)
        XCTAssertTrue(inbox.isReconnecting)
        XCTAssertEqual(inbox.liveStatuses, ["triage": .waiting], "the last known statuses stay")
        XCTAssertTrue(inbox.liveStatusesAreStale)

        inbox.reconnectNow()
        await settle(inbox) { $0.link == .live }
        XCTAssertFalse(inbox.isReconnecting, "the roster settles the reconnect")
        XCTAssertTrue(inbox.liveStatusesAreStale, "a roster vouches for no turn")
        second.release()
        await settle(inbox) { !$0.liveStatusesAreStale }
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working])

        try store.save(BotConnection(id: UUID(), name: "Other", address: URL(string: "https://other.example")!,
                                     username: "u", password: "p", hermesVersion: nil), server: server)
        let reopened = Task { await inbox.open() }
        await settle(inbox) { $0.link == .connecting }
        XCTAssertEqual(inbox.liveStatuses, [:], "another connection's statuses never show")
        third.release()
        await reopened.value
        await settle(inbox) { !$0.liveStatuses.isEmpty }
        third.onDisconnect?(BotFailure.upgradeRefused(403))
        XCTAssertEqual(inbox.liveStatuses, [:], "a refusal leaves nothing to reconnect to")
        inbox.close()
    }

    func testAnOfflinePathMarksTheStatusesStaleBeforeTheSocketDrops() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        var online = true
        let inbox = try makeInbox(wires: [wire], isNetworkAvailable: { online })
        await inbox.open()
        defer { inbox.close() }
        await settle(inbox) { !$0.liveStatuses.isEmpty }

        online = false
        inbox.networkPathDidChange()
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working])
        XCTAssertTrue(inbox.liveStatusesAreStale)
        XCTAssertEqual(HomeConnectionStatus(inbox.homeConnection, isOnline: false), .offline)
    }

    func testEachGroupSortsWaitingThenWorkingThenUnreadThenNewest() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("p-idle", lastActive: 900, look: ["pinned": .bool(true)]),
            row("p-work", lastActive: 100, look: ["pinned": .bool(true)]),
            row("p-wait", lastActive: 50, look: ["pinned": .bool(true)]),
            row("o-idle", lastActive: 800, look: section("sec-ops", "Ops")),
            row("o-wait", lastActive: 10, look: section("sec-ops", "Ops")),
            row("u-new", lastActive: 700),
            row("u-unread", lastActive: 100),
            row("u-work", lastActive: 20)
        ])
        wire.rooms = [.object(["room_id": .string("standup"), "updated_at": .number(600)])]
        wire.active = []
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }

        wire.roster[6] = row("u-unread", lastActive: 650)
        wire.active = [live("p-work-tip", "working"), live("p-wait-tip", "waiting"),
                       live("o-wait-tip", "waiting"), live("u-work-tip", "working")]
        wire.emit("sessions.changed")
        await settle(inbox) { $0.liveStatuses.count == 4 && $0.profiles[6].lastActive == Date(timeIntervalSince1970: 650) }

        XCTAssertEqual(inbox.pinned.map(\.id), ["bot:p-wait", "bot:p-work", "bot:p-idle"])
        XCTAssertEqual(inbox.sections.map { $0.chats.map(\.id) }, [
            ["bot:o-wait", "bot:o-idle"],
            ["bot:u-work", "bot:u-unread", "bot:u-new", "room:standup"]
        ])
    }

    func testTheSuggestedChatIsAWaitingBotBeforeANewerIdleOneAndNeverAHiddenChat() async throws {
        let wire = BotInboxFixtureWire(roster: [
            row("idle", lastActive: 900),
            row("waiting", lastActive: 50),
            row("hidden", lastActive: 999, look: ["hidden": .bool(true)])
        ])
        wire.active = [live("waiting-tip", "waiting"), live("hidden-tip", "waiting")]
        let inbox = try makeInbox(wires: [wire])
        await inbox.open()
        defer { inbox.close() }

        XCTAssertEqual(inbox.suggestedChat?.id, "bot:waiting")
    }

    func testBusyBotsAreReReadUntilIdleWithoutARosterRead() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        let inbox = try makeInbox(wires: [wire], statusPollInterval: .zero)
        await inbox.open()
        defer { inbox.close() }
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working])

        wire.active = []
        await settle(inbox) { $0.liveStatuses.isEmpty }
        let reads = wire.activeCalls
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(wire.activeCalls, reads, "an idle inbox stops re-reading")
        XCTAssertEqual(wire.listCalls, 1, "status re-reads never re-read the roster")
    }

    func testAFailedReReadWhileABotIsBusyTriesAgainUntilOneAnswers() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        let inbox = try makeInbox(wires: [wire], statusPollInterval: .zero)
        await inbox.open()
        defer { inbox.close() }

        var staleAtRead: [Bool] = []
        let retried = expectation(description: "the read after both failures went out")
        wire.onCall = { method in
            guard method == "session.active_list" else { return }
            XCTAssertEqual(inbox.liveStatuses, ["triage": .working], "a failed read keeps the last known statuses")
            staleAtRead.append(inbox.liveStatusesAreStale)
            if staleAtRead.count == 3 { retried.fulfill() }
        }
        wire.failsActive = 2
        await fulfillment(of: [retried], timeout: 5)
        wire.onCall = nil
        XCTAssertEqual(Array(staleAtRead.prefix(3)), [false, true, true], "marked stale, and read again")
        await settle(inbox) { !$0.liveStatusesAreStale }
        XCTAssertEqual(inbox.link, .live, "a failed status read never drops the socket")
        XCTAssertEqual(wire.listCalls, 1, "the retry is a status read, not a roster read")

        wire.active = nil
        await settle(inbox) { $0.liveStatuses.isEmpty }
    }

    func testStatusReReadsStopWhenTheInboxCloses() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        let inbox = try makeInbox(wires: [wire], statusPollInterval: .zero)
        await inbox.open()

        wire.holdsActive = true
        let parked = expectation(description: "re-read parked")
        wire.onCall = { if $0 == "session.active_list" { parked.fulfill() } }
        await fulfillment(of: [parked], timeout: 5)
        let reads = wire.activeCalls

        inbox.close()
        wire.onCall = nil
        wire.active = []
        wire.holdsActive = false
        wire.release()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(wire.activeCalls, reads, "no read after close")
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working], "a closed inbox's late reply is dropped")
    }

    func testTheInboxGoesLiveWithRoomsWhileTheStatusReadIsStillOut() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.rooms = [.object(["room_id": .string("standup"), "updated_at": .number(600)])]
        wire.active = [live("triage-tip", "working")]
        wire.holdsActive = true
        let inbox = try makeInbox(wires: [wire])
        let opened = Task { await inbox.open() }
        defer { inbox.close() }

        await settle(inbox) { $0.link == .live }
        XCTAssertEqual(inbox.rooms.map(\.id), ["standup"])
        XCTAssertEqual(inbox.liveStatuses, [:])

        wire.release()
        await opened.value
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working], "open ends once the statuses are in")
    }

    func testAReplacedStatusReReadNeverSendsItsRead() async throws {
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "working")]
        let inbox = try makeInbox(wires: [wire], statusPollInterval: .zero)
        await inbox.open()
        defer { inbox.close() }

        for _ in 0..<200 {
            wire.emit("sessions.changed")
            await Task.yield()
        }
        XCTAssertEqual(wire.cancelledCalls, 0)
        XCTAssertEqual(inbox.liveStatuses, ["triage": .working])
    }

    func testAFailedConnectionReadClearsTheStatusesAClosedInboxKept() async throws {
        let keychain = InMemoryKeychainStore()
        let store = BotConnectionStore(keychain: keychain)
        try store.save(BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://mac.example")!,
                                     username: "u", password: "p", hermesVersion: nil), server: server)
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.active = [live("triage-tip", "waiting")]
        let inbox = try makeInbox(wires: [wire], store: store)
        await inbox.open()
        inbox.close()
        XCTAssertEqual(inbox.liveStatuses, ["triage": .waiting], "leaving the screen keeps them")

        try keychain.save("{", forKey: .botConnection, scope: server.absoluteString)
        await inbox.open()
        XCTAssertEqual(inbox.link, .disconnected)
        XCTAssertNotNil(inbox.errorMessage)
        XCTAssertEqual(inbox.liveStatuses, [:], "no socket can vouch for them")
    }

    func testTheLastRosterPaintsWhileConnectingAndEachLiveReadReplacesIt() async throws {
        let store = try connectedStore()
        let cache = makeRosterCache()
        let first = BotInboxFixtureWire(roster: [row("triage", preview: "cached"), row("gone")])
        first.active = [live("triage-tip", "working")]
        let earlier = try makeInbox(wires: [first], store: store, rosterCache: cache)
        await earlier.open()
        XCTAssertEqual(earlier.liveStatuses, ["triage": .working])
        earlier.close()

        let wire = BotInboxFixtureWire(roster: [row("triage", preview: "live"), row("added")])
        wire.active = []
        wire.holdsConnect = true
        let inbox = try makeInbox(wires: [wire], store: store, rosterCache: cache)
        let opening = Task { await inbox.open() }
        await settle(inbox) { !$0.profiles.isEmpty }
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage", "gone"])
        XCTAssertEqual(inbox.profiles.first?.preview, "cached")
        XCTAssertEqual(inbox.link, .connecting)
        XCTAssertFalse(inbox.isLoadingRoster)
        XCTAssertEqual(inbox.liveStatuses, [:], "a cached row never claims Working")
        XCTAssertFalse(inbox.profiles.contains(where: inbox.mayEdit))

        wire.release()
        await opening.value
        XCTAssertEqual(inbox.link, .live)
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage", "added"])
        XCTAssertEqual(inbox.profiles.first?.preview, "live")

        wire.roster = []
        let read = expectation(description: "status read after the empty roster")
        wire.onCall = { if $0 == "session.active_list" { read.fulfill() } }
        wire.emit("sessions.changed")
        await fulfillment(of: [read], timeout: 5)
        XCTAssertEqual(inbox.profiles, [])
        let scope = BotRosterCache.Scope(server: server, connectionID: try XCTUnwrap(inbox.connection).id)
        let left = await cache.load(scope)
        XCTAssertNil(left)
    }

    func testACachedRosterNeverCrossesConnectionsOrOutlivesItsRemoval() async throws {
        let store = try connectedStore()
        let a = try XCTUnwrap(store.load(server: server))
        let b = BotConnection(id: UUID(), name: "Other", address: URL(string: "https://other.example")!,
                              username: "u", password: "p", hermesVersion: nil)
        let cache = makeRosterCache { try store.save(b, server: self.server) }
        let other = URL(string: "https://two.example")!
        let otherScope = BotRosterCache.Scope(server: other, connectionID: a.id)
        await cache.save([row("from-a")], scope: .init(server: server, connectionID: a.id), readAt: .now)
        await cache.save([row("elsewhere")], scope: otherScope, readAt: .now)
        let aWire = BotInboxFixtureWire(roster: [row("from-a")])
        let bWire = BotInboxFixtureWire(roster: [row("from-b")])
        bWire.holdsConnect = true
        let inbox = try makeInbox(wires: [], store: store, rosterCache: cache) { $0.id == a.id ? aWire : bWire }

        await inbox.open()
        XCTAssertEqual(inbox.profiles, [], "the outdated load paints nothing")
        XCTAssertEqual(aWire.closed + aWire.calls.count, 0, "and never connects A")

        let reopening = Task { await inbox.open() }
        await settle(inbox) { $0.link == .connecting }
        XCTAssertTrue(inbox.isLoadingRoster, "B has no cached roster, and A's never paints under it")
        bWire.release()
        await reopening.value
        XCTAssertEqual(inbox.profiles.map(\.id), ["from-b"])

        let readBefore = ContinuousClock.now
        await cache.remove(server: server)
        let bScope = BotRosterCache.Scope(server: server, connectionID: b.id)
        await cache.save([row("late")], scope: bScope, readAt: readBefore)
        let late = await cache.load(bScope)
        XCTAssertNil(late)
        let kept = await cache.load(otherScope)
        XCTAssertEqual(kept?.count, 1, "another server's roster stays")
    }

    func testARefreshTokenRotationDuringTheCachedLoadKeepsOpening() async throws {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        var signedIn = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://mac.example")!,
                                     username: "u1", password: "", hermesVersion: nil)
        signedIn.oauth = HermesOAuth(provider: "nous", userID: "u1", refreshToken: "refresh-1")
        try store.save(signedIn, server: server)
        let cache = makeRosterCache {
            try store.saveRotatedRefreshToken("refresh-2", replacing: "refresh-1", connection: signedIn.id, server: self.server)
        }
        await cache.save([row("triage")], scope: .init(server: server, connectionID: signedIn.id), readAt: .now)
        let wire = BotInboxFixtureWire(roster: [row("triage")])
        wire.holdsConnect = true
        var openedWith: String?
        let inbox = try makeInbox(wires: [], store: store, rosterCache: cache) {
            openedWith = $0.oauth?.refreshToken
            return wire
        }

        let opening = Task { await inbox.open() }
        await settle(inbox) { $0.link == .connecting }
        XCTAssertEqual(inbox.profiles.map(\.id), ["triage"])
        XCTAssertEqual(openedWith, "refresh-2")
        wire.release()
        await opening.value
        XCTAssertEqual(inbox.link, .live)
    }

    private func makeInbox(wires: [BotInboxFixtureWire], store: BotConnectionStore? = nil, server: URL? = nil,
                           rosterCache: BotRosterCache? = nil, statusPollInterval: Duration = .seconds(3600),
                           reconnectDelays: [Duration] = [.zero],
                           wireFor: ((BotConnection) -> BotInboxFixtureWire)? = nil,
                           isNetworkAvailable: @escaping @MainActor () -> Bool = { true }) throws -> BotInbox {
        let server = server ?? self.server
        let store = try store ?? connectedStore(server: server)
        var queue = wires
        return BotInbox(server: server, store: store, unread: BotUnreadStore(defaults: defaults),
                        roomStore: BotRoomOrganizeStore(defaults: defaults),
                        sectionOrderStore: BotSectionOrderStore(defaults: defaults),
                        chatOrderStore: BotChatOrderStore(defaults: defaults),
                        avatarStore: BotAvatarStore(), rosterCache: rosterCache ?? makeRosterCache(),
                        profileNames: HermesProfileNameCache(defaults: defaults),
                        reloadSpacing: .zero, reconnectDelays: reconnectDelays,
                        statusPollInterval: statusPollInterval, makeWire: { wireFor?($0) ?? queue.removeFirst() },
                        isNetworkAvailable: isNetworkAvailable)
    }

    private func makeRosterCache() -> BotRosterCache {
        BotRosterCache(directory: rosterRoot.appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    private func makeRosterCache(duringFirstLoad: @escaping @MainActor () throws -> Void) -> BotRosterCache {
        let change = FirstLoadChange(duringFirstLoad)
        return BotRosterCache(directory: rosterRoot.appendingPathComponent(UUID().uuidString, isDirectory: true),
                              willLoad: { await change.run() })
    }

    private func connectedStore(server: URL? = nil) throws -> BotConnectionStore {
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        try store.save(BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://mac.example")!,
                                     username: "u", password: "p", hermesVersion: nil), server: server ?? self.server)
        return store
    }

    private func match(_ id: String, title: String, snippet: String, role: String) -> HermesSessionSearchResult {
        HermesSessionSearchResult(row: HermesSessionRow(id: id, title: title, hidden: title == "Bot Chat" ? true : nil),
                                  snippet: snippet, role: role)
    }

    private func row(_ name: String, lastActive: Double? = 100, preview: String = "hi", root: String? = nil, tip: String? = nil,
                     look: [String: BotJSON]? = nil, revision: Int? = nil, model: String? = nil) -> BotJSON {
        var fields: [String: BotJSON] = [
            "name": .string(name), "display_name": .string(""), "description": .string(""), "has_avatar": .bool(false),
            "canonical_session": .object([
                "id": .string(root ?? name + "-root"), "resolved_id": .string(tip ?? name + "-tip"), "preview": .string(preview),
                "last_active": lastActive.map(BotJSON.number) ?? .null
            ])
        ]
        if let look { fields["ui_meta"] = .object(["hermes-bots": .object(look)]) }
        if let revision { fields["ui_meta_revisions"] = .object(["hermes-bots": .number(Double(revision))]) }
        if let model { fields["model"] = .string(model) }
        return .object(fields)
    }

    private func live(_ key: String, _ status: String) -> BotJSON {
        .object(["id": .string("runtime-" + key), "session_key": .string(key), "status": .string(status),
                 "last_active": .number(100), "started_at": .number(90), "message_count": .number(2),
                 "model": .string("m"), "preview": .string(""), "title": .string("Bot Chat"), "current": .bool(false)])
    }

    private func chatIDs(_ inbox: BotInbox) -> [String] { inbox.sections.flatMap(\.chats).map(\.id) }

    private func section(_ id: String, _ name: String, _ extra: [String: BotJSON] = [:]) -> [String: BotJSON] {
        extra.merging(["sectionId": .string(id), "sectionName": .string(name)]) { $1 }
    }

    private func settle(_ inbox: BotInbox, until condition: @escaping @MainActor (BotInbox) -> Bool) async {
        let done = expectation(description: "inbox settled")
        Task { @MainActor in
            while !condition(inbox) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    withObservationTracking { _ = condition(inbox) } onChange: { continuation.resume() }
                }
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
    }
}

@MainActor private final class FirstLoadChange {
    private var change: (() throws -> Void)?
    init(_ change: @escaping () throws -> Void) { self.change = change }

    func run() {
        defer { change = nil }
        XCTAssertNoThrow(try change?())
    }
}

@MainActor final class BotInboxFixtureWire: BotTransport {
    var replayEpoch: String? = "epoch"
    var serverInstallID: String?
    var onEvent: ((BotJSON) -> Void)?
    var onDisconnect: ((Error) -> Void)?
    var roster: [BotJSON]
    var avatar: String?
    var rooms: [BotJSON]?
    var roomMethods = ["groups.list", "groups.state", "groups.log"]
    var roomAuthority: String?
    var roomCommand: ((String, [String: BotJSON]) throws -> BotJSON)?
    var configure: (([String: BotJSON]) -> BotJSON)?
    var delete: ((String) throws -> Void)?
    var deleted: [String] = []
    var calls: [(String, [String: BotJSON])] = []
    private(set) var cancelledCalls = 0
    var onCall: ((String) -> Void)?
    var holdsList = false
    var active: [BotJSON]?
    var holdsActive = false
    var failsActive = 0
    var holdsConnect = false
    var connectError: Error?
    private(set) var closed = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    var searchResults: [String: [HermesSessionSearchResult]] = [:]
    private(set) var searches: [(query: String, profile: String, limit: Int)] = []

    init(roster: [BotJSON]) { self.roster = roster }

    var listCalls: Int { calls.filter { $0.0 == "profiles.list" }.count }
    var activeCalls: Int { calls.filter { $0.0 == "session.active_list" }.count }

    func connect() async throws {
        if holdsConnect { await withCheckedContinuation { held.append($0) } }
        if let connectError { throw connectError }
    }
    func close() { closed += 1 }

    func deleteProfile(_ name: String) async throws {
        guard let delete else { throw BotFailure.unsupported }
        try delete(name)
        deleted.append(name)
    }

    func searchSessions(query: String, profile: String, limit: Int) async throws -> [HermesSessionSearchResult] {
        searches.append((query, profile, limit))
        return Array((searchResults[profile] ?? []).prefix(limit))
    }

    func call(_ call: HermesCall, validateDispatch: (() throws -> Void)?) async throws -> BotJSON {
        let method = call.method, params = try call.params()
        try validateDispatch?()
        if Task.isCancelled { cancelledCalls += 1 }
        calls.append((method, params))
        onCall?(method)
        switch method {
        case "groups.capabilities":
            guard rooms != nil else { throw BotFailure.unsupported }
            var value: [String: BotJSON] = ["driver": .bool(true), "methods": .array(roomMethods.map(BotJSON.string))]
            if let roomAuthority { value["authority_gateway_id"] = .string(roomAuthority) }
            return .object(value)
        case "groups.rename", "groups.disband":
            guard let roomCommand else { throw BotFailure.unsupported }
            return try roomCommand(method, params)
        case "groups.list":
            return .object(["rooms": .array(rooms ?? [])])
        case "profiles.list":
            if holdsList { await withCheckedContinuation { held.append($0) } }
            return .object(["profiles": .array(roster), "bot_mode_protocol": .bool(true)])
        case "profiles.get_asset":
            guard let avatar else { throw BotFailure.transport }
            return .object(["found": .bool(true), "data": .string(avatar)])
        case "profiles.configure":
            guard let configure else { throw BotFailure.unsupported }
            return configure(params)
        case "session.active_list":
            if holdsActive { await withCheckedContinuation { held.append($0) } }
            if failsActive > 0 { failsActive -= 1; throw BotFailure.transport }
            guard let active else { throw BotFailure.rejected(-32601) }
            return .object(["sessions": .array(active)])
        default:
            throw BotFailure.unsupported
        }
    }

    func release() {
        let waiting = held; held = []
        for continuation in waiting { continuation.resume() }
    }

    func emit(_ type: String) {
        onEvent?(.object(["type": .string(type), "session_id": .string("")]))
    }
}
