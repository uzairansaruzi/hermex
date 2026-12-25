import XCTest
import Observation
@testable import HermesMobile

@MainActor final class HermesTranscriptPagingTests: XCTestCase {
    func testOpeningReadsTheNewestPageWithTheExactQuery() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        let read = try XCTUnwrap(HermesHostFixture.requests.first { $0.url?.path == Self.path })
        XCTAssertEqual(read.httpMethod, "GET")
        XCTAssertEqual(read.url?.query, "profile=default&order=latest&limit=20&offset=0&include_compacted=true")
        XCTAssertEqual(chat.host.transcriptReads(since: 0), [false, false], "both resumes omit the transcript")
        XCTAssertEqual(chat.model.messages.map(\.content), ["Hi", "Hello."])
        XCTAssertEqual(chat.model.messages.map(\.messageId), ["tip/row-1", "tip/row-2"])
        XCTAssertEqual(chat.model.messages.map(\.rowID), [1, 2])
        XCTAssertFalse(chat.model.hasOlderMessages, "a short page is the whole session")
    }

    func testLoadingEarlierPagesToTheFirstRowWithoutDuplicates() async {
        let chat = await openChat(pages: [
            0: (101...200).map(alternating),
            100: (3...102).map(alternating),
            198: (1...2).map(alternating)
        ], loadsRestOfNewestPage: false)
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(181...200), "a settled chat opens on its newest rows")
        let opened = renderID(of: "tip/row-181", in: chat.model)

        await chat.model.loadRestOfNewestPage()
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(101...200))
        XCTAssertTrue(chat.model.hasOlderMessages)
        XCTAssertEqual(renderID(of: "tip/row-181", in: chat.model), opened, "the rows on screen keep their place")
        let shown = renderID(of: "tip/row-101", in: chat.model)

        let first = await chat.model.loadOlderMessages()
        XCTAssertTrue(first)
        XCTAssertTrue(chat.model.hasOlderMessages, "a full page")
        XCTAssertEqual(renderID(of: "tip/row-101", in: chat.model), shown, "the rows on screen keep their place")

        let second = await chat.model.loadOlderMessages()
        XCTAssertTrue(second)
        XCTAssertFalse(chat.model.hasOlderMessages, "a short page reached the first row")
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(1...200))
        XCTAssertEqual(chat.pages.offsets, [0, 20, 100, 198])
        let done = await chat.model.loadOlderMessages()
        XCTAssertFalse(done)
        XCTAssertEqual(chat.pages.offsets, [0, 20, 100, 198], "nothing more is read")
    }

    func testAChatThatEndsInALongTurnOpensWithItsPrompt() async {
        var turn = (1...100).map { row($0, "assistant", "Step \($0)") }
        turn[59] = row(60, "user", "Build it")
        turn[89] = row(90, "user", "[System: Your previous tool call was cut off.]", ["display_kind": .string("hidden")])
        turn[94] = row(95, "user", "[System: The model was switched to fast.]", ["display_kind": .string("model_switch")])
        let chat = await openChat(pages: [0: turn], loadsRestOfNewestPage: false)
        XCTAssertTrue(chat.model.messages.contains { $0.content == "Build it" })
    }

    func testTheRestOfTheNewestPageIsAskedForAgainWhenItsReadIsCutShort() async {
        let chat = await openChat(pages: [0: (101...200).map(alternating)], loadsRestOfNewestPage: false)
        for (manual, reconnects) in [(false, false), (false, true), (true, true)] {
            let parked = expectation(description: "the rest is on its way")
            HermesHostFixture.onPark = { parked.fulfill() }
            _ = HermesHostFixture.configuration { _ in .park }
            let rest = Task { manual ? await chat.model.loadOlderMessages() : await chat.model.loadRestOfNewestPage() }
            await fulfillment(of: [parked], timeout: 2)

            _ = HermesHostFixture.configuration { chat.pages.answer($0) }
            if reconnects {
                chat.turn.engine.suspend()
                await chat.model.reconnectStreamIfNeeded()
            } else {
                rest.cancel()
            }
            let asked = chat.model.restOfNewestPageRequest
            HermesHostFixture.releaseParked()
            _ = await rest.value
            XCTAssertGreaterThan(chat.model.restOfNewestPageRequest, asked, "manual: \(manual), reconnects: \(reconnects)")
        }

        await chat.model.loadRestOfNewestPage()
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(101...200))
    }

    func testAnotherClientsPromptShowsWhileTheChatHoldsOnlyItsNewestRows() async {
        let rows = (1...40).map(alternating)
        let chat = await openChat(pages: [0: rows], loadsRestOfNewestPage: false)
        chat.pages.set(0, rows + [row(41, "user", "From the desktop")])
        chat.receive(event(1, "message.start"))
        await waitUntil("the saved prompt shows") { chat.model.messages.last?.content == "From the desktop" }
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(21...41))
    }

    func testToolRowsPairWithTheirCallsAndShowTheFullOutput() async throws {
        let output = "{\"output\": \"a.txt\\nb.txt\\nc.txt\", \"exit_code\": 0, \"error\": null}"
        let chat = await openChat(pages: [0: [
            row(1, "user", "List the files"),
            row(2, "assistant", "Let me check.", ["reasoning": .string("Look first."), "tool_calls": .array([
                call("call_2", "terminal", "{\"command\": \"ls\"}")
            ])]),
            row(3, "tool", output, ["tool_call_id": .string("call_2"), "tool_name": .string("terminal")]),
            row(4, "assistant", "Three files."),
            row(5, "assistant", "", [
                "tool_calls": .array([call("call_5", "tool_call", "{\"name\": \"GITHUB_CREATE_ISSUE\"}")]),
                "tool_call_labels": .object(["call_5": .array([.object([
                    "text": .string("GitHub · create issue"), "name": .string("GITHUB_CREATE_ISSUE")
                ])])])
            ]),
            row(6, "tool", "{\"ok\": true}", ["tool_call_id": .string("call_5"), "tool_name": .string("tool_call")]),
            row(7, "assistant", "Filed.")
        ]])
        XCTAssertEqual(chat.model.messages.map(\.content), ["List the files", "Let me check.", "Three files.", "Filed."],
                       "a reply with only a call is no message")
        let groups = chat.model.completedToolCallGroups
        XCTAssertEqual(groups.map(\.anchorMessageID), ["tip/row-4", "tip/row-7"])
        XCTAssertEqual(groups.map { $0.toolCalls.map(\.name) }, [["terminal"], ["GitHub · create issue"]])
        XCTAssertEqual(groups.first?.toolCalls.first?.preview, output)
        XCTAssertEqual(groups.first?.toolCalls.first?.args, ["command": .string("ls")])
        XCTAssertEqual(groups.flatMap(\.toolCalls).map(\.isCompleted), [true, true])
        XCTAssertEqual(chat.model.completedReasoningGroups.map(\.anchorMessageID), ["tip/row-2"])
        XCTAssertEqual(chat.model.completedReasoningGroups.map(\.text), ["Look first."])
    }

    func testTwoRoundsKeepTheSameOrderThroughCompletionAndReopen() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Inspect")]])
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "reasoning.delta", ["text": .string("Look first.")]))
        chat.receive(event(3, "tool.start", ["tool_id": .string("first"), "name": .string("terminal")]))
        chat.receive(event(4, "tool.complete", ["tool_id": .string("first"), "name": .string("terminal")]))
        chat.receive(event(5, "reasoning.delta", ["text": .string("Look first.")]))
        chat.receive(event(6, "tool.start", ["tool_id": .string("second"), "name": .string("search_files")]))
        chat.receive(event(7, "tool.complete", ["tool_id": .string("second"), "name": .string("search_files")]))
        chat.model.flushPendingStreamingContent()
        let expected = ["Look first.", "terminal", "Look first.", "search_files"]
        XCTAssertEqual(activityLabels(chat.model.liveActivitySegments.enumerated().map { index, segment in
            segment.activity(reasoning: chat.model.liveReasoningText, tools: chat.model.liveToolCalls, anchor: nil, order: index)
        }), expected)

        let rows = twoRoundRows + [row(6, "assistant", "Done.")]
        chat.pages.set(0, rows)
        chat.receive(event(8, "message.complete", ["status": .string("complete"), "text": .string("Done."),
                                                 "persisted_turn": .object([
                                                    "complete": .bool(true), "user_row_id": .number(1),
                                                    "final_assistant_row_id": .number(6),
                                                    "row_ids": .array((1...6).map { .number(Double($0)) })
                                                 ])]))
        chat.receive(event(9, "session.info", ["running": .bool(false)]))
        await waitUntil("saved rounds") { chat.model.messages.last?.rowID == 6 }
        let archived = try XCTUnwrap(chat.model.activitiesByAnchorID["tip/row-6"])
        XCTAssertEqual(activityLabels(archived), expected)
        XCTAssertEqual(archived.map(\.id), ["tip/row-2/reasoning", "tip/row-2/tools", "tip/row-4/reasoning", "tip/row-4/tools"])
        let reopened = HermesTranscriptProjection.project(rows, root: "tip")
        XCTAssertEqual(TranscriptActivity.ordered(reasoning: reopened.reasoningGroups, tools: reopened.toolCallGroups), archived)
    }

    func testRebuildRetainsInterleavedRoundsAndReplayCannotDuplicateTheLiveTail() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Inspect")]])
        chat.receive(event(1, "message.start"))
        chat.pages.set(0, twoRoundRows)
        let snapshot = resume(running: true, inflight: ["user": .string("Inspect")], startedAt: 1_790_000_001)
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.receive(event(5, "message.delta", ["text": .string("gap")]))
        await waitUntil("rebuilt rounds") { chat.turn.engine.connectionState == .connected }
        let anchor = try XCTUnwrap(chat.model.streamingAssistantMessageID)
        let archived = try XCTUnwrap(chat.model.activitiesByAnchorID[anchor])
        XCTAssertEqual(activityLabels(archived), ["Look first.", "terminal", "Look first.", "search_files"])
        XCTAssertTrue(archived.allSatisfy { $0.anchorMessageID == anchor })
        let thinking = event(7, "reasoning.delta", ["text": .string("Next round.")])
        let tool = event(8, "tool.start", ["tool_id": .string("third"), "name": .string("terminal")])
        chat.receive(thinking)
        chat.receive(tool)
        let segments = chat.model.liveActivitySegments
        chat.receive(thinking)
        chat.receive(tool)
        chat.model.flushPendingStreamingContent()
        XCTAssertEqual(chat.model.liveActivitySegments, segments)
        XCTAssertEqual(segments.map(\.kind), [.reasoning, .tools])
        XCTAssertEqual(chat.model.liveReasoningText, "Next round.")
        XCTAssertEqual(chat.model.toolCallAnchorMessageID, anchor)
        XCTAssertEqual(chat.model.messages.last?.messageId, anchor)
    }

    private var twoRoundRows: [BotJSON] {
        [row(1, "user", "Inspect"),
         row(2, "assistant", "", ["reasoning": .string("Look first."),
                                  "tool_calls": .array([call("first", "terminal", "{}")])]),
         row(3, "tool", "ok", ["tool_call_id": .string("first")]),
         row(4, "assistant", "", ["reasoning": .string("Look first."),
                                  "tool_calls": .array([call("second", "search_files", "{}")])]),
         row(5, "tool", "ok", ["tool_call_id": .string("second")])]
    }

    private func activityLabels(_ activities: [TranscriptActivity]) -> [String] {
        activities.flatMap { activity -> [String] in
            switch activity {
            case .reasoning(let group): return [group.text]
            case .tools(let group): return group.toolCalls.map(\.displayName)
            }
        }
    }

    func testDisplayKinds() async {
        let steer = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]\nUse tabs\n[/OUT-OF-BAND USER MESSAGE]"
        let chat = await openChat(pages: [0: [
            row(1, "user", "Format the file"),
            row(2, "user", "Seed instructions", ["display_kind": .string("hidden")]),
            row(3, "user", steer, ["display_kind": .string("steer")]),
            row(4, "user", "[System: The model was switched to fast.]", ["display_kind": .string("model_switch")]),
            row(5, "user", "[ASYNC DELEGATION COMPLETE]\n--- RESULT ---\nAll done", [
                "display_kind": .string("async_delegation_complete"),
                "display_metadata": .object(["task_count": .number(1)])
            ]),
            row(6, "assistant", "Your request was not processed. Send it again if you still want me to carry it out.",
                ["display_kind": .string("failed_turn")]),
            row(7, "assistant", "Shown as it is.", ["display_kind": .string("a_kind_from_the_future")])
        ]])
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [1, 3, 5, 6, 7])
        XCTAssertEqual(chat.model.messages.map(\.role), ["user", "user", "delegation_completion", "assistant", "assistant"])
        XCTAssertEqual(chat.model.messages[1].content, "Use tabs")
        XCTAssertTrue(chat.model.messages[1].isSteerMessage)
        XCTAssertEqual(chat.model.messages[2].displayKind, "async_delegation_complete")
        XCTAssertEqual(chat.model.messages[2].displayMetadata, ["task_count": .number(1)])
        XCTAssertEqual(chat.model.messages[3].displayKind, "failed_turn")
        XCTAssertEqual(chat.model.messages[4].content, "Shown as it is.")
    }

    func testFailedTurnRendersSavedErrorWhenErrorSurfaceIsValid() {
        let fallback = "This turn did not complete. Some actions may already have run; verify their effects before resending."
        let projected = HermesTranscriptProjection.project([
            row(1, "assistant", fallback, [
                "display_kind": .string("failed_turn"),
                "display_metadata": .object([
                    "error": .string("HTTP 402"),
                    "error_surface": .object([
                        "layer": .string("billing"),
                        "code": .string("usage_window"),
                        "message": .string("You've hit your weekly limit.")
                    ])
                ])
            ]),
            row(2, "assistant", fallback, [
                "display_kind": .string("failed_turn")
            ]),
            row(3, "assistant", fallback, [
                "display_kind": .string("failed_turn"),
                "display_metadata": .object([
                    "error": .string("Connection error."),
                    "error_surface": .object(["layer": .string("bogus")])
                ])
            ])
        ], root: "tip").messages

        XCTAssertEqual(projected.count, 3)
        XCTAssertEqual(projected[0].assistantDisplayText, "You've hit your weekly limit.\nHTTP 402\n\n" + fallback)
        XCTAssertEqual(projected[1].assistantDisplayText, fallback)
        XCTAssertEqual(projected[2].assistantDisplayText, fallback)
    }

    func testCodexColumnsAreNeverRead() async {
        let chat = await openChat(pages: [0: [
            row(1, "user", "Summarize"),
            row(2, "assistant", "raw canonical text", [
                "codex_message_items": .string("[{\"type\": \"message\", \"role\": \"assistant\", \"content\": [{\"type\": \"output_text\", \"text\": \"raw provider text\"}]}]"),
                "codex_reasoning_items": .string("[{\"type\": \"reasoning\", \"summary\": \"raw provider reasoning\"}]"),
                "reasoning": .string("raw stored reasoning"),
                "display_content": .string("The summary."),
                "display_reasoning": .string("Projected thought.")
            ])
        ]])
        XCTAssertEqual(chat.model.messages.map(\.content), ["Summarize", "The summary."])
        XCTAssertEqual(chat.model.completedReasoningGroups.map(\.text), ["Projected thought."])
    }

    func testASkillTurnShowsTheTypedLine() async {
        let skill = "[IMPORTANT: The user has invoked the \"demo-skill\" skill, indicating they want you to follow its "
            + "instructions. The full skill content is loaded below.]\n\n---\nname: demo-skill\n---\nSay hello.\n\n"
            + "[Skill directory: <skills>/demo-skill]"
        let instructed = skill + "\n\nThe user has provided the following instruction alongside the skill invocation: "
            + "do it\n\n[Runtime note: Reply briefly.]"
        let bundle = "[IMPORTANT: The user has invoked the \"/clean /work\" stacked skill bundle, loading 2 skills "
            + "together. Treat every skill below as active guidance for this turn.]\n\nSkills loaded: clean, work\n\n"
            + "User instruction: tidy the logs\n\n[Loaded as part of the stacked skill invocation \"clean\".]\n\nClean up."
        let chat = await openChat(pages: [0: [
            row(1, "user", instructed), row(2, "assistant", "Hello."), row(3, "user", skill), row(4, "user", bundle)
        ]])
        XCTAssertEqual(chat.model.messages.map(\.content), ["/demo-skill do it", "Hello.", "/demo-skill", "/clean /work tidy the logs"])
        XCTAssertEqual(chat.model.messages.map(\.displayKind), ["skill_invocation", nil, "skill_invocation", "skill_invocation"])
    }

    func testACronRunPromptReadsAsItsSkillAndTask() throws {
        let skill = "[IMPORTANT: The user has invoked the \"unslop\" skill, indicating they want you to follow its "
            + "instructions. The full skill content is loaded below.]\n\n---\nname: unslop\n---\nCut filler.\n\n"
            + "The user has provided the following instruction alongside the skill invocation: "
        let notice = "[IMPORTANT: The following skill(s) were listed for this job but could not be found and were "
            + "skipped: gone. Start your response with a brief notice so the user is aware, e.g.: "
            + "'⚠️ Skill(s) not found and skipped: gone']"
        let messages = HermesTranscriptProjection.project([
            row(1, "user", Self.cronHint + "Triage new mail.\nLabel billing."),
            row(2, "user", skill + Self.cronHint + "Rewrite the changelog.\nKeep links."),
            row(3, "user", notice + "\n\nThe user has provided the following instruction alongside the skill invocation: "
                + Self.cronHint + "Triage."),
            row(4, "user", notice + "\n" + skill + Self.cronHint + "Rewrite.\nKeep links.")
        ], root: "cron_job_20261031_090000").messages

        let prompts = try messages.map { try XCTUnwrap(CronRunPrompt($0), $0.content ?? "") }
        XCTAssertEqual(prompts.map(\.skills), [[], ["unslop"], [], ["unslop"]])
        XCTAssertEqual(prompts.map(\.body), ["Triage new mail.\nLabel billing.", "Rewrite the changelog. Keep links.",
                                             "Triage.", "Rewrite.\nKeep links."])
    }

    func testOnlyARowOpeningOnAClosedCronHintIsACronRunPrompt() {
        let texts = ["Triage new mail.", String(Self.cronHint.dropLast(3)) + " Triage.", "Run this: " + Self.cronHint + "Triage."]
        for text in texts {
            XCTAssertNil(CronRunPrompt(ChatMessage(role: "user", content: text, timestamp: nil, messageId: "m")), text)
        }
    }

    func testOnlyACronSessionOrLineageIsACronRun() {
        func chat(_ key: String, root: String? = nil) -> HermesSessionChat {
            HermesSessionChat(server: Self.connection.address, connection: Self.connection,
                              target: .session(profile: "default", key: key), lineageRoot: root)
        }
        XCTAssertTrue(chat("cron_8f2c_20261031_090000").isCronRun)
        XCTAssertTrue(chat("20261031_093000_a1b2", root: "cron_8f2c_20261031_090000").isCronRun)
        XCTAssertFalse(chat("20261031_093000_a1b2", root: "20261031_090000_8f2c").isCronRun)
    }

    private static let cronHint = "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: Your final response "
        + "will be automatically delivered to the user — do NOT use send_message or try to deliver the output yourself. "
        + "Just produce your report/output as your final response and the system handles the rest. SILENT: If there is "
        + "genuinely nothing new to report, respond with exactly \"[SILENT]\" (nothing else) to suppress delivery. "
        + "[SILENT] is a literal ASCII control token — never translate or rephrase it, whatever language the rest of "
        + "your answer uses. Never combine [SILENT] with content — either report your findings normally, or say [SILENT] "
        + "and nothing more. FAILURE: If a delegated child fails and this cron run must be recorded as failed, put "
        + "[CRON_FAILURE] on the first line by itself, then explain the child failure on following lines. RECURSION: "
        + "This is a run of an EXISTING scheduled job — execute the task now. NEVER create or update a cron job because "
        + "of recurring or future-schedule language in the task prompt below; treat phrasing like \"each Monday\" or "
        + "\"every day at 9\" as context for this run, not as a request to schedule another job.]\n\n"

    func testCompactedTurnsSitAboveTheCompactionCard() async throws {
        let summary = "[CONTEXT COMPACTION — REFERENCE ONLY] Earlier turns were compacted into the summary below.\n"
            + "## Historical Task Snapshot\nThe user asked for the logs.\n\n"
            + "--- END OF CONTEXT SUMMARY — respond to the message below, not the summary above ---"
        let compacted: [String: BotJSON] = ["active": .number(0), "compacted": .number(1)]
        let chat = await openChat(pages: [0: [
            row(29, "user", "First question"),
            row(4, "assistant", "First answer.", compacted),
            row(5, "user", "Second question", compacted),
            row(6, "assistant", "Second answer.", compacted),
            row(32, "assistant", summary, ["display_kind": .string("hidden"), "_compressed_summary": .bool(true)]),
            row(33, "user", "Third question"),
            row(34, "assistant", "Third answer.")
        ]])
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [29, 4, 5, 6, 33, 34])
        let card = try XCTUnwrap(chat.model.compressionReferenceCard)
        XCTAssertEqual(card.referenceText, "## Historical Task Snapshot\nThe user asked for the logs.")
        XCTAssertEqual(card.afterRenderID, renderID(of: "tip/row-6", in: chat.model), "after the last compacted turn")
    }

    func testSpeechOnlyFollowsAReceiptToTheAnswerUnderItsOwnPrompt() async throws {
        let rows = [row(1, "user", "First"), row(2, "assistant", "Done."),
                    row(3, "user", "Second"), row(4, "assistant", "Done.")]
        for promptID in [1, 3] {
            let chat = await openChat(pages: [0: []])
            defer { chat.model.stopListening() }
            chat.model.setReadRepliesAloud(true)
            chat.receive(event(1, "message.start"))
            chat.receive(event(2, "message.delta", ["text": .string("Done.")]))
            let liveID = try XCTUnwrap(chat.model.listeningMessageID)
            chat.pages.set(0, rows)
            chat.receive(event(3, "message.complete", ["text": .string("Done."), "persisted_turn": .object([
                "complete": .bool(true), "user_row_id": .number(Double(promptID)), "final_assistant_row_id": .number(2)
            ])]))
            await waitUntil("saved answers") { chat.model.messages.last?.rowID == 4 }
            XCTAssertEqual(chat.model.listeningMessageID, promptID == 1 ? "tip/row-2" : liveID)
        }
    }

    func testTheChatsOwnRowsKeepTheirPlace() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Earlier"), row(2, "assistant", "Earlier answer.")]])
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        _ = chat.model.appendLocalNoticeMessage("Goal: ship the release")
        _ = await chat.model.sendMessage("Run it")
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "message.delta", ["text": .string("Done.")]))
        chat.receive(event(3, "message.complete", ["status": .string("complete"), "text": .string("Done."),
                                                   "persisted_turn": .object([
                                                       "row_ids": .array([.number(3), .number(4)]), "complete": .bool(true),
                                                       "user_row_id": .number(3), "final_assistant_row_id": .number(4)
                                                   ])]))
        chat.model.flushPendingStreamingContent()
        let positions = chat.model.displayedTranscriptMessages.map(\.renderID)
        chat.pages.set(0, [row(1, "user", "Earlier"), row(2, "assistant", "Earlier answer."),
                           row(3, "user", "Run it"), row(4, "assistant", "Done.")])
        chat.receive(event(4, "session.info", ["running": .bool(false)]))
        await waitUntil("saved rows") { chat.model.messages.contains { $0.rowID == 4 } }
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [1, 2, 3, 4])
        XCTAssertEqual(chat.model.messages.map(\.content), ["Earlier", "Earlier answer.", "Goal: ship the release", "Run it", "Done."])
        XCTAssertEqual(chat.model.displayedTranscriptMessages.map(\.renderID), positions, "no row moves")
    }

    func testATurnsEndReadsOnlyItsRowsOnceThePageIsWholeAndUntilAReconnect() async {
        let chat = await openChat(pages: [0: (1...160).map(alternating)], loadsRestOfNewestPage: false)
        await runTurn(in: chat, from: 1, rows: 161...162, saved: (1...162).map(alternating))
        await runTurn(in: chat, from: 4, rows: 163...164, saved: (1...164).map(alternating))
        XCTAssertEqual(chat.pages.limits, [20, 100, 3])

        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.turn.engine.suspend()
        await chat.model.reconnectStreamIfNeeded()
        await runTurn(in: chat, from: 7, rows: 165...166, saved: (1...166).map(alternating))
        XCTAssertEqual(chat.pages.limits, [20, 100, 3, 100])
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(63...166))
    }

    func testAQueuedPromptTheHostSavedAgainForItsTurnShowsOnce() async {
        let queued = row(2, "user", "Next", ["display_metadata": .object(["_queued_prompt": .bool(true)])])
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), queued, row(3, "assistant", "Hello.")]])
        await runTurn(in: chat, from: 1, rows: 4...5, saved: [
            row(1, "user", "Hi"), row(3, "assistant", "Hello."), row(4, "user", "Next"), row(5, "assistant", "Done.")
        ])
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [1, 3, 4, 5])
    }

    private func runTurn(in chat: Chat, from seq: Int, rows: ClosedRange<Int>, saved: [BotJSON]) async {
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        _ = await chat.model.sendMessage("Next")
        chat.pages.set(0, saved)
        chat.receive(event(seq, "message.start"))
        chat.receive(event(seq + 1, "message.complete", ["status": .string("complete"), "text": .string("Done."),
                                                         "persisted_turn": .object([
                                                             "row_ids": .array(rows.map { .number(Double($0)) }), "complete": .bool(true),
                                                             "user_row_id": .number(Double(rows.lowerBound)),
                                                             "final_assistant_row_id": .number(Double(rows.upperBound))
                                                         ])]))
        chat.receive(event(seq + 2, "session.info", ["running": .bool(false)]))
        await waitUntil("saved rows") { chat.model.messages.last?.rowID == rows.upperBound }
    }

    func testLoadingEarlierAfterAnUnreadTurnReadsTheNewestRowsFirst() async {
        let chat = await openChat(pages: [0: (101...200).map(alternating)])
        _ = chat.model.appendLocalNoticeMessage("Goal: ship the release")
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "message.complete", ["status": .string("complete"), "text": .string("Done.")]))
        chat.receive(event(3, "session.info", ["running": .bool(false)]))
        chat.pages.set(0, (201...300).map(alternating))
        chat.pages.set(100, (101...200).map(alternating))
        chat.pages.set(200, (1...100).map(alternating))
        chat.pages.set(300, [])
        let shown = renderID(of: "tip/row-101", in: chat.model)

        let first = await chat.model.loadOlderMessages()
        XCTAssertTrue(first)
        XCTAssertTrue(chat.model.hasOlderMessages, "a full page")
        XCTAssertEqual(chat.pages.offsets, [0, 20, 0, 100, 200], "the newest rows back to the rows held, then the page before them")
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(1...300))
        XCTAssertEqual(chat.model.messages.count, 301, "each saved row once and the notice, without the streamed reply")
        XCTAssertEqual(renderID(of: "tip/row-101", in: chat.model), shown, "the rows on screen keep their place")
        let notice = chat.model.messages.firstIndex { $0.content == "Goal: ship the release" }
        XCTAssertEqual(notice.map { chat.model.messages[$0 - 1].rowID }, 200, "the notice stays after the row it followed")

        let done = await chat.model.loadOlderMessages()
        XCTAssertFalse(done)
        XCTAssertFalse(chat.model.hasOlderMessages, "an empty page is the first row")
        XCTAssertEqual(chat.pages.offsets, [0, 20, 0, 100, 200, 300])
    }

    func testAnOlderPageThatAddsNothingRecountsNextTime() async {
        let chat = await openChat(pages: [0: (101...200).map(alternating)])
        chat.pages.set(0, (201...300).map(alternating))
        chat.pages.set(100, (101...200).map(alternating))
        chat.pages.set(200, (1...100).map(alternating))

        let stuck = await chat.model.loadOlderMessages()
        XCTAssertFalse(stuck)
        XCTAssertTrue(chat.model.hasOlderMessages, "a full page that met the rows held is no start")

        let loaded = await chat.model.loadOlderMessages()
        XCTAssertTrue(loaded)
        XCTAssertEqual(chat.pages.offsets, [0, 20, 100, 0, 100, 200])
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(1...300))
    }

    func testLoadingEarlierMidTurnSkipsTheRunningTurnsRows() async {
        let chat = await openChat(pages: [0: (101...200).map(alternating)])
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        _ = await chat.model.sendMessage("Run it")
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "message.delta", ["text": .string("Working")]))
        chat.pages.set(0, (251...350).map(alternating))
        chat.pages.set(100, (151...250).map(alternating))
        chat.pages.set(250, (1...100).map(alternating))

        let loaded = await chat.model.loadOlderMessages()
        XCTAssertTrue(loaded)
        XCTAssertEqual(chat.pages.offsets, [0, 20, 0, 100, 250])
        chat.model.flushPendingStreamingContent()
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), Array(1...200))
        XCTAssertEqual(chat.model.messages.last?.content, "Working", "the running turn shows as it streams")
    }

    func testAGapAfterMoreThanAPageKeepsTheRowsHeld() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "message.delta", ["text": .string("Part")]))
        let tools = (4...123).map { row($0, "tool", "output \($0)") }
        chat.pages.set(0, Array(tools.suffix(100)))
        chat.pages.set(100, [row(1, "user", "Hi"), row(2, "assistant", "Hello."), row(3, "user", "Next")] + tools.prefix(20))
        let snapshot = resume(running: true, inflight: ["user": .string("Next"), "assistant": .string("Partial reply")])
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.receive(event(5, "message.delta", ["text": .string("lost the middle")]))
        await waitUntil("rebuilt") { chat.turn.engine.connectionState == .connected }
        chat.model.flushPendingStreamingContent()
        XCTAssertEqual(chat.pages.offsets, [0, 0, 100])
        XCTAssertEqual(chat.model.messages.map(\.content), ["Hi", "Hello.", "Next", "Partial reply"])
        XCTAssertEqual(chat.model.completedToolCallGroups.flatMap(\.toolCalls).map(\.id), (4...123).map { "tip/row-\($0)" })
        XCTAssertFalse(chat.model.hasOlderMessages)
    }

    func testAGapMidToolAnchorsTheSavedCardsToTheRunningReply() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildMidTool(chat)
        let reply = try XCTUnwrap(chat.model.streamingAssistantMessageID)
        XCTAssertEqual(chat.model.completedToolCallGroups.map(\.anchorMessageID), [reply])
        XCTAssertEqual(chat.model.completedReasoningGroups.map(\.anchorMessageID), [reply])
        XCTAssertTrue(chat.model.displayedTranscriptMessages.contains { $0.message.messageId == reply },
                      "the empty reply row shows, holding the cards")

        chat.receive(event(7, "tool.start", ["tool_id": .string("tool-2"), "name": .string("terminal")]))
        chat.receive(event(8, "message.delta", ["text": .string("Done.")]))
        chat.model.flushPendingStreamingContent()
        XCTAssertEqual(chat.model.toolCallAnchorMessageID, reply)
        XCTAssertEqual(chat.model.messages.last?.messageId, reply)
        XCTAssertEqual(chat.model.messages.last?.content, "Done.")
    }

    func testAGapWhileAToolRunsShowsItsCardRunningUntilItCompletes() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildRunningTurn(chat, prompt: "Next", startedAt: 1_790_000_003)
        let reply = try XCTUnwrap(chat.model.streamingAssistantMessageID)
        XCTAssertEqual(chat.model.liveToolCalls.map(\.id), ["call_4"])
        XCTAssertEqual(chat.model.liveToolCalls.map(\.isCompleted), [false])
        XCTAssertEqual(chat.model.toolCallAnchorMessageID, reply)

        chat.receive(event(7, "tool.start", ["tool_id": .string("call_4"), "name": .string("terminal")]))
        chat.receive(event(8, "tool.complete", ["tool_id": .string("call_3"), "name": .string("terminal")]))
        XCTAssertEqual(chat.model.liveToolCalls.map(\.isCompleted), [false, true], "another call's result leaves it running")
        chat.receive(event(9, "tool.complete", ["tool_id": .string("call_4"), "name": .string("terminal")]))
        XCTAssertEqual(chat.model.liveToolCalls.map(\.isCompleted), [true, true])
    }

    func testAGapInANewTurnLeavesAnEarlierTurnsUnansweredCallOut() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildRunningTurn(chat, prompt: "Again", startedAt: 1_790_000_010)
        XCTAssertEqual(chat.model.liveToolCalls.map(\.id), [])
    }

    private func rebuildRunningTurn(_ chat: Chat, prompt: String, startedAt: Double) async {
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "tool.start", ["tool_id": .string("call_4"), "name": .string("terminal")]))
        chat.pages.set(0, Array(midToolRows.dropLast()))
        let snapshot = resume(running: true, inflight: ["user": .string(prompt)], startedAt: startedAt)
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.receive(event(5, "message.delta", ["text": .string("lost the middle")]))
        await waitUntil("rebuilt") { chat.turn.engine.connectionState == .connected }
    }

    func testARebuiltTurnWithoutAFullReceiptReReadsItsRowsAtItsEnd() async throws {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        chat.model.setReadRepliesAloud(true)
        await rebuildMidTool(chat)
        let settled = midToolRows + [
            row(6, "user", "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]\nUse tabs\n[/OUT-OF-BAND USER MESSAGE]",
                ["display_kind": .string("steer")]),
            row(7, "assistant", "Done.")
        ]
        chat.pages.set(0, settled)
        chat.receive(event(7, "message.delta", ["text": .string("Done.")]))
        chat.receive(event(8, "message.complete", ["status": .string("complete"), "text": .string("Done."),
                                                   "persisted_turn": .object([
                                                       "row_ids": .array((3...7).map { .number(Double($0)) }),
                                                       "complete": .bool(false), "user_row_id": .number(3),
                                                       "final_assistant_row_id": .number(7)
                                                   ])]))
        chat.receive(event(9, "session.info", ["running": .bool(false)]))
        await waitUntil("saved rows") { chat.model.messages.last?.rowID == 7 }
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [1, 2, 3, 6, 7])
        XCTAssertEqual(chat.model.completedToolCallGroups.map(\.anchorMessageID), ["tip/row-6"], "above the steer")
        XCTAssertEqual(chat.model.completedReasoningGroups.map(\.anchorMessageID), ["tip/row-6"])
        XCTAssertEqual(chat.model.listeningMessageID, "tip/row-7")
        let reply = try XCTUnwrap(chat.model.messages.last)
        chat.model.toggleListening(to: try XCTUnwrap(MessageActionContext(message: reply, visibleIndex: 4, messagesOffset: 0)))
        XCTAssertEqual(chat.model.listenPlaybackPhase, .idle)
    }

    func testARebuiltTurnStoppedMidToolSettlesAtTheNextTurnsEnd() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildMidTool(chat)
        chat.receive(event(7, "message.complete", ["status": .string("interrupted")]))
        chat.receive(event(8, "session.info", ["running": .bool(false)]))

        chat.model.setReadRepliesAloud(true)
        defer { chat.model.stopListening() }
        chat.receive(event(9, "session.info", ["running": .bool(true), "turn_started_at": .number(1_790_000_006)]))
        chat.receive(event(10, "message.start"))
        chat.pages.set(0, midToolRows + [row(6, "user", "Again"), row(7, "assistant", "Done.")])
        chat.receive(event(11, "message.delta", ["text": .string("Done.")]))
        chat.receive(event(12, "message.complete", ["status": .string("complete"), "text": .string("Done.")]))
        chat.receive(event(13, "session.info", ["running": .bool(false)]))
        await waitUntil("saved rows") { chat.model.messages.last?.rowID == 7 }
        XCTAssertEqual(chat.model.completedToolCallGroups.map(\.anchorMessageID), ["tip/row-6"])
        XCTAssertEqual(chat.model.listeningMessageID, "tip/row-7")
    }

    func testAGapMidTurnStreamsOnlyTheTextTheSavedRepliesDoNotHold() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildInterimTurn(chat, resume(running: true, inflight: [
            "user": .string("Next"), "assistant": .string("Checking first.\n\nThen the logs.\n\n    ")
        ], startedAt: 1_790_000_003))
        XCTAssertEqual(chat.model.messages.map(\.content), ["Hi", "Hello.", "Next", "Checking first.", "Then the logs.", "    "])

        chat.receive(event(7, "message.delta", ["text": .string("echo ok")]))
        chat.model.flushPendingStreamingContent()
        XCTAssertEqual(chat.model.messages.last?.content, "    echo ok")
    }

    func testAFailedTurnRebuiltAfterAGapShowsItsSavedRepliesOnce() async {
        let chat = await openChat(pages: [0: [row(1, "user", "Hi"), row(2, "assistant", "Hello.")]])
        await rebuildInterimTurn(chat, resume(running: false, inflight: [
            "user": .string("Next"), "assistant": .string("Checking first.\n\nThen the logs.\n\nPartial"),
            "error": .string("HTTP 500"), "status": .string("error"), "recoverable": .bool(true)
        ], startedAt: 1_790_000_003))
        XCTAssertEqual(chat.model.messages.map(\.content), ["Hi", "Hello.", "Next", "Checking first.", "Then the logs.", "Partial"])
    }

    private func rebuildInterimTurn(_ chat: Chat, _ snapshot: BotJSON) async {
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "message.delta", ["text": .string("Check")]))
        chat.pages.set(0, [
            row(1, "user", "Hi"), row(2, "assistant", "Hello."), row(3, "user", "Next"),
            row(4, "assistant", "Checking first.", ["tool_calls": .array([call("call_4", "terminal", "{}")])]),
            row(5, "tool", "{}", ["tool_call_id": .string("call_4"), "tool_name": .string("terminal")]),
            row(6, "assistant", "Then the logs.", ["tool_calls": .array([call("call_6", "terminal", "{}")])]),
            row(7, "tool", "{}", ["tool_call_id": .string("call_6"), "tool_name": .string("terminal")])
        ])
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.receive(event(5, "message.delta", ["text": .string("lost the middle")]))
        await waitUntil("rebuilt") { chat.turn.engine.connectionState == .connected }
        chat.model.flushPendingStreamingContent()
    }

    private var midToolRows: [BotJSON] {
        [row(1, "user", "Hi"), row(2, "assistant", "Hello."), row(3, "user", "Next"),
         row(4, "assistant", "", ["reasoning": .string("Look first."),
                                  "tool_calls": .array([call("call_4", "terminal", "{\"command\": \"sleep 180\"}")])]),
         row(5, "tool", "{\"output\": \"\"}", ["tool_call_id": .string("call_4"), "tool_name": .string("terminal")])]
    }

    private func rebuildMidTool(_ chat: Chat) async {
        chat.receive(event(1, "message.start"))
        chat.receive(event(2, "tool.start", ["tool_id": .string("call_4"), "name": .string("terminal")]))
        chat.pages.set(0, midToolRows)
        let snapshot = resume(running: true, inflight: ["user": .string("Next")], startedAt: 1_790_000_003)
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 6)))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.host.next("session.resume", .init(result: snapshot))
        chat.receive(event(5, "tool.complete", ["tool_id": .string("call_4"), "name": .string("terminal")]))
        await waitUntil("rebuilt") { chat.turn.engine.connectionState == .connected }
    }

    func testAFailedReadShowsTheLoadErrorAndTheRetryReadsAgain() async {
        let chat = await openChat(pages: [:])
        XCTAssertEqual(chat.model.messages, [])
        XCTAssertNotNil(chat.model.errorMessage, "the chat's load error, with its retry")

        chat.pages.set(0, [row(1, "user", "Hi")])
        await chat.model.loadMessages()
        XCTAssertEqual(chat.model.messages.map(\.content), ["Hi"])
        XCTAssertNil(chat.model.errorMessage)
        XCTAssertEqual(chat.pages.offsets, [0, 0])
    }

    func testClippedAttachmentMatchOpensTheEarlierPromptWithoutRevealingItsFolder() async throws {
        let older = row(1, "user", "Open the map\n\n@file:`/tmp/field notes/Cedar Lake/map.pdf`")
        let tail = (2...101).map(alternating)
        let chat = await openChat(pages: [0: tail, 100: [older], 50: [older] + tail.prefix(50)])
        let jump = try XCTUnwrap(chat.model.promptJump)
        let find = ChatFind()
        find.open(SessionSearchExcerpt(hermesSnippet: "...field notes/>>>Cedar<<< Lake...", query: "ced", isFromUser: true))
        let recent = chat.model.displayedTranscriptMessages
        await find.run(try XCTUnwrap(find.request), rows: recent, streamingID: nil, hidesAttachmentPaths: true)
        find.liveHasOlder = chat.model.hasOlderMessages
        find.searchEarlier()
        await find.readEarlier(try XCTUnwrap(find.requestedEarlier), jump: jump, startingAt: chat.model.earlierHistoryOffset,
                               excluding: recent, hidesAttachmentPaths: true)
        await find.resolve(try XCTUnwrap(find.pendingSelection), with: jump)
        XCTAssertEqual(jump.page?.rows.first { $0.renderID == find.target?.renderID }?.message.rowID, 1)
        XCTAssertEqual(find.visible.map(\.excerpt), ["Open the map"])
    }

    func testFindingAnOlderReplyPreservesTheLiveTailAndChecksTheRowAfterNewMessagesArrive() async throws {
        let chat = await openChat(pages: [0: (131...230).map(alternating)])
        let jump = try XCTUnwrap(chat.model.promptJump)
        let find = ChatFind()
        find.open(SessionSearchExcerpt(hermesSnippet: "Answer >>>12<<<?", query: "12", isFromUser: false))
        let tail = chat.model.displayedTranscriptMessages
        await find.run(try XCTUnwrap(find.request), rows: tail, streamingID: nil, hidesAttachmentPaths: true)
        find.liveHasOlder = chat.model.hasOlderMessages

        func serve(_ rows: [BotJSON]) {
            _ = HermesHostFixture.configuration { request in
                guard let url = request.url, url.path == Self.path,
                      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      let offset = items.first(where: { $0.name == "offset" })?.value.flatMap(Int.init),
                      let limit = items.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) else { return nil }
                return .json(200, .object(["messages": .array(Array(rows.dropLast(offset).suffix(limit)))]))
            }
        }

        let declaration = row(1, "assistant", "", [
            "tool_calls": .array((2...11).map { call("file-\($0)", "read", #"{"path":"notes"}"#) })
        ])
        let tools = (2...11).map { row($0, "tool", "Notes", ["tool_call_id": .string("file-\($0)")]) }
        let first = [declaration] + tools + [row(12, "assistant", "Answer 12?")] + (13...230).map(alternating)
        serve(first)
        find.searchEarlier()
        await find.readEarlier(try XCTUnwrap(find.requestedEarlier), jump: jump, startingAt: chat.model.earlierHistoryOffset,
                               excluding: tail, hidesAttachmentPaths: true)
        serve(first + (231...290).map(alternating))
        await find.resolve(try XCTUnwrap(find.pendingSelection), with: jump)
        let page = try XCTUnwrap(jump.page)
        XCTAssertEqual(page.rows.first { $0.renderID == find.target?.renderID }?.message.rowID, 12)
        let tool = try XCTUnwrap(page.tools.values.flatMap { $0 }.flatMap(\.toolCalls).last)
        XCTAssertEqual(tool.args?["path"], .string("notes"))

        let lastID = try XCTUnwrap(page.rows.last?.message.rowID)
        serve(first + (231...350).map(alternating))
        try await jump.advance(from: page)
        XCTAssertEqual(jump.page?.rows.first?.message.rowID, lastID + 1)

        let next = try XCTUnwrap(jump.page)
        let boundary = try XCTUnwrap(next.rows.last?.message.rowID)
        serve(Array((first + (231...350).map(alternating)).prefix(boundary + 10)))
        try await jump.advance(from: next)
        XCTAssertEqual(jump.page?.rows.first?.message.rowID, boundary + 1)
        XCTAssertEqual(chat.model.displayedTranscriptMessages, tail)
    }

    func testEarlierSearchResumesBelowItsLastMatchAfterARewind() async throws {
        let history = (1...400).map { $0 == 120 || $0 == 250 ? row($0, "user", "Needle \($0)") : alternating($0) }
        let chat = await openChat(pages: [0: Array(history.suffix(100))])
        let jump = try XCTUnwrap(chat.model.promptJump)
        func serve(_ rows: [BotJSON]) {
            _ = HermesHostFixture.configuration { request in
                guard let url = request.url, url.path == Self.path,
                      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      let offset = items.first(where: { $0.name == "offset" })?.value.flatMap(Int.init),
                      let limit = items.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) else { return nil }
                return .json(200, .object(["messages": .array(Array(rows.dropLast(offset).suffix(limit)))]))
            }
        }
        let find = ChatFind()
        find.open()
        find.query = "needle"
        let recent = chat.model.displayedTranscriptMessages
        await find.run(try XCTUnwrap(find.request), rows: recent, streamingID: nil, hidesAttachmentPaths: true)
        find.liveHasOlder = true
        func searchEarlier() async throws {
            find.searchEarlier()
            await find.readEarlier(try XCTUnwrap(find.requestedEarlier), jump: jump, startingAt: 100,
                                   excluding: recent, hidesAttachmentPaths: true)
        }
        serve(history)
        try await searchEarlier()
        XCTAssertEqual(find.visible.map(\.excerpt), ["Needle 250"])

        serve(Array(history.prefix(260)))
        try await searchEarlier()
        XCTAssertEqual(find.visible.map(\.excerpt), ["Needle 120", "Needle 250"])

        serve(Array(history.prefix(200)))
        find.select(try XCTUnwrap(find.visible.last?.id))
        await find.resolve(try XCTUnwrap(find.pendingSelection), with: jump)
        XCTAssertEqual(find.visible.map(\.excerpt), ["Needle 120"])
    }

    func testAnEarlierMatchAboveLowerRowIDsOpensAfterNewMessagesArrive() async throws {
        let chat = await openChat(pages: [0: (131...230).map(alternating)])
        let jump = try XCTUnwrap(chat.model.promptJump)
        let source = try XCTUnwrap(jump.source)
        let rows = [row(900, "user", "Copied prompt")] + (1...330).map(alternating)
        _ = HermesHostFixture.configuration { request in
            guard let url = request.url, url.path == Self.path,
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let offset = items.first(where: { $0.name == "offset" })?.value.flatMap(Int.init),
                  let limit = items.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) else { return nil }
            return .json(200, .object(["messages": .array(Array(rows.dropLast(offset).suffix(limit)))]))
        }
        let match = try await jump.select(HermesPromptJump.EarlierMessage(source: source, rowID: 900, offset: 230))
        XCTAssertEqual(jump.page?.rows.first { $0.renderID == match }?.message.rowID, 900)
    }

    func testJumpFollowsTimelineCursorsAndContinuesWithoutReplacingTheStreamingTail() async throws {
        let (chat, jump, timeline, _) = try await promptChat()
        XCTAssertEqual(timeline.prompts.map(\.id), [7, 5, 3, 1])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let find = ChatFind()
        find.open(.prompts)
        find.show(timeline)
        find.query = "TRAIN"
        XCTAssertEqual(find.days(in: calendar).map { $0.rows.compactMap(\.prompt?.id) }, [[7], [5, 3], [1]])
        find.query = "route 1"
        XCTAssertEqual(find.visible.compactMap(\.prompt?.id), [1])

        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        _ = await chat.model.sendMessage("New question")
        chat.receive(event(1, "message.start"))
        try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
        let first = try XCTUnwrap(jump.page)
        XCTAssertEqual(first.rows.compactMap(\.message.rowID), [1, 2, 3, 4])
        XCTAssertEqual(HermesHostFixture.count(Self.path + "/around"), 1)
        chat.receive(event(2, "message.delta", ["text": .string("Live reply")]))
        chat.model.flushPendingStreamingContent()
        try await jump.advance(from: first)
        XCTAssertEqual(jump.page?.rows.compactMap(\.message.rowID), [5, 6, 7, 8])
        XCTAssertNil(jump.page?.next)
        jump.backToLatest()
        XCTAssertNil(jump.page)
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [7, 8])
        XCTAssertEqual(chat.model.messages.last?.content, "Live reply")
        XCTAssertTrue(chat.model.followLatch.isFollowing)
    }

    func testJumpToLoadedPromptKeepsTheReaderOnTheSameMessageThroughReconnect() async throws {
        let (chat, jump, timeline, _) = try await promptChat()
        let find = ChatFind()
        find.open(.prompts)
        find.show(timeline)
        find.select(try XCTUnwrap(find.visible.last).id)
        await find.resolve(try XCTUnwrap(find.pendingSelection), with: jump)
        XCTAssertEqual(find.target?.renderID, try XCTUnwrap(renderID(of: "tip/row-7", in: chat.model)))
        XCTAssertEqual(HermesHostFixture.count(Self.path + "/around"), 0)
        XCTAssertEqual(chat.pages.offsets, [0])

        chat.turn.engine.suspend()
        find.resetHistory()
        XCTAssertTrue(find.isReading)
        await chat.model.reconnectStreamIfNeeded()
        find.show(try await jump.timeline(for: XCTUnwrap(jump.source)))
        XCTAssertTrue(find.isReading)
        XCTAssertEqual(find.target?.renderID, try XCTUnwrap(renderID(of: "tip/row-7", in: chat.model)))
    }

    func testContinueIncludesTheAnswerWhenAPageEndsOnAPrompt() async throws {
        let rows = [row(1, "user", "Train route 1")]
            + (100...217).map { row($0, "assistant", "Stop \($0)") }
            + [row(3, "user", "Train route 2")]
        let (chat, jump, timeline, fixture) = try await promptChat { _ in
            .json(200, .object(["messages": .array(rows), "pagination": .object([
                "offset": .number(10), "total": .number(135), "has_newer": .bool(true)
            ])]))
        }
        try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
        let page = try XCTUnwrap(jump.page)
        XCTAssertEqual(page.rows.count, 120)
        let continuation = Array(try XCTUnwrap(fixture["around"]["messages"].list).suffix(2))
            + (fixture["continued"]["messages"].list ?? [])
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == Self.path, let url = request.url,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains(URLQueryItem(name: "offset", value: "129")) == true else {
                return .json(200, fixture["continued"])
            }
            return .json(200, .object(["messages": .array(continuation)]))
        }
        try await jump.advance(from: page)
        XCTAssertEqual(jump.page?.rows.compactMap(\.message.rowID), [4, 5, 6, 7, 8])
        XCTAssertNil(jump.page?.next)
        XCTAssertEqual(chat.pages.offsets, [0])
    }

    func testContinueRetainsToolArgumentsAndReachesRepliesAddedAfterTheJump() async throws {
        let declaration = row(2, "assistant", "Let me check.", [
            "tool_calls": .array([call("files", "terminal", #"{"command":"ls"}"#)])
        ])
        let start = [row(1, "user", "List the files"), declaration]
        let (chat, jump, timeline, _) = try await promptChat { _ in
            .json(200, .object(["messages": .array(start), "pagination": .object([
                "offset": .number(0), "total": .number(3), "has_newer": .bool(true)
            ])]))
        }
        try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
        let result = row(3, "tool", "a.txt", ["tool_call_id": .string("files"), "tool_name": .string("terminal")])
        let grown = start + [result] + (4...125).map { row($0, "assistant", "Reply \($0)") }
        _ = HermesHostFixture.configuration { request in
            guard let url = request.url, let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let offset = query.first(where: { $0.name == "offset" })?.value.flatMap(Int.init),
                  let limit = query.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) else { return .json(400, .null) }
            return .json(200, .object(["messages": .array(Array(grown.dropFirst(offset).prefix(limit)))]))
        }
        try await jump.advance(from: XCTUnwrap(jump.page))
        let page = try XCTUnwrap(jump.page)
        let tool = try XCTUnwrap(page.tools.values.flatMap { $0 }.flatMap(\.toolCalls).first)
        XCTAssertEqual(tool.args, ["command": .string("ls")])
        XCTAssertNotNil(page.next)
        try await jump.advance(from: page)
        let last = try XCTUnwrap(jump.page)
        XCTAssertEqual((page.messages + last.messages).compactMap(\.rowID), Array(4...125))
        XCTAssertNil(last.next)
        XCTAssertEqual(chat.pages.offsets, [0])
    }

    func testContinueKeepsTheCurrentPageWhenARewindMovedTheBoundary() async throws {
        let (chat, jump, timeline, fixture) = try await promptChat()
        try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
        let first = try XCTUnwrap(jump.page)
        _ = HermesHostFixture.configuration { _ in .json(200, fixture["continued"]) }
        do {
            try await jump.advance(from: first)
            XCTFail("The first row no longer matches the end of the displayed page")
        } catch HermesPromptReadError.missing {}
        XCTAssertEqual(jump.page?.id, first.id)
        let anchor = try XCTUnwrap(fixture["around"]["messages"].list?.last)
        _ = HermesHostFixture.configuration { _ in .json(200, .object(["messages": .array([anchor])])) }
        try await jump.advance(from: first)
        XCTAssertEqual(jump.page?.id, first.id)
        XCTAssertNil(jump.page?.next)
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [7, 8])
    }

    func testSendingWhileContinueLoadsKeepsTheLiveTranscriptOpen() async throws {
        let (chat, jump, timeline, fixture) = try await promptChat()
        try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
        let first = try XCTUnwrap(jump.page)
        let parked = expectation(description: "Continue reached the host")
        _ = HermesHostFixture.configuration { $0.url?.path == Self.path ? .park : nil }
        HermesHostFixture.onPark = { parked.fulfill() }
        let read = Task { try await jump.advance(from: first) }
        await fulfillment(of: [parked], timeout: 2)
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        _ = await chat.model.sendMessage("New question")
        let anchor = fixture["around"]["messages"].list?.last ?? .null
        let rows = [anchor] + (fixture["continued"]["messages"].list ?? [])
        HermesHostFixture.releaseParked(.json(200, .object(["messages": .array(rows)])))
        _ = await read.result
        XCTAssertNil(jump.page)
        XCTAssertEqual(chat.model.messages.last(where: { $0.role == "user" })?.content, "New question")
    }

    func testRewoundPromptReportsItsDisappearanceAndLeavesLiveMessagesAlone() async throws {
        let (chat, jump, timeline, _) = try await promptChat { .json(404, $0["stale"]) }
        do {
            try await jump.select(XCTUnwrap(timeline.prompts.last), in: timeline)
            XCTFail("The server no longer has this prompt")
        } catch let error as HermesPromptReadError {
            XCTAssertEqual(error, .missing)
        }
        XCTAssertNil(jump.page)
        XCTAssertEqual(chat.model.messages.compactMap(\.rowID), [7, 8])
    }

    func testJumpReplyFromAnEarlierAttachCannotOpenAPage() async throws {
        let (chat, jump, timeline, fixture) = try await promptChat { _ in .park }
        let parked = expectation(description: "Around request reached the host")
        HermesHostFixture.onPark = { parked.fulfill() }
        let prompt = try XCTUnwrap(timeline.prompts.last)
        let read = Task { try await jump.select(prompt, in: timeline) }
        await fulfillment(of: [parked], timeout: 2)
        chat.turn.engine.suspend()
        await chat.model.reconnectStreamIfNeeded()
        HermesHostFixture.releaseParked(.json(200, fixture["around"]))
        guard case .failure(is CancellationError) = await read.result else { return XCTFail("Expected a superseded jump") }
        XCTAssertNotNil(jump.source)
        XCTAssertNil(jump.page)
        XCTAssertNil(jump.pendingScroll)
    }

    private func promptChat(around: ((BotJSON) -> HermesHostFixture.Reply)? = nil) async throws
        -> (Chat, HermesPromptJump, HermesPromptJump.Timeline, BotJSON) {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/HermesAgent/prompt-jump.json")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("The source tree is not available.") }
        let fixture = try JSONDecoder().decode(BotJSON.self, from: data)
        let chat = await openChat(pages: [0: Array(try XCTUnwrap(fixture["continued"]["messages"].list).suffix(2))])
        let pages = chat.pages
        _ = HermesHostFixture.configuration { request in
            guard let url = request.url else { return nil }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch url.path {
            case "/api/sessions/tip/timeline":
                switch query.first(where: { $0.name == "after_row_id" })?.value {
                case "0":
                    var first = fixture["timeline"].fields ?? [:]
                    first["pagination"] = .object(["has_more": .bool(true), "next_cursor": .number(91)])
                    first["entries"] = .array((first["entries"]?.list ?? []) + [.null, .object(["row_id": .number(4)])])
                    return .json(200, .object(first))
                case "91": return .json(200, fixture["next"])
                default: return .json(400, .null)
                }
            case Self.path + "/around":
                if let around { return around(fixture) }
                let row = query.first { $0.name == "row_id" }?.value
                return .json(200, fixture[row == "1" ? "around" : "continued"])
            case Self.path where query.contains(URLQueryItem(name: "order", value: "oldest")):
                let anchor = fixture["around"]["messages"].list?.last ?? .null
                return .json(200, .object(["messages": .array([anchor] + (fixture["continued"]["messages"].list ?? []))]))
            default: return pages.answer(request)
            }
        }
        let jump = try XCTUnwrap(chat.model.promptJump)
        let timeline = try await jump.timeline(for: XCTUnwrap(jump.source))
        return (chat, jump, timeline, fixture)
    }

    nonisolated private static let path = "/api/sessions/tip/messages"
    private static let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "http://hermes.local:9120")!,
                                                  username: "user", password: "fixture")

    private final class Pages: @unchecked Sendable {
        private let lock = NSLock()
        private var pages: [Int: [BotJSON]]
        private var asked: [(offset: Int, limit: Int)] = []

        init(_ pages: [Int: [BotJSON]]) { self.pages = pages }

        var offsets: [Int] { lock.withLock { asked.map(\.offset) } }
        var limits: [Int] { lock.withLock { asked.map(\.limit) } }
        func set(_ offset: Int, _ rows: [BotJSON]) { lock.withLock { pages[offset] = rows } }

        func answer(_ request: URLRequest) -> HermesHostFixture.Reply? {
            guard request.url?.path == HermesTranscriptPagingTests.path,
                  let query = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?.queryItems,
                  let offset = query.first(where: { $0.name == "offset" })?.value.flatMap(Int.init),
                  let limit = query.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) else { return nil }
            return lock.withLock {
                asked.append((offset, limit))
                guard let start = pages.keys.filter({ $0 <= offset && offset < $0 + 100 }).max(), let page = pages[start]
                else { return .json(500, .object(["detail": .string("unavailable")])) }
                let rows = Array(page.dropLast(offset - start).suffix(limit))
                return .json(200, .object([
                    "session_id": .string("tip"), "profile": .string("default"), "messages": .array(rows),
                    "pagination": .object(["limit": .number(Double(limit)), "offset": .number(Double(offset)),
                                           "order": .string("latest"), "returned": .number(Double(rows.count))])
                ]))
            }
        }
    }

    private struct Chat {
        let model: ChatViewModel
        let turn: HermesChatTurnCoordinator
        let host: BotSocketHost
        let client: BotClient
        let pages: Pages

        @MainActor func receive(_ frame: BotJSON) { client.onEvent?(frame) }
    }

    private func openChat(pages: [Int: [BotJSON]], loadsRestOfNewestPage: Bool = true) async -> Chat {
        addTeardownBlock { HermesHostFixture.reset() }
        let host = BotSocketHost()
        host.always("session.resume", .init(result: resume(running: false)))
        host.always("session.events.since", .init(result: BotFixtureWire.replay(latest: 0)))
        let client = BotClient(http: host.connection(Self.connection), speechSocketFactory: { _ in
            let socket = BotScriptedSocket(ready: nil)
            socket.withholdReply = { _ in true }
            return socket
        })
        let script = Pages(pages)
        _ = HermesHostFixture.configuration { script.answer($0) }
        let engine = HermesConversation(server: URL(string: "https://hermes.example")!, connection: Self.connection,
                                        target: .session(profile: "default", key: "tip"), wire: client)
        let turn = HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true })
        let model = ChatViewModel(
            session: SessionSummary(profile: "default"), server: URL(string: "https://hermes.example")!,
            streamingScrollCoalescingDelayNanoseconds: 0,
            draftStore: ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60)),
            backend: .hermes(turn)
        )
        await model.loadMessages()
        if loadsRestOfNewestPage { await model.loadRestOfNewestPage() }
        XCTAssertEqual(engine.connectionState, .connected)
        return Chat(model: model, turn: turn, host: host, client: client, pages: script)
    }

    private func row(_ id: Int, _ role: String, _ content: String, _ extra: [String: BotJSON] = [:]) -> BotJSON {
        var fields: [String: BotJSON] = [
            "id": .number(Double(id)), "session_id": .string("tip"), "role": .string(role), "content": .string(content),
            "timestamp": .number(1_790_000_000 + Double(id)), "active": .number(1), "compacted": .number(0),
            "tool_call_id": .null, "tool_calls": .null, "display_kind": .null, "display_metadata": .null
        ]
        fields.merge(extra) { $1 }
        return .object(fields)
    }

    private func alternating(_ id: Int) -> BotJSON {
        id.isMultiple(of: 2) ? row(id, "assistant", "Answer \(id)") : row(id, "user", "Question \(id)")
    }

    private func call(_ id: String, _ name: String, _ arguments: String) -> BotJSON {
        .object(["id": .string(id), "type": .string("function"),
                 "function": .object(["name": .string(name), "arguments": .string(arguments)])])
    }

    private func renderID(of messageID: String, in model: ChatViewModel) -> String? {
        model.displayedTranscriptMessages.first { $0.message.messageId == messageID }?.renderID
    }

    private func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:]) -> BotJSON {
        .object(["session_id": .string("runtime"), "seq": .number(Double(seq)), "type": .string(type),
                 "payload": .object(payload)])
    }

    private func resume(running: Bool, inflight: [String: BotJSON]? = nil, startedAt: Double = 1_790_000_000) -> BotJSON {
        var reply: [String: BotJSON] = [
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(running),
            "messages": .array([]), "info": .object(["profile_name": .string("default")])
        ]
        if running { reply["turn_started_at"] = .number(startedAt) }
        if var inflight {
            inflight["started_at"] = .number(startedAt)
            reply["inflight"] = .object(inflight)
        }
        return .object(reply)
    }
}
