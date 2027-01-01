import XCTest
@testable import HermesMobile

@MainActor final class HermesCronClientTests: XCTestCase {
    func testTheListIsEveryProfilesJobsFromABareArray() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path == "/api/cron/jobs" ? .json(200, .array([
                HermesCronFixture.job("a1", profile: "default", ["future_field": .object(["x": .number(1)])]),
                HermesCronFixture.job("b2", profile: "research", ["enabled": .bool(false), "state": .string("paused")]),
                HermesCronFixture.job("c3", profile: "research", ["enabled": .bool(false), "state": .string("completed"),
                                                                  "latest_execution": .object(["status": .string("completed")])])
            ])) : nil
        }

        let list = try await client.cronJobs()

        XCTAssertEqual(list.jobs.map(\.jobId), ["a1", "b2", "c3"])
        XCTAssertEqual(list.jobs.map(\.profile), ["default", "research", "research"])
        XCTAssertEqual(list.jobs.map(\.state), ["scheduled", "paused", "completed"])
        XCTAssertEqual(list.jobs.map(\.latestExecution?.status), [nil, nil, "completed"])
        let request = try XCTUnwrap(HermesHostFixture.requests.last)
        XCTAssertEqual(request.url?.path, "/api/cron/jobs")
        XCTAssertNil(request.url?.query, "The host's default lists every Profile")
    }

    func testAJobRunsWhileItHoldsAFireClaimOrItsExecutionIsInFlight() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let claimedAt = ISO8601DateFormatter().string(from: now.addingTimeInterval(-42))
        let statuses = ["claimed", "running", "completed", "failed", "unknown"]
        let jobs = try HermesCronFixture.decode(
            [HermesCronFixture.job("claim", profile: "default", ["fire_claim": .object(["at": .string(claimedAt), "by": .string("m:1")])])]
                + statuses.map { HermesCronFixture.job($0, profile: "default", ["latest_execution": .object(["status": .string($0)])]) }
                + [HermesCronFixture.job("idle", profile: "default")]
        )

        let list = CronJobList(hermesJobs: jobs, now: now)

        XCTAssertEqual(list.runningJobs, ["claim": 42, "claimed": 0, "running": 0])
    }

    func testALiveExecutionRunsEvenBehindARefusedNewerAttempt() throws {
        let live = BotJSON.object(["id": .string("exec-1"), "status": .string("running")])
        let jobs = try HermesCronFixture.decode([
            HermesCronFixture.job("hidden", profile: "default", ["live_execution": live,
                                                                 "latest_execution": .object(["status": .string("refused")])]),
            HermesCronFixture.job("idle", profile: "default", ["live_execution": .null])
        ])

        let list = CronJobList(hermesJobs: jobs)

        XCTAssertEqual(list.runningJobs, ["hidden": 0])
        XCTAssertTrue(list.tracksLiveRuns)
        XCTAssertFalse(CronJobList(hermesJobs: try HermesCronFixture.decode([HermesCronFixture.job("old", profile: "default")]))
            .tracksLiveRuns, "A host without live_execution offers neither Stop nor Missed runs")
    }

    func testRecentRunsAreEachJobsLastRun() throws {
        let jobs = try HermesCronFixture.decode([
            HermesCronFixture.job("ok", profile: "default", ["last_run_at": .string("2026-10-05T09:00:00-04:00"),
                                                             "last_status": .string("ok")]),
            HermesCronFixture.job("failed", profile: "research", ["last_run_at": .string("2026-10-05T10:00:00.123456-04:00"),
                                                                  "last_status": .string("error")]),
            HermesCronFixture.job("stopped", profile: "research", ["last_run_at": .string("2026-10-05T11:00:00-04:00"),
                                                                   "last_status": .string("cancelled")]),
            HermesCronFixture.job("never", profile: "default")
        ])

        let recent = CronRecentCompletion.newestFirst(try XCTUnwrap(CronJobList(hermesJobs: jobs).recentRuns))

        XCTAssertEqual(recent.map(\.jobId), ["stopped", "failed", "ok"])
        XCTAssertEqual(recent.map(\.outcome), [.stopped, .failed, .completed])
    }

    func testCreateSendsTheEditorsFieldsToTheTasksProfile() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path == "/api/cron/jobs" && request.httpMethod == "POST"
                ? .json(200, HermesCronFixture.job("new1", profile: "research")) : nil
        }

        let response = try await client.createCron(
            prompt: "Summarize the news", schedule: "0 9 * * *", name: nil, deliver: "local", skills: ["arxiv"],
            model: "gpt-5", provider: "openai", profile: "research", toastNotifications: true
        )

        XCTAssertEqual(response.job?.jobId, "new1")
        let request = try XCTUnwrap(HermesHostFixture.requests.last)
        XCTAssertEqual(request.url?.query, "profile=research")
        XCTAssertEqual(HermesCronFixture.body(request), .object([
            "schedule": .string("0 9 * * *"), "prompt": .string("Summarize the news"), "name": .string(""),
            "deliver": .string("local"), "skills": .array([.string("arxiv")]), "model": .string("gpt-5"),
            "provider": .string("openai")
        ]), "No toast setting, and the Profile only in the query")
    }

    func testAFailureReadsAsTheHostOrTheHopThatAnswered() async throws {
        let replies: [(id: String, reply: HermesHostFixture.Reply, expected: String)] = [
            ("gone", .json(404, .object(["detail": .string("Job not found")])), "The server rejected the request: Job not found"),
            ("a1", .json(502, .string("Bad Gateway")),
             BotFailure.rejected(502).localizedDescription),
            ("b2", .json(530, .string("")),
             BotFailure.rejected(530).localizedDescription)
        ]
        let client = HermesCronFixture.client { request in
            replies.first { request.url?.path == "/api/cron/jobs/\($0.id)/pause" }?.reply
        }

        for row in replies {
            do {
                _ = try await client.pauseCron(jobID: row.id, profile: "research")
                XCTFail("\(row.id): expected a failure")
            } catch {
                XCTAssertEqual(error.localizedDescription, row.expected, row.id)
            }
        }
    }

    func testAnEditSendsOnlyUpdatesAndNeverTheJobOrItsProfile() async throws {
        let client = HermesCronFixture.client { request in
            request.httpMethod == "PUT" ? .json(200, HermesCronFixture.job("d804e8d67342", profile: "research",
                                                                          ["name": .string("Digest")])) : nil
        }

        let response = try await client.updateCron(
            jobID: "d804e8d67342", prompt: "Summarize", schedule: "every 30m", name: "Digest", deliver: "local",
            skills: [], model: "", provider: "", profile: "research", toastNotifications: false
        )

        XCTAssertEqual(response.job?.name, "Digest")
        let request = try XCTUnwrap(HermesHostFixture.requests.last)
        XCTAssertEqual(request.url?.path, "/api/cron/jobs/d804e8d67342")
        XCTAssertEqual(request.url?.query, "profile=research")
        XCTAssertEqual(HermesCronFixture.body(request), .object(["updates": .object([
            "prompt": .string("Summarize"), "schedule": .string("every 30m"), "name": .string("Digest"),
            "deliver": .string("local"), "skills": .array([]), "model": .string(""), "provider": .string("")
        ])]))
    }

    func testPausingARunningTaskKeepsItsRun() async throws {
        let live = ["live_execution": BotJSON.object(["id": .string("exec-1"), "status": .string("running")])]
        let tasks = try await bulkTasks(listed: live, held: [[HermesCronFixture.job("same", profile: "research", live)]],
                                        reply: HermesCronFixture.job("same", profile: "research", Self.paused))

        let result = await tasks.change(.pause, Self.researchTask, permit: .always)

        XCTAssertEqual(result, .changed)
        XCTAssertEqual(tasks.jobs.map(\.isLive), [false])
        XCTAssertEqual(tasks.sections().map(\.group), [.now], "The paused schedule's run is still going")
    }

    func testATaskItsProfileNoLongerHoldsAloneIsNotPaused() async throws {
        let owned = HermesCronFixture.job("same", profile: "research"), foreign = HermesCronFixture.job("same", profile: "default")
        for held in [[], [foreign], [owned, foreign]] {
            let tasks = try await bulkTasks(held: [held], reply: HermesCronFixture.job("same", profile: "default", Self.paused))

            let result = await tasks.change(.pause, Self.researchTask, permit: .always)

            guard case .failed(_, endsRun: false) = result else { return XCTFail("\(result)") }
            XCTAssertFalse(HermesHostFixture.requests.contains { $0.url?.path.hasSuffix("/pause") == true })
            XCTAssertEqual(tasks.jobs.map(\.isLive), [true])
        }
    }

    func testAReplyAfterLeavingDoesNotBringBackADeletedTask() async throws {
        let tasks = try await bulkTasks(held: [[HermesCronFixture.job("same", profile: "research")]],
                                        reply: HermesCronFixture.job("same", profile: "research", Self.paused), relisted: [])

        let result = await tasks.change(.pause, Self.researchTask, permit: BulkPermit(isCurrent: { false }, maySend: { true }))

        XCTAssertEqual(result, .changed)
        XCTAssertEqual(tasks.jobs, [])
    }

    func testOnlyTheOwnersPausedTaskConfirmsAPause() async throws {
        let owned = HermesCronFixture.job("same", profile: "research")
        let ownedPaused = HermesCronFixture.job("same", profile: "research", Self.paused)
        let cases: [(reply: BotJSON, after: BotJSON, confirmed: Bool)] = [
            (HermesCronFixture.job("same", profile: "default", Self.paused), ownedPaused, false),
            (HermesCronFixture.job("other", profile: "research", Self.paused), ownedPaused, false),
            (.object([:]), owned, false),
            (owned, owned, false),
            (.object([:]), ownedPaused, true)
        ]
        for (index, scenario) in cases.enumerated() {
            let tasks = try await bulkTasks(held: [[owned], [scenario.after]], reply: scenario.reply)

            let result = await tasks.change(.pause, Self.researchTask, permit: .always)

            if scenario.confirmed {
                XCTAssertEqual(result, .changed, "case \(index)")
            } else if case .failed(_, endsRun: true) = result {} else {
                XCTFail("case \(index): \(result)")
            }
            XCTAssertEqual(tasks.jobs.map(\.bulkItem), [Self.researchTask], "case \(index)")
            XCTAssertEqual(tasks.jobs.map(\.isLive), [!scenario.confirmed], "case \(index)")
        }
    }

    func testStoppingWhileTheOwnerIsCheckedSendsNoPause() async throws {
        let tasks = try await bulkTasks(held: [[HermesCronFixture.job("same", profile: "research")]],
                                        reply: HermesCronFixture.job("same", profile: "research", Self.paused))

        let result = await tasks.change(.pause, Self.researchTask, permit: BulkPermit(isCurrent: { true }, maySend: { false }))

        XCTAssertEqual(result, .unchanged)
        XCTAssertFalse(HermesHostFixture.requests.contains { $0.url?.path.hasSuffix("/pause") == true })
    }

    func testTasksWithoutAnIDOfTheirOwnCannotBeSelected() async throws {
        let client = HermesCronFixture.client { request in
            guard request.url?.path == "/api/cron/jobs" else { return nil }
            return .json(200, .array(["unknown", "", "twin", "twin", "own"].map { HermesCronFixture.job($0, profile: "research") }))
        }
        let tasks = TasksViewModel(server: try XCTUnwrap(URL(string: "https://hermes.example")), client: client)

        await tasks.refresh()

        XCTAssertEqual(tasks.bulkCandidates().items, [BulkItem(profile: "research", id: "own")])
    }

    private static let researchTask = BulkItem(profile: "research", id: "same")
    private static let paused: [String: BotJSON] = ["enabled": .bool(false), "state": .string("paused")]

    private func bulkTasks(listed: [String: BotJSON] = [:], held: [[BotJSON]], reply: BotJSON,
                           relisted: [BotJSON]? = nil) async throws -> TasksViewModel {
        var held = held
        var lists = [[HermesCronFixture.job("same", profile: "research", listed)], relisted].compactMap { $0 }
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs":
                guard request.url?.query?.contains("profile=research") == true else {
                    return .json(200, .array(lists.count > 1 ? lists.removeFirst() : lists[0]))
                }
                return .json(200, .array(held.count > 1 ? held.removeFirst() : held[0]))
            case "/api/cron/jobs/same/pause": return .json(200, reply)
            default: return nil
            }
        }
        let tasks = TasksViewModel(server: try XCTUnwrap(URL(string: "https://hermes.example")), client: client)
        await tasks.refresh()
        return tasks
    }

    func testPauseResumeAndDeleteNameTheJobsProfile() async throws {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs/a1/pause": return .json(200, HermesCronFixture.job("a1", profile: "research",
                                                                                   ["state": .string("paused")]))
            case "/api/cron/jobs/a1/resume": return .json(200, HermesCronFixture.job("a1", profile: "research"))
            case "/api/cron/jobs/a1": return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }

        let paused = try await client.pauseCron(jobID: "a1", profile: "research")
        let resumed = try await client.resumeCron(jobID: "a1", profile: "research")
        let deleted = try await client.deleteCron(jobID: "a1", profile: "research")

        XCTAssertEqual([paused.job?.state, resumed.job?.state], ["paused", "scheduled"])
        XCTAssertEqual(deleted.ok, true)
        let sent = HermesHostFixture.requests.suffix(3)
        XCTAssertEqual(sent.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")?\($0.url?.query ?? "")" }, [
            "POST /api/cron/jobs/a1/pause?profile=research", "POST /api/cron/jobs/a1/resume?profile=research",
            "DELETE /api/cron/jobs/a1?profile=research"
        ])
        XCTAssertEqual(sent.map { HermesCronFixture.body($0) }, [.null, .null, .null], "Pause and resume send no body")
    }

    func testATriggerAHopGaveUpOnFailsAsTheHop() async {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs/a1/trigger": return .json(524, .string(""))
            case "/api/cron/jobs/b2/trigger": return .fail(URLError(.timedOut))
            case "/api/cron/jobs/c3/trigger": return .fail(URLError(.networkConnectionLost))
            case "/api/cron/jobs/d4/trigger":
                return .json(409, .object(["detail": .string("Job is already running or was claimed by another scheduler")]))
            default: return nil
            }
        }

        var failures: [String] = []
        for id in ["a1", "b2", "c3", "d4"] {
            do {
                _ = try await client.runCron(jobID: id, profile: "research")
                XCTFail("\(id): expected a failure")
            } catch BotFailure.rejected(let status) {
                failures.append("rejected \(status)")
            } catch APIError.network(let underlying as URLError) {
                failures.append("network \(underlying.code.rawValue)")
            } catch let refusal as HermesRefusal {
                failures.append("refused: \(refusal.detail)")
            } catch {
                XCTFail("\(id): \(error)")
            }
        }

        XCTAssertEqual(failures, ["rejected 524", "network \(URLError.timedOut.rawValue)",
                                  "network \(URLError.networkConnectionLost.rawValue)",
                                  "refused: Job is already running or was claimed by another scheduler"])
    }

    func testStopCancelsOnlyTheLiveRunInTheTasksProfile() async throws {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs/a1/cancel":
                return .json(200, .object(["success": .bool(true), "cancelled": .bool(true), "execution_id": .string("exec-1"),
                                           "detail": .string("Cancel requested; the run stops at its next cancel check.")]))
            case "/api/cron/jobs/b2/cancel":
                return .json(200, .object(["success": .bool(true), "cancelled": .bool(false), "execution_id": .null,
                                           "detail": .string("No run of this job is in flight — nothing to cancel.")]))
            default: return nil
            }
        }

        let accepted = try await client.cancelCronRun(jobID: "a1", profile: "research")
        let idle = try await client.cancelCronRun(jobID: "b2", profile: "research")

        XCTAssertTrue(accepted.cancelled)
        XCTAssertEqual(idle, CronCancelResponse(cancelled: false, detail: "No run of this job is in flight — nothing to cancel."))
        let sent = HermesHostFixture.requests.suffix(2)
        XCTAssertEqual(sent.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")?\($0.url?.query ?? "")" }, [
            "POST /api/cron/jobs/a1/cancel?profile=research", "POST /api/cron/jobs/b2/cancel?profile=research"
        ])
    }

    func testMissedRunsSendCatchUpOnlyWhenChosenAndNullForTheDefault() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path.hasPrefix("/api/cron/jobs") == true
                ? .json(200, HermesCronFixture.job("a1", profile: "research")) : nil
        }

        for choice in [CronMissedRuns.serverDefault, .skip] {
            _ = try await client.createCron(prompt: "p", schedule: "every 1h", name: nil, deliver: "local", skills: [],
                                            model: nil, provider: nil, profile: "research", toastNotifications: true,
                                            missedRuns: choice)
        }
        for choice in [CronMissedRuns.runOnce, .serverDefault] {
            _ = try await client.updateCron(jobID: "a1", prompt: nil, schedule: nil, name: nil, deliver: nil, skills: nil,
                                            model: nil, provider: nil, profile: "research", toastNotifications: nil,
                                            missedRuns: choice)
        }

        let bodies = HermesHostFixture.requests.suffix(4).map { HermesCronFixture.body($0) }
        XCTAssertEqual(bodies.map { $0.fields?["catch_up"] }, [nil, .bool(false), nil, nil])
        XCTAssertEqual(bodies.map { $0["updates"].fields?["catch_up"] }, [nil, nil, .bool(true), .null])
    }

    func testTheEditorsDeliveryTargetsAndSkillsFollowTheProfile() async throws {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/delivery-targets":
                return .json(200, .object(["targets": .array([
                    .object(["id": .string("local"), "name": .string("Local (save only)"), "home_target_set": .bool(true)]),
                    .object(["id": .string("telegram"), "name": .string("Telegram"), "home_target_set": .bool(false)])
                ])]))
            case "/api/skills":
                return .json(200, .array([
                    .object(["name": .string("arxiv"), "category": .string("research"), "enabled": .bool(true)]),
                    .object(["name": .string("retired"), "enabled": .bool(false)])
                ]))
            default: return nil
            }
        }
        let loader = CronJobEditorConfigurationLoader(server: URL(string: "https://hermes.example")!, client: client,
                                                      profile: "research")

        await loader.loadDeliveryOptions()
        await loader.loadSkills()

        XCTAssertEqual(loader.deliveryOptions, [CronDeliveryOption(value: "local", label: "Local (save only)"),
                                                CronDeliveryOption(value: "telegram", label: "Telegram")])
        XCTAssertEqual(loader.skills.compactMap(\.name), ["arxiv"])
        let reads = HermesHostFixture.requests.filter { $0.url?.path == "/api/cron/delivery-targets" || $0.url?.path == "/api/skills" }
        XCTAssertEqual(reads.map { $0.url?.query }, ["profile=research", "profile=research"])
    }

    func testAPickedProfileKeepsOnlyTheChoicesItOffers() {
        let earlier = CronJobEditorDraft(deliver: "telegram,discord:123", skills: ["arxiv", "web-search"])
        var draft = earlier
        draft.skills = earlier.skills + ["my-custom"]

        draft.keepChoices(madeBefore: earlier, offeredTargets: ["local", "discord"], offeredSkills: ["web-search"])
        XCTAssertEqual(draft.deliver, "discord:123")
        XCTAssertEqual(draft.skills, ["web-search", "my-custom"])

        draft.keepChoices(madeBefore: draft, offeredTargets: ["local"], offeredSkills: nil)
        XCTAssertEqual(draft.deliver, "local", "With no target left, delivery falls back to local")
        XCTAssertEqual(draft.skills, ["web-search", "my-custom"], "A skill list that didn't load checks nothing")

        var retargeted = earlier
        retargeted.deliver = "telegram"
        retargeted.keepChoices(madeBefore: earlier, offeredTargets: ["local"], offeredSkills: nil)
        XCTAssertEqual(retargeted.deliver, "telegram", "A target chosen since the pick stays")
    }
}

extension CronManagementViewModelTests {
    @MainActor
    func testHermesListShowsEveryProfilesTasksWithTheirRunningAndRecentState() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path == "/api/cron/jobs" ? .json(200, .array([
                HermesCronFixture.job("a1", profile: "default", ["fire_claim": .object(["at": .string("2026-10-05T09:00:00-04:00")])]),
                HermesCronFixture.job("b2", profile: "research", ["last_run_at": .string("2026-10-05T08:00:00-04:00"),
                                                                  "last_status": .string("ok")])
            ])) : nil
        }
        let viewModel = TasksViewModel(server: URL(string: "https://hermes.example")!, client: client)

        await viewModel.load()

        XCTAssertEqual(viewModel.jobs.map(\.profileLabel), ["Default", "research"])
        XCTAssertEqual(viewModel.runningJobIDs, ["a1"])
        XCTAssertEqual(viewModel.recentRuns.map(\.jobId), ["b2"])
        XCTAssertNil(viewModel.deliveryOptions, "The editor reads targets for the Task's own Profile")
        XCTAssertNil(viewModel.recentRunsTask, "The host has no recent-runs feed")
        XCTAssertEqual(HermesHostFixture.requests.compactMap(\.url?.path).filter { $0.hasPrefix("/api/cron") }, ["/api/cron/jobs"])
    }

    @MainActor
    func testHermesSchedulerNoticeStartsPastThreeMissedTicks() async throws {
        let rows: [(BotJSON, enabled: Bool, expected: Double?)] = [
            (.number(180), true, nil), (.number(181), true, 181), (.null, true, nil), (.number(900), false, nil)
        ]
        for row in rows {
            HermesHostFixture.reset()
            let client = HermesCronFixture.client { request in
                request.url?.path == "/api/cron/jobs" ? .json(200, .array([
                    HermesCronFixture.job("a1", profile: "default", ["scheduler_heartbeat_age_s": row.0,
                                                                     "enabled": .bool(row.enabled)])
                ])) : nil
            }
            let viewModel = TasksViewModel(server: URL(string: "https://hermes.example")!, client: client)

            await viewModel.load()

            XCTAssertEqual(viewModel.schedulerStallAge, row.expected, "\(row.0), enabled \(row.enabled)")
        }
    }

    @MainActor
    func testHermesCreateTheSchedulerCouldNotRegisterIsSavedWithItsWarning() async throws {
        let client = HermesCronFixture.client { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST"?, "/api/cron/jobs"?):
                return .json(424, .object(["detail": .object(["error": .string("Saved, not registered.")])]))
            case ("GET"?, "/api/cron/jobs"?):
                return .json(200, .array([HermesCronFixture.job("new1", profile: "research")]))
            default: return nil
            }
        }
        let viewModel = TasksViewModel(server: URL(string: "https://hermes.example")!, client: client)

        let didCreate = await viewModel.create(from: CronJobEditorDraft(prompt: "p", schedule: "0 9 * * *", profile: "research"))

        XCTAssertTrue(didCreate)
        XCTAssertEqual(viewModel.saveWarning, "Saved, not registered.")
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertEqual(viewModel.jobs.map(\.jobId), ["new1"])
    }

    @MainActor
    func testHermesEditKeepsTheTasksProfile() async throws {
        let client = HermesCronFixture.client { request in
            request.httpMethod == "PUT" ? .json(200, HermesCronFixture.job("a1", profile: "research")) : nil
        }
        let job = try XCTUnwrap(HermesCronFixture.decode([HermesCronFixture.job("a1", profile: "research")]).first)
        let viewModel = TaskDetailViewModel(job: job, runningElapsed: nil, server: URL(string: "https://hermes.example")!,
                                            client: client)
        var draft = CronJobEditorDraft(job: job)
        draft.applyProfileSelection("default")

        let didUpdate = await viewModel.update(from: draft, original: CronJobEditorDraft(job: job))

        XCTAssertTrue(didUpdate)
        let request = try XCTUnwrap(HermesHostFixture.requests.last)
        XCTAssertEqual(request.url?.query, "profile=research")
        let updates = try XCTUnwrap(HermesCronFixture.body(request)["updates"].fields)
        XCTAssertNil(updates["profile"])
    }

    @MainActor
    func testHermesPauseResumeAndDeleteUpdateTheListAndAFailureLeavesTheRow() async throws {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs":
                return .json(200, .array([HermesCronFixture.job("a1", profile: "research"),
                                          HermesCronFixture.job("b2", profile: "default")]))
            case "/api/cron/jobs/a1/pause":
                return .json(200, HermesCronFixture.job("a1", profile: "research", ["enabled": .bool(false), "state": .string("paused")]))
            case "/api/cron/jobs/a1/resume": return .json(200, HermesCronFixture.job("a1", profile: "research"))
            case "/api/cron/jobs/b2/resume": return .json(500, .string("Internal Server Error"))
            case "/api/cron/jobs/b2": return .json(200, .object(["ok": .bool(true)]))
            default: return nil
            }
        }
        let viewModel = TasksViewModel(server: URL(string: "https://hermes.example")!, client: client)
        await viewModel.load()

        await viewModel.pause(viewModel.jobs[0])
        XCTAssertEqual(viewModel.jobs.map(\.state), ["paused", "scheduled"])
        await viewModel.resume(viewModel.jobs[0])
        XCTAssertEqual(viewModel.jobs.map(\.state), ["scheduled", "scheduled"])

        await viewModel.resume(viewModel.jobs[1])
        XCTAssertEqual(viewModel.jobs.map(\.state), ["scheduled", "scheduled"], "A failure leaves the row as it was")
        XCTAssertEqual(viewModel.actionErrorMessage, "The Hermes server hit an internal error. Check the server logs, then try again.")

        await viewModel.delete(viewModel.jobs[1])
        XCTAssertEqual(viewModel.jobs.map(\.jobId), ["a1"])
        XCTAssertEqual(HermesHostFixture.requests.last?.url?.query, "profile=default")
    }

    @MainActor
    func testHermesTaskDetailReadsTheJobFromTheList() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path == "/api/cron/jobs" ? .json(200, .array([
                HermesCronFixture.job("a1", profile: "research", ["latest_execution": .object(["status": .string("running")])])
            ])) : nil
        }
        let job = try XCTUnwrap(HermesCronFixture.decode([HermesCronFixture.job("a1", profile: "research")]).first)
        let viewModel = TaskDetailViewModel(job: job, runningElapsed: nil, server: URL(string: "https://hermes.example")!,
                                            client: client)

        await viewModel.load()

        XCTAssertEqual(viewModel.runningElapsed, 0)
        XCTAssertEqual(HermesHostFixture.count("/api/cron/jobs"), 1)
        guard case .upsert(let forwarded)? = viewModel.lastMutation else {
            return XCTFail("The list gets the job the detail re-read")
        }
        XCTAssertEqual(forwarded.latestExecution?.status, "running")
    }

    @MainActor
    func testHermesTaskDetailKeepsAPauseThatFinishedDuringItsListRead() async throws {
        let client = HermesCronFixture.client { request in
            switch request.url?.path {
            case "/api/cron/jobs": return .park
            case "/api/cron/jobs/a1/pause":
                return .json(200, HermesCronFixture.job("a1", profile: "research", ["enabled": .bool(false), "state": .string("paused")]))
            default: return nil
            }
        }
        let job = try XCTUnwrap(HermesCronFixture.decode([HermesCronFixture.job("a1", profile: "research")]).first)
        let viewModel = TaskDetailViewModel(job: job, runningElapsed: 12, server: URL(string: "https://hermes.example")!,
                                            client: client)
        let listRead = expectation(description: "the list read is out")
        HermesHostFixture.onPark = { listRead.fulfill() }

        let load = Task { await viewModel.load() }
        await fulfillment(of: [listRead], timeout: 5)
        let didPause = await viewModel.pause()
        HermesHostFixture.releaseParked(.json(200, .array([
            HermesCronFixture.job("a1", profile: "research", ["latest_execution": .object(["status": .string("running")])])
        ])))
        await load.value

        XCTAssertTrue(didPause)
        XCTAssertEqual(viewModel.job.state, "paused")
        XCTAssertEqual(viewModel.runningElapsed, 12, "Pausing a schedule leaves its run going")
        XCTAssertEqual(viewModel.lastMutation, .upsert(viewModel.job))
    }
}

@MainActor final class HermesRunNowTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let clock = RunNowClock()


    func testATriggerReplyIsTheOutcome() async throws {
        let client = HermesCronFixture.client { request in
            request.url?.path == "/api/cron/jobs/a1/trigger" ? .json(200, HermesCronFixture.job("a1", profile: "research", [
                "last_run_at": .string("2026-10-05T23:33:41.890071-04:00"), "last_status": .string("ok")
            ])) : nil
        }
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: client,
                                            sleep: clock.sleep)

        let didRun = await viewModel.runNow()

        XCTAssertTrue(didRun)
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertEqual(viewModel.job.lastStatus, "ok")
        XCTAssertNil(viewModel.runningElapsed, "The run is over")
        XCTAssertEqual(viewModel.runNowState, .idle)
        XCTAssertEqual(viewModel.lastMutation, .upsert(viewModel.job))
        let sent = HermesHostFixture.requests.filter { $0.url?.path.hasPrefix("/api/cron") == true }
        XCTAssertEqual(sent.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")?\($0.url?.query ?? "")" },
                       ["POST /api/cron/jobs/a1/trigger?profile=research"], "One trigger, in the Task's Profile")
    }

    func testARunTheTunnelGaveUpOnEndsInTheHostsOutcome() async throws {
        let failures: [(String, Error)] = [
            ("524", BotFailure.rejected(524)),
            ("timeout", APIError.network(underlying: URLError(.timedOut))),
            ("dropped", APIError.network(underlying: URLError(.networkConnectionLost)))
        ]
        for (label, failure) in failures {
            let clock = RunNowClock()
            let host = RunNowHost(lists: [[Self.running], [Self.finished]])
            let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                                sleep: clock.sleep)

            let run = Task { await viewModel.runNow() }
            await clock.waitUntilSleeping(1)
            XCTAssertEqual(viewModel.runNowState, .requested, "\(label): not running until the host says so")
            host.answerTrigger(0, .failure(failure))

            clock.advance()
            await clock.waitUntilSleeping(2)
            XCTAssertEqual(viewModel.runNowState, .running, label)
            XCTAssertNil(viewModel.actionErrorMessage, label)

            clock.advance()
            let didRun = await run.value

            XCTAssertTrue(didRun, label)
            XCTAssertEqual(viewModel.runNowState, .idle, label)
            XCTAssertEqual(viewModel.job.lastStatus, "error", "\(label): the host's outcome")
            XCTAssertNil(viewModel.actionErrorMessage, label)
            XCTAssertEqual(host.triggers, ["a1?profile=research"], label)
            XCTAssertEqual(host.listReads, 2, label)
        }
    }

    func testAlreadyRunningShowsTheTaskRunning() async throws {
        let host = RunNowHost(lists: [[Self.running], [Self.finished]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                            sleep: clock.sleep)

        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        host.answerTrigger(0, .failure(HermesRefusal(detail: "Job is already running or was claimed by another scheduler")))
        await clock.waitUntilSleeping(2)

        XCTAssertEqual(viewModel.runNowState, .running)
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertEqual(host.listReads, 1, "Read as soon as the host refused")

        clock.advance()
        let didRun = await run.value
        XCTAssertTrue(didRun)
        XCTAssertEqual(viewModel.job.lastStatus, "error")
    }

    func testARefusalTheListDoesNotExplainShowsTheHostsReason() async throws {
        let host = RunNowHost(lists: [[HermesCronFixture.job("a1", profile: "research")]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                            sleep: clock.sleep)

        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        host.answerTrigger(0, .failure(HermesRefusal(detail: "Cron provider 'chronos' does not support atomic forced firing of paused jobs")))
        let didRun = await run.value

        XCTAssertFalse(didRun)
        XCTAssertEqual(viewModel.runNowState, .idle)
        XCTAssertEqual(viewModel.actionErrorMessage,
                       "The server rejected the request: Cron provider 'chronos' does not support atomic forced firing of paused jobs")
        XCTAssertEqual(host.listReads, 1)
    }

    func testAPausedTaskAsksFirstAndEndsResumed() async throws {
        let paused = try Self.job(["enabled": .bool(false), "state": .string("paused")])
        let completed = try Self.job(["enabled": .bool(false), "state": .string("completed")])
        XCTAssertEqual([CronFeatures.hermes.runNowResumes(paused), CronFeatures.hermes.runNowResumes(try Self.job()),
                        CronFeatures.webui.runNowResumes(paused)], [true, false, false])
        XCTAssertEqual([CronFeatures.hermes.offersRunNow(for: completed), CronFeatures.hermes.offersRunNow(for: paused),
                        CronFeatures.webui.offersRunNow(for: completed)], [false, true, true])

        let host = RunNowHost(lists: [])
        let viewModel = TaskDetailViewModel(job: paused, runningElapsed: nil, server: server, client: host, sleep: clock.sleep)
        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        host.answerTrigger(0, .success(CronMutationResponse(ok: true, job: try Self.job(Self.finishedFields), error: nil)))
        let didRun = await run.value

        XCTAssertTrue(didRun)
        XCTAssertEqual(viewModel.job.enabled, true)
        XCTAssertEqual(viewModel.job.status, .error, "Resumed, with the run's own outcome")
        XCTAssertEqual(host.listReads, 0)
    }

    func testLeavingTheScreenStopsTheReadsAndNeverResendsTheTrigger() async throws {
        let host = RunNowHost(lists: [[Self.running]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                            sleep: clock.sleep)

        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        clock.advance()
        await clock.waitUntilSleeping(2)
        run.cancel()
        let didRun = await run.value
        clock.advance()

        XCTAssertFalse(didRun)
        XCTAssertEqual(viewModel.runNowState, .idle)
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertEqual(host.listReads, 1)
        XCTAssertEqual(host.triggers, ["a1?profile=research"])
        host.answerTrigger(0, .failure(BotFailure.rejected(524)))
    }

    func testAStaleReplyNeverStandsInForALaterRun() async throws {
        let host = RunNowHost(lists: [])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                            sleep: clock.sleep)
        let first = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        first.cancel()
        _ = await first.value

        let second = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(2)
        host.answerTrigger(0, .success(CronMutationResponse(ok: true, job: try Self.job([
            "last_run_at": .string("2026-10-05T09:00:00-04:00"), "last_status": .string("ok")
        ]), error: nil)))
        host.answerTrigger(1, .success(CronMutationResponse(ok: true, job: try Self.job(Self.finishedFields), error: nil)))
        let didRun = await second.value

        XCTAssertTrue(didRun)
        XCTAssertEqual(viewModel.job.lastStatus, "error", "The later run's outcome")
        XCTAssertEqual(viewModel.lastMutation, .upsert(viewModel.job))
        XCTAssertEqual(host.triggers.count, 2)
    }

    func testARowsRunNowShowsTheRunOnTheList() async throws {
        let host = RunNowHost(lists: [[HermesCronFixture.job("a1", profile: "research")], [Self.running], [Self.finished]])
        let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
        await viewModel.load()
        let job = try XCTUnwrap(viewModel.jobs.first)

        let run = Task { await viewModel.runNow(job) }
        await clock.waitUntilSleeping(1)
        XCTAssertTrue(viewModel.isPendingAction(job))
        XCTAssertEqual(viewModel.runningJobIDs, [])

        clock.advance()
        await clock.waitUntilSleeping(2)
        XCTAssertEqual(viewModel.runningJobIDs, ["a1"])

        clock.advance()
        await run.value
        XCTAssertEqual(viewModel.runningJobIDs, [])
        XCTAssertEqual(viewModel.jobs.map(\.lastStatus), ["error"])
        XCTAssertFalse(viewModel.isPendingAction(job))
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertEqual(host.triggers, ["a1?profile=research"])
        host.answerTrigger(0, .failure(BotFailure.rejected(524)))
    }

    func testLeavingTheTasksScreenEndsARowsRunNowWithoutAnError() async throws {
        let host = RunNowHost(lists: [[HermesCronFixture.job("a1", profile: "research")]])
        let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
        await viewModel.load()
        let job = try XCTUnwrap(viewModel.jobs.first)

        let run = Task { await viewModel.runNow(job) }
        await clock.waitUntilSleeping(1)
        run.cancel()
        await run.value

        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertFalse(viewModel.isPendingAction(job))
        host.answerTrigger(0, .failure(BotFailure.rejected(524)))
    }

    func testARowsRunNowReadNeverUndoesAChangeMadeWhileItWasOut() async throws {
        let idle = HermesCronFixture.job("a1", profile: "research")
        let active = HermesCronFixture.job("b2", profile: "research")
        let paused = HermesCronFixture.job("b2", profile: "research", ["enabled": .bool(false)])
        let cases: [(String, [[BotJSON]], @MainActor (TasksViewModel, CronJob) async -> Void, [String])] = [
            ("delete", [[idle, active], [Self.running, active], [Self.finished]],
             { await $0.delete($1) }, ["a1 active"]),
            ("refresh", [[idle, active], [Self.running, active], [Self.running, paused], [Self.finished, paused]],
             { viewModel, _ in await viewModel.load() }, ["a1 active", "b2 paused"])
        ]
        for (label, lists, change, expected) in cases {
            let clock = RunNowClock()
            let host = RunNowHost(lists: lists)
            let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
            await viewModel.load()
            let jobs = viewModel.jobs

            let run = Task { await viewModel.runNow(jobs[0]) }
            await clock.waitUntilSleeping(1)
            host.duringListRead = { await change(viewModel, jobs[1]) }
            clock.advance()
            await clock.waitUntilSleeping(2)
            XCTAssertEqual(viewModel.jobs.map { "\($0.jobId ?? "") \($0.enabled == false ? "paused" : "active")" },
                           expected, "\(label): the change stays")

            clock.advance()
            await run.value
            XCTAssertEqual(viewModel.jobs.first?.lastStatus, "error", label)
            host.answerTrigger(0, .failure(BotFailure.rejected(524)))
        }
    }

    func testReadsThatKeepFailingEndRunNowWithWhy() async throws {
        let host = RunNowHost(lists: [])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, server: server, client: host,
                                            sleep: clock.sleep)

        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        host.answerTrigger(0, .failure(BotFailure.rejected(524)))
        clock.advance()
        await clock.waitUntilSleeping(2)
        clock.advance()
        await clock.waitUntilSleeping(3)
        XCTAssertEqual(viewModel.runNowState, .requested, "Two failed reads still wait")
        XCTAssertNil(viewModel.actionErrorMessage)

        clock.advance()
        let didRun = await run.value

        XCTAssertFalse(didRun)
        XCTAssertEqual(viewModel.runNowState, .idle)
        let why = try XCTUnwrap(viewModel.actionErrorMessage)
        XCTAssertFalse(why.localizedCaseInsensitiveContains("webui"), "A Hermes host is not hermes-webui: \(why)")
        XCTAssertEqual(host.listReads, 3)
        XCTAssertEqual(host.triggers, ["a1?profile=research"])
    }

    func testStopFollowsTheRunUntilItEndsAndKeepsTheSchedule() async throws {
        let host = RunNowHost(lists: [[Self.liveRun], [Self.stopped]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: 12, tracksLiveRuns: true, server: server,
                                            client: host, sleep: clock.sleep)
        XCTAssertTrue(viewModel.offersStop)

        let stop = Task { await viewModel.stop() }
        await clock.waitUntilSleeping(1)
        XCTAssertTrue(viewModel.isStopping)
        clock.advance()
        await clock.waitUntilSleeping(2)
        XCTAssertTrue(viewModel.isStopping, "Still running after the first read")
        clock.advance()
        let didStop = await stop.value

        XCTAssertTrue(didStop)
        XCTAssertFalse(viewModel.isStopping)
        XCTAssertFalse(viewModel.offersStop)
        XCTAssertNil(viewModel.runningElapsed)
        XCTAssertEqual(viewModel.actionNotice, "Stopped")
        XCTAssertEqual(viewModel.job.lastRunStop, CronRunStop(reason: "cancelled on request (Stop)"))
        XCTAssertNil(viewModel.job.failure)
        XCTAssertEqual([viewModel.job.state, viewModel.job.nextRunAt.map { _ in "next" }], ["scheduled", "next"])
        XCTAssertEqual(host.cancels, ["a1?profile=research"])
        XCTAssertEqual(host.triggers, [])
        XCTAssertEqual(viewModel.lastMutation, .upsert(viewModel.job))
    }

    func testARunThatEndsBeforeTheStopLandsSaysSo() async throws {
        let host = RunNowHost(lists: [[Self.finished]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: 12, tracksLiveRuns: true, server: server,
                                            client: host, sleep: clock.sleep)

        let stop = Task { await viewModel.stop() }
        await clock.waitUntilSleeping(1)
        clock.advance()
        let didStop = await stop.value

        XCTAssertTrue(didStop)
        XCTAssertEqual(viewModel.actionNotice, "Finished before it could stop")
    }

    func testAStopWithNothingInFlightShowsTheHostsDetailAndReloads() async throws {
        let host = RunNowHost(lists: [[Self.stopped]])
        host.cancelAnswer = CronCancelResponse(cancelled: false, detail: "No run of this job is in flight — nothing to cancel.")
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: 12, tracksLiveRuns: true, server: server,
                                            client: host, sleep: clock.sleep)

        let didStop = await viewModel.stop()

        XCTAssertTrue(didStop)
        XCTAssertEqual(viewModel.actionNotice, "No run of this job is in flight — nothing to cancel.")
        XCTAssertNil(viewModel.actionErrorMessage)
        XCTAssertFalse(viewModel.isStopping)
        XCTAssertNil(viewModel.runningElapsed)
        XCTAssertEqual(host.listReads, 1)
        XCTAssertEqual(clock.begun, 0)
    }

    func testAStopDuringRunNowLetsRunNowSettleIt() async throws {
        let host = RunNowHost(lists: [[Self.liveRun], [Self.stopped]])
        let viewModel = TaskDetailViewModel(job: try Self.job(), runningElapsed: nil, tracksLiveRuns: true, server: server,
                                            client: host, sleep: clock.sleep)
        let run = Task { await viewModel.runNow() }
        await clock.waitUntilSleeping(1)
        host.answerTrigger(0, .failure(BotFailure.rejected(524)))
        clock.advance()
        await clock.waitUntilSleeping(2)
        XCTAssertTrue(viewModel.offersStop)

        let didStop = await viewModel.stop()
        XCTAssertTrue(didStop)
        XCTAssertTrue(viewModel.isStopping)
        XCTAssertEqual(clock.begun, 2, "Run Now's reads follow the stop")

        clock.advance()
        let didRun = await run.value

        XCTAssertTrue(didRun)
        XCTAssertFalse(viewModel.isStopping)
        XCTAssertEqual(viewModel.actionNotice, "Stopped")
        XCTAssertEqual(host.listReads, 2)
        XCTAssertEqual(host.cancels, ["a1?profile=research"])
    }

    func testARowsStopShowsTheStopOnTheList() async throws {
        let host = RunNowHost(lists: [[Self.liveRun], [Self.liveRun], [Self.stopped]])
        let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
        await viewModel.load()
        let job = try XCTUnwrap(viewModel.jobs.first)
        XCTAssertTrue(viewModel.offersStop(for: job))
        XCTAssertTrue(viewModel.offersMissedRuns)

        let stop = Task { await viewModel.stop(job) }
        await clock.waitUntilSleeping(1)
        XCTAssertTrue(viewModel.isStopping(job))
        clock.advance()
        await clock.waitUntilSleeping(2)
        XCTAssertEqual(viewModel.runningJobIDs, ["a1"])
        clock.advance()
        await stop.value

        XCTAssertEqual(viewModel.runningJobIDs, [])
        XCTAssertFalse(viewModel.isStopping(job))
        XCTAssertEqual(viewModel.actionNotice, "Stopped")
        XCTAssertEqual(viewModel.jobs.first?.lastStatus, "cancelled")
        XCTAssertEqual(host.cancels, ["a1?profile=research"])
    }

    func testStopEndsWithErrorWhenTaskIsDeletedElsewhere() async throws {
        let host = RunNowHost(lists: [[Self.liveRun], []])
        let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
        await viewModel.load()
        let job = try XCTUnwrap(viewModel.jobs.first)

        let stop = Task { await viewModel.stop(job) }
        await clock.waitUntilSleeping(1)
        clock.advance()
        await stop.value

        XCTAssertFalse(viewModel.isStopping(job))
        XCTAssertNil(viewModel.actionNotice)
        XCTAssertEqual(viewModel.actionErrorMessage, "This task is no longer available.")
        XCTAssertEqual(host.listReads, 2)
    }

    func testAnEmptyListStillOffersMissedRunsWhileOldHostsHideIt() async throws {
        let emptyHost = RunNowHost(lists: [[]])
        let emptyModel = TasksViewModel(server: server, client: emptyHost, sleep: clock.sleep)
        await emptyModel.load()
        XCTAssertTrue(emptyModel.offersMissedRuns)

        let oldHost = RunNowHost(lists: [[HermesCronFixture.job("old", profile: "default")]])
        let oldModel = TasksViewModel(server: server, client: oldHost, sleep: clock.sleep)
        await oldModel.load()
        XCTAssertFalse(oldModel.offersMissedRuns)
    }

    func testAStaleListReadDoesNotEndStop() async throws {
        let host = RunNowHost(lists: [[Self.liveRun], [Self.stopped], [Self.liveRun], [Self.stopped]])
        let viewModel = TasksViewModel(server: server, client: host, sleep: clock.sleep)
        await viewModel.load()
        let job = try XCTUnwrap(viewModel.jobs.first)
        var didOverlap = false
        host.duringListRead = {
            guard !didOverlap else { return }
            didOverlap = true
            await viewModel.load()
        }

        let stop = Task { await viewModel.stop(job) }
        await clock.waitUntilSleeping(1)
        clock.advance()
        await clock.waitUntilSleeping(2)
        XCTAssertEqual(viewModel.runningJobIDs, ["a1"])
        clock.advance()
        await stop.value

        XCTAssertEqual(viewModel.runningJobIDs, [])
        XCTAssertEqual(viewModel.actionNotice, "Stopped")
    }

    private static let liveRun = HermesCronFixture.job("a1", profile: "research", [
        "live_execution": .object(["id": .string("exec-1"), "status": .string("running")]),
        "latest_execution": .object(["status": .string("running")])
    ])
    private static let stopped = HermesCronFixture.job("a1", profile: "research", [
        "last_run_at": .string("2026-10-05T23:34:44.738586-04:00"), "last_status": .string("cancelled"),
        "live_execution": .null,
        "latest_execution": .object(["status": .string("cancelled"), "error": .string("cancelled on request (Stop)")])
    ])
    private static let running = HermesCronFixture.job("a1", profile: "research", [
        "fire_claim": .object(["by": .string("host:1")]), "latest_execution": .object(["status": .string("running")])
    ])
    private static let finishedFields: [String: BotJSON] = [
        "last_run_at": .string("2026-10-05T23:34:44.738586-04:00"), "last_status": .string("error"),
        "last_error": .string("boom")
    ]
    private static let finished = HermesCronFixture.job("a1", profile: "research", finishedFields.merging([
        "latest_execution": .object(["status": .string("failed")])
    ]) { $1 })

    private static func job(_ overrides: [String: BotJSON] = [:]) throws -> CronJob {
        try XCTUnwrap(HermesCronFixture.decode([HermesCronFixture.job("a1", profile: "research", overrides)]).first)
    }
}

@MainActor final class RunNowClock {
    private var sleeps = CallCount()
    var begun: Int { sleeps.value }
    private var sleepers: [Int: CheckedContinuation<Void, Error>] = [:]

    var sleep: @MainActor @Sendable (Duration) async throws -> Void { { try await self.hold($0) } }

    private func hold(_ duration: Duration) async throws {
        XCTAssertEqual(duration, TaskDetailViewModel.runNowReadInterval)
        let id = sleeps.value + 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sleepers[id] = continuation
                sleeps.record()
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    func waitUntilSleeping(_ count: Int) async {
        await awaitSignal(sleeps.expectation(reaching: count))
    }

    func advance() {
        let waiting = sleepers.values
        sleepers = [:]
        waiting.forEach { $0.resume() }
    }
}

@MainActor final class RunNowHost: CronDataClient {
    nonisolated var cronFeatures: CronFeatures { .hermes }
    private(set) var triggers: [String] = []
    private(set) var cancels: [String] = []
    private(set) var listReads = 0
    var cancelAnswer = CronCancelResponse(cancelled: true, detail: "Cancel requested; the run stops at its next cancel check.")
    var duringListRead: (@MainActor () async -> Void)?
    var chatConnection: BotConnection?
    var profiles: @MainActor () async throws -> [String] = { throw BotFailure.unsupported }
    private let lists: [[BotJSON]]
    private var answers: [Int: CheckedContinuation<CronMutationResponse, Error>] = [:]

    init(lists: [[BotJSON]]) { self.lists = lists }

    func answerTrigger(_ index: Int, _ result: Result<CronMutationResponse, Error>) {
        answers.removeValue(forKey: index)?.resume(with: result)
    }

    func runCron(jobID: String, profile: String?) async throws -> CronMutationResponse {
        triggers.append("\(jobID)?profile=\(profile ?? "")")
        let index = triggers.count - 1
        return try await withCheckedThrowingContinuation { answers[index] = $0 }
    }

    func cancelCronRun(jobID: String, profile: String?) async throws -> CronCancelResponse {
        cancels.append("\(jobID)?profile=\(profile ?? "")")
        return cancelAnswer
    }

    func cronJobs() async throws -> CronJobList {
        listReads += 1
        let read = listReads
        if let during = duringListRead {
            duringListRead = nil
            await during()
        }
        guard !lists.isEmpty else { throw APIError.network(underlying: URLError(.cannotConnectToHost)) }
        return CronJobList(hermesJobs: try HermesCronFixture.decode(lists[min(read, lists.count) - 1]))
    }

    func cronRecent() async throws -> CronRecentCompletionsResponse { throw BotFailure.unsupported }
    func cronDeliveryOptions(profile _: String?) async throws -> CronDeliveryOptionsResponse { throw BotFailure.unsupported }
    func createCron(prompt _: String, schedule _: String, name _: String?, deliver _: String?, skills _: [String],
                    model _: String?, provider _: String?, profile _: String?, toastNotifications _: Bool,
                    missedRuns _: CronMissedRuns?) async throws -> CronMutationResponse { throw BotFailure.unsupported }
    func updateCron(jobID _: String, prompt _: String?, schedule _: String?, name _: String?, deliver _: String?,
                    skills _: [String]?, model _: String?, provider _: String?, profile _: String?,
                    toastNotifications _: Bool?, missedRuns _: CronMissedRuns?) async throws -> CronMutationResponse {
        throw BotFailure.unsupported
    }
    func pauseCron(jobID _: String, profile _: String?) async throws -> CronMutationResponse {
        throw BotFailure.unsupported
    }
    func resumeCron(jobID _: String, profile _: String?) async throws -> CronMutationResponse { throw BotFailure.unsupported }
    func deleteCron(jobID _: String, profile _: String?) async throws -> CronMutationResponse {
        CronMutationResponse(ok: true, job: nil, error: nil)
    }
    func cronOutput(jobID _: String, limit _: Int?) async throws -> CronOutputResponse { throw BotFailure.unsupported }
    func cronHistory(jobID _: String, profile _: String?, offset _: Int, limit _: Int) async throws -> CronRunHistoryResponse {
        throw BotFailure.unsupported
    }
    func cronRunDetail(jobID _: String, profile _: String?, run _: CronRunHistoryItem) async throws -> CronRunDetailResponse {
        throw BotFailure.unsupported
    }
    func cronModelGroups(profile _: String?) async throws -> [ModelCatalogGroup] { throw BotFailure.unsupported }
    func cronProfiles() async throws -> [ProfileSummary] {
        try await profiles().map {
            ProfileSummary(name: $0, path: nil, isDefault: nil, isActive: nil, model: nil, provider: nil, skillCount: nil)
        }
    }
    func cronSkills(profile _: String?) async throws -> [SkillSummary] { throw BotFailure.unsupported }
}

@MainActor enum HermesCronFixture {
    static func client(_ script: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> HermesCronClient {
        let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                   username: "user", password: "secret")
        return HermesCronClient(http: HermesConnection(connection: record, configuration: HermesHostFixture.configuration(script)))
    }

    static func job(_ id: String, profile: String, _ overrides: [String: BotJSON] = [:]) -> BotJSON {
        var fields = (try? JSONDecoder().decode(BotJSON.self, from: Data(#"""
        {"name": "Morning digest", "prompt": "Summarize the news", "skills": [], "skill": null, "model": null,
         "provider": null, "schedule": {"kind": "cron", "expr": "0 9 * * *", "display": "0 9 * * *"},
         "schedule_display": "0 9 * * *", "repeat": {"times": null, "completed": 0}, "enabled": true,
         "state": "scheduled", "paused_at": null, "next_run_at": "2026-10-06T09:00:00-04:00", "last_run_at": null,
         "last_status": null, "last_error": null, "last_delivery_error": null, "deliver": "local",
         "hermes_home": "/Users/someone/.hermes/profiles/x", "is_default_profile": false,
         "scheduler_heartbeat_age_s": null, "latest_execution": null}
        """#.utf8)))?.fields ?? [:]
        fields["id"] = .string(id)
        fields["profile"] = .string(profile)
        fields["profile_name"] = .string(profile)
        fields.merge(overrides) { $1 }
        return .object(fields)
    }

    static func decode(_ jobs: [BotJSON]) throws -> [CronJob] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([CronJob].self, from: JSONEncoder().encode(jobs))
    }

    static func body(_ request: URLRequest) -> BotJSON {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(buffer, count: read)
            }
        }
        return (try? JSONDecoder().decode(BotJSON.self, from: data)) ?? .null
    }
}
