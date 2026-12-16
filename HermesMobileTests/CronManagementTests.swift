import XCTest
import AVFoundation
import ImageIO
import os
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class CronManagementModelTests: XCTestCase {
    func testCronMutationResponseDecodesAliasesAndStringSchedule() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let response = try decoder.decode(
            CronMutationResponse.self,
            from: Data("""
            {
              "ok": true,
              "job": {
                "job_id": "job-aliased",
                "name": "Aliased task",
                "prompt": 42,
                "schedule": "0 9 * * *",
                "enabled": "true",
                "state": "scheduled",
                "model": "@openai:gpt-5.5",
                "profile": "work",
                "toast_notifications": "yes"
              }
            }
            """.utf8)
        )

        let job = try XCTUnwrap(response.job)
        XCTAssertEqual(job.jobId, "job-aliased")
        XCTAssertEqual(job.prompt, "42")
        XCTAssertEqual(job.scheduleText, "0 9 * * *")
        XCTAssertEqual(job.status, .active)
        XCTAssertEqual(job.model, "@openai:gpt-5.5")
        XCTAssertEqual(job.profile, "work")
        XCTAssertEqual(job.toastNotifications, true)
    }

    func testCronJobEditorDraftRoundTripsUnknownDeliverAndProvider() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let job = try decoder.decode(
            CronJob.self,
            from: Data("""
            {
              "id": "job-legacy",
              "prompt": "Run it",
              "schedule": "0 7 * * *",
              "deliver": "legacy-target",
              "provider": "openai"
            }
            """.utf8)
        )

        let draft = CronJobEditorDraft(job: job)

        XCTAssertEqual(draft.deliver, "legacy-target")
        XCTAssertEqual(draft.trimmedDeliver, "legacy-target")
        XCTAssertEqual(draft.provider, "openai")
    }

    func testCronDeliverPickerFallsBackWithoutUsableOptions() {
        XCTAssertNil(CronDeliverPicker.options(serverOptions: nil, currentValue: "local"))
        XCTAssertNil(CronDeliverPicker.options(serverOptions: [], currentValue: "local"))
        XCTAssertNil(
            CronDeliverPicker.options(
                serverOptions: [CronDeliveryOption(value: "  ", label: "Blank"), CronDeliveryOption(value: nil, label: "No value")],
                currentValue: "local"
            )
        )
        XCTAssertNil(
            CronDeliverPicker.options(
                serverOptions: [CronDeliveryOption(value: "local", label: "Local")],
                currentValue: "   "
            ),
            "A blank draft value has nothing safe to select, so free text is kept."
        )
    }

    func testCronDeliverPickerKeepsUnknownValueAsCustomRow() throws {
        let serverOptions = [
            CronDeliveryOption(value: "local", label: "Local (save output only)"),
            CronDeliveryOption(value: "origin", label: "Origin (reply to creator)"),
            CronDeliveryOption(value: "origin", label: "Duplicate ignored"),
            CronDeliveryOption(value: "telegram", label: nil)
        ]

        let options = try XCTUnwrap(
            CronDeliverPicker.options(serverOptions: serverOptions, currentValue: "legacy-target")
        )

        XCTAssertEqual(options.map(\.value), ["local", "origin", "telegram", "legacy-target"])
        XCTAssertEqual(options.map(\.isCustom), [false, false, false, true])
        XCTAssertEqual(options.first?.label, "Local (save output only)")
        XCTAssertEqual(options[2].label, "telegram", "Missing labels fall back to the raw value.")

        let knownValue = try XCTUnwrap(
            CronDeliverPicker.options(serverOptions: serverOptions, currentValue: "origin")
        )
        XCTAssertEqual(knownValue.map(\.value), ["local", "origin", "telegram"])
        XCTAssertFalse(knownValue.contains(where: \.isCustom))
    }

    func testCronDeliverPickerPreservesInitialAndLiveCustomValues() throws {
        let serverOptions = [
            CronDeliveryOption(value: "local", label: "Local"),
            CronDeliveryOption(value: "telegram", label: "Telegram")
        ]

        let afterSelection = try XCTUnwrap(
            CronDeliverPicker.options(
                serverOptions: serverOptions,
                currentValue: "telegram",
                initialValue: "legacy-target"
            )
        )
        XCTAssertEqual(afterSelection.map(\.value), ["local", "telegram", "legacy-target"])
        XCTAssertEqual(afterSelection.map(\.isCustom), [false, false, true])

        let typedWhileLoading = try XCTUnwrap(
            CronDeliverPicker.options(
                serverOptions: serverOptions,
                currentValue: "typed-target",
                initialValue: "local"
            )
        )
        XCTAssertEqual(typedWhileLoading.map(\.value), ["local", "telegram", "typed-target"])
        XCTAssertEqual(typedWhileLoading.map(\.isCustom), [false, false, true])

        let sameCustom = try XCTUnwrap(
            CronDeliverPicker.options(
                serverOptions: serverOptions,
                currentValue: "legacy-target",
                initialValue: "legacy-target"
            )
        )
        XCTAssertEqual(sameCustom.map(\.value), ["local", "telegram", "legacy-target"])
        XCTAssertEqual(sameCustom.filter(\.isCustom).count, 1)

        let blankInitial = try XCTUnwrap(
            CronDeliverPicker.options(
                serverOptions: serverOptions,
                currentValue: "local",
                initialValue: "   "
            )
        )
        XCTAssertEqual(blankInitial.map(\.value), ["local", "telegram"])
    }

    func testCronJobEditorDraftRequiresPromptAndSchedule() {
        XCTAssertEqual(
            CronJobEditorDraft(prompt: "", schedule: "0 7 * * *").validationMessage,
            "Prompt is required."
        )
        XCTAssertEqual(
            CronJobEditorDraft(prompt: "Run it", schedule: "   ").validationMessage,
            "Schedule is required."
        )
    }
}

final class CronManagementViewModelTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        HermesHostFixture.reset()
        super.tearDown()
    }

    @MainActor
    func testTasksViewModelCreateInsertsReturnedJob() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/crons/create")

            return apiTestJSONResponse("""
            {
              "ok": true,
              "job": {
                "id": "job-created",
                "name": "Created",
                "prompt": "Run it",
                "schedule": {"kind": "cron", "expr": "0 7 * * *"},
                "enabled": true,
                "state": "scheduled"
              }
            }
            """, for: request)
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        let didCreate = await viewModel.create(
            from: CronJobEditorDraft(
                name: "Created",
                prompt: "Run it",
                schedule: "0 7 * * *"
            )
        )

        XCTAssertTrue(didCreate)
        XCTAssertEqual(viewModel.jobs.map(\.jobId), ["job-created"])
        XCTAssertNil(viewModel.actionErrorMessage)
    }

    @MainActor
    func testTasksViewModelLoadPopulatesDeliveryOptions() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                return apiTestJSONResponse(#"{"jobs": []}"#, for: request)
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                return apiTestJSONResponse(
                    #"{"platforms": [{"value": "local", "label": "Local (save output only)"}]}"#,
                    for: request
                )
            case "/api/crons/recent":
                return apiTestJSONResponse(#"{"completions": []}"#, for: request)
            default:
                XCTFail("Unexpected request: \(request.url?.path ?? "nil")")
                return apiTestJSONResponse("{}", for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        await viewModel.load()

        XCTAssertEqual(viewModel.deliveryOptions?.count, 1)
        XCTAssertEqual(viewModel.deliveryOptions?.first?.value, "local")
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testTasksViewModelLoadToleratesDeliveryOptionsFailure() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                return apiTestJSONResponse(#"{"jobs": [{"id": "job123", "name": "Digest"}]}"#, for: request)
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(#"{"error": "not found"}"#.utf8))
            case "/api/crons/recent":
                return apiTestJSONResponse(#"{"completions": []}"#, for: request)
            default:
                XCTFail("Unexpected request: \(request.url?.path ?? "nil")")
                return apiTestJSONResponse("{}", for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        await viewModel.load()

        XCTAssertNil(viewModel.deliveryOptions, "Endpoint failure must fall back to free-text deliver entry.")
        XCTAssertEqual(viewModel.jobs.map(\.jobId), ["job123"], "Jobs must still load when delivery options fail.")
        XCTAssertNil(viewModel.errorMessage)
    }

    private static let jobsJSON = #"{"jobs": [{"id": "job-a", "name": "Digest"}, {"id": null, "name": "Backup"}]}"#

    @MainActor
    func testTasksViewModelLoadsRecentRunsNewestFirstAndMatchesJobs() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                return apiTestJSONResponse(Self.jobsJSON, for: request)
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                return apiTestJSONResponse(#"{"platforms": []}"#, for: request)
            case "/api/crons/recent":
                return apiTestJSONResponse("""
                {
                  "completions": [
                    {"job_id": "job-a", "name": "Renamed", "completed_at": 100.5},
                    {"job_id": "job-gone", "name": "Deleted", "status": "delivery_failed", "completed_at": 300, "message_count": 1e30},
                    {"job_id": "b-id", "name": "Backup", "status": "ok", "completed_at": "200", "message_count": "4"},
                    {"job_id": "no-time", "name": "Broken", "status": "ok", "completed_at": "soon"}
                  ],
                  "since": 0
                }
                """, for: request)
            default:
                XCTFail("Unexpected request: \(request.url?.path ?? "nil")")
                return apiTestJSONResponse("{}", for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        await viewModel.load()
        await viewModel.recentRunsTask?.value

        XCTAssertEqual(viewModel.recentRuns.map(\.jobId), ["job-gone", "b-id", "job-a"], "Newest first; the entry without a usable time is dropped.")
        XCTAssertEqual(viewModel.recentRuns.map(\.outcome), [.failed, .completed, .unknown])
        XCTAssertEqual(viewModel.recentRuns.map(\.messageCount), [nil, 4, nil], "Out-of-range and string counts decode without trapping.")

        XCTAssertEqual(viewModel.job(for: viewModel.recentRuns[2])?.name, "Digest", "Id wins over a stale name.")
        XCTAssertEqual(viewModel.job(for: viewModel.recentRuns[1])?.name, "Backup", "Name is the fallback when the list has no id.")
        XCTAssertNil(viewModel.job(for: viewModel.recentRuns[0]), "A job missing from the list stays display-only.")
    }

    @MainActor
    func testTasksViewModelKeepsTheNewestListReadInEitherArrivalOrder() async throws {
        for olderAnswersFirst in [true, false] {
            let sent = [expectation(description: "older read out"), expectation(description: "newer read out")]
            let release = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
            let reads = OSAllocatedUnfairLock(initialState: 0)
            let client = makeClient { request in
                switch request.url?.path {
                case "/api/crons":
                    let read = reads.withLock { count in defer { count += 1 }; return count }
                    sent[read].fulfill()
                    release[read].wait()
                    let name = read == 0 ? "Older" : "Newer"
                    return apiTestJSONResponse(#"{"jobs": [{"id": "job", "name": "\#(name)"}]}"#, for: request)
                case "/api/crons/status":
                    return apiTestJSONResponse(#"{"running": {}}"#, for: request)
                case "/api/crons/delivery-options":
                    return apiTestJSONResponse(#"{"platforms": []}"#, for: request)
                default:
                    return apiTestJSONResponse(#"{"completions": []}"#, for: request)
                }
            }
            let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

            let older = Task { await viewModel.load() }
            await fulfillment(of: [sent[0]], timeout: 5)
            let newer = Task { await viewModel.load() }
            await fulfillment(of: [sent[1]], timeout: 5)
            let (first, second) = olderAnswersFirst ? (0, 1) : (1, 0)
            release[first].signal()
            await (first == 0 ? older : newer).value
            release[second].signal()
            await (second == 0 ? older : newer).value

            XCTAssertEqual(viewModel.jobs.map(\.name), ["Newer"], "older answers first: \(olderAnswersFirst)")
        }
    }

    @MainActor
    func testTasksViewModelRefreshKeepsTheRowsWhileOutAndAfterAFailure() async throws {
        let refreshOut = expectation(description: "refresh out")
        let release = DispatchSemaphore(value: 0)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                let read = reads.withLock { count in defer { count += 1 }; return count }
                switch read {
                case 0: return apiTestJSONResponse(#"{"jobs": [{"id": "a", "name": "A"}]}"#, for: request)
                case 1:
                    refreshOut.fulfill()
                    release.wait()
                    return apiTestJSONResponse(#"{"jobs": [{"id": "a", "name": "A"}, {"id": "b", "name": "B"}]}"#, for: request)
                default: return apiTestJSONResponse(#"{"error": "down"}"#, for: request, status: 500)
                }
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                return apiTestJSONResponse(#"{"platforms": []}"#, for: request)
            default:
                return apiTestJSONResponse(#"{"completions": []}"#, for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)
        await viewModel.load()

        let refresh = Task { await viewModel.refresh() }
        await fulfillment(of: [refreshOut], timeout: 5)
        XCTAssertEqual(viewModel.jobs.map(\.name), ["A"])
        XCTAssertFalse(viewModel.isLoading)
        release.signal()
        await refresh.value
        XCTAssertEqual(viewModel.jobs.map(\.name), ["A", "B"])

        await viewModel.refresh()
        XCTAssertEqual(viewModel.jobs.map(\.name), ["A", "B"])
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
    }

    @MainActor
    func testTasksViewModelLoadFinishesWhileRecentRunsAreStillInFlight() async throws {
        let releaseFeed = DispatchSemaphore(value: 0)
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                return apiTestJSONResponse(Self.jobsJSON, for: request)
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                return apiTestJSONResponse(#"{"platforms": []}"#, for: request)
            case "/api/crons/recent":
                releaseFeed.wait()
                return apiTestJSONResponse(
                    #"{"completions": [{"job_id": "job-a", "name": "Digest", "status": "ok", "completed_at": 1}]}"#,
                    for: request
                )
            default:
                XCTFail("Unexpected request: \(request.url?.path ?? "nil")")
                return apiTestJSONResponse("{}", for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        await viewModel.load()

        XCTAssertFalse(viewModel.isLoading, "A pending feed must not hold the list in its loading state.")
        XCTAssertEqual(viewModel.jobs.map(\.name), ["Digest", "Backup"])
        XCTAssertTrue(viewModel.recentRuns.isEmpty, "The group stays absent until the feed answers.")

        releaseFeed.signal()
        await viewModel.recentRunsTask?.value

        XCTAssertEqual(viewModel.recentRuns.map(\.jobId), ["job-a"])
    }

    @MainActor
    func testTasksViewModelLoadToleratesRecentRunsFailure() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/crons":
                return apiTestJSONResponse(Self.jobsJSON, for: request)
            case "/api/crons/status":
                return apiTestJSONResponse(#"{"running": {}}"#, for: request)
            case "/api/crons/delivery-options":
                return apiTestJSONResponse(#"{"platforms": []}"#, for: request)
            case "/api/crons/recent":
                return apiTestJSONResponse(#"{"error": "not found"}"#, for: request, status: 404)
            default:
                XCTFail("Unexpected request: \(request.url?.path ?? "nil")")
                return apiTestJSONResponse("{}", for: request)
            }
        }
        let viewModel = TasksViewModel(server: try XCTUnwrap(URL(string: "https://example.test")), client: client)

        await viewModel.load()
        await viewModel.recentRunsTask?.value

        XCTAssertTrue(viewModel.recentRuns.isEmpty, "An older server without the endpoint leaves the group absent.")
        XCTAssertEqual(viewModel.jobs.count, 2, "The task list is untouched by a feed failure.")
        XCTAssertNil(viewModel.errorMessage, "No error surfaces for the optional feed.")
    }

    @MainActor
    func testTaskDetailViewModelPauseUpdatesJobAndPublishesMutation() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/crons/pause")

            return apiTestJSONResponse("""
            {
              "ok": true,
              "job": {
                "id": "job123",
                "name": "Digest",
                "prompt": "Run it",
                "schedule": {"kind": "cron", "expr": "0 7 * * *"},
                "enabled": true,
                "state": "paused"
              }
            }
            """, for: request)
        }
        let viewModel = TaskDetailViewModel(
            job: try decodeCronJob("""
            {
              "id": "job123",
              "name": "Digest",
              "prompt": "Run it",
              "schedule": {"kind": "cron", "expr": "0 7 * * *"},
              "enabled": true,
              "state": "scheduled"
            }
            """),
            runningElapsed: 12,
            server: try XCTUnwrap(URL(string: "https://example.test")),
            client: client
        )

        let didPause = await viewModel.pause()

        XCTAssertTrue(didPause)
        XCTAssertEqual(viewModel.job.status, .paused)
        XCTAssertNil(viewModel.runningElapsed)
        guard case .upsert(let updatedJob) = viewModel.lastMutation else {
            XCTFail("Expected upsert mutation.")
            return
        }
        XCTAssertEqual(updatedJob.jobId, "job123")
    }

    @MainActor
    func testTaskDetailViewModelWebuiRunNowShowsTheRunAtOnce() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/crons/run")
            return apiTestJSONResponse(#"{"ok": true, "job": {"id": "job123", "name": "Digest", "state": "scheduled"}}"#,
                                       for: request)
        }
        let clock = RunNowClock()
        let viewModel = TaskDetailViewModel(
            job: try decodeCronJob(#"{"id": "job123", "name": "Digest"}"#),
            runningElapsed: nil,
            server: try XCTUnwrap(URL(string: "https://example.test")),
            client: client,
            sleep: clock.sleep
        )

        let didRun = await viewModel.runNow()

        XCTAssertTrue(didRun)
        XCTAssertEqual(viewModel.runningElapsed, 0)
        XCTAssertEqual(viewModel.runNowState, .idle)
        XCTAssertEqual(clock.begun, 0, "No list reads follow it")
    }

    func testACancelledRunReadsAsStoppedNotFailed() throws {
        let job = try decodeCronJob("""
        {"id": "a1", "name": "Digest", "schedule": {"kind": "cron", "expr": "0 9 * * *"}, "enabled": true,
         "state": "scheduled", "last_status": "cancelled", "last_error": null,
         "latest_execution": {"status": "cancelled", "error": "cancelled on request (Stop)"}, "live_execution": null}
        """)

        XCTAssertEqual(job.lastRunStop, CronRunStop(reason: "cancelled on request (Stop)"))
        XCTAssertFalse(job.hasFailedRun)
        XCTAssertNil(job.failureSummary)
        XCTAssertEqual(job.status, .active)
        XCTAssertFalse(TaskAgenda.matches(job, filter: .errors, isRunning: false))
    }

    @MainActor
    func testAnEditKeepsTheScheduleAndMissedRunsUnlessTheyChange() async throws {
        let fields = HermesCronFixture.job("a1", profile: "research", [
            "catch_up": .bool(false),
            "schedule": .object(["kind": .string("cron"), "expr": .string("5 0 * * 7")])
        ])
        let client = HermesCronFixture.client { request in
            request.httpMethod == "PUT" ? .json(200, fields) : nil
        }
        let job = try XCTUnwrap(HermesCronFixture.decode([fields]).first)
        let viewModel = TaskDetailViewModel(job: job, runningElapsed: nil, tracksLiveRuns: true,
                                            server: try XCTUnwrap(URL(string: "https://hermes.example")), client: client)
        var unchanged = CronJobEditorDraft(job: job)
        XCTAssertEqual(unchanged.missedRuns, .skip)
        var selection = TaskScheduleSelection(unchanged.trimmedSchedule)
        selection.kind = .custom
        selection.custom = unchanged.schedule
        selection.kind = .weekly
        unchanged.schedule = selection.expression(preserving: unchanged.schedule)
        unchanged.name = "Weekend digest"
        var reset = unchanged
        reset.missedRuns = .serverDefault
        reset.schedule = "15 8 * * 1-5"

        let original = CronJobEditorDraft(job: job)
        let keptUnchanged = await viewModel.update(from: unchanged, original: original)
        let didReset = await viewModel.update(from: reset, original: original)

        XCTAssertTrue(keptUnchanged && didReset)
        let edits = HermesHostFixture.requests.filter { $0.httpMethod == "PUT" }.suffix(2).map { HermesCronFixture.body($0)["updates"] }
        XCTAssertEqual(edits.map { $0.fields?["catch_up"] }, [nil, .null])
        XCTAssertEqual(edits.map { $0.fields?["schedule"] }, [nil, .string(reset.schedule)])
    }

    @MainActor
    func testTaskDetailViewModelDeletePublishesDeleteMutation() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/crons/delete")

            return apiTestJSONResponse("""
            {
              "ok": true,
              "job": {"id": "job123"}
            }
            """, for: request)
        }
        let viewModel = TaskDetailViewModel(
            job: try decodeCronJob(#"{"id": "job123", "name": "Digest"}"#),
            runningElapsed: nil,
            server: try XCTUnwrap(URL(string: "https://example.test")),
            client: client
        )

        let didDelete = await viewModel.delete()

        XCTAssertTrue(didDelete)
        XCTAssertEqual(viewModel.lastMutation, .delete(jobID: "job123"))
    }

    private func makeClient(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> APIClient {
        MockURLProtocol.requestHandler = handler

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        return APIClient(baseURL: URL(string: "https://example.test")!, session: session)
    }

    private func decodeCronJob(_ json: String) throws -> CronJob {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CronJob.self, from: Data(json.utf8))
    }
}
