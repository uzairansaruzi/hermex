import Foundation

@MainActor struct HermesCronClient: CronDataClient {
    nonisolated var cronFeatures: CronFeatures { .hermes }
    let http: HermesConnection
    var chatConnection: BotConnection? { http.connection }

    func cronJobs() async throws -> CronJobList {
        CronJobList(hermesJobs: try JSONDecoder.snakeCase.decode([CronJob].self, from: try await http.body(.cronJobs(profile: nil))))
    }

    func cronJobs(in profile: String) async throws -> [CronJob] {
        try JSONDecoder.snakeCase.decode([CronJob].self, from: try await http.body(.cronJobs(profile: profile)))
    }

    func setCronPaused(_ paused: Bool, jobID: String, profile: String,
                       validateDispatch: @escaping @MainActor () throws -> Void) async throws -> CronJob? {
        let call: HermesREST = paused ? .cronPause(id: jobID, profile: profile) : .cronResume(id: jobID, profile: profile)
        let body = try HermesConnection.accepted(try await http.answer(call, validateDispatch: validateDispatch))
        return try? JSONDecoder.snakeCase.decode(CronJob.self, from: body)
    }

    func cronDeliveryOptions(profile: String?) async throws -> CronDeliveryOptionsResponse {
        let targets = try await http.json(.cronDeliveryTargets(profile: profile))["targets"].list ?? []
        return CronDeliveryOptionsResponse(platforms: targets.compactMap { target in
            target["id"].text.map { CronDeliveryOption(value: $0, label: target["name"].text) }
        })
    }

    func createCron(
        prompt: String, schedule: String, name: String?, deliver: String?, skills: [String],
        model: String?, provider: String?, profile: String?, toastNotifications _: Bool,
        missedRuns: CronMissedRuns? = nil
    ) async throws -> CronMutationResponse {
        var fields: [String: BotJSON] = [
            "schedule": .string(schedule), "prompt": .string(prompt), "name": .string(name ?? ""),
            "deliver": .string(deliver ?? "local"), "skills": .array(skills.map(BotJSON.string))
        ]
        if let model { fields["model"] = .string(model) }
        if let provider { fields["provider"] = .string(provider) }
        if let catchUp = missedRuns?.catchUp { fields["catch_up"] = .bool(catchUp) }
        let answer = try await http.answer(.cronCreate(profile: profile, fields: fields))
        if answer.status == 424 {
            let warning = (try? HermesConnection.decode(BotJSON.self, answer.body))?["detail"]["error"].text
            return CronMutationResponse(ok: true, job: nil, error: nil, warning: warning)
        }
        return try Self.job(try HermesConnection.accepted(answer))
    }

    func updateCron(
        jobID: String, prompt: String?, schedule: String?, name: String?, deliver: String?, skills: [String]?,
        model: String?, provider: String?, profile: String?, toastNotifications _: Bool?,
        missedRuns: CronMissedRuns? = nil
    ) async throws -> CronMutationResponse {
        var updates: [String: BotJSON] = [:]
        for (key, value) in [("prompt", prompt), ("schedule", schedule), ("name", name), ("deliver", deliver),
                             ("model", model), ("provider", provider)] {
            if let value { updates[key] = .string(value) }
        }
        if let skills { updates["skills"] = .array(skills.map(BotJSON.string)) }
        if let missedRuns { updates["catch_up"] = missedRuns.catchUp.map(BotJSON.bool) ?? .null }
        return try Self.job(try await http.body(.cronUpdate(id: jobID, profile: profile, updates: updates)))
    }

    func pauseCron(jobID: String, profile: String?) async throws -> CronMutationResponse {
        try Self.job(try await http.body(.cronPause(id: jobID, profile: profile)))
    }

    func resumeCron(jobID: String, profile: String?) async throws -> CronMutationResponse {
        try Self.job(try await http.body(.cronResume(id: jobID, profile: profile)))
    }

    func deleteCron(jobID: String, profile: String?) async throws -> CronMutationResponse {
        let ok = try await http.json(.cronDelete(id: jobID, profile: profile))["ok"].flag
        return CronMutationResponse(ok: ok, job: nil, error: nil)
    }

    func runCron(jobID: String, profile: String?) async throws -> CronMutationResponse {
        try Self.job(try await http.body(.cronTrigger(id: jobID, profile: profile), deadline: .provisioning))
    }

    func cancelCronRun(jobID: String, profile: String?) async throws -> CronCancelResponse {
        let body = try await http.body(.cronCancel(id: jobID, profile: profile))
        do { return try JSONDecoder.snakeCase.decode(CronCancelResponse.self, from: body) } catch {
            throw APIError.decoding(underlying: error)
        }
    }

    func cronModelGroups(profile: String?) async throws -> [ModelCatalogGroup] {
        let call: HermesCall
        if let profile, !profile.isEmpty { call = .profileModelOptions(profile: profile) } else { call = .configuredModelOptions }
        return HermesModelCatalog(try await http.once(call)).groups
    }

    func cronProfiles() async throws -> [ProfileSummary] { try await http.profiles() }

    func cronSkills(profile: String?) async throws -> [SkillSummary] {
        try HermesSkillsClient.skills(try await http.body(.skills(profile: profile)))
    }

    func cronRecent() async throws -> CronRecentCompletionsResponse { throw BotFailure.unsupported }
    func cronOutput(jobID _: String, limit _: Int?) async throws -> CronOutputResponse { throw BotFailure.unsupported }

    func cronHistory(jobID: String, profile: String?, offset: Int, limit _: Int) async throws -> CronRunHistoryResponse {
        guard offset == 0 else { return CronRunHistoryResponse(runs: [], total: nil) }
        let page = try await http.body(.cronRuns(id: jobID, profile: profile, limit: 100))
        let answer = try JSONDecoder.snakeCase.decode(HermesCronRuns.self, from: page)
        try await confirm(profile, owns: jobID, runs: answer)
        return CronRunHistoryResponse(runs: answer.runs, total: nil)
    }

    private func confirm(_ profile: String?, owns jobID: String, runs answer: HermesCronRuns) async throws {
        guard !answer.runs.isEmpty else { return }
        guard let profile, !profile.isEmpty else {
            guard answer.owners.isEmpty else { throw HermesTaskUnavailable() }
            return
        }
        guard jobID != CronJob.missingID else { throw HermesTaskUnavailable() }
        guard answer.owners.isEmpty else {
            guard answer.owners == [profile] else { throw HermesTaskUnavailable() }
            return
        }
        let named = try await cronJobs(in: profile).filter { $0.jobId == jobID }
        guard named.count == 1, named[0].profile == profile else { throw HermesTaskUnavailable() }
    }

    func cronRunDetail(jobID: String, profile: String?, run: CronRunHistoryItem) async throws -> CronRunDetailResponse {
        if let output = run.scriptOutput {
            return CronRunDetailResponse(content: output, snippet: nil)
        }
        let answer = try await http.answer(.sessionMessages(key: run.filename, profile: profile ?? ""))
        guard answer.status != 404 else { throw HermesCronRunUnavailable() }
        let messages = try HermesConnection.decode(BotJSON.self, try HermesConnection.accepted(answer))["messages"].list ?? []
        return CronRunDetailResponse(content: HermesChatSideTasks.result(messages), snippet: nil)
    }

    private static func job(_ body: Data) throws -> CronMutationResponse {
        CronMutationResponse(ok: true, job: try JSONDecoder.snakeCase.decode(CronJob.self, from: body), error: nil)
    }
}

struct HermesTaskUnavailable: LocalizedError, Equatable {
    var errorDescription: String? { String(localized: "This task is no longer available.") }
}

struct HermesCronRunUnavailable: LocalizedError, Equatable {
    var errorDescription: String? { String(localized: "This run is no longer on the server.") }
}

private struct HermesCronRuns: Decodable {
    let runs: [CronRunHistoryItem]
    let owners: Set<String>

    enum CodingKeys: String, CodingKey { case runs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try container.decode([Run].self, forKey: .runs)
        runs = Self.withoutAmbiguousEvidence(rows.compactMap(\.item))
        owners = Set(rows.compactMap(\.profile))
    }

    private static func withoutAmbiguousEvidence(_ runs: [CronRunHistoryItem]) -> [CronRunHistoryItem] {
        let copies = Dictionary(grouping: runs.filter(\.isLedgerRow), by: \.evidence).mapValues(\.count)
        return runs.map { run in
            guard run.isLedgerRow, run.evidence.isEmpty || copies[run.evidence] != 1 else { return run }
            var unproven = run
            unproven.evidence = []
            unproven.filename += ":\(UUID().uuidString)"
            return unproven
        }
    }

    private struct Run: Decodable {
        let item: CronRunHistoryItem?
        let profile: String?

        enum CodingKeys: String, CodingKey {
            case id, source, title, preview, startedAt, endedAt, isActive, model, inputTokens, outputTokens, estimatedCostUsd,
                 actualCostUsd, cronExecutionId, profile
        }

        init(from decoder: Decoder) throws {
            guard let row = try? decoder.container(keyedBy: CodingKeys.self),
                  let id = row.decodeLossyStringIfPresent(forKey: .id), !id.isEmpty else {
                item = nil
                profile = nil
                return
            }
            profile = row.decodeLossyStringIfPresent(forKey: .profile)?.nonEmpty
            let date = { (key: CodingKeys) in
                row.decodeLossyDoubleIfPresent(forKey: key).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
            }
            let started = date(.startedAt), ended = date(.endedAt)
            let input = row.decodeLossyIntIfPresent(forKey: .inputTokens)
            let output = row.decodeLossyIntIfPresent(forKey: .outputTokens)
            let tokens = (input ?? 0).addingReportingOverflow(output ?? 0)
            var run = CronRunHistoryItem(filename: id, modified: ended, usage: CronRunUsage(
                model: row.decodeLossyStringIfPresent(forKey: .model),
                estimatedCostUsd: row.decodeLossyDoubleIfPresent(forKey: .actualCostUsd)
                    ?? row.decodeLossyDoubleIfPresent(forKey: .estimatedCostUsd),
                durationSeconds: started.flatMap { start in ended.map { $0.timeIntervalSince(start) } },
                totalTokens: (input == nil && output == nil) || tokens.overflow ? nil : tokens.partialValue
            ))
            run.startedAt = started
            run.executionID = row.decodeLossyStringIfPresent(forKey: .cronExecutionId)?.nonEmpty
            run.evidence = [CronRunEvidence.row(id)]
            if let execution = run.executionID { run.evidence.insert(CronRunEvidence.execution(execution)) }
            run.isRunning = row.decodeLossyBoolIfPresent(forKey: .isActive) ?? false
            run.recordedOutcome = CronRunOutcome(hostTitle: row.decodeLossyStringIfPresent(forKey: .title))
            if row.decodeLossyStringIfPresent(forKey: .source) == "cron_output" {
                run.scriptOutput = row.decodeLossyStringIfPresent(forKey: .preview) ?? ""
                let isLatest = id.hasSuffix(":latest")
                if isLatest || id.range(of: #":exec:\d+$"#, options: .regularExpression) != nil {
                    let moment = isLatest ? CronRunEvidence.ran(started) : CronRunEvidence.finished(started)
                    run.isLedgerRow = true
                    run.evidence = Set([moment].compactMap { $0 })
                    run.filename = "cron_output:\(moment ?? id)"
                }
            }
            item = run
        }
    }
}

extension CronJobList {
    init(hermesJobs jobs: [CronJob], now: Date = .now) {
        self.jobs = jobs
        runningJobs = jobs.reduce(into: [:]) { running, job in
            let executing = job.latestExecution?.status.map { ["claimed", "running"].contains($0) } ?? false
            guard let id = job.jobId, job.fireClaim != nil || executing || job.liveExecution == .inFlight else { return }
            running[id] = job.fireClaim?.at.map { max(0, now.timeIntervalSince($0)) } ?? 0
        }
        recentRuns = jobs.compactMap { job in
            job.lastRunAt.map { CronRecentCompletion(jobId: job.jobId, name: job.name, status: job.lastStatus, completedAt: $0.date) }
        }
        tracksLiveRuns = jobs.contains { $0.liveExecution != .unreported }
    }
}
