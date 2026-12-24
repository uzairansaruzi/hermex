import XCTest
@testable import HermesMobile

@MainActor final class BotLiveActivityTests: XCTestCase {
    private let server = URL(string: "https://webui.example")!
    private let profile = BotProfile(.object(["name": .string("inbox-triage")]))!

    private func destination(_ connectionID: UUID = UUID()) -> BotDestination {
        BotDestination(server: server, connectionID: connectionID, profile: "inbox-triage", conversation: "root")
    }

    func testATapOpensTheBotsCanonicalChat() throws {
        let connection = BotConnection(id: UUID(), name: "Mac", address: server, username: "user", password: "fixture")
        let bot = try XCTUnwrap(AgentRunActivityBot(destination(connection.id)))
        let attributes = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage", startedAt: .now, bot: bot)
        let tap = try XCTUnwrap(AgentRunTapTarget.url(attributes: attributes, sessionID: bot.key, activityID: "activity-1"))

        var selection = BotInboxSelection()
        selection.open(try XCTUnwrap(HermesDeepLink.botDestination(from: tap)), connection: connection, profiles: [profile])
        let chat = try XCTUnwrap(selection.chat(server: server, connection: connection))
        XCTAssertEqual(chat.target, .canonicalChat(profile: "inbox-triage"))
        XCTAssertEqual(chat.linkedRoot, "root")
    }

    func testEqualProfileNamesOnTwoConnectionsNeverShareAnActivity() throws {
        let first = try XCTUnwrap(AgentRunActivityBot(destination()))
        let second = try XCTUnwrap(AgentRunActivityBot(destination()))
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertFalse(AgentLiveActivityReusePolicy.canReuseActivity(
            existingSessionID: first.key, existingStreamID: first.streamID(turn: "100.0"),
            requestedSessionID: second.key, requestedStreamID: second.streamID(turn: "100.0")))
        XCTAssertNotEqual(first.streamID(turn: "100.0"), first.streamID(turn: "200.0"))
    }

    func testColdLaunchRestoresCompactPushOwnershipSoCompletedBotCanEndIt() throws {
        let bot = try XCTUnwrap(AgentRunActivityBot(destination()))
        let attributes = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage",
                                                    streamID: bot.streamID(turn: "100.0"),
                                                    startedAt: Date(timeIntervalSince1970: 100), bot: bot)
        let state = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self,
                                            from: Data(#"{"v":1,"status":"running","tool_calls":5}"#.utf8))
        let manager = AgentLiveActivityManager()
        XCTAssertTrue(manager.restoreOwnership(attributes: attributes, state: state))
        XCTAssertEqual(manager.drivenSessionID, bot.key)
        XCTAssertEqual(manager.currentStateForTesting()?.sessionTitle, "Inbox Triage")
        XCTAssertNil(manager.activeConnectedStreamID, "A restored push activity does not own a foreground stream")

        manager.end(status: .complete, activity: "Done", errorSummary: nil)
        XCTAssertTrue(try XCTUnwrap(manager.currentStateForTesting()).isFinal)
        XCTAssertNil(manager.drivenSessionID)
    }

    func testColdLaunchRejectsFinalActivitiesAndDoesNotReplaceAnAdoptedOwner() throws {
        let bot = try XCTUnwrap(AgentRunActivityBot(destination()))
        let attributes = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage",
                                                    streamID: bot.streamID(turn: "100.0"),
                                                    startedAt: Date(timeIntervalSince1970: 100), bot: bot)
        let running = AgentRunActivityStateReducer.initialState(sessionID: bot.key, sessionTitle: "Inbox Triage")
        let final = AgentRunActivityStateReducer.final(status: .complete, activity: "Done", state: running)
        let manager = AgentLiveActivityManager()
        XCTAssertFalse(manager.restoreOwnership(attributes: attributes, state: final))
        XCTAssertNil(manager.drivenSessionID)
        XCTAssertTrue(manager.restoreOwnership(attributes: attributes, state: running))
        var duplicate = attributes
        duplicate.sessionID = "another-bot"
        XCTAssertFalse(manager.restoreOwnership(attributes: duplicate, state: running))
        XCTAssertEqual(manager.drivenSessionID, bot.key)
    }

    func testABotsPushesFollowAKeyMove() throws {
        var bot = try XCTUnwrap(AgentRunActivityBot(destination()))
        bot.pushSessionID = "tip"
        let attributes = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage",
                                                    streamID: bot.streamID(turn: "100.0"),
                                                    startedAt: Date(timeIntervalSince1970: 100), bot: bot)
        let running = AgentRunActivityStateReducer.initialState(sessionID: bot.key, sessionTitle: "Inbox Triage")
        let manager = AgentLiveActivityManager()
        XCTAssertTrue(manager.restoreOwnership(attributes: attributes, state: running))
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip")
        manager.movePushSession(to: "tip-2")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip-2")
        manager.movePushSession(to: "")
        XCTAssertEqual(manager.drivenPushSessionIDForTesting, "tip-2")
    }

    func testPushTargetRoutesWebuiRunsAndBotsToTheirOwnServerAndAgentSession() throws {
        let webui = AgentRunActivityAttributes(sessionID: "webui-session", sessionTitle: "Plan",
                                               startedAt: .now, server: server)
        XCTAssertEqual(webui.pushTarget, AgentRunActivityPushTarget(server: server, sessionID: "webui-session"))

        var bot = try XCTUnwrap(AgentRunActivityBot(destination()))
        let unsettled = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage",
                                                   startedAt: .now, bot: bot)
        XCTAssertNil(unsettled.pushTarget, "A bot without its agent session ID has no route yet")
        bot.pushSessionID = "tip"
        let settled = AgentRunActivityAttributes(sessionID: bot.key, sessionTitle: "Inbox Triage",
                                                 startedAt: .now, bot: bot)
        XCTAssertEqual(settled.pushTarget, AgentRunActivityPushTarget(server: server, sessionID: "tip"))

        let legacy = AgentRunActivityAttributes(sessionID: "webui-session", sessionTitle: "Plan", startedAt: .now)
        XCTAssertNil(legacy.pushTarget)
    }

    func testRelayContentDecodesWithoutLocalFieldsAndUsesAttributeIdentity() throws {
        let data = Data(#"{"v":1,"status":"running","tool":"terminal","tool_calls":3,"started_at":1800000000}"#.utf8)
        let decoded = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: data)
        XCTAssertEqual(decoded.rawStatus, "running")
        XCTAssertEqual(decoded.status, .runningCommand)
        XCTAssertEqual(decoded.startedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(decoded.chips, ["3 tools"])
        let attributes = AgentRunActivityAttributes(sessionID: "bot-key", sessionTitle: "Triage", startedAt: .now)
        let shown = decoded.presented(attributes: attributes, systemIsStale: true)
        XCTAssertEqual(shown.sessionID, "bot-key")
        XCTAssertEqual(shown.sessionTitle, "Triage")
        XCTAssertTrue(shown.isStale)
    }

    func testUnknownVersionAndStatusSurviveRoundTripWithoutClaimingCompletion() throws {
        for json in [#"{"v":99,"status":"done"}"#, #"{"v":1,"status":"future-status"}"#] {
            let state = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: Data(json.utf8))
            XCTAssertEqual(state.status, .starting)
            XCTAssertFalse(state.isFinal)
            XCTAssertFalse(state.currentActivity.isEmpty)
            let copy = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(copy, state)
        }
    }

    func testRelayWaitAndFinalStatuses() throws {
        for (raw, expected, final) in [("waiting", AgentRunActivityStatus.waiting, false),
                                       ("done", .complete, true), ("failed", .failed, true)] {
            let beforeReceipt = Date()
            let data = try JSONSerialization.data(withJSONObject: ["v": 1, "status": raw])
            let state = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: data)
            XCTAssertEqual(state.status, expected)
            XCTAssertEqual(state.isFinal, final)
            XCTAssertGreaterThanOrEqual(state.updatedAt, beforeReceipt)
        }
    }

    func testOnlyARealUpdateTimeIsShownAsFreshness() throws {
        let stamped = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: Data(
            #"{"v":1,"status":"running","tool_calls":3,"started_at":1800000000,"updated_at":1800000042}"#.utf8))
        let sentAt = Date(timeIntervalSince1970: 1_800_000_042)
        XCTAssertEqual(stamped.updatedAt, sentAt)
        XCTAssertEqual(stamped.detailChips, [.text("3 tools"), .updated(sentAt)])

        let unstamped = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: Data(
            #"{"v":1,"status":"running","tool_calls":3,"started_at":1800000000}"#.utf8))
        XCTAssertFalse(unstamped.updateTimeIsKnown)
        XCTAssertEqual(unstamped.detailChips, [.text("3 tools")], "A decode time is never presented as an update time")

        var local = AgentRunActivityStateReducer.initialState(sessionID: "s", sessionTitle: "Plan",
                                                               startedAt: Date().addingTimeInterval(-60))
        local.updatedAt = Date()
        let written = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: JSONEncoder().encode(local))
        XCTAssertTrue(written.updateTimeIsKnown)
        XCTAssertEqual(written.detailChips, [.updated(local.updatedAt)])
    }

    func testLocalWritesKeepTheCountTheRelayShowed() throws {
        let shown = try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self,
                                             from: Data(#"{"v":1,"status":"running","tool_calls":3}"#.utf8))
        let local = AgentRunActivityStateReducer.initialState(sessionID: "s", sessionTitle: "Plan")
        XCTAssertEqual(local.keepingCounts(from: shown).chips, ["3 tools"])
        var counted = local
        counted.chips = ["Plan 2 of 5"]
        XCTAssertEqual(counted.keepingCounts(from: shown).chips, ["Plan 2 of 5"], "A state's own chips win")
    }

    func testAnActivityPersistedByAnOlderBuildStillDecodes() throws {
        let state = Data(#"{"sessionID":"s","sessionTitle":"T","status":"thinking","currentActivity":"Thinking","responseExcerpt":"","startedAt":0,"updatedAt":0,"isStale":false,"isFinal":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(AgentRunActivityAttributes.ContentState.self, from: state).chips)
        let attributes = Data(#"{"sessionID":"s","sessionTitle":"T","startedAt":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(AgentRunActivityAttributes.self, from: attributes).bot)
    }

    func testChipsAreBoundedAndAvatarNamesCannotLeaveTheirDirectory() {
        let chips = AgentRunActivitySanitizer.chips(["a", " ", "b\nc", "d", String(repeating: "x", count: 80)])
        XCTAssertEqual(chips, ["a", "b c", "d"])
        XCTAssertNil(AgentRunActivityAvatarFile.url(named: "../escape.png"))
        XCTAssertNil(AgentRunActivityAvatarFile.url(named: nil))
    }

    func testStaleBotPresentationSelectsOnlyPendingInput() {
        typealias Row = (status: AgentRunActivityStatus, isStale: Bool, isBot: Bool, chips: [String]?,
                         lead: String?, lockScreen: [String], line: String)
        let approval = AgentRunActivityStatus.waitingForApproval, question = AgentRunActivityStatus.waitingForClarification
        let rows: [Row] = [
            (approval, true, true, ["2 workers"], approval.title, ["2 workers", "Open to answer"],
             "\(approval.title) · 2 workers · Open to answer"),
            (question, true, true, nil, question.title, ["Open to answer"], "\(question.title) · Open to answer"),
            (.thinking, true, true, ["2 workers"], "Not connected", ["2 workers", "Open to reconnect"], "Not connected · 2 workers"),
            (approval, false, true, ["2 workers"], nil, ["2 workers"], "Sketching · 2 workers"),
            (approval, true, false, ["2 workers"], nil, ["2 workers"], "Sketching · 2 workers")
        ]
        for row in rows {
            let state = activityState(status: row.status, isStale: row.isStale, currentActivity: "Sketching", chips: row.chips)
            let pending = row.lead == row.status.title
            XCTAssertEqual(AgentRunStaleBotPresentation.presentation(state: state, isBot: row.isBot)?.lead, row.lead, "\(row)")
            XCTAssertEqual(AgentRunStaleBotPresentation.lockScreenChips(state: state, isBot: row.isBot), row.lockScreen, "\(row)")
            XCTAssertEqual(AgentRunStaleBotPresentation.expandedCountsLine(state: state, isBot: row.isBot), row.line, "\(row)")
            XCTAssertEqual(AgentRunStaleBotPresentation.prefersWaitingAnswer(state: state, isBot: row.isBot), pending, "\(row)")
        }
    }

    private func activityState(
        status: AgentRunActivityStatus,
        isStale: Bool,
        currentActivity: String,
        chips: [String]? = nil,
        excerpt: String = "",
        errorSummary: String? = nil
    ) -> AgentRunActivityAttributes.ContentState {
        var state = AgentRunActivityAttributes.ContentState(
            sessionID: "bot-key",
            sessionTitle: "Inbox Triage",
            status: status,
            currentActivity: currentActivity,
            responseExcerpt: excerpt,
            startedAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 140),
            isStale: isStale,
            isFinal: false,
            errorSummary: errorSummary
        )
        state.chips = chips
        return state
    }
}
