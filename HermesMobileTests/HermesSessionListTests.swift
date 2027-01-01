import XCTest
import Observation
@testable import HermesMobile

extension SessionListViewModel {
    func states(in profile: String = "default") -> [String: SessionRowAttentionState] {
        Dictionary(uniqueKeysWithValues: hermesAttentionStates.filter { $0.key.profile == profile }.map { ($0.key.key, $0.value) })
    }
}

@MainActor class HermesSessionListTestCase: XCTestCase {
    let server = URL(string: "https://hermes.example")!
    let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "https://hermes.example")!,
                                           username: "user", password: "secret")
    var defaults: UserDefaults!
    var suite = ""

    override func setUp() {
        super.setUp()
        suite = "HermesSessionListTestCase." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func makeList(_ wire: HermesSessionListWire, profile: String? = "default",
                  reconnectDelays: [Duration] = [.seconds(3600)], changeSpacing: Duration = .zero,
                  statusPollInterval: Duration = .seconds(3600),
                  isNetworkAvailable: @escaping @MainActor () -> Bool = { true }) -> SessionListViewModel {
        SessionListViewModel(server: server, unreadStore: SessionUnreadStore(defaults: defaults), hermes: HermesSessionListSource(
            connection: connection, profile: profile, makeWire: { _ in wire }, preferences: defaults,
            changeDebounce: .zero, changeSpacing: changeSpacing, statusPollInterval: statusPollInterval,
            reconnectDelays: reconnectDelays, isNetworkAvailable: isNetworkAvailable
        ))
    }

    func owned(_ key: String, by profile: String = "default") -> Set<HermesSessionOwner> { [.init(profile: profile, key: key)] }
}

@MainActor final class HermesSessionListTests: HermesSessionListTestCase {
    func testFoldingDuringTheFirstPageKeepsTheReplacementListLive() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "trail")])]
        wire.holdsPages = true
        let list = makeList(wire)
        let compact = UUID(), split = UUID()
        let loading = list.listReaders.enter(compact) { await list.openHermes() }
        await waitUntil("the first page is in flight") { !wire.pageReads.isEmpty }
        let replacement = list.listReaders.enter(split) { await list.openHermes() }
        list.listReaders.leave(compact) { list.closeHermes() }

        wire.holdsPages = false
        wire.release()
        await loading.value
        await replacement.value
        XCTAssertEqual(list.sessions.map(\.sessionId), ["trail"])
        XCTAssertTrue(list.isHermesLive)

        list.listReaders.leave(split) { list.closeHermes() }
        XCTAssertFalse(list.isHermesConnected)
    }

    func testOrdinaryAndScheduledPagesStartTogetherAndCancelWithTheirOwner() async {
        let wire = HermesSessionListWire()
        wire.holdsPages = true
        wire.holdsScheduledPages = true
        let list = makeList(wire)
        defer { list.closeHermes() }
        let loading = Task { await list.openHermes() }
        await waitUntil("both independent pages started") { wire.pageReads.count == 1 && wire.scheduledReads.count == 1 }
        loading.cancel()
        await loading.value
        XCTAssertTrue(list.sessions.isEmpty)
        XCTAssertFalse(list.isLoading)
        XCTAssertNil(list.errorMessage)
    }

    func testScheduledLoadMoreDuringAnOrdinaryRefreshKeepsItsRows() async {
        let wire = HermesSessionListWire()
        let first = (0..<100).map { HermesSessionRow(id: "job-\($0)", source: "cron") }
        wire.scheduledPages["default"] = [0: HermesSessionPage(rows: first, total: 101),
                                           100: HermesSessionPage(rows: [HermesSessionRow(id: "last-job", source: "cron")], total: 101)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        wire.holdsPages = true
        wire.emit("sessions.changed")
        await waitUntil("refresh has read scheduled rows while ordinary is parked") {
            wire.pageReads.count == 2 && wire.scheduledReads.count == 4
        }
        await list.loadMoreHermesScheduledSessions()
        XCTAssertEqual(list.sessions.count, 101)
        wire.holdsPages = false
        wire.release()
        await waitUntil("refresh has extended to the newly loaded page") { wire.scheduledReads.count == 6 }
        await waitUntil("refresh applied") { wire.requested.filter { $0.method == "projects.tree" }.count == 2 }
        XCTAssertEqual(list.sessions.count, 101)
        await list.openHermes()
        XCTAssertEqual(list.sessions.count, 101)
        XCTAssertTrue(list.sessions.contains { $0.sessionId == "last-job" })
        XCTAssertFalse(list.hasMoreScheduledSessions)
    }

    func testScheduledSectionLoadsGroupsCountsAndFollowsProfile() async throws {
        let wire = HermesSessionListWire()
        let rows = (0..<7).map { HermesSessionRow(id: "job-\($0)", title: "Job \($0)", lastActive: Double($0), profile: "default", source: "cron") }
        wire.scheduledPages = ["default": [0: HermesSessionPage(rows: rows, total: 207)],
                               "research": [0: HermesSessionPage(rows: [HermesSessionRow(id: "research-job", source: "cron")], total: 1)]]
        wire.pages = ["default": [0: HermesSessionPage(rows: [HermesSessionRow(id: "ordinary")])]]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        let groups = list.scheduledSessionGroups(searchText: "", selectedProjectID: nil)
        XCTAssertEqual(groups.ordinary.map(\.sessionId), ["ordinary"])
        XCTAssertEqual(groups.scheduledPreview.compactMap(\.sessionId), ["job-6", "job-5", "job-4", "job-3", "job-2"])
        XCTAssertEqual(groups.totalScheduledCount, 207, "Badge includes unread pages")
        XCTAssertTrue(groups.showsDisclosure(isSearchActive: false))
        await list.selectHermesProfile("research")
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).scheduled.compactMap(\.sessionId), ["research-job"])
        await list.selectHermesProfile("empty")
        XCTAssertFalse(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).showsDisclosure(isSearchActive: false))
    }

    func testDeliveredReportsCoverRunsTheScheduledPageLeftOutAndKeepProfilesApart() async {
        let wire = HermesSessionListWire()
        wire.scheduledPages["default"] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "local-only", source: "cron")], total: 207)]
        wire.inbox = ["default": [.init(key: "same", deliveredAt: 1)], "research": [.init(key: "same", deliveredAt: 2, unread: false)]]
        wire.inboxUnread["default"] = 9
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        list.reports.isShowing = true
        await list.showAllHermesProfiles()
        await list.refreshReports()

        XCTAssertEqual(list.reports.reports.map(\.id), [.init(profile: "research", key: "same"), .init(profile: "default", key: "same")])
        XCTAssertEqual(list.reports.reports.map { list.isUnread($0) }, [false, true])
        XCTAssertEqual(list.unreadReportCount, 9)
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).scheduled.map(\.sessionId), ["local-only"])

        wire.failingInboxes = ["default"]
        wire.inbox["research"] = [.init(key: "newer", deliveredAt: 3)]
        await list.refreshReports()
        XCTAssertEqual(list.reports.failedProfiles, ["default"])
        XCTAssertEqual(list.reports.reports.map(\.id.key), ["newer", "same"])
    }

    func testReturningFromARunLeavesAnotherProfilesSessionWithTheSameKeyUnread() async throws {
        let wire = HermesSessionListWire()
        for profile in ["default", "research"] {
            wire.scheduledPages[profile] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "same", unread: true, source: "cron")], total: 1)]
        }
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await list.showAllHermesProfiles()
        list.beginViewing(try XCTUnwrap(list.sessions.first { $0.profile == "research" }))
        list.noteHermesOpened(profile: "research", key: "same")
        await waitUntil("marked read") { wire.unreadWrites.count == 1 }
        list.noteHermesReturn(from: "same", profile: "research")
        await list.refreshHermes()

        XCTAssertEqual(Set(wire.unreadWrites.map(\.profile)), ["research"])
        XCTAssertEqual(list.sessions.filter { list.isUnread($0) }.map(\.profile), ["default"])
    }

    func testReturningFromARunKeepsDesktopsUnreadMarkButReadsItsNewContent() async throws {
        let wire = HermesSessionListWire()
        func show(marked: Double, replied: Double) {
            wire.scheduledPages["default"] = [0: HermesSessionPage(rows: [
                HermesSessionRow(id: "marked", unread: true, source: "local", createdSource: "cron", lastReadAt: marked),
                HermesSessionRow(id: "replied", unread: true, source: "cron", lastReadAt: replied),
            ], total: 2)]
        }
        show(marked: 0, replied: 0)
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        for row in list.sessions {
            list.beginViewing(row)
            list.noteHermesOpened(profile: "default", key: try XCTUnwrap(row.sessionId))
        }
        await waitUntil("both marked read") { wire.unreadWrites.count == 2 }

        show(marked: 0, replied: 5)
        list.noteHermesReturn(from: "marked")
        list.noteHermesReturn(from: "replied")
        await list.refreshHermes()
        await waitUntil("new content read") { wire.unreadWrites.count == 3 }

        XCTAssertEqual(wire.unreadWrites.last, .init(key: "replied", profile: "default", unread: false))
        XCTAssertEqual(list.sessions.filter { list.isUnread($0) }.compactMap(\.sessionId), ["marked"])
    }

    func testAListReadAlreadyOnItsWayCannotAnswerAReturn() async {
        let wire = HermesSessionListWire()
        func show(lastReadAt: Double) {
            wire.scheduledPages["default"] = [0: HermesSessionPage(rows: [
                HermesSessionRow(id: "run", unread: true, source: "cron", lastReadAt: lastReadAt),
            ], total: 1)]
        }
        show(lastReadAt: 5)
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        wire.holdsPages = true
        wire.emit("sessions.changed")
        await waitUntil("the refresh holds the older row") { wire.pageReads.count == 2 && wire.scheduledReads.count == 2 }

        show(lastReadAt: 0)
        list.noteHermesReturn(from: "run")
        wire.holdsPages = false
        wire.release()
        await waitUntil("the read after the return applied") { wire.requested.filter { $0.method == "projects.tree" }.count == 3 }

        XCTAssertTrue(wire.unreadWrites.isEmpty)
        XCTAssertTrue(list.sessions.allSatisfy(list.isUnread))
    }

    func testRepliedToRunKeepsScheduledReachable() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "run", source: "local", createdSource: "cron")])]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()

        XCTAssertTrue(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).showsDisclosure(isSearchActive: false))
    }

    func testALookupThatFindsNoInboxDropsTheReportsAndFiltersAlreadyShown() async {
        let wire = HermesSessionListWire()
        for profile in ["default", "research"] {
            wire.pages[profile] = [0: HermesSessionPage(rows: (0..<100).map { HermesSessionRow(id: "\(profile)-\($0)") })]
        }
        wire.inbox["default"] = [.init(key: "run", deliveredAt: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        list.reports.isShowing = true
        await list.refreshReports()
        XCTAssertTrue(list.reports.isOffered)

        list.reports.isShowing = false
        wire.lacksInbox = true
        await list.selectHermesProfile("research")

        await waitUntil("the lookup withdrew the reports") { !list.reports.isOffered }
        XCTAssertTrue(list.reports.reports.isEmpty)
    }

    func testReportsPastTheLoadedPagesKeepScheduledReachableWithoutRepeatedLookups() async {
        let wire = HermesSessionListWire()
        for profile in ["default", "research"] {
            wire.pages[profile] = [0: HermesSessionPage(rows: (0..<100).map { HermesSessionRow(id: "\(profile)-\($0)") })]
        }
        wire.inbox["default"] = [.init(key: "replied", deliveredAt: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        let showsScheduled = {
            list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).showsDisclosure(isSearchActive: false)
        }
        let lookups = { wire.requested.filter { $0.method == "inbox.list" }.map(\.profile) }

        await list.openHermes()
        await waitUntil("the report was found") { showsScheduled() }
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).totalScheduledCount, 0)

        await list.selectHermesProfile("research")
        await waitUntil("the empty Inbox was asked") { lookups().count == 2 }
        await list.openHermes()
        XCTAssertFalse(showsScheduled())

        await list.selectHermesProfile("default")
        await list.openHermes()
        XCTAssertTrue(showsScheduled())
        XCTAssertEqual(lookups(), ["default", "research"])

        wire.scheduledPages["default"] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "new", source: "cron")], total: 1)]
        await list.openHermes()
        await list.selectHermesProfile("research")
        await list.openHermes()
        XCTAssertEqual(lookups().count, 2, "a run in one Profile leaves the other's answer alone")

        wire.failingInboxes = ["research"]
        await list.refreshHermes()
        await waitUntil("the refresh asked again") { lookups().count == 3 }
        await list.openHermes()
        XCTAssertEqual(lookups().count, 3, "a failed lookup waits for a reconnect or a refresh")

        wire.failingInboxes = []
        wire.inbox["research"] = [.init(key: "later", deliveredAt: 2)]
        list.closeHermes()
        await list.openHermes()
        await waitUntil("the reconnect asked again") { showsScheduled() }
    }

    func testAReportIsReadOnlyOnceItsChatOpensAndARefusedMarkRollsBack() async throws {
        let wire = HermesSessionListWire()
        wire.inbox["default"] = [.init(key: "run", deliveredAt: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        list.reports.isShowing = true
        await list.refreshReports()
        let report = try XCTUnwrap(list.reports.reports.first)
        let session = list.session(for: report)

        list.beginViewing(session)
        list.noteHermesReturn(from: "run", profile: "default")
        await list.refreshHermes()
        XCTAssertTrue(list.isUnread(report), "the chat never opened")

        wire.refusesReportWrites = true
        list.beginViewing(session)
        list.noteHermesOpened(profile: "default", key: "run")
        await waitUntil("refused mark rolled back") { wire.reportWrites.count == 1 && list.isUnread(report) }
        XCTAssertEqual(list.unreadReportCount, 1)

        wire.refusesReportWrites = false
        let retried = await list.setReportUnread(false, session)
        XCTAssertTrue(retried)
        XCTAssertEqual(list.unreadReportCount, 0)
        let marked = await list.setReportUnread(true, session)
        XCTAssertTrue(marked)
        XCTAssertEqual(list.unreadReportCount, 1)

        wire.inbox["default"] = [.init(key: "run", deliveredAt: 1, unread: false)]
        await list.refreshReports()
        XCTAssertEqual(list.unreadReportCount, 0, "Desktop read it after the saved mark")
    }

    func testAHostWithoutTheInboxStillListsScheduledRuns() async {
        let wire = HermesSessionListWire()
        wire.lacksInbox = true
        wire.scheduledPages["default"] = [0: HermesSessionPage(rows: [HermesSessionRow(id: "job", source: "cron")], total: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        list.reports.isShowing = true
        await list.openHermes()
        await list.refreshHermes()

        XCTAssertFalse(list.reports.isOffered)
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).scheduled.map(\.sessionId), ["job"])
    }

    func testScheduledContentSearchIsSeparateFromOrdinaryMatches() async throws {
        let wire = HermesSessionListWire()
        wire.scheduledPages = ["default": [0: HermesSessionPage(rows: [HermesSessionRow(id: "loaded-job", title: "Other", source: "cron")], total: 1)]]
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "ordinary", title: "Other"), snippet: ">>>needle<<<", role: "user")]
        wire.scheduledResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "past-page-job", title: "Other", source: "cron"), snippet: ">>>needle<<<", role: "user"),
                                 HermesSessionSearchResult(row: HermesSessionRow(id: "archived-job", archived: true, source: "cron"))]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await list.searchSessions(query: "needle", debounceNanoseconds: 0)
        let groups = list.scheduledSessionGroups(searchText: "needle", selectedProjectID: nil)
        XCTAssertEqual(groups.ordinary.compactMap(\.sessionId), ["ordinary"])
        XCTAssertEqual(groups.scheduled.compactMap(\.sessionId), ["past-page-job"])
        XCTAssertEqual(wire.scheduledSearches.map(\.query), ["needle"])
        var cronHidden = AutomatedSessionVisibility.showAll
        cronHidden.showsCron = false
        let hidden = list.scheduledSessionGroups(searchText: "needle", selectedProjectID: nil, automatedVisibility: cronHidden)
        XCTAssertEqual(hidden.ordinary.compactMap(\.sessionId), ["ordinary"])
        XCTAssertTrue(hidden.scheduled.isEmpty)
    }

    func testFilteredScheduledSessionsKeepOlderMatchesReachable() async {
        let wire = HermesSessionListWire()
        let first = (0..<100).map { HermesSessionRow(id: "job-\($0)", source: "cron") }
        let older = HermesSessionRow(id: "older", unread: true, source: "cron")
        wire.projectTree = launchLane(sessionIDs: ["job-0", "older"])
        wire.scheduledPages["default"] = [0: HermesSessionPage(rows: first, total: 101),
                                          100: HermesSessionPage(rows: [older], total: 101)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()

        let project = list.scheduledSessionGroups(searchText: "", selectedProjectID: "p_1")
        XCTAssertEqual(project.totalScheduledCount, 1)
        XCTAssertTrue(project.hasAdditionalScheduledSessions)
        let unread = list.scheduledSessionGroups(searchText: "", selectedProjectID: nil, statusFilter: .unread)
        XCTAssertTrue(unread.showsDisclosure(isSearchActive: false))
        XCTAssertTrue(unread.hasAdditionalScheduledSessions)

        await list.loadMoreHermesScheduledSessions()
        let allPages = list.scheduledSessionGroups(searchText: "", selectedProjectID: "p_1", statusFilter: .unread)
        XCTAssertEqual(allPages.scheduledPreview.compactMap(\.sessionId), ["older"])
        XCTAssertEqual(allPages.totalScheduledCount, 1)
        XCTAssertFalse(allPages.hasAdditionalScheduledSessions)
    }

    func testAFailedListReadDuringScheduledLoadMoreLeavesItUsable() async throws {
        let wire = HermesSessionListWire()
        let first = (0..<100).map { HermesSessionRow(id: "job-\($0)", lastActive: Double(200 - $0), source: "cron") }
        wire.scheduledPages = ["default": [0: HermesSessionPage(rows: first, total: 101),
                                         100: HermesSessionPage(rows: [HermesSessionRow(id: "last-job", source: "cron")], total: 101)]]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()

        wire.holdsScheduledPages = true
        let more = Task { await list.loadMoreHermesScheduledSessions() }
        await waitUntil("scheduled page parked") { wire.scheduledReads.count == 3 }
        wire.pageFailure = .rejected(500)
        wire.emit("sessions.changed")
        await waitUntil("list read failed") { list.errorMessage != nil }
        wire.holdsScheduledPages = false
        wire.release()
        await more.value

        XCTAssertFalse(list.isLoadingMoreScheduledSessions, "the failed read let go of the scheduled Load more")
        let earlierReads = wire.scheduledReads.count
        await list.loadMoreHermesScheduledSessions()
        XCTAssertEqual(wire.scheduledReads.dropFirst(earlierReads).map(\.offset), [100])
        XCTAssertTrue(list.sessions.contains { $0.sessionId == "last-job" })
        XCTAssertFalse(list.hasMoreScheduledSessions)
    }

    func testARefusedScheduledLoadMoreClearsOnceARetryLoads() async {
        let wire = HermesSessionListWire()
        wire.scheduledPages = ["default": [0: page(rows(0..<100)), 100: page(rows(100..<101))]]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()

        wire.pageFailure = .rejected(403)
        await list.loadMoreHermesScheduledSessions()
        XCTAssertNotNil(list.hermesRefusalOverRows)
        await list.loadMoreHermesScheduledSessions()
        XCTAssertNil(list.hermesRefusalOverRows, "the loaded page answers the refusal")
    }

    func testScheduledSearchRequestAndOrdinaryRequestsKeepSeparateSourceScopes() throws {
        let calls: [HermesREST] = [.sessionList(profile: "default", offset: 0, scheduled: true),
                                  .sessionList(profile: "default", offset: 100, scheduled: true),
                                  .sessionSearch(query: "sapphire", profile: "research", limit: 100, scheduled: true),
                                  .sessionList(profile: "default", offset: 0),
                                  .sessionSearch(query: "sapphire", profile: "default", limit: 100)]
        for (index, call) in calls.enumerated() {
            let url = try XCTUnwrap(try call.request(base: server).url)
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(query["sources"], index < 3 ? "cron" : nil)
            XCTAssertEqual(query["exclude_sources"], index < 3 ? "kanban,oneshot,subagent,tool" : "cron,kanban,oneshot,subagent,tool")
            if index == 2 { XCTAssertEqual(query["profile"], "research"); XCTAssertEqual(query["q"], "sapphire") }
            if index == 1 { XCTAssertEqual(query["offset"], "100"); XCTAssertEqual(query["archived"], "exclude") }
        }
    }

    func testScheduledSourceIsDecodedWithoutRelyingOnAnIDPrefix() throws {
        let row = try JSONDecoder().decode(HermesSessionRow.self, from: Data(#"{"id":"20261014_job","source":"cron","profile":"research"}"#.utf8))
        XCTAssertTrue(row.summary(in: "research").isCronSession)
        let search = try JSONDecoder().decode(HermesSessionSearch.self, from: Data(#"{"results":[{"session_id":"20261014_job","source":"cron","profile":"research"}]}"#.utf8))
        XCTAssertTrue(try XCTUnwrap(search.results.first).row.summary(in: "research").isCronSession)
    }

    func testArchivingAScheduledRowLeavesTheSectionAndItsCount() async throws {
        let wire = HermesSessionListWire()
        wire.scheduledPages = ["default": [0: HermesSessionPage(rows: [HermesSessionRow(id: "job-a", lastActive: 2, source: "cron"),
                                                                       HermesSessionRow(id: "job-b", lastActive: 1, source: "cron")], total: 2)]]
        wire.pages = ["default": [0: HermesSessionPage(rows: [HermesSessionRow(id: "ordinary")])]]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        let job = try XCTUnwrap(list.sessions.first { $0.sessionId == "job-a" })

        let archived = await list.archive(job)

        XCTAssertTrue(archived)
        XCTAssertEqual(wire.changes, [.archived(true)])
        let groups = list.scheduledSessionGroups(searchText: "", selectedProjectID: nil)
        XCTAssertEqual(groups.scheduled.compactMap(\.sessionId), ["job-b"])
        XCTAssertEqual(groups.totalScheduledCount, 1)
        XCTAssertEqual(groups.ordinary.compactMap(\.sessionId), ["ordinary"])
    }

    func testBulkArchiveRemovesOnlyItsProfilesRowAndOnlyOnceTheHostAgrees() async {
        let wire = HermesSessionListWire()
        for profile in ["default", "research"] {
            wire.pages[profile] = [0: page([HermesSessionRow(id: "tip", lastActive: 1, lineageRootID: "same")])]
        }
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await list.showAllHermesProfiles()
        let item = BulkItem(profile: "research", id: "same")

        wire.changeFailure = .rejected(500)
        let refused = await list.changeArchived(true, item, permit: .always)
        XCTAssertNotEqual(refused, .changed)
        XCTAssertEqual(Set(list.sessions.map(\.profile)), ["default", "research"])

        wire.changeFailure = nil
        let archived = await list.changeArchived(true, item, permit: .always)
        XCTAssertEqual(archived, .changed)
        XCTAssertEqual(list.sessions.map(\.profile), ["default"])
        XCTAssertTrue(list.canUnarchive(item))

        let left = BulkPermit(isCurrent: { false }, maySend: { true })
        let late = await list.changeArchived(true, BulkItem(profile: "default", id: "same"), permit: left)
        XCTAssertEqual(late, .changed)
        XCTAssertEqual(list.sessions.map(\.profile), ["default"], "Only a new read may remove a row after leaving")

        wire.onDisconnect?(BotFailure.transport)
        XCTAssertTrue(list.bulkCandidates(in: list.sessions).isOffline)
    }

    func testALateArchiveReplyLeavesANewerSearchAloneAndSearchesAgain() async {
        let wire = HermesSessionListWire()
        let match = HermesSessionRow(id: "far", title: "Plan")
        wire.searchResults = [HermesSessionSearchResult(row: match)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await list.searchSessions(query: "plan", debounceNanoseconds: 0)
        let item = BulkItem(profile: "default", id: "far")
        wire.duringChange = {
            await list.refreshHermes()
            var archived = match
            archived.archived = true
            wire.searchResults = [HermesSessionSearchResult(row: archived)]
        }

        let reply = await list.changeArchived(true, item, permit: .always)

        XCTAssertEqual(reply, .changed)
        XCTAssertNotNil(list.bulkSession(item), "The newer search still lists it")
        await waitUntil("the search ran again") { list.bulkSession(item) == nil }
    }

    func testBulkArchiveHidesASearchMatchFoundBeforeCompressionChangedItsKey() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "new", title: "Plan", lastActive: 1, lineageRootID: "root")])]
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "tip", title: "Plan", lineageRootID: "root"))]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await list.searchSessions(query: "plan", debounceNanoseconds: 0)
        let item = BulkItem(profile: "default", id: "root")

        let archived = await list.changeArchived(true, item, permit: .always)

        XCTAssertEqual(archived, .changed)
        XCTAssertTrue(list.canUnarchive(item))
    }

    func testPagesLoadInTurnAndAShortPageEndsTheList() async {
        let wire = HermesSessionListWire()
        let pinsTheFirstReadBrings = rows(30..<100).map { row in
            var row = row
            row.pinned = true
            return row
        }
        wire.pages["default"] = [0: page(rows(0..<30) + pinsTheFirstReadBrings), 100: page(rows(100..<130))]
        let list = makeList(wire)

        await list.openHermes()
        XCTAssertTrue(list.hasMoreSessions)
        await list.loadMoreHermesSessions()
        await list.loadMoreHermesSessions()

        XCTAssertEqual(wire.pageReads.map(\.offset), [0, 30, 100])
        XCTAssertEqual(list.sessions.count, 130)
        XCTAssertFalse(list.hasMoreSessions)
    }

    func testARowTheFirstReadLeftOutGetsItsStateOnceItLoads() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page(rows(0..<40))]
        wire.active = [live("s35", "waiting")]
        wire.holdsPages = true
        let list = makeList(wire)
        let open = Task { await list.openHermes() }
        await waitUntil("the first page is in flight") { wire.pageReads.count == 1 }
        wire.release()
        await waitUntil("states were read while the rest is in flight") {
            wire.pageReads.count == 2 && wire.requested.contains { $0.method == "session.active_list" }
        }
        XCTAssertEqual(list.sessions.count, 30)

        wire.holdsPages = false
        wire.release()
        await open.value

        await waitUntil("the new row's state was read") { list.states()["s35"] == .input }
    }

    func testPinnedBackFillShowsOnceAndArchivedPinnedRowsNever() async {
        let wire = HermesSessionListWire()
        let pinned = HermesSessionRow(id: "pinned", lastActive: 1, pinned: true)
        let archived = HermesSessionRow(id: "archived", lastActive: 2, pinned: true, archived: true)
        wire.pages["default"] = [0: page(rows(0..<100) + [pinned, archived]),
                                 100: page([pinned, archived] + rows(100..<110))]
        let list = makeList(wire)

        await list.openHermes()
        await list.loadMoreHermesSessions()

        let shown = list.visibleSessions(searchText: "", selectedProjectID: nil).compactMap(\.sessionId)
        XCTAssertEqual(shown.count, 111)
        XCTAssertEqual(shown.first, "pinned")
        XCTAssertEqual(shown.filter { $0 == "pinned" }.count, 1)
        XCTAssertFalse(shown.contains("archived"))
    }

    func testAListReadDuringLoadMoreReadsThatPageItself() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page(rows(0..<100)), 100: page(rows(100..<130))]
        let list = makeList(wire)
        await list.openHermes()

        wire.holdsPages = true
        let more = Task { await list.loadMoreHermesSessions() }
        await waitUntil("next page parked") { wire.pageReads.count == 3 }
        wire.emit("sessions.changed")
        await waitUntil("list read parked") { wire.pageReads.count == 4 }
        XCTAssertTrue(list.isLoadingMoreSessions, "the next page is still on its way")
        wire.holdsPages = false
        wire.release()
        await more.value
        await waitUntil("both pages applied") { !list.isLoadingMoreSessions }

        XCTAssertEqual(wire.pageReads.map(\.offset), [0, 30, 100, 0, 30, 100])
        XCTAssertEqual(list.sessions.count, 130)
        XCTAssertFalse(list.hasMoreSessions)
    }

    func testMovingBetweenTheListAndViewAllKeepsLiveUpdates() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        var covers = HermesSessionListCovers()

        covers.showingScheduled = true
        await list.openHermes()
        covers.listDisappeared(list)
        var reads = wire.pageReads.count
        wire.emit("sessions.changed")
        await waitUntil("View all read the change") { wire.pageReads.count > reads }

        covers.showingScheduled = false
        await list.openHermes()
        covers.scheduledDisappeared(list)
        reads = wire.pageReads.count
        wire.emit("sessions.changed")
        await waitUntil("the list read the change") { wire.pageReads.count > reads }

        covers.showingScheduled = true
        await list.openHermes()
        covers.listDisappeared(list)
        covers.chat = HermesSessionChat(server: server, connection: connection, target: .session(profile: "default", key: "a"))
        covers.scheduledDisappeared(list)
        XCTAssertTrue(list.isHermesConnected)
    }

    func testForegroundReopensOnlyAListWhoseRowsAreShowing() {
        var covers = HermesSessionListCovers()
        covers.showingScheduled = true
        XCTAssertTrue(covers.reopensOnForeground(usesSplit: false), "View all on a phone")

        covers.chat = HermesSessionChat(server: server, connection: connection, target: .session(profile: "default", key: "a"))
        XCTAssertFalse(covers.reopensOnForeground(usesSplit: false), "a chat over View all")
        XCTAssertTrue(covers.reopensOnForeground(usesSplit: true), "a split's sidebar beside the chat")

        covers = HermesSessionListCovers()
        covers.showingArchived = true
        XCTAssertFalse(covers.reopensOnForeground(usesSplit: false), "another screen over the list")
    }

    func testTitlesAndPreviewsDropAttachmentReferences() {
        let image = "[The user attached an image: dashboard_20261005_120000_0123abcd_IMG_2041.jpg]"
        let examine = "[Examine it with the vision_analyze tool using image_url: /h/.hermes/images/dashboard_20261005_120000_0123abcd_IMG_2041.jpg]"
        let rows: [(text: String, shown: String?)] = [
            (image + "\n" + examine, "IMG_2041.jpg"),
            (image + " " + examine, "IMG_2041.jpg"),
            ("[The user attached an image: dashboard_20261005_120000_0123a...", nil),
            ("[The user attached an image…", nil),
            ("What breed is this?\n\n" + image + "\n" + examine, "What breed is this?"),
            ("What breed is this?  [The user attached an image: dashboard_202...", "What breed is this?"),
            ("@file:`/Users/someone/.hermes/attachments/1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed-report.pdf`", "report.pdf"),
            ("Summarize report.pdf @file:`/Users/someone/.hermes/attach...", "Summarize report.pdf"),
            ("Plan the launch for the new pricing page and draft the e...", "Plan the launch for the new pricing page and draft the e..."),
            ("Email bob@example.com about [the plan]", "Email bob@example.com about [the plan]"),
            ("What is this?  [Image attached at: /private/var/folders/sk/6...", "What is this?"),
            ("What do you see in this image?  [Image attached at: /h/.hermes/cache/documents/native-inputs/3f/"
                + "dashboard_20261111_194223_195f8b19_cat.png] [screenshot]", "cat.png"),
            ("[The user sent an image~ Here's what I can see: A small red square on a white...", nil)
        ]
        for row in rows {
            XCTAssertEqual(MessageAttachment.hermesTitle(row.text), row.shown, row.text)
        }

        let untitled = HermesSessionRow(id: "a", preview: "What breed is this?  [The user attached an image: dashb...")
        XCTAssertEqual(SessionRowView.displayTitle(for: untitled.summary(in: "default")), "What breed is this?")
        let photoOnly = HermesSessionRow(id: "b", title: "[The user attached an image…",
                                         preview: "[The user attached an image: dashboard_20261005_120000_0123a...")
        XCTAssertEqual(SessionRowView.displayTitle(for: photoOnly.summary(in: "default")), "Untitled Session")
    }

    func testOpeningARowMarksItReadAndARefusedWriteShowsItUnreadAgain() async throws {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", unread: true, profile: "default")])]
        let list = makeList(wire)
        await list.openHermes()
        let row = try XCTUnwrap(list.sessions.first)
        XCTAssertTrue(list.isUnread(row))

        wire.holdsUnread = true
        wire.unreadFails = true
        list.beginViewing(row)
        XCTAssertFalse(list.isUnread(row), "the dot clears before the host answers")
        await waitUntil("write sent") { wire.unreadWrites.count == 1 }
        XCTAssertEqual(wire.unreadWrites.first, .init(key: "a", profile: "default", unread: false))
        wire.release()
        await waitUntil("rolled back") { list.isUnread(row) }
    }

    func testASessionsMarksReachTheHostInTheOrderTheyWereMade() async throws {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", unread: false)])]
        let list = makeList(wire)
        await list.openHermes()
        let row = try XCTUnwrap(list.sessions.first)

        wire.holdsUnread = true
        list.toggleUnread(row)
        await waitUntil("unread mark sent") { wire.unreadWrites.count == 1 }
        list.beginViewing(row)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(wire.unreadWrites.count, 1, "the read mark waits while the unread mark is out")
        XCTAssertFalse(list.isUnread(row), "the newer mark shows at once")

        wire.holdsUnread = false
        wire.release()
        await waitUntil("read mark sent") { wire.unreadWrites.count == 2 }
        XCTAssertEqual(wire.unreadWrites.map(\.unread), [true, false])
        XCTAssertFalse(list.isUnread(row))
    }

    func testReturningFromAChatMarksItReadAgain() async throws {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", unread: false), HermesSessionRow(id: "b", unread: true)])]
        let list = makeList(wire)
        await list.openHermes()
        list.beginViewing(try XCTUnwrap(list.sessions.first { $0.sessionId == "a" }))
        list.pauseHermes()
        await waitUntil("open write") { wire.unreadWrites.count == 1 }

        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", unread: true), HermesSessionRow(id: "b", unread: true)])]
        list.noteHermesReturn(from: "a")
        await list.openHermes()
        await waitUntil("marked read again") { wire.unreadWrites.count == 2 }

        XCTAssertEqual(wire.unreadWrites.map(\.key), ["a", "a"])
        XCTAssertEqual(wire.unreadWrites.map(\.unread), [false, false])
        XCTAssertEqual(list.sessions.map { list.isUnread($0) }, [false, true])
    }

    func testLiveStatesMarkListedRowsBySessionKey() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page(["a", "b", "c"].map { HermesSessionRow(id: $0) })]
        wire.active = [live("a", "streaming"), live("b", "waiting"), live("b", "working"), live("c", "idle"),
                       live("elsewhere", "working")]
        let list = makeList(wire)

        await list.openHermes()
        await waitUntil("states read") { list.states() == ["a": .working, "b": .input] }
    }

    func testWaitingRowsTellApprovalFromInput() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page(["approve", "ask", "work"].map { HermesSessionRow(id: $0) })]
        wire.active = [live("approve", "waiting"), live("ask", "waiting"), live("work", "working")]
        wire.approvals["runtime-approve"] = [.object(["request_id": .string("r1")])]
        wire.holdsApprovals = true
        let list = makeList(wire)
        defer { list.closeHermes() }

        await list.openHermes()
        await waitUntil("states read") { list.states() == ["approve": .input, "ask": .input, "work": .working] }

        wire.holdsApprovals = false
        wire.release()
        await waitUntil("approvals read") { list.states()["approve"] == .approval }
        XCTAssertEqual(list.states(), ["approve": .approval, "ask": .input, "work": .working])
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).needsYou.compactMap(\.sessionId),
                       ["approve", "ask"])

        wire.active = [live("approve", "waiting"), live("approve", "waiting", runtime: "runtime-approve-2"),
                       live("ask", "waiting"), live("work", "working")]
        wire.approvals = ["runtime-ask": [.object(["request_id": .string("r2")])]]
        wire.failingApprovals = ["runtime-approve-2"]
        wire.emit("sessions.changed")
        await waitUntil("approvals read again") { list.states()["ask"] == .approval }
        XCTAssertEqual(list.states()["approve"], .approval)
    }

    func testAGatewaysWaitingRowsBelongToTheProfileThatOwnsThem() async throws {
        let wire = HermesSessionListWire()
        wire.speaksCanonicalProtocol = true
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin")])],
                      "research": [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "ask")])]]
        wire.activeByProfile = ["default": [],
                                "research": [live("twin", "waiting", runtime: "twin"), live("ask", "waiting", runtime: "ask")]]
        wire.approvals["twin"] = [.object(["request_id": .string("r1")])]
        let list = makeList(wire)
        defer { list.closeHermes() }
        func needsYou() -> [HermesSessionOwner] {
            list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).needsYou
                .map { HermesSessionOwner(profile: $0.profile ?? "", key: $0.sessionId ?? "") }
        }

        await list.openHermes()
        await list.showAllHermesProfiles()
        await waitUntil("research's approval read") { list.states(in: "research") == ["twin": .approval, "ask": .input] }
        XCTAssertEqual(list.states(), [:])
        XCTAssertEqual(Set(needsYou()), owned("twin", by: "research").union(owned("ask", by: "research")))
        XCTAssertEqual(list.sessionNeedingYou(excluding: owned("twin"))?.profile, "research")
        XCTAssertEqual(list.sessionNeedingYou(excluding: owned("twin", by: "research"))?.sessionId, "ask")

        wire.failingActive = ["research"]
        wire.activeByProfile["default"] = [live("twin", "working", runtime: "twin")]
        wire.emit("sessions.changed")
        await waitUntil("default read past research's failure") { list.states() == ["twin": .working] && !list.hermesStaleProfiles.isEmpty }
        XCTAssertEqual(list.hermesStaleProfiles, ["research"])
        XCTAssertEqual(list.states(in: "research"), ["twin": .approval, "ask": .input], "the last known states stay")

        wire.failingActive = []
        wire.activeByProfile["research"] = []
        wire.emit("sessions.changed")
        await waitUntil("answered on another client") { needsYou().isEmpty }
        XCTAssertEqual(list.hermesStaleProfiles, [])
        XCTAssertEqual(list.states(), ["twin": .working])
        XCTAssertEqual(wire.rowReads, [], "a gateway already names the owner")
    }

    func testAnApprovalReplyForTheProfileTheListLeftIsDropped() async {
        let wire = HermesSessionListWire()
        wire.speaksCanonicalProtocol = true
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin")])],
                      "research": [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "ask")])]]
        wire.activeByProfile = ["default": [live("twin", "waiting", runtime: "twin")]]
        wire.activeByProfile["research"] = [live("ask", "waiting", runtime: "ask")]
        wire.approvals = ["twin": [.object(["request_id": .string("r1")])], "ask": [.object(["request_id": .string("r2")])]]
        wire.holdsApprovals = true
        let list = makeList(wire)
        defer { list.closeHermes() }
        func parked() -> Int { wire.requested.filter { $0.method == "approval.pending" }.count }
        await list.openHermes()
        await waitUntil("default's approval read parked") { parked() == 1 }

        await list.selectHermesProfile("research")
        await waitUntil("research's parked behind it") { parked() == 2 }
        wire.release()
        await waitUntil("research's approval read") { list.states(in: "research")["ask"] == .approval }
        XCTAssertEqual(list.hermesAttentionStates, [.init(profile: "research", key: "ask"): .approval])
    }

    func testANeedsYouRowDescribesOnlyItsOwnCurrentRecognizedApproval() async {
        let wire = HermesSessionListWire()
        wire.speaksCanonicalProtocol = true
        func approval(_ id: String, _ description: String) -> BotJSON {
            .object(["request_id": .string(id), "command": .string("deploy --token hunter2"), "description": .string(description)])
        }
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin")])],
                      "research": [0: page(["twin", "many", "plugin", "odd", "ask"].map { HermesSessionRow(id: $0) })]]
        wire.activeByProfile = ["default": [live("twin", "waiting", runtime: "r-default")],
                                "research": ["twin", "many", "plugin", "odd", "ask"].map { live($0, "waiting", runtime: "r-\($0)") }]
        wire.approvals = ["r-default": [approval("1", "package manager uninstall")],
                          "r-twin": [approval("2", "recursive delete")],
                          "r-many": [approval("3", "recursive delete"), approval("4", "send hunter2 to the vendor")],
                          "r-plugin": [approval("5", "send hunter2 to the vendor")],
                          "r-odd": [.object(["request_id": .string("6"), "description": .string("recursive delete"), "kind": .number(1)])]]
        let list = makeList(wire)
        defer { list.closeHermes() }
        func preview(_ key: String, in profile: String = "research") -> SessionApprovalPreview? {
            list.sessions.first { $0.sessionId == key && $0.profile == profile }.flatMap(list.approvalPreview)
        }

        await list.openHermes()
        await list.showAllHermesProfiles()
        await waitUntil("approvals read") {
            preview("twin", in: "default") != nil && list.states(in: "research")["plugin"] == .approval
        }
        XCTAssertEqual(preview("twin", in: "default"), .action(.uninstallPackages))
        XCTAssertEqual(preview("twin"), .action(.deleteRecursively))
        XCTAssertEqual(preview("many"), .several(2))
        XCTAssertNil(preview("plugin"))
        XCTAssertNil(preview("odd"))
        XCTAssertNil(preview("ask"))

        wire.activeByProfile["research"] = [live("twin", "waiting", runtime: "r-next"), live("many", "waiting", runtime: "r-many")]
        wire.failingApprovals = ["r-next"]
        wire.emit("sessions.changed")
        await waitUntil("another runtime waits") { preview("twin") == nil }
        XCTAssertEqual(list.states(in: "research")["twin"], .approval)
        XCTAssertEqual(preview("many"), .several(2))

        wire.failingActive = ["research"]
        wire.emit("sessions.changed")
        await waitUntil("research went stale") { list.hermesStaleProfiles == ["research"] }
        XCTAssertNil(preview("many"))
        XCTAssertEqual(preview("twin", in: "default"), .action(.uninstallPackages))

        let asked = wire.requested.filter { $0.method == "approval.pending" }.count
        wire.holdsApprovals = true
        wire.emit("sessions.changed")
        await waitUntil("the next lookup parked") { wire.requested.filter { $0.method == "approval.pending" }.count > asked }
        XCTAssertEqual(preview("twin", in: "default"), .action(.uninstallPackages))
        list.coverHermes(byChat: owned("twin"))
        wire.holdsApprovals = false
        wire.release()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(preview("twin", in: "default"), "an answer given in the chat leaves no old description")
    }

    func testAHostListingEveryProfileDescribesAProvedApprovalWhileOtherOwnersAreChecked() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page(["twin", "push", "slow"].map { HermesSessionRow(id: $0) })],
                      "research": [0: page([HermesSessionRow(id: "twin")])]]
        wire.active = ["twin", "push", "slow"].map { live($0, "waiting") }
        for key in ["twin", "push", "slow"] {
            wire.approvals["runtime-\(key)"] = [.object(["request_id": .string(key), "description": .string("recursive delete")])]
        }
        wire.heldRows = owned("slow", by: "research")
        let list = makeList(wire)
        defer { list.closeHermes() }
        func described() -> Set<String> {
            Set(list.sessions.filter { list.approvalPreview(for: $0) == .action(.deleteRecursively) }.compactMap(\.sessionId))
        }

        await list.openHermes()
        await waitUntil("described while another owner is checked") { described() == ["push"] }
        wire.release()
        await waitUntil("the slow check answered") { described() == ["push", "slow"] }
    }

    func testARefusedApprovalLookupEndsEveryDescriptionWhileOthersArePending() async {
        let wire = HermesSessionListWire()
        wire.speaksCanonicalProtocol = true
        wire.pages = ["default": [0: page([HermesSessionRow(id: "push"), HermesSessionRow(id: "ask")])],
                      "research": [0: page([HermesSessionRow(id: "clean")])]]
        wire.activeByProfile = ["default": [live("push", "waiting", runtime: "push")], "research": [live("clean", "waiting", runtime: "clean")]]
        for key in ["push", "clean"] {
            wire.approvals[key] = [.object(["request_id": .string(key), "description": .string("recursive delete")])]
        }
        let list = makeList(wire)
        defer { list.closeHermes() }
        func previews() -> [SessionApprovalPreview] { list.sessions.compactMap(list.approvalPreview) }
        await list.openHermes()
        await list.showAllHermesProfiles()
        await waitUntil("described") { previews() == [.action(.deleteRecursively), .action(.deleteRecursively)] }

        wire.holdsApprovals = true
        wire.unsupportedApprovals = ["ask"]
        wire.activeByProfile["default"]?.append(live("ask", "waiting", runtime: "ask"))
        wire.emit("sessions.changed")
        await waitUntil("one refused with the others parked") { previews().isEmpty }
        wire.release()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(previews(), [])
    }

    func testAHostListingEveryProfileMarksNoRowOfAnIDTwoProfilesShare() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin")])],
                      "research": [0: page([HermesSessionRow(id: "ask")])]]
        wire.active = [live("twin", "waiting"), live("ask", "waiting")]
        let list = makeList(wire)
        defer { list.closeHermes() }

        await list.openHermes()
        await list.showAllHermesProfiles()
        await waitUntil("states read") { list.states() == ["twin": .input] && list.states(in: "research") == ["ask": .input] }

        wire.pages["research"] = [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "ask")])]
        wire.failingActive = ["default"]
        wire.emit("sessions.changed")
        await waitUntil("the shared id listed past a failed read") { list.sessions.count == 3 && !list.hermesStaleProfiles.isEmpty }
        XCTAssertEqual(list.hermesAttentionStates, [.init(profile: "research", key: "ask"): .input])

        wire.failingActive = []
        wire.emit("sessions.changed")
        await waitUntil("states read again") {
            list.hermesStaleProfiles.isEmpty && list.hermesAttentionStates == [.init(profile: "research", key: "ask"): .input]
        }
        XCTAssertEqual(wire.requested.filter { $0.method == "session.active_list" }.compactMap(\.profile), [])
    }

    func testAHostListingEveryProfileMarksNoRowWhoseTwinWaitsPastThePage() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page(rows(0..<100))], "research": [0: page([HermesSessionRow(id: "s1", lastActive: 1)])]]
        wire.active = [live("s1", "waiting"), live("s2", "waiting")]
        let list = makeList(wire)
        defer { list.closeHermes() }

        await list.openHermes()
        await list.showAllHermesProfiles()
        await waitUntil("states read") { !list.hermesAttentionStates.isEmpty }
        XCTAssertFalse(list.sessions.contains { $0.profile == "research" })
        XCTAssertEqual(list.hermesAttentionStates, [.init(profile: "default", key: "s2"): .input])
    }

    func testAHostListingEveryProfileMarksAWaitOnlyWhileNoUnlistedProfileHoldsItsChat() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "ask")])],
                      "research": [0: page([HermesSessionRow(id: "twin")])]]
        wire.active = [live("twin", "waiting"), live("ask", "waiting")]
        let list = makeList(wire, statusPollInterval: .milliseconds(1))
        defer { list.closeHermes() }

        await list.openHermes()
        await waitUntil("the unseen twin checked") { wire.rowReads.count { $0 == .init(profile: "research", key: "twin") } > 1 }
        XCTAssertEqual(list.states(), ["ask": .input])
        XCTAssertEqual(list.sessionNeedingYou(excluding: [])?.sessionId, "ask")
        XCTAssertEqual(wire.rowReads.count { $0.key == "ask" }, 1, "a proved wait isn't looked up again")

        await list.showAllHermesProfiles()
        await list.selectHermesProfile("default")
        let reads = wire.rowReads.count
        await waitUntil("checked again after All Profiles") { wire.rowReads.count > reads + 1 }
        XCTAssertEqual(list.states(), ["ask": .input])

        wire.pages["research"] = [0: page([])]
        await waitUntil("the twin deleted") { list.states() == ["twin": .input, "ask": .input] }

        wire.pages["research"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.active = [live("twin", "waiting", runtime: "runtime-research"), live("ask", "waiting")]
        await waitUntil("the twin's own run waits") { list.states() == ["ask": .input] }
    }

    func testAWaitWhoseOwnerCouldNotBeCheckedShowsOnceTheCheckSucceeds() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "ask"), HermesSessionRow(id: "work")])]
        wire.active = [live("ask", "waiting"), live("work", "idle")]
        wire.failingRows = ["research"]
        let list = makeList(wire, statusPollInterval: .milliseconds(1))
        defer { list.closeHermes() }

        await list.openHermes()
        await waitUntil("the failed check repeated") { wire.rowReads.count > 1 }
        XCTAssertEqual(list.states(), [:])

        for unusable: [String: BotJSON] in [["profile": .string("research")],
                                            ["id": .string("ask-2"), "profile": .string("default")]] {
            wire.rowReplies["research"] = .object(unusable)
            wire.failingRows = []
            let reads = wire.rowReads.count
            await waitUntil("the unusable reply repeated") { wire.rowReads.count > reads + 1 }
            XCTAssertEqual(list.states(), [:])
        }

        wire.rowReplies["research"] = .object(["id": .string("ask-2"), "profile": .string("research")])
        await waitUntil("the host matched only a longer id") { list.states() == ["ask": .input] }
    }

    func testAWaitIsCheckedAgainWhenAnotherProfileAppears() async {
        let wire = HermesSessionListWire()
        wire.profiles = ["default"]
        wire.pages["default"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.active = [live("twin", "waiting")]
        wire.approvals["runtime-twin"] = [.object(["request_id": .string("r1")])]
        wire.holdsApprovals = true
        let list = makeList(wire, statusPollInterval: .milliseconds(1))
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("marked with its approval read parked") {
            list.states() == ["twin": .input] && wire.requested.contains { $0.method == "approval.pending" }
        }

        wire.profiles = ["default", "research"]
        wire.pages["research"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.failingActive = ["default"]
        await list.openHermes()
        await waitUntil("unmarked") { list.states() == [:] }
        func activeReads() -> Int { wire.requested.filter { $0.method == "session.active_list" }.count }
        let failed = activeReads()
        await waitUntil("still read past failures") { activeReads() > failed + 1 }
        wire.failingActive = []
        await waitUntil("the new Profile checked") { wire.rowReads.contains(.init(profile: "research", key: "twin")) }
        wire.release()
        let answered = activeReads()
        await waitUntil("read on past the late approval") { activeReads() > answered + 1 }
        XCTAssertEqual(list.states(), [:])
    }

    func testAnOlderProfileListCannotReplaceANewerOne() async {
        let wire = HermesSessionListWire()
        wire.profiles = ["default"]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        func reads() -> Int { wire.requested.filter { $0.method == "profiles.list" }.count }
        let before = reads()

        wire.holdsProfiles = true
        async let older = list.readHostProfiles()
        await waitUntil("the older read parked") { reads() == before + 1 }
        wire.holdsProfiles = false
        wire.profiles = ["default", "research"]
        _ = await list.readHostProfiles()
        wire.release()
        _ = await older
        XCTAssertEqual(list.hermesProfiles, ["default", "research"])
    }

    func testARestartedOwnerCheckGoesOnWhereItStopped() async {
        let wire = HermesSessionListWire()
        wire.profiles = ["default", "ops", "research"]
        wire.pages["default"] = [0: page([HermesSessionRow(id: "ask")])]
        wire.active = [live("ask", "waiting")]
        wire.heldRows = owned("ask", by: "research")
        let list = makeList(wire)
        defer { list.closeHermes() }
        func reads(_ profile: String) -> Int { wire.rowReads.count { $0.profile == profile } }

        await list.openHermes()
        await waitUntil("the last Profile parked") { reads("research") == 1 }
        await list.openHermes()
        await waitUntil("restarted") { wire.requested.filter { $0.method == "session.active_list" }.count == 2 }
        wire.release()
        await waitUntil("proved") { list.states() == ["ask": .input] }
        XCTAssertEqual([reads("ops"), reads("research")], [1, 1])
    }

    func testAWaitNeverMovesToAnotherProfileWhenItsOwnIsDeleted() async {
        let wire = HermesSessionListWire()
        wire.pages["research"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.active = [live("twin", "waiting"), live("in-default", "waiting"), live("in-added", "waiting")]
        let list = makeList(wire, profile: "research", statusPollInterval: .milliseconds(1))
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("research owns it") { list.states(in: "research") == ["twin": .input] }

        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "in-default")])],
                      "added": [0: page([HermesSessionRow(id: "twin"), HermesSessionRow(id: "in-added")])]]
        func activeReads() -> Int { wire.requested.filter { $0.method == "session.active_list" }.count }
        for listed in [["default", "research", "added"], ["default", "added"]] {
            wire.profiles = listed
            _ = await list.readHostProfiles()
            wire.profiles = ["default", "added"]
            for profile in wire.profiles {
                await list.selectHermesProfile(profile)
                await waitUntil("\(profile)'s own wait shown") { list.states(in: profile)["in-\(profile)"] == .input }
                let reads = activeReads()
                await waitUntil("checked once more") { activeReads() > reads + 1 }
                XCTAssertEqual(list.states(in: profile), ["in-\(profile)": .input])
            }
        }
    }

    func testAWaitReachesItsOwnerOnceAnOutdatedGuessIsDeleted() async {
        let wire = HermesSessionListWire()
        wire.profiles = ["default"]
        wire.pages = ["default": [0: page([HermesSessionRow(id: "twin")])], "research": [0: page([HermesSessionRow(id: "twin")])]]
        wire.active = [live("twin", "waiting")]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("credited to the only Profile known") { list.states() == ["twin": .input] }
        wire.profiles = ["default", "research"]
        _ = await list.readHostProfiles()
        await waitUntil("unmarked") { list.states() == [:] }

        wire.pages["default"] = [0: page([])]
        await list.selectHermesProfile("research")
        await waitUntil("research owns it") { list.states(in: "research") == ["twin": .input] }
    }

    func testAnAmbiguousSecondRunLeavesTheProvedOnesApprovalCurrent() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.active = [live("twin", "waiting")]
        wire.approvals["runtime-twin"] = [.object(["request_id": .string("r1")])]
        let list = makeList(wire, statusPollInterval: .milliseconds(1))
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("approval read") { list.states() == ["twin": .approval] }

        wire.pages["research"] = [0: page([HermesSessionRow(id: "twin")])]
        wire.active.append(live("twin", "waiting", runtime: "runtime-research"))
        wire.approvals = ["runtime-research": [.object(["request_id": .string("r2")])]]
        await waitUntil("the first run asks a question now") { list.states() == ["twin": .input] }
    }

    func testASlowOwnerCheckHoldsBackNoOtherWait() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "slow"), HermesSessionRow(id: "ask")])]
        wire.active = [live("slow", "waiting"), live("ask", "waiting")]
        wire.approvals["runtime-ask"] = [.object(["request_id": .string("r1")])]
        wire.heldRows = owned("slow", by: "research")
        let list = makeList(wire)
        defer { list.closeHermes() }

        await list.openHermes()
        await waitUntil("the other wait settled") { list.states() == ["ask": .approval] }
        wire.release()
        await waitUntil("the slow check answered") { list.states() == ["slow": .input, "ask": .approval] }
    }

    func testTheArchivedRowCountsTheListedProfile() async {
        let wire = HermesSessionListWire()
        wire.archivedTotals = ["default": 3, "research": 5]
        wire.holdsProjects = ["default"]
        wire.holdsArchivedCount = true
        let list = makeList(wire)
        defer { list.closeHermes() }

        let open = Task { await list.openHermes() }
        await waitUntil("default's lanes held") { wire.requested.contains { $0.method == "projects.tree" } }
        await list.selectHermesProfile("research")
        wire.pages["research"] = [0: page([HermesSessionRow(id: "new")])]
        wire.emit("sessions.changed")
        await waitUntil("the change read past the held count") { list.sessions.map(\.sessionId) == ["new"] }
        wire.releaseProjects()
        await open.value
        XCTAssertNil(list.archivedCount)

        wire.holdsArchivedCount = false
        wire.release()
        await waitUntil("count read") { list.archivedCount != nil }
        XCTAssertEqual(list.archivedCount, 5)

        await list.showAllHermesProfiles()
        XCTAssertNil(list.archivedCount)
    }

    func testBackgroundWorkKeepsAnEndedTurnWorking() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([
            HermesSessionRow(id: "delegating"), HermesSessionRow(id: "tip", lineageRootID: "root"),
            HermesSessionRow(id: "approve"), HermesSessionRow(id: "done"), HermesSessionRow(id: "plain")
        ])]
        wire.active = [live("delegating", "idle"), live("approve", "waiting")]
        wire.approvals["runtime-approve"] = [.object(["request_id": .string("r1")])]
        wire.roster["default"] = [rosterEntry("delegating", subagents: 2), rosterEntry("root", background: 1),
                                  rosterEntry("approve", subagents: 1), rosterEntry("done"),
                                  rosterEntry("elsewhere", subagents: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        func state(_ id: String) -> SessionRowAttentionState? {
            list.sessions.first { $0.sessionId == id }.flatMap { list.attentionState(for: $0) }
        }

        await list.openHermes()
        await waitUntil("roster read") { state("delegating") == .working && state("approve") == .approval }
        XCTAssertEqual(state("tip"), .working, "matched by its lineage root")
        XCTAssertNil(state("done"))
        XCTAssertNil(state("plain"))
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).needsYou.compactMap(\.sessionId),
                       ["approve"])

        wire.roster["default"] = []
        wire.emit("sessions.changed")
        await waitUntil("work ended") { state("delegating") == nil }
        XCTAssertNil(state("tip"))
        XCTAssertEqual(state("approve"), .approval)
    }

    func testBackgroundWorkMarksARowLoadMoreBringsIn() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page(rows(0..<100)), 100: page(rows(100..<101))]
        wire.roster["default"] = [rosterEntry("s0", subagents: 1), rosterEntry("s100", background: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        func state(_ id: String) -> SessionRowAttentionState? {
            list.sessions.first { $0.sessionId == id }.flatMap { list.attentionState(for: $0) }
        }

        await list.openHermes()
        await waitUntil("roster read") { state("s0") == .working }
        await list.loadMoreHermesSessions()

        XCTAssertEqual(state("s100"), .working)
        XCTAssertEqual(wire.requested.filter { $0.method == "subagent.roster" }.count, 1)
    }

    func testTheRosterIsReadOncePerListRead() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        wire.active = [live("a", "working")]
        wire.holdsActive = true
        let list = makeList(wire, statusPollInterval: .zero)
        defer { list.closeHermes(); wire.holdsActive = false; wire.release() }
        func count(_ method: String) -> Int { wire.requested.filter { $0.method == method }.count }

        await list.openHermes()
        for tick in 1...3 {
            await waitUntil("status read \(tick)") { count("session.active_list") == tick }
            wire.release()
        }
        await waitUntil("status re-read") { count("session.active_list") == 4 }
        XCTAssertEqual(count("subagent.roster"), 1)

        wire.emit("sessions.changed")
        await waitUntil("list read again") { count("subagent.roster") == 2 }
    }

    func testAChatCoveringTheListNamesAnotherChatThatNeedsYou() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "open"), HermesSessionRow(id: "other")])]
        wire.active = [live("open", "working"), live("other", "working")]
        wire.holdsActive = true
        let list = makeList(wire, reconnectDelays: [.zero], statusPollInterval: .zero)
        defer { list.closeHermes(); wire.holdsActive = false; wire.release() }
        func reads() -> Int { wire.requested.filter { $0.method == "session.active_list" }.count }

        await list.openHermes()
        await waitUntil("first status read") { reads() == 1 }
        list.coverHermes(byChat: owned("open"))
        wire.release()
        await waitUntil("still reading while another chat works") { reads() == 2 }
        XCTAssertNil(list.sessionNeedingYou)

        wire.active = [live("open", "waiting"), live("other", "waiting")]
        wire.release()
        await waitUntil("the other chat needs you") { list.sessionNeedingYou?.sessionId == "other" }

        await waitUntil("next status read") { reads() == 3 }
        wire.active = [live("open", "working")]
        wire.release()
        await waitUntil("the other chat settled") { list.sessionNeedingYou == nil }
        await Task.yield(); await Task.yield()
        XCTAssertEqual(reads(), 3, "only the open chat works, so the covered list stops reading")
    }

    func testCoveredStatusWatchRecoversAfterDisconnectAndBackgroundReturn() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "open"), HermesSessionRow(id: "other")])]
        wire.active = [live("open", "working"), live("other", "working")]
        wire.holdsActive = true
        let list = makeList(wire, reconnectDelays: [.zero], statusPollInterval: .zero)
        defer { list.closeHermes(); wire.holdsActive = false; wire.release() }
        func activeReads() -> Int { wire.requested.filter { $0.method == "session.active_list" }.count }
        func listReads() -> Int { wire.requested.filter { $0.method == "session.list" }.count }

        await list.openHermes()
        await waitUntil("first status read") { activeReads() == 1 }
        let initialListReads = listReads()
        wire.release()
        await waitUntil("working states loaded") { list.states()["other"] == .working }
        list.coverHermes(byChat: owned("open"))

        wire.active = [live("open", "working"), live("other", "waiting")]
        wire.holdsActive = false
        wire.onDisconnect?(BotFailure.transport)
        await waitUntil("covered reconnect polls and shows banner") { list.sessionNeedingYou?.sessionId == "other" }
        XCTAssertEqual(listReads(), initialListReads)

        list.closeHermes()
        XCTAssertNil(list.sessionNeedingYou)
        wire.active = [live("open", "working"), live("other", "waiting")]
        await list.resumeCoveredHermes(byChat: owned("open"))
        await waitUntil("foreground return restores covered banner") { list.sessionNeedingYou?.sessionId == "other" }
        XCTAssertEqual(listReads(), initialListReads)

        wire.onDisconnect?(BotFailure.transport)
        list.closeHermes()
        XCTAssertTrue(list.states().isEmpty)
        wire.active = [live("open", "working"), live("other", "waiting")]
        await list.resumeCoveredHermes(byChat: owned("open"))
        await waitUntil("foreground return after stale disconnect restores covered banner") {
            list.sessionNeedingYou?.sessionId == "other"
        }
        XCTAssertEqual(listReads(), initialListReads)
        XCTAssertEqual(list.sessionNeedingYou(excluding: owned("open"))?.sessionId, "other")
        XCTAssertNil(list.sessionNeedingYou(excluding: owned("other")))
    }

    func testAHostWithoutTheRosterShowsOnlyTheActiveListStates() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a"), HermesSessionRow(id: "b")])]
        wire.active = [live("a", "working"), live("b", "idle")]
        wire.roster["default"] = [rosterEntry("b", background: 1)]
        let list = makeList(wire)
        defer { list.closeHermes() }
        func state(_ id: String) -> SessionRowAttentionState? {
            list.sessions.first { $0.sessionId == id }.flatMap { list.attentionState(for: $0) }
        }
        func count(_ method: String) -> Int { wire.requested.filter { $0.method == method }.count }

        await list.openHermes()
        await waitUntil("roster read") { state("b") == .working }

        wire.lacksRoster = true
        wire.emit("sessions.changed")
        await waitUntil("roster refused") { state("b") == nil }
        XCTAssertEqual(state("a"), .working)
        XCTAssertEqual(count("subagent.roster"), 2)

        wire.emit("sessions.changed")
        await waitUntil("list read again") { count("session.active_list") == 3 }
        XCTAssertEqual(count("subagent.roster"), 2)
        XCTAssertNil(state("b"))
    }

    func testProviderMissingFollowsTheHostsSetupStatus() async {
        let wire = HermesSessionListWire()
        let list = makeList(wire)
        defer { list.closeHermes() }
        func reads() -> Int { wire.requested.filter { $0.method == "setup.status" }.count }
        func refresh(_ reply: BotJSON, refused: Bool = false, missing: Bool) async {
            wire.setup["default"] = reply
            wire.lacksSetup = refused
            await list.refreshHermes()
            await waitUntil("setup read") { list.providerMissing == missing }
        }
        let unconfigured = BotJSON.object(["provider_configured": .bool(false)])

        wire.setup["default"] = unconfigured
        await list.openHermes()
        await waitUntil("no provider") { list.providerMissing }
        XCTAssertEqual(wire.requested.last { $0.method == "setup.status" }?.profile, "default")
        await refresh(.object(["provider_configured": .bool(true)]), missing: false)
        await refresh(unconfigured, missing: true)
        await refresh(.object([:]), missing: false)
        await refresh(unconfigured, missing: true)
        await refresh(unconfigured, refused: true, missing: false)

        let refusedReads = reads()
        await list.refreshHermes()
        XCTAssertEqual(reads(), refusedReads)
        XCTAssertFalse(list.providerMissing)
    }

    func testASetupReplyForTheProfileTheListLeftIsDropped() async {
        let wire = HermesSessionListWire()
        wire.setup = ["default": .object(["provider_configured": .bool(true)]),
                      "research": .object(["provider_configured": .bool(false)])]
        wire.holdsSetup = ["default"]
        let list = makeList(wire)
        defer { list.closeHermes() }

        await list.openHermes()
        await waitUntil("default read parked") { wire.requested.contains { $0.method == "setup.status" && $0.profile == "default" } }
        await list.selectHermesProfile("research")
        await waitUntil("research has no provider") { list.providerMissing }
        wire.releaseSetup()
        await waitUntil("default answered late") { wire.answeredSetups == 2 }
        XCTAssertTrue(list.providerMissing)
    }

    func testHostIdleCheckReadsTheHostFresh() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire)
        let notLive = await list.hermesHostIsIdle()
        XCTAssertNil(notLive)

        await list.openHermes()
        wire.active = [live("a", "idle")]
        let idle = await list.hermesHostIsIdle()
        XCTAssertEqual(idle, true)
        wire.active = [live("elsewhere", "working")]
        let busy = await list.hermesHostIsIdle()
        XCTAssertEqual(busy, false)
        wire.active = [live("a", "paused")]
        let unknown = await list.hermesHostIsIdle()
        XCTAssertEqual(unknown, false, "a status the app doesn't know is not idle")
    }

    func testWaitingRowsLiftIntoNeedsYouUntilAnswered() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([
            HermesSessionRow(id: "pinned-idle", title: "Row", lastActive: 1, pinned: true),
            HermesSessionRow(id: "pinned-waiting", title: "Row", lastActive: 2, pinned: true),
            HermesSessionRow(id: "working", title: "Row", lastActive: 5),
            HermesSessionRow(id: "waiting", title: "Row", lastActive: 4),
            HermesSessionRow(id: "idle", title: "Row", lastActive: 3)
        ])]
        wire.scheduledPages = ["default": [0: HermesSessionPage(rows: [HermesSessionRow(id: "job", source: "cron")], total: 1)]]
        wire.projectTree = launchLane(sessionIDs: ["waiting", "idle"])
        wire.active = [live("pinned-waiting", "waiting"), live("working", "working"), live("waiting", "waiting"), live("job", "waiting")]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("states read") { list.states()["waiting"] == .input }
        func ids(_ rows: [SessionSummary]) -> [String] { rows.compactMap(\.sessionId) }

        let groups = list.scheduledSessionGroups(searchText: "", selectedProjectID: nil)
        XCTAssertEqual(ids(groups.needsYou), ["pinned-waiting", "waiting"])
        XCTAssertEqual(ids(groups.ordinary), ["pinned-idle", "working", "idle"])
        XCTAssertEqual(ids(list.scheduledSessionGroups(searchText: "", selectedProjectID: "p_1").needsYou), ["waiting"])
        XCTAssertEqual(list.scheduledSessionGroups(searchText: "row", selectedProjectID: nil).needsYou, [], "a search keeps list order")

        wire.active = [live("working", "working")]
        wire.emit("sessions.changed")
        await waitUntil("answered") { list.states()["waiting"] == nil }
        XCTAssertEqual(ids(list.scheduledSessionGroups(searchText: "", selectedProjectID: nil).ordinary),
                       ["pinned-waiting", "pinned-idle", "working", "waiting", "idle"])
    }

    func testHidingCliAndMessagingSessionsDropsChippedRows() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([
            HermesSessionRow(id: "cli", title: "Row", lastActive: 3, source: "cli"),
            HermesSessionRow(id: "telegram", title: "Row", lastActive: 2, source: "telegram"),
            HermesSessionRow(id: "hermex", title: "Row", lastActive: 1, source: "gui")
        ])]
        wire.active = [live("telegram", "waiting")]
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        await waitUntil("states read") { !list.states().isEmpty }
        var hidden = AutomatedSessionVisibility.showAll
        hidden.showsCli = false

        let groups = list.scheduledSessionGroups(searchText: "", selectedProjectID: nil, automatedVisibility: hidden)

        XCTAssertEqual(groups.needsYou, [])
        XCTAssertEqual(groups.ordinary.compactMap(\.sessionId), ["hermex"])
    }

    func testSessionsChangedBurstsReadOnceAndQueueOneMore() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "First")])]
        let list = makeList(wire)
        await list.openHermes()

        wire.holdsPages = true
        for _ in 0..<3 { wire.emit("sessions.changed") }
        await waitUntil("burst read parked") { wire.pageReads.count == 2 }
        for _ in 0..<3 { wire.emit("sessions.changed") }
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "Latest")])]
        wire.holdsPages = false
        wire.release()
        await waitUntil("trailing read applied") { list.sessions.first?.title == "Latest" }

        XCTAssertEqual(wire.pageReads.count, 3, "open, the burst's read and exactly one more")
    }

    func testOnlyTheNewestReadApplies() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "Old")])]
        let list = makeList(wire)
        await list.openHermes()

        wire.holdsPages = true
        wire.emit("sessions.changed")
        await waitUntil("stale read parked") { wire.pageReads.count == 2 }
        wire.holdsPages = false
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "New")])]
        await list.openHermes()
        XCTAssertEqual(list.sessions.first?.title, "New")

        wire.release()
        await waitUntil("stale read answered") { wire.answeredPages == 3 }
        XCTAssertEqual(list.sessions.first?.title, "New")
    }

    func testOnlyALostSocketReconnects() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire, reconnectDelays: [.zero])
        await list.openHermes()

        wire.onDisconnect?(BotFailure.transport)
        await waitUntil("reconnected") { wire.connects == 2 }
        XCTAssertNil(list.sessionLoadError)

        wire.onDisconnect?(BotFailure.outdated("0.20.0"))
        XCTAssertFalse(list.isHermesConnected)
        XCTAssertEqual(list.sessionLoadError as? BotFailure, .outdated("0.20.0"))
        XCTAssertEqual(list.sessions.map(\.sessionId), ["a"], "the rows stay")
    }

    func testALostSocketKeepsTheLastKnownStatesUntilTheHostAnswersAgain() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        wire.active = [live("a", "working")]
        let list = makeList(wire)
        await list.openHermes()
        await waitUntil("states read") { !list.states().isEmpty }

        wire.onDisconnect?(BotFailure.transport)
        XCTAssertTrue(list.isHermesReconnecting)
        XCTAssertEqual(list.states(), ["a": .working], "the last known states stay")
        XCTAssertFalse(list.hermesStaleProfiles.isEmpty)

        wire.holdsActive = true
        wire.active = [live("a", "waiting")]
        list.reconnectNow()
        await waitUntil("rows read") { wire.connects == 2 && !list.isHermesReconnecting }
        XCTAssertFalse(list.hermesStaleProfiles.isEmpty, "rows vouch for no run")
        wire.holdsActive = false
        wire.release()
        await waitUntil("the waiting state shows") { list.states() == ["a": .input] }
        XCTAssertTrue(list.hermesStaleProfiles.isEmpty)

        wire.onDisconnect?(BotFailure.outdated("0.20.0"))
        XCTAssertEqual(list.states(), [:], "a refusal leaves nothing to reconnect to")
    }

    func testAFailedReadAfterAReconnectRecoversAsALostSocket() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        wire.active = [live("a", "working")]
        let list = makeList(wire)
        await list.openHermes()
        await waitUntil("states read") { !list.states().isEmpty }

        wire.onDisconnect?(BotFailure.transport)
        wire.pageFailure = .rejected(503)
        list.reconnectNow()
        await waitUntil("the read failed") { wire.connects == 2 && wire.closes == 2 }
        XCTAssertTrue(list.isHermesReconnecting)

        wire.pageFailure = .rejected(403)
        list.reconnectNow()
        await waitUntil("reconnected and refused") { wire.connects == 3 && !list.isHermesReconnecting }
        XCTAssertEqual(list.states(), [:])
        XCTAssertNotNil(list.hermesRefusalOverRows, "the refusal shows over the rows")
    }

    func testAnOfflinePathMarksTheStatesStaleBeforeTheSocketDrops() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        wire.active = [live("a", "working")]
        var online = true
        let list = makeList(wire, isNetworkAvailable: { online })
        await list.openHermes()
        await waitUntil("states read") { !list.states().isEmpty }

        online = false
        list.networkPathDidChange()
        XCTAssertEqual(list.states(), ["a": .working])
        XCTAssertFalse(list.hermesStaleProfiles.isEmpty)
        XCTAssertEqual(HomeConnectionStatus(list.hermesConnection, isOnline: false), .offline)
    }

    func testALostListReconnectsAtOnceWhenTheNetworkReturns() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        var online = true
        let list = makeList(wire, isNetworkAvailable: { online })
        await list.openHermes()

        wire.onDisconnect?(BotFailure.transport)
        online = false
        list.networkPathDidChange()
        online = true
        list.networkPathDidChange()
        await waitUntil("reconnected") { wire.connects == 2 }

        online = false
        wire.onDisconnect?(BotFailure.transport)
        list.pauseHermes()
        online = true
        list.networkPathDidChange()
        await Task.yield(); await Task.yield()
        XCTAssertEqual(wire.connects, 2, "a list a chat covers stays down")
        XCTAssertEqual(list.sessions.map(\.sessionId), ["a"], "the rows stay")
    }

    func testAClientThatLeftTheSocketReconnects() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "Old")])]
        let list = makeList(wire, reconnectDelays: [.zero])
        await list.openHermes()

        wire.pageFailure = .stale
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a", title: "New")])]
        await list.openHermes()
        await waitUntil("reconnected and read") { list.sessions.first?.title == "New" }

        XCTAssertEqual(wire.connects, 2)
    }

    func testSwitchingProfileListsItsSessionsAndSavesThePick() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([HermesSessionRow(id: "d")])], "research": [0: page([HermesSessionRow(id: "r")])]]
        let list = makeList(wire)
        await list.openHermes()
        XCTAssertEqual(list.hermesProfiles, ["default", "research"])

        await list.selectHermesProfile("research")

        XCTAssertEqual(list.hermesProfile, "research")
        XCTAssertEqual(list.sessions.map(\.sessionId), ["r"])
        XCTAssertEqual(wire.requested.last { $0.method == "session.most_recent" }?.profile, "research",
                       "the host watches the new Profile's store")
        XCTAssertEqual(defaults.string(forKey: HermesProfilePreference.key(for: server)), "research",
                       "the composer's Profile chip shares the pick")
    }

    func testARemovedProfileMovesToTheHostsCurrentProfile() async {
        let wire = HermesSessionListWire()
        wire.removed = ["gone"]
        wire.current = "research"
        wire.pages = ["research": [0: page([HermesSessionRow(id: "r")])]]
        HermesProfilePreference.save("gone", for: server, in: defaults)
        let list = makeList(wire, profile: "gone")

        await list.openHermes()

        XCTAssertEqual(list.hermesProfile, "research")
        XCTAssertEqual(list.sessions.map(\.sessionId), ["r"])
        XCTAssertNil(list.errorMessage)
        XCTAssertNil(defaults.string(forKey: HermesProfilePreference.key(for: server)))
    }

    func testAllProfilesListsEveryProfileUntilOneIsPicked() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([HermesSessionRow(id: "d", lastActive: 1)])],
                      "research": [0: page([HermesSessionRow(id: "r", lastActive: 2)])]]
        let list = makeList(wire)
        await list.openHermes()

        await list.showAllHermesProfiles()

        XCTAssertEqual(list.visibleSessions(searchText: "", selectedProjectID: nil).map { "\($0.sessionId!)@\($0.profile!)" },
                       ["r@research", "d@default"])
        XCTAssertEqual(Set(wire.requested.filter { $0.method == "session.most_recent" }.compactMap(\.profile)), ["default", "research"])
        XCTAssertTrue(HermesProfilePreference.showsAllProfiles(for: server, in: defaults))
        XCTAssertEqual(list.hermesProfile, "default", "New Session still opens in the pick")

        await list.selectHermesProfile("research")

        XCTAssertFalse(list.hermesShowsAllProfiles)
        XCTAssertEqual(list.sessions.map(\.sessionId), ["r"])
        XCTAssertFalse(HermesProfilePreference.showsAllProfiles(for: server, in: defaults))
    }

    func testABurstOfProjectChangesReadsTheLanesOnceAndNothingForAllProfiles() async {
        let wire = HermesSessionListWire()
        wire.projectTree = .object(["projects": .array([])])
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()
        func laneReads() -> Int { wire.requested.filter { $0.method == "projects.tree" }.count }
        XCTAssertEqual(laneReads(), 1)

        wire.projectTree = launchLane(sessionIDs: [])
        wire.emit("projects.changed")
        wire.emit("projects.changed")
        wire.emit("projects.changed")
        await waitUntil("the new lane shows") { list.projects.map(\.name) == ["Launch"] }
        XCTAssertEqual(laneReads(), 2)

        await list.showAllHermesProfiles()
        let reads = laneReads(), pageReads = wire.pageReads.count
        wire.emit("projects.changed")
        wire.emit("sessions.changed")
        await waitUntil("the list read its change") { wire.pageReads.count > pageReads }
        XCTAssertEqual(laneReads(), reads)
    }

    func testAChangeInAnotherProfileReadsNothing() async {
        let wire = HermesSessionListWire()
        let list = makeList(wire)
        defer { list.closeHermes() }
        await list.openHermes()

        wire.emit("sessions.changed", profiles: ["research"])
        for reads in 2...3 {
            wire.emit("projects.changed")
            await waitUntil("a later event was read") { wire.requested.filter { $0.method == "projects.tree" }.count >= reads }
        }
        XCTAssertEqual(wire.pageReads.count, 1)

        wire.emit("sessions.changed", profiles: ["default", "research"])
        await waitUntil("its own Profile's change was read") { wire.pageReads.count == 2 }
    }

    func testAChangeSoonAfterAnotherReadsOnlyLiveStatesUntilAReturnFromAChat() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "turn"), HermesSessionRow(id: "background")])]
        let list = makeList(wire, changeSpacing: .seconds(3600))
        defer { list.closeHermes(); wire.holdsApprovals = false; wire.release() }
        func setWork(_ ids: [String]) {
            wire.active = ids.contains("turn") ? [live("turn", "working")] : []
            wire.roster["default"] = ids.contains("background") ? [rosterEntry("background", background: 1)] : []
        }
        func shows(_ ids: [String]) async {
            await waitUntil("\(ids) working") {
                list.sessions.filter { list.attentionState(for: $0) == .working }.compactMap(\.sessionId) == ids
            }
        }

        setWork(["turn", "background"])
        await list.openHermes()
        await shows(["turn", "background"])
        setWork([])
        wire.emit("sessions.changed")
        await shows([])
        XCTAssertEqual(wire.pageReads.count, 2)

        for working in [["turn", "background"], ["background"], []] {
            setWork(working)
            wire.emit("sessions.changed")
            await shows(working)
        }

        setWork(["background"])
        wire.active = [live("turn", "waiting")]
        wire.approvals["runtime-turn"] = [.object(["request_id": .string("r1")])]
        wire.holdsApprovals = true
        wire.emit("sessions.changed")
        await shows(["background"])
        await waitUntil("its approval is being checked") { wire.requested.contains { $0.method == "approval.pending" } }
        wire.emit("sessions.changed")
        wire.release()
        await waitUntil("the next change left that check alone") { list.states()["turn"] == .approval }
        XCTAssertEqual(wire.pageReads.count, 2)

        list.noteHermesReturn(from: "turn")
        await waitUntil("the return was read") { wire.pageReads.count == 3 }
    }

    func testNewSessionStartsInTheSelectedLanesFolderUntilAllProfiles() async {
        let wire = HermesSessionListWire()
        wire.projectTree = launchLane(sessionIDs: [])
        let list = makeList(wire)
        await list.openHermes()

        XCTAssertEqual(list.hermesNewSessionFolder(lane: "p_1"), "/launch")
        XCTAssertNil(list.hermesNewSessionFolder(lane: nil))

        await list.showAllHermesProfiles()

        XCTAssertNil(list.hermesNewSessionFolder(lane: "p_1"))
    }

    func testAllProfilesHoldsBackOlderRowsUntilTheNextPagesAreIn() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page(rows(0..<100)), 100: page(rows(100..<110))],
                      "research": [0: page([HermesSessionRow(id: "new", lastActive: 20_000),
                                            HermesSessionRow(id: "old", lastActive: 1),
                                            HermesSessionRow(id: "pinned", lastActive: 0, pinned: true)])]]
        HermesProfilePreference.saveShowsAllProfiles(true, for: server, in: defaults)
        let list = makeList(wire)

        await list.openHermes()

        var shown = Set(list.sessions.compactMap(\.sessionId))
        XCTAssertTrue(shown.isSuperset(of: ["new", "pinned"]))
        XCTAssertFalse(shown.contains("old"), "the default Profile's next page may hold newer rows")
        XCTAssertEqual(shown.count, 102)
        XCTAssertTrue(list.hasMoreSessions)

        await list.loadMoreHermesSessions()

        shown = Set(list.sessions.compactMap(\.sessionId))
        XCTAssertTrue(shown.contains("old"))
        XCTAssertEqual(shown.count, 113)
        XCTAssertFalse(list.hasMoreSessions)
        XCTAssertEqual(wire.pageReads.filter { $0.profile == "research" }.map(\.offset), [0])
    }

    func testRefreshingAllProfilesListsAProfileAddedElsewhere() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([HermesSessionRow(id: "d", lastActive: 1)])],
                      "research": [0: page([])], "ops": [0: page([HermesSessionRow(id: "o", lastActive: 3)])]]
        HermesProfilePreference.saveShowsAllProfiles(true, for: server, in: defaults)
        let list = makeList(wire)
        await list.openHermes()
        XCTAssertEqual(list.sessions.map(\.sessionId), ["d"])

        wire.profiles = ["default", "research", "ops"]
        await list.refreshHermes()

        XCTAssertEqual(Set(list.sessions.compactMap(\.sessionId)), ["d", "o"])
        XCTAssertEqual(wire.requested.last { $0.method == "session.most_recent" && $0.profile == "ops" }?.profile, "ops")
    }

    func testAllProfilesMovesOffAPickTheHostNoLongerHas() async {
        let wire = HermesSessionListWire()
        wire.current = "research"
        wire.pages = ["default": [0: page([])], "research": [0: page([])]]
        HermesProfilePreference.save("gone", for: server, in: defaults)
        HermesProfilePreference.saveShowsAllProfiles(true, for: server, in: defaults)
        let list = makeList(wire, profile: "gone")

        await list.openHermes()

        XCTAssertEqual(list.hermesProfile, "research")
        XCTAssertNil(defaults.string(forKey: HermesProfilePreference.key(for: server)))
        XCTAssertTrue(list.hermesShowsAllProfiles)
    }

    func testAListWithoutAProfileOpensOnTheHostsCurrentProfile() async {
        let wire = HermesSessionListWire()
        wire.current = "research"
        wire.pages = ["research": [0: page([HermesSessionRow(id: "r")])]]
        let list = makeList(wire, profile: nil)

        await list.openHermes()

        XCTAssertEqual(list.hermesProfile, "research")
        XCTAssertEqual(list.sessions.map(\.sessionId), ["r"])
    }

    func testAllProfilesSearchesEveryProfile() async {
        let wire = HermesSessionListWire()
        wire.pages = ["default": [0: page([])], "research": [0: page([])]]
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "far", title: "Nimbus plan"))]
        HermesProfilePreference.saveShowsAllProfiles(true, for: server, in: defaults)
        let list = makeList(wire)
        await list.openHermes()

        await list.searchSessions(query: "nimbus", debounceNanoseconds: 0)

        XCTAssertEqual(wire.searches.map(\.profile).sorted(), ["default", "research"])
        XCTAssertEqual(list.visibleSessions(searchText: "nimbus", selectedProjectID: nil).compactMap(\.sessionId), ["far"])
    }

    func testANewChatWaitsAgainAfterTheListLosesTheHost() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire)
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        let request = HermesNewChatDestination(server: server, profile: "research")
        let chat = { request.chat(on: entry, listed: list.hermesProfile, isLive: list.isHermesLive) }
        await list.openHermes()
        XCTAssertTrue(list.isHermesLive)

        list.closeHermes()
        XCTAssertFalse(list.isHermesLive)
        XCTAssertNil(chat(), "Held once the list closes its connection")
        await list.openHermes()
        XCTAssertEqual(chat()?.target, .new(profile: "research"))

        wire.onDisconnect?(BotFailure.transport)
        XCTAssertFalse(list.isHermesLive)
        XCTAssertNil(chat(), "Held once the list's socket drops")
        await list.openHermes()
        XCTAssertEqual(chat()?.target, .new(profile: "research"))
    }

    func testAHeldNewChatOverACachedChatOpensAfterTheListReadsAgain() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        wire.connectFailure = BotFailure.transport
        let list = makeList(wire)
        await list.openHermes()
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        var covers = HermesSessionListCovers()
        covers.chat = HermesSessionChat(server: server, connection: connection, target: .session(profile: "default", key: "a"))
        list.pauseHermes()
        let request = HermesNewChatDestination(server: server, profile: "research")

        XCTAssertFalse(covers.open(request, on: entry, listed: list.hermesProfile, isLive: list.isHermesLive))
        XCTAssertNil(covers.chat, "The cached chat closes before the list is live")

        wire.connectFailure = nil
        await list.openHermes()
        XCTAssertTrue(covers.open(request, on: entry, listed: list.hermesProfile, isLive: list.isHermesLive))
        XCTAssertEqual(covers.chat?.target, .new(profile: "research"))
    }

    func testAShareOverAChatTheBackgroundClosedOpensAfterTheListReadsAgain() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire)
        await list.openHermes()
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        var covers = HermesSessionListCovers()
        covers.chat = HermesSessionChat(server: server, connection: connection, target: .new(profile: "default"))
        list.pauseHermes()
        list.closeHermes()
        let share = SharedImportReservation(itemID: "item", reservationID: "reservation", createdAt: Date(),
                                            sharedImport: SharedImport(draft: "Read this", attachments: []))

        XCTAssertNil(covers.open(share, on: entry, listed: list.hermesProfile, isLive: list.isHermesLive))
        XCTAssertNil(covers.chat, "The covering chat closes before the list is live")

        await list.openHermes()
        guard case .chat(let chat)? = covers.open(share, on: entry, listed: list.hermesProfile,
                                                   isLive: list.isHermesLive) else {
            return XCTFail("The share opens a new session once the list reads the host")
        }
        XCTAssertEqual(chat.target, .new(profile: "default"))
    }

    func testAShortcutsProfileDeletedWhileAChatCoveredTheListIsReportedMissing() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([HermesSessionRow(id: "a")])]
        let list = makeList(wire)
        await list.openHermes()
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        var covers = HermesSessionListCovers()
        covers.chat = HermesSessionChat(server: server, connection: connection, target: .session(profile: "default", key: "a"))
        list.pauseHermes()
        wire.profiles = ["default"]
        let share = SharedImportReservation(
            itemID: "shortcut-1", reservationID: "reservation", createdAt: Date(),
            sharedImport: SharedImport(draft: "Hi", attachments: [],
                                       shortcut: SharedShortcutDestination(server: server, profile: "research"))
        )

        guard case .chat(let chat)? = covers.open(share, on: entry, listed: list.hermesProfile, isLive: list.isHermesLive) else {
            return XCTFail("The paused list is still live")
        }
        let confirmed = await share.confirmingProfile(of: chat, readProfiles: list.readHostProfiles)
        XCTAssertEqual(confirmed, .missingProfile("research"))
    }

    func testAShortcutTextHeldPastItsLifetimeOpensNoChat() {
        let entry = HermesSessionListEntry(server: server, connection: connection, profile: "default")
        var covers = HermesSessionListCovers()
        let share = SharedImportReservation(
            itemID: "shortcut-1", reservationID: "reservation",
            createdAt: Date().addingTimeInterval(-HermesShareDraft.shortcutTextLifetime - 60),
            sharedImport: SharedImport(draft: "Hi", attachments: [], shortcut: SharedShortcutDestination(server: server, profile: nil))
        )

        XCTAssertEqual(covers.open(share, on: entry, listed: "default", isLive: true), .nothing)
    }

    private func launchLane(sessionIDs: [String]) -> BotJSON {
        .object(["projects": .array([.object([
            "id": .string("p_1"), "label": .string("Launch"), "path": .string("/launch"), "isAuto": .bool(false),
            "isNoProject": .bool(false), "sessionCount": .number(Double(sessionIDs.count)),
            "sessionIds": .array(sessionIDs.map { .string($0) })
        ])])])
    }

    func testTheStatusFiltersKeepOnlyMatchingRowsInTheLane() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page([
            HermesSessionRow(id: "a", lastActive: 5, pinned: true, unread: true), HermesSessionRow(id: "b", lastActive: 4, unread: false),
            HermesSessionRow(id: "c", lastActive: 3, unread: true), HermesSessionRow(id: "tip", lastActive: 2, lineageRootID: "root"),
        ])]
        wire.projectTree = launchLane(sessionIDs: ["a", "b", "tip"])
        wire.active = [live("b", "streaming"), live("c", "streaming")]
        let list = makeList(wire)
        await list.openHermes()
        await waitUntil("states read") { !list.states().isEmpty }
        func ids(_ filter: HermesSessionStatusFilter, drafts: Set<ChatDraftStore.DraftRow> = []) -> [String] {
            list.visibleSessions(searchText: "", selectedProjectID: "p_1", statusFilter: filter, draftRows: drafts)
                .compactMap(\.sessionId)
        }

        XCTAssertEqual(ids(.unread), ["a"], "c is unread but outside the lane")
        XCTAssertEqual(ids(.working), ["b"])
        XCTAssertEqual(ids(.pinned), ["a"])
        XCTAssertEqual(ids(.draft, drafts: [.init(profile: "default", key: "root"), .init(profile: "research", key: "a")]), ["tip"])
        XCTAssertEqual(ids(.all), ["a", "b", "tip"])
    }

    func testMarkAllAsReadWritesOnlyTheScopesUnreadRowsAndCountsWhatTheHostTook() async throws {
        let wire = HermesSessionListWire()
        wire.pages = [
            "default": [0: page([
                HermesSessionRow(id: "a", lastActive: 6, unread: true), HermesSessionRow(id: "b", lastActive: 5, unread: true),
                HermesSessionRow(id: "seen", lastActive: 4, unread: false), HermesSessionRow(id: "out", lastActive: 3, unread: true),
            ])],
            "research": [0: page([HermesSessionRow(id: "elsewhere", lastActive: 9, unread: true)])],
        ]
        wire.projectTree = launchLane(sessionIDs: ["a", "b", "seen"])
        wire.failingUnreadKeys = ["b"]
        let list = makeList(wire)
        await list.openHermes()
        let rows = list.unreadRowsInScope(selectedProjectID: "p_1")
        XCTAssertEqual(Set(rows.compactMap(\.sessionId)), ["a", "b"])

        let marked = await list.markAllHermesRead(rows: rows)

        XCTAssertEqual(marked, 1)
        XCTAssertEqual(Set(wire.unreadWrites), [.init(key: "a", profile: "default", unread: false),
                                                .init(key: "b", profile: "default", unread: false)])
        let state = Dictionary(uniqueKeysWithValues: list.sessions.map { ($0.sessionId!, list.isUnread($0)) })
        XCTAssertEqual(state, ["a": false, "b": true, "seen": false, "out": true])
    }

    func testMarkAllAsReadIgnoresARepeatWhileItsWritesAreOut() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: page((0..<6).map { HermesSessionRow(id: "u\($0)", lastActive: Double(10 - $0), unread: true) })]
        let list = makeList(wire)
        await list.openHermes()
        wire.holdsUnread = true
        let rows = list.unreadRowsInScope(selectedProjectID: nil)

        let first = Task { await list.markAllHermesRead(rows: rows) }
        await waitUntil("four writes out") { wire.unreadWrites.count == 4 }
        let second = Task { await list.markAllHermesRead(rows: list.unreadRowsInScope(selectedProjectID: nil)) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(wire.unreadWrites.count, 4)

        wire.holdsUnread = false
        wire.release()
        let firstMarked = await first.value
        let secondMarked = await second.value

        XCTAssertEqual(firstMarked, 6)
        XCTAssertEqual(secondMarked, 0)
        XCTAssertEqual(wire.unreadWrites.count, 6, "no row is written twice")
    }

    private func page(_ rows: [HermesSessionRow]) -> HermesSessionPage { HermesSessionPage(rows: rows) }

    private func rows(_ range: Range<Int>) -> [HermesSessionRow] {
        range.map { HermesSessionRow(id: "s\($0)", lastActive: Double(10_000 - $0)) }
    }

    private func rosterEntry(_ id: String, subagents: Int = 0, background: Int = 0) -> BotJSON {
        .object(["session_id": .string(id), "subagents": .number(Double(subagents)), "background": .number(Double(background))])
    }

    private func live(_ key: String, _ status: String, runtime: String? = nil) -> BotJSON {
        .object(["id": .string(runtime ?? "runtime-" + key), "session_key": .string(key), "status": .string(status),
                 "last_active": .number(100), "started_at": .number(90), "message_count": .number(2),
                 "model": .string("m"), "preview": .string(""), "title": .string(""), "current": .bool(false)])
    }
}

@MainActor final class HermesSessionSearchTests: HermesSessionListTestCase {
    func testTheSearchAsksForTheQueryInTheListedProfile() throws {
        let request = try HermesREST.sessionSearch(query: "c++ nimb", profile: "research")
            .request(base: URL(string: "https://hermes.example/base")!)

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/base/api/sessions/search")
        XCTAssertEqual(request.url?.query, "q=c%2B%2B%20nimb&profile=research&limit=50&exclude_sources=cron,kanban,oneshot,subagent,tool")
        XCTAssertThrowsError(try HermesREST.sessionSearch(query: "", profile: "research").request(base: server))
        XCTAssertThrowsError(try HermesREST.sessionSearch(query: "nimb", profile: "").request(base: server))
    }

    func testResultsReadAsRowsWithTheirSnippetsAndRecency() throws {
        let reply = Data(#"""
        {"results": [
          {"snippet": "Plan the >>>Nimbus<<< cloud migration", "role": "user", "source": "cli", "model": "hermex-stub",
           "session_started": 1791400926.3, "last_active": 1791400927.2, "session_id": "tip", "lineage_root": "root",
           "profile": "default", "id": "tip", "title": null, "started_at": 1791400926.3, "message_count": 4,
           "preview": "Plan the Nimbus cloud migration", "parent_session_id": null, "archived": false},
          {"snippet": "Draft release notes", "role": null, "session_started": 1791400930.9, "last_active": 1791400931.6,
           "session_id": "20261007_152208_588bfb", "lineage_root": "20261007_152208_588bfb", "profile": "default",
           "title": "Release notes", "archived": true},
          {"snippet": "the >>>nimbus<<< cluster", "role": "assistant", "session_started": 1791400900, "last_active": null,
           "session_id": "orphan", "lineage_root": "orphan", "profile": "default"},
          {"snippet": "no id", "role": "user"}
        ]}
        """#.utf8)

        let results = try JSONDecoder().decode(HermesSessionSearch.self, from: reply).results

        XCTAssertEqual(results.map(\.row.id), ["tip", "20261007_152208_588bfb", "orphan"])
        XCTAssertEqual(results.map(\.row.identity), ["root", "20261007_152208_588bfb", "orphan"])
        XCTAssertEqual(results.map(\.snippet), ["Plan the >>>Nimbus<<< cloud migration", nil, "the >>>nimbus<<< cluster"])
        XCTAssertEqual(results.map(\.row.lastActive), [1_791_400_927.2, 1_791_400_931.6, 1_791_400_900])
        XCTAssertEqual(results.map(\.row.archived), [false, true, nil])
        XCTAssertEqual(results[0].row.preview, "Plan the Nimbus cloud migration")
        XCTAssertEqual(results[0].row.messageCount, 4)
    }

    func testHostMatchesMergeByLineageRootWithTheLoadedRows() async {
        let wire = HermesSessionListWire()
        wire.pages["default"] = [0: HermesSessionPage(rows: [
            HermesSessionRow(id: "plan", title: "Nimbus plan", lastActive: 30),
            HermesSessionRow(id: "tip", title: "Deploy notes", lastActive: 20, pinned: true, unread: true, lineageRootID: "root"),
            HermesSessionRow(id: "lunch", title: "Lunch", lastActive: 10)
        ])]
        wire.searchResults = [
            HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "Old chat", lastActive: 1, profile: "default",
                                                            lineageRootID: "old"), snippet: "the >>>nimbus<<< cluster"),
            HermesSessionSearchResult(row: HermesSessionRow(id: "tip", title: "Deploy notes", profile: "default", lineageRootID: "root"),
                                      snippet: ">>>Nimbus<<< rollout", role: "user"),
            HermesSessionSearchResult(row: HermesSessionRow(id: "plan", title: "Nimbus plan", profile: "default", lineageRootID: "plan"))
        ]
        let list = makeList(wire)
        await list.openHermes()

        XCTAssertEqual(list.visibleSessions(searchText: "nimbus", selectedProjectID: nil).compactMap(\.sessionId), ["plan"],
                       "the loaded rows filter before the host answers")
        await list.searchSessions(query: " Nimbus ", debounceNanoseconds: 0)

        let shown = list.visibleSessions(searchText: "Nimbus", selectedProjectID: nil)
        XCTAssertEqual(shown.compactMap(\.sessionId), ["plan", "old", "tip"])
        XCTAssertEqual(wire.searches.map(\.query), ["nimbus"])
        XCTAssertEqual(wire.searches.map(\.profile), ["default"])
        let tip = shown[2]
        XCTAssertEqual(tip.pinned, true)
        XCTAssertTrue(list.isUnread(tip))
        XCTAssertEqual(list.searchExcerpt(for: tip, searchText: "Nimbus")?.text, "Nimbus rollout")
        XCTAssertEqual(list.searchExcerpt(for: tip, searchText: "Nimbus")?.isFromUser, true)
        XCTAssertEqual(list.searchExcerpt(for: tip, searchText: "Nimbus")?.searchTerm, "Nimbus")
        XCTAssertEqual(list.searchExcerpt(for: shown[1], searchText: "Nimbus")?.text, "the nimbus cluster")
        XCTAssertNil(list.searchExcerpt(for: shown[0], searchText: "Nimbus"), "an id or title match has no excerpt")
        XCTAssertNil(list.searchExcerpt(for: tip, searchText: "rollout"), "another screen's query shows none")
    }

    func testArchivedAndBotChatMatchesAreLabeledAndRouted() async throws {
        let wire = HermesSessionListWire()
        wire.searchResults = [
            HermesSessionSearchResult(row: HermesSessionRow(id: "gone", title: "Old launch", archived: true, profile: "default")),
            HermesSessionSearchResult(row: HermesSessionRow(id: "bot", title: "Bot Chat", hidden: true, profile: "default"))
        ]
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "launch", debounceNanoseconds: 0)

        let shown = list.visibleSessions(searchText: "launch", selectedProjectID: nil)
        let archived = try XCTUnwrap(shown.first { $0.sessionId == "gone" })
        XCTAssertTrue(SessionRowView.accessibilityStateLabels(for: archived, isViewingCachedData: false, labelsArchived: true)
            .contains("Archived"))
        XCTAssertFalse(SessionRowView.accessibilityStateLabels(for: archived, isViewingCachedData: false).contains("Archived"),
                       "the Archived screen's rows go unlabeled")
        XCTAssertEqual(archived.hermesTarget(listedIn: "default"), .session(profile: "default", key: "gone"))
        XCTAssertNil(archived.hermesBot(on: server, connectionID: connection.id))
        XCTAssertTrue(SessionRowActionPolicy.offersMutationActions(for: archived))
        XCTAssertFalse(SessionRowActionPolicy.offersArchive(for: archived), "the Archived screen restores it")

        let bot = try XCTUnwrap(shown.first { $0.sessionId == "bot" })
        XCTAssertEqual(SessionRowView.displayTitle(for: bot), "Bot Chat · default")
        XCTAssertEqual(bot.hermesBot(on: server, connectionID: connection.id),
                       BotDestination(server: server, connectionID: connection.id, profile: "default"))
        XCTAssertFalse(SessionRowActionPolicy.offersMutationActions(for: bot), "pinning would unhide it")
        XCTAssertFalse(list.canToggleUnread(bot), "the Bots inbox keeps its own read mark")
        XCTAssertTrue(list.canToggleUnread(archived))
    }

    func testARoomSessionIsNeverASearchMatch() throws {
        let reply = """
        {"results": [
          {"session_id": "room", "title": "Group: room-1", "snippet": ">>>nimbus<<<", "role": "user"},
          {"session_id": "desktop-room", "title": "Group: Launch · Ops", "snippet": ">>>nimbus<<<", "role": "assistant"},
          {"session_id": "bot", "title": "Bot Chat", "snippet": ">>>nimbus<<<", "role": "assistant"},
          {"session_id": "plan", "title": "Plan", "snippet": ">>>nimbus<<<", "role": "user"}
        ]}
        """
        let search = try JSONDecoder().decode(HermesSessionSearch.self, from: Data(reply.utf8))
        XCTAssertEqual(search.results.map(\.row.id), ["bot", "plan"])
    }

    func testAMatchChangedHereShowsTheChange() async throws {
        let wire = HermesSessionListWire()
        wire.searchResults = ["gone", "old", "draft"].map { id in
            HermesSessionSearchResult(row: HermesSessionRow(id: id, title: "Plan \(id)", profile: "default"), snippet: ">>>nimbus<<<")
        }
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "nimbus", debounceNanoseconds: 0)
        let shown = list.visibleSessions(searchText: "nimbus", selectedProjectID: nil)
        XCTAssertEqual(shown.compactMap(\.sessionId), ["gone", "old", "draft"])

        let deleted = await list.delete(shown[0])
        let archived = await list.archive(shown[1])
        let renamed = await list.rename(shown[2], to: "Nimbus draft")

        XCTAssertEqual([deleted, archived, renamed], [true, true, true])
        XCTAssertEqual(wire.changes, [.archived(true), .title("Nimbus draft")])
        let after = list.visibleSessions(searchText: "nimbus", selectedProjectID: nil)
        XCTAssertEqual(after.compactMap(\.sessionId), ["old", "draft"])
        XCTAssertEqual(after.map(\.archived), [true, nil])
        XCTAssertEqual(after.map(\.title), ["Plan old", "Nimbus draft"])
        XCTAssertEqual(wire.searches.count, 1)
    }

    func testASearchBeforeTheSocketIsAttachedRunsOnceItIs() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "Old", profile: "default"))]
        wire.holdsConnect = true
        let list = makeList(wire)
        let open = Task { await list.openHermes() }
        await waitUntil("connecting") { wire.connects == 1 }

        await list.searchSessions(query: "old", debounceNanoseconds: 0)
        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil), [])
        XCTAssertNil(list.searchErrorMessage)

        wire.release()
        await open.value

        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil).compactMap(\.sessionId), ["old"])
        XCTAssertEqual(wire.searches.map(\.query), ["old"])
    }

    func testMatchesFollowTheProjectLanesReadAfterTheSearch() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "Old", profile: "default"))]
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "old", debounceNanoseconds: 0)
        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: "p_1"), [])

        wire.projectTree = .object(["projects": .array([.object([
            "id": .string("p_1"), "label": .string("Launch"), "path": .string("/Users/me/launch"), "isAuto": .bool(false),
            "isNoProject": .bool(false), "sessionCount": .number(1), "sessionIds": .array([.string("old")])
        ])])])
        await list.openHermes()

        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: "p_1").compactMap(\.sessionId), ["old"])
    }

    func testRepeatingTheSearchKeepsItsMatchesUntilTheHostAnswers() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "Old", profile: "default"))]
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "old", debounceNanoseconds: 0)

        wire.holdsSearch = true
        let again = Task { await list.searchSessions(query: "old", debounceNanoseconds: 0) }
        await waitUntil("search parked") { wire.searches.count == 2 }
        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil).compactMap(\.sessionId), ["old"])
        wire.release()
        await again.value

        let other = Task { await list.searchSessions(query: "older", debounceNanoseconds: 0) }
        await waitUntil("search parked") { wire.searches.count == 3 }
        XCTAssertEqual(list.visibleSessions(searchText: "older", selectedProjectID: nil), [])
        wire.release()
        await other.value
    }

    func testAnEarlierReplyCannotReplaceANewSearchForTheSameWords() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "First", profile: "default"))]
        let list = makeList(wire)
        await list.openHermes()
        wire.holdsSearch = true
        let first = Task { await list.searchSessions(query: "trail", debounceNanoseconds: 0) }
        await waitUntil("search parked") { wire.searches.count == 1 }
        XCTAssertEqual(list.searchStatus(for: "trail"), .searching)

        await list.searchSessions(query: "")
        wire.holdsSearch = false
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "current", title: "Second", profile: "default"))]
        await list.searchSessions(query: "trail", debounceNanoseconds: 0)
        wire.release()
        await first.value

        XCTAssertNil(list.searchStatus(for: "trail"))
        XCTAssertEqual(list.visibleSessions(searchText: "trail", selectedProjectID: nil).compactMap(\.sessionId), ["current"])
    }

    func testRetryingAFailedSearchClearsTheFailure() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "found", title: "Trail", profile: "default"))]
        wire.searchFailure = BotFailure.rejected(500)
        let list = makeList(wire)
        await list.openHermes()

        await list.searchSessions(query: "trail", debounceNanoseconds: 0)
        XCTAssertEqual(list.searchStatus(for: "trail"), .failed)

        wire.searchFailure = nil
        await list.searchSessions(query: "trail", debounceNanoseconds: 0)
        XCTAssertNil(list.searchStatus(for: "trail"))
        XCTAssertEqual(list.visibleSessions(searchText: "trail", selectedProjectID: nil).compactMap(\.sessionId), ["found"])
    }

    func testAWriteConfirmedDuringARepeatedSearchIsNotUndoneByItsAnswer() async throws {
        let wire = HermesSessionListWire()
        wire.searchResults = ["gone", "kept"].map { HermesSessionSearchResult(row: HermesSessionRow(id: $0, title: "Old \($0)", profile: "default")) }
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "old", debounceNanoseconds: 0)
        let gone = try XCTUnwrap(list.visibleSessions(searchText: "old", selectedProjectID: nil).first)

        wire.holdsSearch = true
        let again = Task { await list.searchSessions(query: "old", debounceNanoseconds: 0) }
        await waitUntil("search parked") { wire.searches.count == 2 }
        let deleted = await list.delete(gone)
        wire.searchResults.removeFirst()
        wire.holdsSearch = false
        wire.release()
        await again.value

        XCTAssertTrue(deleted)
        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil).compactMap(\.sessionId), ["kept"])
        XCTAssertEqual(wire.searches.count, 3)
    }

    func testAReconnectSearchesAgainSoAMatchDeletedElsewhereGoes() async throws {
        let wire = HermesSessionListWire()
        wire.searchResults = ["gone", "kept"].map { HermesSessionSearchResult(row: HermesSessionRow(id: $0, title: "Old \($0)", profile: "default")) }
        let list = makeList(wire)
        await list.openHermes()
        await list.searchSessions(query: "old", debounceNanoseconds: 0)

        wire.searchResults.removeFirst()
        wire.onDisconnect?(BotFailure.transport)
        await list.openHermes()

        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil).compactMap(\.sessionId), ["kept"])
        XCTAssertEqual(wire.searches.count, 2)
    }

    func testASearchAnotherProfileReplacedIsDropped() async {
        let wire = HermesSessionListWire()
        wire.searchResults = [HermesSessionSearchResult(row: HermesSessionRow(id: "old", title: "Old", profile: "default"))]
        let list = makeList(wire)
        await list.openHermes()

        wire.holdsSearch = true
        let search = Task { await list.searchSessions(query: "old", debounceNanoseconds: 0) }
        await waitUntil("search parked") { wire.searches.count == 1 }
        await list.selectHermesProfile("research")
        wire.release()
        await search.value

        XCTAssertEqual(list.hermesProfile, "research")
        XCTAssertEqual(list.visibleSessions(searchText: "old", selectedProjectID: nil), [])
    }
}

@MainActor @Observable final class HermesSessionListWire: BotTestWire {
    struct UnreadWrite: Hashable { let key: String; let profile: String; let unread: Bool }
    struct Report { let key: String; let deliveredAt: Double; var unread = true }

    var pages: [String: [Int: HermesSessionPage]] = [:]
    var active: [BotJSON] = []
    var activeByProfile: [String: [BotJSON]] = [:]
    var failingActive: Set<String> = []
    var failingRows: Set<String> = []
    var rowReplies: [String: BotJSON] = [:]
    var heldRows: Set<HermesSessionOwner> = []
    var holdsProfiles = false
    private(set) var rowReads: [HermesSessionOwner] = []
    var archivedTotals: [String: Int] = [:]
    var approvals: [String: [BotJSON]] = [:]
    var roster: [String: [BotJSON]] = [:]
    var lacksRoster = false
    var setup: [String: BotJSON] = [:]
    var lacksSetup = false
    var holdsSetup: Set<String> = []
    private(set) var answeredSetups = 0
    var inbox: [String: [Report]] = [:]
    var inboxUnread: [String: Int] = [:]
    var failingInboxes: Set<String> = []
    var lacksInbox = false
    var refusesReportWrites = false
    private(set) var reportWrites: [UnreadWrite] = []
    var holdsActive = false
    var holdsApprovals = false
    var holdsArchivedCount = false
    var holdsProjects: Set<String> = []
    var failingApprovals: Set<String> = []
    var unsupportedApprovals: Set<String> = []
    var profiles = ["default", "research"]
    var current = "default"
    var removed: Set<String> = []
    var holdsPages = false
    var holdsUnread = false
    var unreadFails = false
    var failingUnreadKeys: Set<String> = []
    var pageFailure: BotFailure?
    var scheduledPages: [String: [Int: HermesSessionPage]] = [:]
    var scheduledResults: [HermesSessionSearchResult] = []
    var holdsScheduledPages = false
    private(set) var scheduledReads: [(profile: String, offset: Int)] = []
    private(set) var scheduledSearches: [(query: String, profile: String)] = []
    var searchResults: [HermesSessionSearchResult] = []
    var searchFailure: Error?
    var holdsSearch = false
    var holdsConnect = false
    var connectFailure: Error?
    var projectTree: BotJSON?
    private(set) var attached = false
    private(set) var searches: [(query: String, profile: String)] = []
    private(set) var connects = 0
    private(set) var closes = 0
    private(set) var pageReads: [(profile: String, offset: Int)] = []
    private(set) var answeredPages = 0
    private(set) var unreadWrites: [UnreadWrite] = []
    private(set) var changes: [HermesSessionChange] = []
    var duringChange: (() async -> Void)?
    var changeFailure: BotFailure?
    private(set) var requested: [(method: String, profile: String?)] = []
    @ObservationIgnored private var held: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var heldPages: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var heldProjects: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var heldSetup: [CheckedContinuation<Void, Never>] = []

    private func parkPage() async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() }
                else { heldPages[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.heldPages.removeValue(forKey: id)?.resume() }
        }
        try Task.checkCancellation()
    }

    override func connect() async throws {
        connects += 1
        if holdsConnect { await withCheckedContinuation { held.append($0) } }
        if let connectFailure { throw connectFailure }
        attached = true
    }
    override func close() { closes += 1 }

    override func sessionRow(key: String, profile: String) async throws -> BotJSON? {
        rowReads.append(HermesSessionOwner(profile: profile, key: key))
        if heldRows.contains(.init(profile: profile, key: key)) { await withCheckedContinuation { held.append($0) } }
        if failingRows.contains(profile) { throw BotFailure.rejected(500) }
        if let reply = rowReplies[profile] { return reply }
        let isStored = pages[profile]?.values.contains { $0.rows.contains { $0.id == key } } == true
        return isStored ? .object(["id": .string(key), "profile": .string(profile)]) : nil
    }

    override func call(_ call: HermesCall, validateDispatch: (() throws -> Void)?) async throws -> BotJSON {
        let params = try call.params()
        requested.append((call.method, params["profile"]?.text))
        switch call.method {
        case "session.most_recent":
            if removed.contains(params["profile"]?.text ?? "") { throw BotFailure.rejected(4064) }
            return .object(["session_id": .null])
        case "session.active_list":
            if holdsActive { await withCheckedContinuation { held.append($0) } }
            let profile = params["profile"]?.text ?? current
            if failingActive.contains(profile) { throw BotFailure.rejected(4001) }
            guard speaksCanonicalProtocol else { return .object(["sessions": .array(active)]) }
            return .object(["sessions": .array(activeByProfile[profile] ?? [])])
        case "approval.pending":
            let runtime = params["session_id"]?.text ?? ""
            let isServed = activeByProfile[params["profile"]?.text ?? current]?.contains { $0["id"].text == runtime } == true
            if unsupportedApprovals.contains(runtime) { throw BotFailure.rejected(-32601) }
            if holdsApprovals { await withCheckedContinuation { held.append($0) } }
            if speaksCanonicalProtocol, !isServed { throw BotFailure.rejected(4001) }
            if failingApprovals.contains(runtime) { throw BotFailure.rejected(500) }
            return .object(["approvals": .array(approvals[runtime] ?? [])])
        case "subagent.roster":
            if lacksRoster { throw BotFailure.rejected(-32601) }
            return .object(["sessions": .array(roster[params["profile"]?.text ?? ""] ?? [])])
        case "setup.status":
            let profile = params["profile"]?.text ?? ""
            if holdsSetup.contains(profile) { await withCheckedContinuation { heldSetup.append($0) } }
            defer { answeredSetups += 1 }
            if lacksSetup { throw BotFailure.rejected(-32601) }
            return setup[profile] ?? .object([:])
        case "inbox.list":
            let profile = params["profile"]?.text ?? ""
            if lacksInbox { throw BotFailure.rejected(-32601) }
            if failingInboxes.contains(profile) { throw BotFailure.rejected(500) }
            let reports = inbox[profile] ?? []
            return .object([
                "items": .array(reports.map {
                    .object(["session_id": .string($0.key), "job_name": .string("Digest"), "preview": .string("Two updates"),
                             "delivered_at": .number($0.deliveredAt), "unread": .bool($0.unread), "running": .bool(false)])
                }),
                "unread_count": .number(Double(inboxUnread[profile] ?? reports.count(where: \.unread))),
            ])
        case "inbox.read":
            let profile = params["profile"]?.text ?? "", key = params["session_id"]?.text ?? ""
            let unread = params["read"]?.flag == false
            reportWrites.append(UnreadWrite(key: key, profile: profile, unread: unread))
            if refusesReportWrites { throw BotFailure.rejected(500) }
            if let index = inbox[profile]?.firstIndex(where: { $0.key == key }) { inbox[profile]?[index].unread = unread }
            return .object(["session_id": .string(key), "unread": .bool(unread)])
        case "profiles.list":
            let names = profiles
            if holdsProfiles { await withCheckedContinuation { held.append($0) } }
            return .object(["profiles": .array(names.map { .object(["name": .string($0)]) })])
        case "session.delete": return .object([:])
        case "projects.tree":
            if holdsProjects.contains(params["profile"]?.text ?? "") {
                await withCheckedContinuation { heldProjects.append($0) }
            }
            guard let projectTree else { throw BotFailure.unsupported }
            return projectTree
        default: throw BotFailure.unsupported
        }
    }

    override func currentProfile() async throws -> String { current }

    private static func reply(from pages: [Int: HermesSessionPage]?, offset: Int, limit: Int) -> HermesSessionPage {
        let start = offset / HermesREST.sessionPageSize * HermesREST.sessionPageSize
        guard let stored = pages?[start] else { return HermesSessionPage(rows: []) }
        let own = stored.rows.dropFirst(offset - start).prefix(limit)
        let missedPins = stored.rows.filter { $0.pinned == true && !own.contains($0) }
        return HermesSessionPage(rows: own + missedPins, total: stored.total)
    }

    override func sessionPage(profile: String, offset: Int, limit: Int, archived: Bool, scheduled: Bool) async throws -> HermesSessionPage {
        guard attached else { throw BotFailure.stale }
        if scheduled { scheduledReads.append((profile, offset)) } else { pageReads.append((profile, offset)) }
        let reply = Self.reply(from: (scheduled ? scheduledPages : pages)[profile], offset: offset, limit: limit)
        if scheduled ? holdsScheduledPages : holdsPages { try await parkPage() }
        if !scheduled { answeredPages += 1 }
        if let failure = pageFailure { pageFailure = nil; throw failure }
        if !scheduled, removed.contains(profile) { throw BotFailure.rejected(404) }
        return reply
    }

    override func archivedSessionCount(profile: String) async throws -> Int {
        if holdsArchivedCount { await withCheckedContinuation { held.append($0) } }
        guard let total = archivedTotals[profile] else { throw BotFailure.unsupported }
        return total
    }

    override func updateSession(_ change: HermesSessionChange, key: String, profile: String) async throws -> String? {
        guard case .unread(let unread) = change else {
            changes.append(change)
            await duringChange?()
            if let changeFailure { throw changeFailure }
            return nil
        }
        unreadWrites.append(UnreadWrite(key: key, profile: profile, unread: unread))
        if holdsUnread { await withCheckedContinuation { held.append($0) } }
        if unreadFails { throw BotFailure.rejected(500) }
        if failingUnreadKeys.contains(key) { throw BotFailure.rejected(500) }
        return nil
    }

    override func searchSessions(query: String, profile: String, limit: Int, scheduled: Bool) async throws -> [HermesSessionSearchResult] {
        if scheduled {
            scheduledSearches.append((query, profile))
            return scheduledResults
        }
        guard attached else { throw BotFailure.stale }
        searches.append((query, profile))
        if let searchFailure { throw searchFailure }
        let reply = searchResults
        if holdsSearch { await withCheckedContinuation { held.append($0) } }
        return reply
    }

    override func release() {
        let pages = heldPages
        heldPages = [:]
        for continuation in pages.values { continuation.resume() }
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }

    func releaseSetup() {
        let waiting = heldSetup
        heldSetup = []
        for continuation in waiting { continuation.resume() }
    }

    func releaseProjects() {
        let waiting = heldProjects
        heldProjects = []
        for continuation in waiting { continuation.resume() }
    }
}
