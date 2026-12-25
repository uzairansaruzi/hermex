import XCTest
@testable import HermesMobile

final class WebuiWireTests: APIClientTestCase {
    private typealias Row = (route: String, query: [String: String], body: [String: Any], call: (APIClient) async throws -> Any)
    private struct LeftOut {}
    private let sid = ["session_id": "s1"], file = ["session_id": "s1", "path": "a/b.png"]
    private let unset = LeftOut(), cleared = NSNull()
    private let remote = GitCheckoutTarget(ref: "origin/dev", mode: .remote, newBranch: "dev", track: true)

    func testEveryCallSendsTheRouteAndTheFieldsTheServerReads() async throws {
        try await check(reads + sessionWrites + serverWrites + gitWrites + kanbanReads + kanbanWrites)
    }

    func testChangesOfOneFieldSendNothingElse() async throws {
        try await check(settingsSingleChanges + kanbanSingleChanges, exactly: true)
    }

    private func check(_ rows: [Row], exactly: Bool = false) async throws {
        for (route, query, fields, call) in rows {
            var sent: URLRequest?, body = Data()
            let client = makeClient { request in
                sent = request
                body = apiTestBodyData(from: request) ?? Data()
                return apiTestJSONResponse("{}", for: request)
            }
            _ = try? await call(client)
            let request = try XCTUnwrap(sent, route)
            let url = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            XCTAssertEqual("\(request.httpMethod ?? "") \(url.path)", route)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") }), query, route)
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            for (key, value) in fields {
                if value is LeftOut { XCTAssertNil(json[key], "\(route) must leave \(key) out") }
                else { XCTAssertEqual(json[key] as? NSObject, value as? NSObject, "\(route) \(key)") }
            }
            if exactly { XCTAssertEqual(json as NSDictionary, fields as NSDictionary, route) }
            if !json.isEmpty { XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json", route) }
            for header in ["Origin", "Referer", "Authorization"] { XCTAssertNil(request.value(forHTTPHeaderField: header), "\(route) \(header)") }
        }
    }

    func testStreamURLsCarryTheirSessionOrResumePoint() {
        let client = makeClient { _ in throw URLError(.badURL) }
        XCTAssertEqual(client.chatStreamURL(streamID: "r1", replayAfterSeq: 4).absoluteString,
                       "https://example.test/api/chat/stream?stream_id=r1&replay=1&after_seq=4")
        XCTAssertEqual(client.approvalStreamURL(sessionID: "s1").absoluteString, "https://example.test/api/approval/stream?session_id=s1")
        XCTAssertEqual(client.clarifyStreamURL(sessionID: "s1").absoluteString, "https://example.test/api/clarify/stream?session_id=s1")
        XCTAssertEqual(Endpoint.kanbanEventsStream(KanbanEventsStreamRequest(board: "main board", since: 42))
            .url(relativeTo: URL(string: "https://example.test/root")!).absoluteString,
                       "https://example.test/root/api/kanban/events/stream?board=main%20board&since=42")
    }

    func testQueryValuesEscapePlus() throws {
        let url = Endpoint.file(sessionID: "s1", path: "src/C++ notes/a+b.md")
            .url(relativeTo: URL(string: "https://example.test")!)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)

        XCTAssertFalse(query.contains("+"))
        XCTAssertTrue(query.contains("path=src/C%2B%2B%20notes/a%2Bb.md"))
    }

    func testRepliesKeepTheFactsNoOtherTestReads() async throws {
        func read<T>(_ reply: String, _ call: (APIClient) async throws -> T) async throws -> T {
            try await call(makeClient { apiTestJSONResponse(reply, for: $0) })
        }

        let goal = try await read(#"""
        {"ok":true,"message":"Goal set.","goal":{"turns_used":"2","last_verdict":"continue","last_reason":"still working"},"kickoff_prompt":"Go on."}
        """#) { try await $0.submitGoal(sessionID: "s1", args: "ship", workspace: nil, model: nil, modelProvider: nil, profile: nil) }
        XCTAssertEqual(goal.displayMessage, "Goal set.")
        XCTAssertEqual(goal.goal?.turnsUsed, 2, "a count sent as a string still reads")
        XCTAssertEqual(goal.goal?.lastReason, "still working")
        XCTAssertEqual(goal.kickoffPromptText, "Go on.")

        let btw = try await read(#"{"stream_id":"r1","session_id":"side"}"#) { try await $0.startBtw(sessionID: "s1", question: "why") }
        XCTAssertEqual(btw.streamId, "r1")

        let compressed = try await read(#"{"ok":true,"focus_topic":"auth","summary":{"headline":"8 -> 3 messages","token_line":"~1200 -> ~320"}}"#) {
            try await $0.compressSession(id: "s1")
        }
        XCTAssertEqual(compressed.focusTopic, "auth")
        XCTAssertEqual(compressed.summary?.headline, "8 -> 3 messages")
        XCTAssertEqual(compressed.summary?.tokenLine, "~1200 -> ~320")

        let personality = try await read(#"{"ok":true,"personality":"mentor","prompt":"Be direct."}"#) {
            try await $0.setPersonality(sessionID: "s1", name: "mentor")
        }
        XCTAssertEqual(personality.personality, "mentor")

        let staged = try await read(#"{"ok":true,"git":{"branch":"main","totals":{"changed":2}}}"#) { try await $0.gitStage(sessionID: "s1", paths: ["a"]) }
        XCTAssertEqual(staged.resolvedStatus?.totals?.changed, 2, "stage answers under git, commit under status")

        let status = try await read(#"{"git":{"files":[{"path":"a","status":"A","new_key":9}],"new_key":{}}}"#) { try await $0.gitStatus(sessionID: "s1") }
        XCTAssertEqual(status.git?.changedCount, 1, "without totals the files are counted")
        XCTAssertEqual(status.git?.files?.first?.changeKind, .added)

        let diff = try await read(#"{"diff":{"path":"a","too_large":true,"diff":"+added"}}"#) { try await $0.gitDiff(sessionID: "s1", path: "a") }
        XCTAssertEqual(diff.diff?.diff, "+added")
        XCTAssertEqual(diff.diff?.tooLarge, true)

        let folder = try await read(#"{"entries":[{"name":"Docs","path":"Docs","type":"symlink","is_dir":true}]}"#) { try await $0.directoryList(sessionID: "s1") }
        XCTAssertEqual(folder.entries?.first?.isDirectory, true)

        let settings = try await read(#"{"show_claude_code_sessions":false}"#) { try await $0.updateSettings(showClaudeCodeSessions: false) }
        XCTAssertEqual(settings.showClaudeCodeSessions, false)

        let updates = try await read(#"{"webui":{"name":"webui","behind":3}}"#) { try await $0.updatesCheck() }
        XCTAssertEqual(updates.forcedCheckOutcome, .updateAvailable(behind: 3))
        let applied = try await read(#"{"ok":true,"target":"webui","restart_scheduled":true}"#) { try await $0.applyUpdate() }
        XCTAssertEqual(applied.outcome, .applying)

        let usage = try await read(#"""
        {"period_days":30,"total_cost":0.0323,"models":[{"model":"gpt-5.5","cost_share":100,"cache_hit_percent":87.5}],
         "daily_tokens":[{"date":"2026-05-21"}],"activity_by_day":[{"day":"Thu","sessions":3}],"activity_by_hour":[{"hour":14,"sessions":3}]}
        """#) { try await $0.insights(days: 30) }
        XCTAssertEqual(usage.models?.first?.costShare, 100)
        XCTAssertEqual(usage.dailyTokens?.first?.date, "2026-05-21")
        XCTAssertEqual(usage.activityByDay?.first?.day, "Thu")
        XCTAssertEqual(usage.activityByHour?.first?.hour, 14)
    }

    private var reads: [Row] {[
        ("GET /health", [:], [:], { try await $0.health() }),
        ("GET /api/auth/status", [:], [:], { try await $0.authStatus() }),
        ("GET /api/sessions", [:], [:], { try await $0.sessions() }),
        ("GET /api/sessions", ["include_archived": "1", "archived_limit": "3"], [:],
         { try await $0.sessions(includeArchived: true, archivedLimit: 3) }),
        ("GET /api/sessions", ["include_archived": "1"], [:], { try await $0.sessions(includeArchived: true) }),
        ("GET /api/sessions/search", ["q": "bill plan", "content": "1", "depth": "5"], [:], { try await $0.searchSessions(query: "bill plan") }),
        ("GET /api/session", ["session_id": "s1", "messages": "1", "msg_limit": "50", "msg_before": "100"], [:],
         { try await $0.session(id: "s1", messageBefore: 100) }),
        ("GET /api/session", ["session_id": "s1", "messages": "1", "msg_limit": "50", "expand_renderable": "1"], [:],
         { try await $0.session(id: "s1", expandRenderable: true) }),
        ("GET /api/session", ["session_id": "s1", "messages": "0"], [:],
         { try await $0.session(id: "s1", includeMessages: false, messageLimit: nil) }),
        ("GET /api/session/status", sid, [:], { try await $0.sessionStatus(id: "s1") }),
        ("GET /api/session/yolo", sid, [:], { try await $0.sessionYolo(sessionID: "s1") }),
        ("GET /api/projects", [:], [:], { try await $0.projects() }),
        ("GET /api/chat/cancel", ["stream_id": "r1"], [:], { try await $0.cancelChat(streamID: "r1") }),
        ("GET /api/chat/stream/status", ["stream_id": "r1"], [:], { try await $0.chatStreamStatus(streamID: "r1") }),
        ("GET /api/approval/pending", sid, [:], { try await $0.approvalPending(sessionID: "s1") }),
        ("GET /api/clarify/pending", sid, [:], { try await $0.clarifyPending(sessionID: "s1") }),
        ("GET /api/background/status", sid, [:], { try await $0.backgroundStatus(sessionID: "s1") }),
        ("GET /api/workspaces", [:], [:], { try await $0.workspaces() }),
        ("GET /api/workspaces/suggest", ["prefix": "/Users/u"], [:], { try await $0.workspaceSuggestions(prefix: "/Users/u") }),
        ("GET /api/list", sid, [:], { try await $0.directoryList(sessionID: "s1") }),
        ("GET /api/list", file, [:], { try await $0.directoryList(sessionID: "s1", path: "a/b.png") }),
        ("GET /api/file", file, [:], { try await $0.file(sessionID: "s1", path: "a/b.png") }),
        ("GET /api/file/raw", file, [:], { try await $0.rawFileData(sessionID: "s1", path: "a/b.png") }),
        ("GET /api/media", file, [:], { try await $0.mediaData(sessionID: "s1", path: "a/b.png") }),
        ("GET /api/models", [:], [:], { try await $0.models() }),
        ("GET /api/models/live", [:], [:], { try await $0.modelsLive() }),
        ("GET /api/commands", [:], [:], { try await $0.commands() }),
        ("GET /api/reasoning", ["model": "gpt-5.4", "provider": "openai"], [:], { try await $0.reasoning(model: "gpt-5.4", provider: "openai") }),
        ("GET /api/personalities", [:], [:], { try await $0.personalities() }),
        ("GET /api/profiles", [:], [:], { try await $0.profiles() }),
        ("GET /api/providers", [:], [:], { try await $0.providers() }),
        ("GET /api/provider/quota", ["provider": "openai"], [:], { try await $0.providerQuota(provider: "openai") }),
        ("GET /api/provider/quota", ["provider": "openai", "refresh": "1"], [:], { try await $0.providerQuota(provider: "openai", refresh: true) }),
        ("GET /api/settings", [:], [:], { try await $0.settings() }),
        ("GET /api/updates/check", [:], [:], { try await $0.updatesCheck() }),
        ("GET /api/insights", ["days": "30"], [:], { try await $0.insights(days: 30) }),
        ("GET /api/crons", [:], [:], { try await $0.crons() }),
        ("GET /api/crons/run", ["job_id": "j1", "filename": "a.md"], [:], { try await $0.cronRunDetail(jobID: "j1", filename: "a.md") }),
        ("GET /api/crons/history", ["job_id": "j1", "offset": "50", "limit": "50"], [:],
         { try await $0.cronHistory(jobID: "j1", offset: 50, limit: 50) }),
        ("GET /api/crons/status", [:], [:], { try await $0.cronStatus() }),
        ("GET /api/crons/output", ["job_id": "j1", "limit": "5"], [:], { try await $0.cronOutput(jobID: "j1") }),
        ("GET /api/crons/delivery-options", [:], [:], { try await $0.cronDeliveryOptions() }),
        ("GET /api/crons/recent", [:], [:], { try await $0.cronRecent() }),
        ("GET /api/memory", [:], [:], { try await $0.memory() as MemoryResponse }),
        ("GET /api/skills", [:], [:], { try await $0.skills() }),
        ("GET /api/skills/content", ["name": "ui", "file": "a.md"], [:], { try await $0.skillContent(name: "ui", file: "a.md") }),
        ("GET /api/skills/content", ["name": "ui"], [:], { try await $0.skillContent(name: "ui") }),
        ("GET /api/session/export", ["session_id": "s1", "format": "html"], [:], { try await $0.exportSession(id: "s1", format: .html) }),
        ("GET /api/git-info", sid, [:], { try await $0.gitInfo(sessionID: "s1") }),
        ("GET /api/git/status", sid, [:], { try await $0.gitStatus(sessionID: "s1") }),
        ("GET /api/git/branches", sid, [:], { try await $0.gitBranches(sessionID: "s1") }),
        ("GET /api/git/diff", ["session_id": "s1", "path": "a", "kind": "staged"], [:],
         { try await $0.gitDiff(sessionID: "s1", path: "a", kind: "staged") }),
    ]}

    private var sessionWrites: [Row] {[
        ("POST /api/session/new", [:], ["workspace": "/r", "profile": "work", "project_id": "p1"],
         { try await $0.createSession(workspace: "/r", model: nil, modelProvider: nil, profile: "work", projectID: "p1") }),
        ("POST /api/session/import_cli", [:], sid, { try await $0.importExternalSession(id: "s1") }),
        ("POST /api/session/rename", [:], ["session_id": "s1", "title": "T"], { try await $0.renameSession(id: "s1", title: "T") }),
        ("POST /api/upload", [:], [:], { try await $0.uploadFile(sessionID: "s1", data: Data([1]), filename: "a.txt") }),
        ("POST /api/session/delete", [:], sid, { try await $0.deleteSession(id: "s1") }),
        ("POST /api/session/pin", [:], ["session_id": "s1", "pinned": false], { try await $0.pinSession(id: "s1", pinned: false) }),
        ("POST /api/session/archive", [:], ["session_id": "s1", "archived": true], { try await $0.archiveSession(id: "s1", archived: true) }),
        ("POST /api/session/branch", [:], ["session_id": "s1", "keep_count": 6, "title": unset],
         { try await $0.branchSession(id: "s1", keepCount: 6) }),
        ("POST /api/session/branch", [:], ["keep_count": unset, "title": "F"], { try await $0.branchSession(id: "s1", title: "F") }),
        ("POST /api/session/duplicate", [:], sid, { try await $0.duplicateSession(id: "s1") }),
        ("POST /api/session/compress", [:], ["session_id": "s1", "focus_topic": "auth"],
         { try await $0.compressSession(id: "s1", focusTopic: "auth") }),
        ("POST /api/session/clear", [:], sid, { try await $0.clearSession(id: "s1") }),
        ("POST /api/session/undo", [:], sid, { try await $0.undoSession(id: "s1") }),
        ("POST /api/session/retry", [:], sid, { try await $0.retrySession(id: "s1") }),
        ("POST /api/session/truncate", [:], ["session_id": "s1", "keep_count": 3], { try await $0.truncateSession(id: "s1", keepCount: 3) }),
        ("POST /api/session/update", [:], ["session_id": "s1", "workspace": "/r", "model": "m", "model_provider": "p"],
         { try await $0.updateSession(id: "s1", workspace: "/r", model: "m", modelProvider: "p") }),
        ("POST /api/session/move", [:], ["session_id": "s1", "project_id": "p1"], { try await $0.moveSession(id: "s1", projectID: "p1") }),
        ("POST /api/session/move", [:], ["session_id": "s1", "project_id": unset], { try await $0.moveSession(id: "s1", projectID: nil) }),
        ("POST /api/session/yolo", [:], ["session_id": "s1", "enabled": true], { try await $0.setSessionYolo(sessionID: "s1", enabled: true) }),
        ("POST /api/chat/start", [:], ["session_id": "s1", "message": "hi", "workspace": "/r", "model": "m", "model_provider": "p", "profile": "work",
          "explicit_model_pick": true, "attachments": [["path": "/r/a.csv", "is_image": false]]],
         { try await $0.startChat(sessionID: "s1", message: "hi", workspace: "/r", model: "m", modelProvider: "p", profile: "work",
           explicitModelPick: true, attachments: [.object(["path": .string("/r/a.csv"), "is_image": .bool(false)])]) }),
        ("POST /api/chat/start", [:], ["message": "hi", "explicit_model_pick": unset],
         { try await $0.startChat(sessionID: "s1", message: "hi", workspace: nil, model: "m") }),
        ("POST /api/chat/steer", [:], ["session_id": "s1", "text": "hi"], { await $0.steerChat(sessionID: "s1", text: "hi") }),
        ("POST /api/goal", [:], ["session_id": "s1", "args": "ship", "workspace": "/r", "model": "m", "model_provider": "p", "profile": "work"],
         { try await $0.submitGoal(sessionID: "s1", args: "ship", workspace: "/r", model: "m", modelProvider: "p", profile: "work") }),
        ("POST /api/btw", [:], ["session_id": "s1", "question": "why"], { try await $0.startBtw(sessionID: "s1", question: "why") }),
        ("POST /api/background", [:], ["session_id": "s1", "prompt": "go"], { try await $0.startBackground(sessionID: "s1", prompt: "go") }),
        ("POST /api/approval/respond", [:], ["session_id": "s1", "choice": "session", "approval_id": "a1"],
         { try await $0.respondApproval(sessionID: "s1", choice: .session, approvalID: "a1") }),
        ("POST /api/approval/respond", [:], ["choice": "once"], { try await $0.respondApproval(sessionID: "s1", choice: .once, approvalID: "a1") }),
        ("POST /api/approval/respond", [:], ["choice": "always"],
         { try await $0.respondApproval(sessionID: "s1", choice: .always, approvalID: "a1") }),
        ("POST /api/approval/respond", [:], ["choice": "deny", "approval_id": unset],
         { try await $0.respondApproval(sessionID: "s1", choice: .deny, approvalID: nil) }),
        ("POST /api/clarify/respond", [:], ["session_id": "s1", "response": "main", "clarify_id": "c1"],
         { try await $0.respondClarification(sessionID: "s1", response: "main", clarifyID: "c1") }),
        ("POST /api/personality/set", [:], ["session_id": "s1", "name": "x"], { try await $0.setPersonality(sessionID: "s1", name: "x") }),
    ]}

    private var serverWrites: [Row] {[
        ("POST /api/auth/login", [:], ["password": "pw"], { try await $0.login(password: "pw") }),
        ("POST /api/auth/logout", [:], [:], { try await $0.logout() }),
        ("POST /api/projects/create", [:], ["name": "P", "color": "#fff"], { try await $0.createProject(name: "P", color: "#fff") }),
        ("POST /api/projects/rename", [:], ["project_id": "p1", "name": "P", "color": "#fff"],
         { try await $0.renameProject(id: "p1", name: "P", color: "#fff") }),
        ("POST /api/projects/rename", [:], ["name": "P", "color": unset], { try await $0.renameProject(id: "p1", name: "P", color: nil) }),
        ("POST /api/projects/delete", [:], ["project_id": "p1"], { try await $0.deleteProject(id: "p1") }),
        ("POST /api/workspaces/add", [:], ["path": "/r", "name": "R", "create": true],
         { try await $0.addWorkspace(path: "/r", name: "R", create: true) }),
        ("POST /api/workspaces/remove", [:], ["path": "/r"], { try await $0.removeWorkspace(path: "/r") }),
        ("POST /api/workspaces/rename", [:], ["path": "/r", "name": "R"], { try await $0.renameWorkspace(path: "/r", name: "R") }),
        ("POST /api/workspaces/reorder", [:], ["paths": ["/b", "/a"]], { try await $0.reorderWorkspaces(paths: ["/b", "/a"]) }),
        ("POST /api/default-model", [:], ["model": "m", "provider": "p"], { try await $0.saveDefaultModel(model: "m", provider: "p") }),
        ("POST /api/default-model", [:], ["model": "m", "provider": unset], { try await $0.saveDefaultModel(model: "m") }),
        ("POST /api/reasoning", [:], ["effort": "high", "session_id": "s1"], { try await $0.saveReasoningEffort("high", sessionID: "s1") }),
        ("POST /api/reasoning", [:], ["display": "show", "effort": unset], { try await $0.saveReasoningDisplay("show") }),
        ("POST /api/profile/switch", [:], ["name": "work"], { try await $0.switchProfile(name: "work") }),
        ("POST /api/profile/create", [:], ["name": "work", "clone_config": true, "default_model": "m", "model_provider": "p", "base_url": "http://h",
           "api_key": "k"],
         { try await $0.createProfile(name: "work", cloneConfig: true, defaultModel: "m", modelProvider: "p", baseUrl: "http://h", apiKey: "k") }),
        ("POST /api/profile/create", [:], ["name": "work", "clone_config": false, "default_model": unset, "model_provider": unset, "base_url": unset,
          "api_key": unset],
         { try await $0.createProfile(name: "work") }),
        ("POST /api/updates/check", [:], ["force": true], { try await $0.updatesCheckForced() }),
        ("POST /api/updates/apply", [:], ["target": "webui"], { try await $0.applyUpdate() }),
        ("POST /api/memory/write", [:], ["section": "user", "content": "c"], { try await $0.writeMemory(section: .user, content: "c") }),
        ("POST /api/skills/toggle", [:], ["name": "ui", "enabled": false], { try await $0.toggleSkill(name: "ui", enabled: false) }),
        ("POST /api/crons/create", [:], ["prompt": "p", "schedule": "0 9 * * *", "name": "N", "deliver": "local", "skills": ["ui"], "model": "m",
           "provider": "x", "profile": "work", "toast_notifications": false],
         { try await $0.createCron(prompt: "p", schedule: "0 9 * * *", name: "N", deliver: "local", skills: ["ui"], model: "m", provider: "x",
           profile: "work", toastNotifications: false) }),
        ("POST /api/crons/create", [:], ["prompt": "p", "provider": unset],
         { try await $0.createCron(prompt: "p", schedule: "0 9 * * *", name: nil, deliver: nil, skills: [], model: "m", provider: nil, profile: nil,
           toastNotifications: true) }),
        ("POST /api/crons/update", [:], ["job_id": "j1", "prompt": "p", "schedule": "0 9 * * *", "name": "N", "deliver": "local", "skills": ["ui"],
           "model": "m", "provider": "x", "profile": "work", "toast_notifications": true],
         { try await $0.updateCron(jobID: "j1", prompt: "p", schedule: "0 9 * * *", name: "N", deliver: "local", skills: ["ui"], model: "m",
           provider: "x", profile: "work", toastNotifications: true) }),
        ("POST /api/crons/update", [:], ["job_id": "j1", "name": "N", "prompt": unset, "schedule": unset, "model": unset, "provider": unset],
         { try await $0.updateCron(jobID: "j1", prompt: nil, schedule: nil, name: "N", deliver: nil, skills: nil, model: nil, provider: nil,
           profile: nil, toastNotifications: nil) }),
        ("POST /api/crons/run", [:], ["job_id": "j1"], { try await $0.runCron(jobID: "j1") }),
        ("POST /api/crons/pause", [:], ["job_id": "j1"], { try await $0.pauseCron(jobID: "j1") }),
        ("POST /api/crons/resume", [:], ["job_id": "j1"], { try await $0.resumeCron(jobID: "j1") }),
        ("POST /api/crons/delete", [:], ["job_id": "j1"], { try await $0.deleteCron(jobID: "j1") }),
    ]}

    private var gitWrites: [Row] {[
        ("POST /api/git/fetch", [:], sid, { try await $0.gitFetch(sessionID: "s1") }),
        ("POST /api/git/pull", [:], sid, { try await $0.gitPull(sessionID: "s1") }),
        ("POST /api/git/push", [:], sid, { try await $0.gitPush(sessionID: "s1") }),
        ("POST /api/git/stage", [:], ["session_id": "s1", "paths": ["a"]], { try await $0.gitStage(sessionID: "s1", paths: ["a"]) }),
        ("POST /api/git/unstage", [:], ["session_id": "s1", "paths": ["a"]], { try await $0.gitUnstage(sessionID: "s1", paths: ["a"]) }),
        ("POST /api/git/discard", [:], ["session_id": "s1", "paths": ["a"], "delete_untracked": true],
         { try await $0.gitDiscard(sessionID: "s1", paths: ["a"], deleteUntracked: true) }),
        ("POST /api/git/commit", [:], ["session_id": "s1", "message": "m"], { try await $0.gitCommit(sessionID: "s1", message: "m") }),
        ("POST /api/git/commit-selected", [:], ["session_id": "s1", "message": "m", "paths": ["a"]],
         { try await $0.gitCommitSelected(sessionID: "s1", message: "m", paths: ["a"]) }),
        ("POST /api/git/commit-message", [:], ["session_id": "s1", "paths": unset], { try await $0.gitCommitMessage(sessionID: "s1") }),
        ("POST /api/git/commit-message-selected", [:], ["session_id": "s1", "paths": ["a"]],
         { try await $0.gitCommitMessageSelected(sessionID: "s1", paths: ["a"]) }),
        ("POST /api/git/checkout", [:], ["session_id": "s1", "ref": "origin/dev", "mode": "remote", "new_branch": "dev", "track": true,
          "dirty_mode": "block"],
         { [remote] in try await $0.gitCheckout(sessionID: "s1", target: remote) }),
        ("POST /api/git/checkout", [:], ["ref": "main", "mode": "new", "new_branch": "x"],
         { try await $0.gitCheckout(sessionID: "s1", target: GitCheckoutTarget(ref: "main", mode: .local, newBranch: "x")) }),
        ("POST /api/git/stash-checkout", [:], ["session_id": "s1", "ref": "origin/dev", "mode": "remote", "new_branch": "dev", "track": true,
          "dirty_mode": unset],
         { [remote] in try await $0.gitStashCheckout(sessionID: "s1", target: remote) }),
    ]}

    private var kanbanReads: [Row] {[
        ("GET /api/kanban/config", [:], [:], { try await $0.kanbanConfiguration() }),
        ("GET /api/kanban/boards", [:], [:], { try await $0.kanbanBoards() }),
        ("GET /api/kanban/board", ["board": "main board"], [:], { try await $0.kanbanBoard(KanbanBoardRequest(board: "main board")) }),
        ("GET /api/kanban/board", ["board": "b1", "tenant": "mobile", "assignee": "work", "include_archived": "true", "only_mine": "true",
          "since": "42"], [:],
         { try await $0.kanbanBoard(KanbanBoardRequest(board: "b1", tenant: "mobile", assignee: "work", includeArchived: true, onlyMine: true,
                                                       since: 42)) }),
        ("GET /api/kanban/stats", ["board": "b1"], [:], { try await $0.kanbanStats(board: "b1") }),
        ("GET /api/kanban/assignees", ["board": "b1"], [:], { try await $0.kanbanAssignees(board: "b1") }),
        ("GET /api/kanban/events", ["board": "b1", "since": "0", "limit": "200"], [:],
         { try await $0.kanbanEvents(KanbanEventsRequest(board: "b1", since: -4, limit: 999)) }),
        ("GET /api/kanban/tasks/C1", ["board": "b1"], [:], { try await $0.kanbanCardDetail(KanbanCardDetailRequest(cardID: "C1", board: "b1")) }),
        ("GET /api/kanban/tasks/C1/log", ["board": "b1", "tail": "2000000"], [:],
         { try await $0.kanbanWorkerLog(KanbanWorkerLogRequest(cardID: "C1", board: "b1", tailBytes: 9_000_000)) }),
    ]}

    private var kanbanWrites: [Row] {[
        ("POST /api/kanban/boards", [:], ["slug": "r b", "name": "R", "description": "D", "icon": "I", "color": "#fff", "switch": unset],
         { try await $0.createKanbanBoard(KanbanCreateBoardRequest(slug: "r b", name: "R", description: "D", icon: "I", color: "#fff")) }),
        ("PATCH /api/kanban/boards/r b", [:], ["name": "R", "description": "", "icon": "I", "color": "#fff", "slug": unset],
         { try await $0.editKanbanBoard(KanbanEditBoardRequest(slug: "r b", name: "R", description: "", icon: "I", color: "#fff")) }),
        ("POST /api/kanban/tasks", ["board": "b1"], ["title": "T", "body": "B", "status": "ready", "priority": 4, "assignee": "work",
          "tenant": "mobile", "workspace_kind": "worktree", "workspace_path": "/r", "skills": ["swift"], "max_runtime_seconds": 900,
          "parents": ["C0"], "idempotency_key": "k"],
         { try await $0.createKanbanCard(KanbanCreateCardRequest(
            board: "b1", title: "T", body: "B", status: "ready", priority: 4, assignee: "work", tenant: "mobile", workspaceKind: "worktree",
            workspacePath: "/r", skills: ["swift"], maxRuntimeSeconds: 900, prerequisiteID: "C0", idempotencyKey: "k")) }),
        ("POST /api/kanban/tasks", ["board": "b1"], ["title": "T", "status": "triage", "workspace_kind": "scratch", "idempotency_key": "k",
          "body": unset, "priority": unset, "assignee": unset, "tenant": unset, "workspace_path": unset, "skills": unset,
          "max_runtime_seconds": unset, "parents": unset],
         { try await $0.createKanbanCard(KanbanCreateCardRequest(
            board: "b1", title: "T", body: nil, status: "triage", priority: nil, assignee: nil, tenant: nil, workspaceKind: nil,
            workspacePath: nil, skills: nil, maxRuntimeSeconds: nil, prerequisiteID: nil, idempotencyKey: "k")) }),
        ("PATCH /api/kanban/tasks/C1", ["board": "b1"], ["title": "T", "body": "B", "priority": 2, "assignee": "work", "tenant": "mobile",
          "status": "todo"],
         { try await $0.editKanbanCard(KanbanEditCardRequest(cardID: "C1", board: "b1", title: "T", body: "B", tenant: "mobile", priority: 2,
                                                             assignee: "work", status: "todo")) }),
        ("PATCH /api/kanban/tasks/C1", ["board": "b1"], ["title": "T", "body": "", "priority": 0, "assignee": cleared, "tenant": cleared,
          "status": unset, "workspace_kind": unset, "idempotency_key": unset],
         { try await $0.editKanbanCard(KanbanEditCardRequest(cardID: "C1", board: "b1", title: "T", body: "", tenant: nil, priority: 0,
                                                             assignee: nil, status: nil)) }),
    ]}

    private var settingsSingleChanges: [Row] {[
        ("POST /api/settings", [:], ["show_cli_sessions": true], { try await $0.updateSettings(showCliSessions: true) }),
        ("POST /api/settings", [:], ["show_claude_code_sessions": true], { try await $0.updateSettings(showClaudeCodeSessions: true) }),
    ]}

    private var kanbanSingleChanges: [Row] {
        let link = KanbanDependencyMutationRequest(board: "b1", prerequisiteID: "C0", dependentID: "C1")
        func bulk(_ change: [String: Any], _ action: KanbanBulkAction) -> Row {
            ("POST /api/kanban/tasks/bulk", ["board": "b1"], change.merging(["ids": ["C1", "C2"]]) { $1 },
             { try await $0.performKanbanBulkAction(KanbanBulkActionRequest(board: "b1", cardIDs: ["C1", "C2"], action: action)) })
        }
        return [
            bulk(["status": "ready"], .changeStatus("ready")),
            bulk(["status": "done"], .complete(result: "Shipped")),
            bulk(["assignee": "work"], .assignProfile("work")),
            bulk(["assignee": ""], .assignProfile(nil)),
            bulk(["priority": 4], .setPriority(4)),
            bulk(["archive": true], .archiveCards),
            ("PATCH /api/kanban/tasks/C1", ["board": "b1"], ["status": "done"],
             { try await $0.setKanbanCardStatus(KanbanCardStatusRequest(cardID: "C1", board: "b1", status: "done")) }),
            ("POST /api/kanban/tasks/C1/block", ["board": "b1"], ["reason": "Waiting"],
             { try await $0.blockKanbanCard(KanbanCardActionRequest(cardID: "C1", board: "b1", reason: "Waiting")) }),
            ("POST /api/kanban/tasks/C1/block", ["board": "b1"], [:],
             { try await $0.blockKanbanCard(KanbanCardActionRequest(cardID: "C1", board: "b1", reason: nil)) }),
            ("POST /api/kanban/tasks/C1/unblock", ["board": "b1"], [:],
             { try await $0.unblockKanbanCard(KanbanCardActionRequest(cardID: "C1", board: "b1", reason: nil)) }),
            ("POST /api/kanban/tasks/C1/comments", ["board": "b1"], ["body": "Ship it"],
             { try await $0.addKanbanComment(KanbanAddCommentRequest(cardID: "C1", board: "b1", body: "Ship it")) }),
            ("POST /api/kanban/links", ["board": "b1"], ["parent_id": "C0", "child_id": "C1"], { try await $0.addKanbanDependency(link) }),
            ("POST /api/kanban/links/delete", ["board": "b1"], ["parent_id": "C0", "child_id": "C1"],
             { try await $0.removeKanbanDependency(link) }),
            ("POST /api/kanban/dispatch", ["board": "b1", "dry_run": "true", "max": "8"], [:],
             { try await $0.dispatchKanban(KanbanDispatchRequest(board: "b1", dryRun: true)) }),
            ("POST /api/kanban/dispatch", ["board": "b1", "dry_run": "false", "max": "8"], [:],
             { try await $0.dispatchKanban(KanbanDispatchRequest(board: "b1", dryRun: false)) }),
            ("DELETE /api/kanban/boards/r b", [:], [:], { try await $0.archiveKanbanBoard(KanbanBoardMutationRequest(slug: "r b")) }),
            ("POST /api/kanban/boards/r b/switch", [:], [:], { try await $0.makeKanbanBoardActive(KanbanBoardMutationRequest(slug: "r b")) }),
        ]
    }
}
