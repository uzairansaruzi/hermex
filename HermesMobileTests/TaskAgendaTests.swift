import XCTest
@testable import HermesMobile

final class TaskAgendaTests: XCTestCase {

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private static let locale = Locale(identifier: "en_US")

    private func makeJob(
        id: String? = "job-1",
        name: String = "Task",
        schedule: String? = "0 7 * * *",
        enabled: Bool = true,
        state: String = "scheduled",
        nextRunAt: Date? = nil,
        lastStatus: String? = "ok",
        lastError: String? = nil,
        lastDeliveryError: String? = nil,
        lastRunSilent: Bool = false
    ) throws -> CronJob {
        var payload: [String: Any] = [
            "name": name,
            "enabled": enabled,
            "state": state,
            "toast_notifications": true,
            "last_run_silent": lastRunSilent
        ]
        if let id { payload["id"] = id }
        if let schedule { payload["schedule"] = ["kind": "cron", "expr": schedule, "display": schedule] }
        if let nextRunAt { payload["next_run_at"] = ISO8601DateFormatter().string(from: nextRunAt) }
        if let lastStatus { payload["last_status"] = lastStatus }
        if let lastError { payload["last_error"] = lastError }
        if let lastDeliveryError { payload["last_delivery_error"] = lastDeliveryError }

        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CronJob.self, from: data)
    }

    private func describe(_ expression: String) -> CronScheduleDescription? {
        CronScheduleHumanizer.describe(expression, locale: Self.locale, calendar: Self.calendar)
    }

    private func sentence(_ expression: String) -> String? {
        describe(expression)?.sentence.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testHumanisesEveryExpressionOnTheReferenceServer() {
        let expectations: [String: String] = [
            "*/15 * * * *": "Every 15 minutes",
            "0 4 * * *": "Daily at 4:00 AM",
            "0 7 * * *": "Daily at 7:00 AM",
            "0 8 * * *": "Daily at 8:00 AM",
            "0 9 * * *": "Daily at 9:00 AM",
            "0 16 1 * *": "Monthly on the 1st at 4:00 PM",
            "0 18 * * 5": "Weekly on Friday at 6:00 PM",
            "0 20 * * 0": "Weekly on Sunday at 8:00 PM",
            "25 9 * * 1-5": "Weekdays at 9:25 AM",
            "5 16 * * 1-5": "Weekdays at 4:05 PM",
            "30 16 * * 1-5": "Weekdays at 4:30 PM"
        ]

        for (expression, expected) in expectations {
            XCTAssertEqual(sentence(expression), expected, expression)
        }
    }

    func testRecurrenceDropsTheTimeOfDayForRowsThatShowTheNextRun() {
        XCTAssertEqual(describe("0 7 * * *")?.recurrence, "Daily")
        XCTAssertEqual(describe("25 9 * * 1-5")?.recurrence, "Weekdays")
        XCTAssertEqual(describe("0 16 1 * *")?.recurrence, "Monthly on the 1st")
        XCTAssertEqual(describe("0 20 * * 0")?.recurrence, "Weekly on Sunday")
        XCTAssertEqual(describe("*/15 * * * *")?.recurrence, "Every 15 minutes")
    }

    func testHumanisesTheRemainingRecognisedShapes() {
        XCTAssertEqual(sentence("* * * * *"), "Every minute")
        XCTAssertEqual(sentence("*/1 * * * *"), "Every minute")
        XCTAssertEqual(sentence("0 */2 * * *"), "Every 2 hours")
        XCTAssertEqual(sentence("0 12 * * 0,6"), "Weekends at 12:00 PM")
        XCTAssertEqual(sentence("0 20 * * 7"), "Weekly on Sunday at 8:00 PM")
    }

    func testUnrecognisedExpressionsFallThroughInsteadOfGuessing() {
        let unrecognised = [
            "",
            "not a cron",
            "*/15 * * *",
            "*/15 * * * * *",
            "0 7 * * 9",
            "0 9 * * 0-7",
            "0 9 * * 1-1",
            "0 99 * * *",
            "*/0 * * * *",
            "0 7 1 * 1",
            "0 7 * 3 *",
            "0 7 * * 2-4",
            "0,30 7 * * *"
        ]

        for expression in unrecognised {
            XCTAssertNil(describe(expression), expression)
        }
    }

    func testEditingTheWeekdayKeepsTheHermesWallClock() {
        var schedule = TaskScheduleSelection("5 0 * * 7")
        XCTAssertEqual(schedule.weekday, 0)
        schedule.weekday = 2
        XCTAssertEqual(schedule.expression, "5 0 * * 2")
    }

    func testOneTimeScheduleKeepsItsInstantAcrossTimeZones() throws {
        let original = "2027-02-18T00:05:00+05:30"
        var schedule = TaskScheduleSelection(original)
        XCTAssertEqual(schedule.kind, .once)
        schedule.kind = .daily
        schedule.kind = .once
        XCTAssertEqual(schedule.expression(preserving: original), original)
        schedule.runAt.addTimeInterval(3600)
        let edited = try Date(schedule.expression(preserving: original), strategy: .iso8601)
        XCTAssertEqual(edited, try Date(original, strategy: .iso8601).addingTimeInterval(3600))
    }

    func testOneTimeSchedulesAreRecognisedInEveryHostForm() {
        XCTAssertTrue(TaskScheduleSelection.runsOnce("2027-02-18T09:00:00+05:30"))
        XCTAssertTrue(TaskScheduleSelection.runsOnce("2027-02-18 09:00"))
        XCTAssertTrue(TaskScheduleSelection.runsOnce("in 30m"))
        XCTAssertFalse(TaskScheduleSelection.runsOnce("every 30m"))
        XCTAssertFalse(TaskScheduleSelection.runsOnce("0 9 * * 1-5"))
    }

    func testMonthlyAndWeekdayConstraintsStayEditableAsWritten() {
        let expression = "0 7 1 * 1"
        let schedule = TaskScheduleSelection(expression)
        XCTAssertEqual(schedule.kind, .custom)
        XCTAssertEqual(schedule.expression, expression)
    }

    private func group(
        _ job: CronJob,
        isRunning: Bool = false,
        now: Date
    ) -> TaskAgendaGroup {
        TaskAgenda.group(for: job, isRunning: isRunning, now: now, calendar: Self.calendar)
    }

    func testGroupsByWhenTheJobRunsNext() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let startOfToday = Self.calendar.startOfDay(for: now)

        func job(offsetDays: Int, hour: Int) throws -> CronJob {
            let day = try XCTUnwrap(Self.calendar.date(byAdding: .day, value: offsetDays, to: startOfToday))
            let next = try XCTUnwrap(Self.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
            return try makeJob(nextRunAt: next)
        }

        XCTAssertEqual(group(try job(offsetDays: 0, hour: 23), now: now), .laterToday)
        XCTAssertEqual(group(try job(offsetDays: 1, hour: 7), now: now), .tomorrow)
        XCTAssertEqual(group(try job(offsetDays: 3, hour: 7), now: now), .thisWeek)
        XCTAssertEqual(group(try job(offsetDays: 6, hour: 23), now: now), .thisWeek)
        XCTAssertEqual(group(try job(offsetDays: 7, hour: 1), now: now), .later)
        XCTAssertEqual(group(try job(offsetDays: 30, hour: 7), now: now), .later)
        XCTAssertEqual(group(try makeJob(nextRunAt: nil), now: now), .later)
    }

    func testAnOverdueNextRunStaysTodaysBusiness() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let overdue = try XCTUnwrap(Self.calendar.date(byAdding: .hour, value: -3, to: now))

        XCTAssertEqual(group(try makeJob(nextRunAt: overdue), now: now), .laterToday)
    }

    func testRunningWinsOverEveryOtherGroup() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let job = try makeJob(
            enabled: false,
            state: "paused",
            lastStatus: "error",
            lastError: "Script exited with code 1"
        )

        XCTAssertEqual(group(job, isRunning: true, now: now), .now)
    }

    func testAFailedLastRunNeedsAttentionWhateverTheEnabledState() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)

        let pausedFailure = try makeJob(
            enabled: false,
            state: "paused",
            lastStatus: "error",
            lastError: "Script exited with code 1"
        )
        XCTAssertEqual(group(pausedFailure, now: now), .needsAttention)
        XCTAssertTrue(pausedFailure.shouldResume)

        let liveFailure = try makeJob(
            nextRunAt: now.addingTimeInterval(3600),
            lastStatus: "error"
        )
        XCTAssertEqual(group(liveFailure, now: now), .needsAttention)

        let deliveryFailure = try makeJob(lastDeliveryError: "discord: 403")
        XCTAssertEqual(group(deliveryFailure, now: now), .needsAttention)
    }

    func testAPausedJobWithoutAFailureIsPaused() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let job = try makeJob(enabled: false, state: "paused", nextRunAt: now.addingTimeInterval(-86_400))

        XCTAssertEqual(group(job, now: now), .paused)
    }

    func testEveryJobLandsInExactlyOneGroup() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let jobs = try referenceServerJobs(now: now)
        let running: Set<String> = ["job-2"]

        let sections = TaskAgenda.sections(
            jobs: jobs,
            runningJobIDs: running,
            filter: .all,
            now: now,
            calendar: Self.calendar
        )

        let placed = sections.flatMap(\.jobs).map(\.id)
        XCTAssertEqual(placed.count, jobs.count, "A job was dropped or duplicated by the grouping.")
        XCTAssertEqual(Set(placed), Set(jobs.map(\.id)))
        XCTAssertTrue(sections.allSatisfy { !$0.jobs.isEmpty }, "Empty groups must not be rendered.")
        XCTAssertEqual(
            sections.map(\.group),
            sections.map(\.group).sorted { $0.rawValue < $1.rawValue },
            "Groups must keep their declared screen order."
        )
    }

    func testJobsSortByNextRunThenName() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let soon = now.addingTimeInterval(3600)
        let later = now.addingTimeInterval(7200)

        let jobs = [
            try makeJob(id: "c", name: "Beta", nextRunAt: later),
            try makeJob(id: "b", name: "Zulu", nextRunAt: soon),
            try makeJob(id: "a", name: "Alpha", nextRunAt: soon)
        ]

        let sections = TaskAgenda.sections(
            jobs: jobs,
            runningJobIDs: [],
            filter: .all,
            now: now,
            calendar: Self.calendar
        )

        XCTAssertEqual(sections.flatMap(\.jobs).map(\.name), ["Alpha", "Zulu", "Beta"])
    }

    func testFilterCountsMatchTheReferenceServer() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let jobs = try referenceServerJobs(now: now)

        XCTAssertEqual(TaskAgenda.count(of: .all, in: jobs, runningJobIDs: []), 11)
        XCTAssertEqual(TaskAgenda.count(of: .live, in: jobs, runningJobIDs: []), 3)
        XCTAssertEqual(TaskAgenda.count(of: .paused, in: jobs, runningJobIDs: []), 8)
        XCTAssertEqual(TaskAgenda.count(of: .errors, in: jobs, runningJobIDs: []), 1)
    }

    func testOnlyTheLastRunsOwnFailureCounts() throws {
        let cases: [(CronJob, TaskFailure?)] = try [
            (makeJob(lastStatus: "error", lastError: "exit 1", lastDeliveryError: "old 403"), .run("exit 1")),
            (makeJob(lastStatus: "delivery_failed", lastDeliveryError: "403"), .delivery("403")),
            (makeJob(lastStatus: "delivery_queued", lastDeliveryError: "old 403"), nil),
            (makeJob(lastStatus: "cancelled", lastDeliveryError: "old 403"), nil),
            (makeJob(lastDeliveryError: "old 403", lastRunSilent: true), nil),
            (makeJob(state: "paused", lastError: "old exit 1"), nil),
            (makeJob(state: "error", lastError: "Failed to compute next run"), nil)
        ]

        for (job, failure) in cases {
            XCTAssertEqual(job.failure, failure, "\(job.lastStatus ?? "") \(job.state ?? "")")
        }
        XCTAssertEqual(cases.map(\.0.needsAttention), [true, true, false, false, false, false, true])
    }

    func testTheErrorsFilterSelectsTheFailingJob() throws {
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        let jobs = try referenceServerJobs(now: now)

        let sections = TaskAgenda.sections(
            jobs: jobs,
            runningJobIDs: [],
            filter: .errors,
            now: now,
            calendar: Self.calendar
        )

        XCTAssertEqual(sections.flatMap(\.jobs).map(\.name), ["trading-bot-start-weekdays-0925"])
    }

    func testARunningPausedJobStillCountsAsLive() throws {
        let job = try makeJob(id: "job-1", enabled: false, state: "paused")

        XCTAssertEqual(TaskAgenda.count(of: .live, in: [job], runningJobIDs: ["job-1"]), 1)
        XCTAssertEqual(TaskAgenda.count(of: .paused, in: [job], runningJobIDs: ["job-1"]), 0)
    }

    private func referenceServerJobs(now: Date) throws -> [CronJob] {
        var jobs: [CronJob] = [
            try makeJob(
                id: "job-0",
                name: "trading-bot-start-weekdays-0925",
                schedule: "25 9 * * 1-5",
                enabled: false,
                state: "paused",
                nextRunAt: now.addingTimeInterval(-86_400 * 40),
                lastStatus: "error",
                lastError: "Script exited with code 1\nstdout:\nFAIL — trading bot did not verify cleanly."
            )
        ]

        for index in 1...7 {
            jobs.append(
                try makeJob(
                    id: "paused-\(index)",
                    name: "Paused \(index)",
                    enabled: false,
                    state: "paused",
                    nextRunAt: now.addingTimeInterval(-86_400 * Double(index))
                )
            )
        }

        for index in 1...3 {
            jobs.append(
                try makeJob(
                    id: "job-\(index)",
                    name: "Live \(index)",
                    nextRunAt: now.addingTimeInterval(3600 * Double(index))
                )
            )
        }

        return jobs
    }

    func testStripsColourCodesFromRunOutput() {
        let raw = "\u{1B}[0;32m[BOT START]\u{1B}[0m Starting Trading Bot"

        XCTAssertEqual(raw.strippingANSIEscapes(), "[BOT START] Starting Trading Bot")
    }

    func testDropsASequenceSplitAcrossATruncationBoundary() {
        XCTAssertEqual("done \u{1B}[0;3".strippingANSIEscapes(), "done ")
        XCTAssertEqual("done \u{1B}".strippingANSIEscapes(), "done ")
        XCTAssertEqual("done \u{1B}]0;title".strippingANSIEscapes(), "done ")
    }

    func testStripsOperatingSystemCommandsAndTwoCharacterEscapes() {
        XCTAssertEqual("\u{1B}]0;window title\u{07}ready".strippingANSIEscapes(), "ready")
        XCTAssertEqual("\u{1B}]0;window title\u{1B}\\ready".strippingANSIEscapes(), "ready")
        XCTAssertEqual("\u{1B}creset".strippingANSIEscapes(), "reset")
    }

    func testFirstLineSummaryTakesOneReadableLine() {
        let raw = "\n\n\u{1B}[0;31mScript exited with code 1\u{1B}[0m\nstdout:\nFAIL"

        XCTAssertEqual(raw.firstLineSummary(), "Script exited with code 1")
        XCTAssertNil("   \n\n".firstLineSummary())
    }
}
