import Foundation
import Observation

enum CronJobListMutation: Equatable {
    case upsert(CronJob)
    case delete(jobID: String)
}

@MainActor
@Observable
final class TasksViewModel {
    private(set) var jobs: [CronJob] = []
    private(set) var runningJobs: [String: Double] = [:]
    private(set) var tracksLiveRuns = false
    private var observedLiveRunSupport: Bool?
    private(set) var deliveryOptions: [CronDeliveryOption]?
    private(set) var recentRuns: [CronRecentCompletion] = []
    private(set) var recentRunsTask: Task<Void, Never>?
    private(set) var isLoading = true
    private(set) var isMutating = false
    private(set) var errorMessage: String?
    private(set) var actionErrorMessage: String?
    private(set) var actionNotice: String?
    private(set) var saveWarning: String?

    var filter: TaskFilter = .all

    private(set) var pendingActionJobIDs: Set<String> = []
    private(set) var stoppingJobIDs: Set<String> = []
    private var runNowFollowers: [String: TaskDetailViewModel] = [:]
    private var rowChanges = 0
    private var readsSent = 0
    private var newestReadShown = 0

    private struct ListRead: Equatable {
        let number: Int
        let rowChanges: Int
    }

    private let server: URL
    let client: any CronDataClient
    private let sleep: @MainActor @Sendable (Duration) async throws -> Void

    init(
        server: URL,
        client: (any CronDataClient)? = nil,
        sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.server = server
        self.client = client ?? APIClient(baseURL: server)
        self.sleep = sleep
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        if client.cronFeatures.hasRecentRunsFeed {
            refreshRecentRuns()
        }

        do {
            let read = beginListRead()
            async let listResponse = client.cronJobs()
            async let deliveryOptionsResponse = listDeliveryOptions()

            show(try await listResponse, from: read)
            deliveryOptions = await deliveryOptionsResponse
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refresh() async {
        let read = beginListRead()
        guard let list = try? await client.cronJobs() else { return }
        if show(list, from: read) {
            errorMessage = nil
        } else if read.rowChanges != rowChanges, read.number > newestReadShown {
            await refresh()
        }
    }

    private func beginListRead() -> ListRead {
        readsSent += 1
        return ListRead(number: readsSent, rowChanges: rowChanges)
    }

    @discardableResult
    private func show(_ list: CronJobList, from read: ListRead) -> Bool {
        guard read.rowChanges == rowChanges, read.number > newestReadShown else { return false }
        newestReadShown = read.number
        runningJobs = list.runningJobs
        if !list.jobs.isEmpty {
            observedLiveRunSupport = list.tracksLiveRuns
            tracksLiveRuns = list.tracksLiveRuns
        }
        jobs = list.jobs
        if let recent = list.recentRuns {
            recentRuns = CronRecentCompletion.newestFirst(recent)
        }
        return true
    }

    private func listDeliveryOptions() async -> [CronDeliveryOption]? {
        guard !client.cronFeatures.isProfileScoped else { return nil }
        return (try? await client.cronDeliveryOptions(profile: nil))?.platforms
    }

    var schedulerStallAge: Double? {
        jobs.filter { $0.enabled != false }
            .compactMap(\.schedulerHeartbeatAge)
            .filter { $0 > 180 }
            .max()
    }

    func clearSaveWarning() {
        saveWarning = nil
    }

    private func refreshRecentRuns() {
        recentRunsTask?.cancel()
        recentRunsTask = Task { [weak self, client] in
            let response = try? await client.cronRecent()
            guard let self, !Task.isCancelled, let response else { return }
            recentRuns = CronRecentCompletion.newestFirst(response.completions ?? [])
        }
    }

    func job(for completion: CronRecentCompletion) -> CronJob? {
        if let jobID = completion.jobId, let job = jobs.first(where: { $0.jobId == jobID }) {
            return job
        }
        guard let name = completion.name, !name.isEmpty else { return nil }
        return jobs.first { $0.name == name }
    }

    func runningElapsed(for job: CronJob) -> Double? {
        guard let jobID = job.jobId else { return nil }
        return runningJobs[jobID]
    }

    var runningJobIDs: Set<String> {
        Set(runningJobs.keys)
    }

    func sections(now: Date = .now, calendar: Calendar = .current) -> [TaskAgendaSection] {
        TaskAgenda.sections(
            jobs: jobs,
            runningJobIDs: runningJobIDs,
            filter: filter,
            now: now,
            calendar: calendar
        )
    }

    func count(for filter: TaskFilter) -> Int {
        TaskAgenda.count(of: filter, in: jobs, runningJobIDs: runningJobIDs)
    }

    func isPendingAction(_ job: CronJob) -> Bool {
        guard let jobID = job.jobId else { return false }
        return pendingActionJobIDs.contains(jobID)
    }

    func clearActionError() {
        actionErrorMessage = nil
    }

    func clearActionNotice() {
        actionNotice = nil
    }

    func offersStop(for job: CronJob) -> Bool {
        client.cronFeatures.stopsRuns && tracksLiveRuns && runningElapsed(for: job) != nil
    }

    var offersMissedRuns: Bool {
        client.cronFeatures.stopsRuns && (observedLiveRunSupport ?? true)
    }

    func isStopping(_ job: CronJob) -> Bool {
        guard let jobID = job.jobId else { return false }
        return stoppingJobIDs.contains(jobID)
    }

    func create(from draft: CronJobEditorDraft) async -> Bool {
        guard draft.validationMessage == nil else {
            actionErrorMessage = draft.validationMessage
            return false
        }

        isMutating = true
        actionErrorMessage = nil
        defer { isMutating = false }

        do {
            let response = try await client.createCron(
                prompt: draft.trimmedPrompt,
                schedule: draft.trimmedSchedule,
                name: draft.trimmedName,
                deliver: draft.trimmedDeliver,
                skills: draft.skills,
                model: draft.trimmedModel,
                provider: draft.trimmedProvider,
                profile: draft.trimmedProfile,
                toastNotifications: draft.toastNotifications,
                missedRuns: draft.missedRuns
            )

            guard response.ok != false else {
                actionErrorMessage = response.error ?? String(localized: "Could not create task.")
                return false
            }

            saveWarning = response.warning
            if let job = response.job {
                apply(.upsert(job))
            } else {
                await load()
            }
            return true
        } catch {
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func apply(_ mutation: CronJobListMutation) {
        rowChanges += 1
        switch mutation {
        case .upsert(let job):
            if job.liveExecution != .unreported {
                observedLiveRunSupport = true
                tracksLiveRuns = true
            }
            upsert(job)
        case .delete(let jobID):
            jobs.removeAll { $0.jobId == jobID }
            runningJobs.removeValue(forKey: jobID)
        }
    }

    func runNow(_ job: CronJob) async {
        var elapsed: Double?
        var notice: String?
        guard let jobID = await perform(job, action: { detail in
            follow(detail)
            let jobID = detail.job.jobId ?? ""
            runNowFollowers[jobID] = detail
            defer {
                runNowFollowers[jobID] = nil
                stoppingJobIDs.remove(jobID)
            }
            let didRun = await detail.runNow()
            elapsed = detail.runningElapsed
            notice = detail.actionNotice
            return didRun
        }) else { return }
        runningJobs[jobID] = elapsed
        if let notice { actionNotice = notice }
    }

    func stop(_ job: CronJob) async {
        guard let jobID = job.jobId, !stoppingJobIDs.contains(jobID) else { return }
        actionNotice = nil
        stoppingJobIDs.insert(jobID)
        if let follower = runNowFollowers[jobID] {
            let accepted = await follower.stop()
            if !follower.isStopping { stoppingJobIDs.remove(jobID) }
            if !accepted {
                if !Task.isCancelled { actionErrorMessage = follower.actionErrorMessage }
            } else if let notice = follower.actionNotice {
                actionNotice = notice
            }
            return
        }

        defer { stoppingJobIDs.remove(jobID) }
        var elapsed: Double?
        var notice: String?
        guard await perform(job, action: { detail in
            follow(detail)
            let didStop = await detail.stop()
            elapsed = detail.runningElapsed
            notice = detail.actionNotice
            return didStop
        }) != nil else { return }
        runningJobs[jobID] = elapsed
        actionNotice = notice
    }

    var listReader: @MainActor () async throws -> CronJobList? {
        { [weak self, client] in
            let read = self?.beginListRead()
            let list = try await client.cronJobs()
            guard let self, let read else { return list }
            guard !Task.isCancelled, self.show(list, from: read) else { return nil }
            return list
        }
    }

    private func follow(_ detail: TaskDetailViewModel) {
        detail.readList = listReader
    }

    func pause(_ job: CronJob) async {
        guard let jobID = await perform(job, action: { await $0.pause() }) else { return }
        if !client.cronFeatures.stopsRuns { runningJobs.removeValue(forKey: jobID) }
    }

    func bulkCandidates() -> BulkCandidates {
        let listed = Dictionary(grouping: jobs, by: \.bulkItem)
        return BulkCandidates(sections().flatMap(\.jobs).compactMap { job in
            guard job.hasOwnID, job.state != "completed", listed[job.bulkItem]?.count == 1 else { return nil }
            return (job.bulkItem, job.isLive ? .pause : .resume)
        })
    }

    func isApplied(_ action: BulkAction, to item: BulkItem) -> Bool {
        let matches = jobs.filter { $0.bulkItem == item }
        guard matches.count == 1, let job = matches.first, job.hasOwnID, job.state != "completed" else { return false }
        return job.isLive == (action == .resume)
    }

    func change(_ action: BulkAction, _ item: BulkItem, permit: BulkPermit) async -> BulkResult {
        guard isApplied(action.inverse, to: item), pendingActionJobIDs.insert(item.id).inserted else { return .unchanged }
        defer { pendingActionJobIDs.remove(item.id) }
        let reply: CronJob?
        var shown = shownList
        do {
            let matches = try await heldJobs(item)
            guard let held = matches.first, matches.count == 1, held.profile == item.profile else {
                return .failed(matches.isEmpty ? String(localized: "This task is no longer available.")
                                               : String(localized: "Could not update task."), endsRun: false)
            }
            guard held.state != "completed", held.isLive == (action == .pause) else { return .unchanged }
            shown = shownList
            reply = try await client.setCronPaused(action == .pause, jobID: item.id, profile: item.profile,
                                                   validateDispatch: permit.validate)
        } catch is BulkStopped {
            return .unchanged
        } catch {
            return .failure(error, message: \.localizedDescription)
        }
        if let reply, reply.namesAnotherJob(than: item) {
            let isElsewhere = reply.profile?.nonEmpty.map { $0 != item.profile } ?? false
            return .failed(isElsewhere
                ? String(localized: "This Task is no longer in its Profile. A Task in another Profile may have changed instead.")
                : String(localized: "The server did not confirm the change."), endsRun: true)
        }
        if let reply, reply.confirms(action, for: item) {
            await showConfirmed(reply, over: shown, permit: permit)
            return .changed
        }
        guard let matches = try? await heldJobs(item), matches.count == 1, matches[0].confirms(action, for: item) else {
            return .failed(String(localized: "The server did not confirm the change."), endsRun: true)
        }
        await showConfirmed(matches[0], over: shown, permit: permit)
        return .changed
    }

    private var shownList: ListRead { ListRead(number: newestReadShown, rowChanges: rowChanges) }

    private func showConfirmed(_ job: CronJob, over shown: ListRead, permit: BulkPermit) async {
        if permit.isCurrent(), shownList == shown {
            apply(.upsert(job))
        } else {
            await refresh()
        }
    }

    private func heldJobs(_ item: BulkItem) async throws -> [CronJob] {
        try await client.cronJobs(in: item.profile).filter { $0.jobId == item.id }
    }

    func resume(_ job: CronJob) async {
        _ = await perform(job, action: { await $0.resume() })
    }

    func delete(_ job: CronJob) async {
        _ = await perform(job, action: { await $0.delete() })
    }

    @discardableResult
    private func perform(
        _ job: CronJob,
        action: (TaskDetailViewModel) async -> Bool
    ) async -> String? {
        guard let jobID = job.jobId, !pendingActionJobIDs.contains(jobID) else { return nil }

        pendingActionJobIDs.insert(jobID)
        actionErrorMessage = nil
        defer { pendingActionJobIDs.remove(jobID) }

        let detail = TaskDetailViewModel(
            job: job,
            runningElapsed: runningElapsed(for: job),
            tracksLiveRuns: tracksLiveRuns,
            server: server,
            client: client,
            sleep: sleep
        )

        let succeeded = await action(detail)

        guard succeeded else {
            if !Task.isCancelled {
                actionErrorMessage = detail.actionErrorMessage ?? String(localized: "Could not update task.")
            }
            return nil
        }

        if let mutation = detail.lastMutation {
            apply(mutation)
        }
        return jobID
    }

    private func isInAnotherProfile(_ listed: CronJob, than job: CronJob) -> Bool {
        client.cronFeatures.isProfileScoped && listed.profile != nil && job.profile != nil
    }

    private func upsert(_ job: CronJob) {
        let matchingIndex: Int?
        if let jobID = job.jobId {
            matchingIndex = jobs.firstIndex { $0.jobId == jobID && $0.profile == job.profile }
                ?? jobs.firstIndex { $0.jobId == jobID && !isInAnotherProfile($0, than: job) }
        } else if let name = job.name {
            matchingIndex = jobs.firstIndex { $0.jobId == nil && $0.name == name }
        } else {
            matchingIndex = nil
        }

        if let index = matchingIndex {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
    }
}

private extension CronJob {
    var hasOwnID: Bool {
        guard let jobId, jobId.nonEmpty == jobId, jobId != CronJob.missingID else { return false }
        return profile?.nonEmpty != nil
    }

    func namesAnotherJob(than item: BulkItem) -> Bool {
        [(jobId, item.id), (profile, item.profile)].contains { named, expected in
            named?.nonEmpty != nil && named != expected
        }
    }

    func confirms(_ action: BulkAction, for item: BulkItem) -> Bool {
        guard jobId == item.id, profile == item.profile, let enabled, state != "completed" else { return false }
        return enabled == (action == .resume) && isLive == enabled
    }
}
