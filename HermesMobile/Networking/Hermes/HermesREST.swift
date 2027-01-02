import Foundation

enum HermesREST: Equatable, Sendable {
    static let platformNote = """
        You are chatting with the user through Hermex, a native iPhone app for Hermes. Markdown renders. \
        To send the user a file from this machine, write MEDIA:/absolute/path/to/file in your reply: \
        images show inline, audio plays in the chat, video opens from a tile, and any other file arrives \
        as a file the user can save or share. Send the file rather than asking the user to open a path. \
        Hermex has no tours, tips, panes or layouts: don't call gui_tour or show_tip; set_theme changes \
        only light, dark and the accent.
        """

    static let sessionPageSize = 100
    static let firstSessionLimit = 30
    static let transcriptPageSize = 100
    static let firstTranscriptLimit = 20
    static let promptPageSize = 120
    static let sessionSearchLimit = 50
    static let sessionSearchMaximum = 100

    enum Socket: String, Sendable {
        case gateway
        case speakStream = "speak-stream"
        case transcribeStream = "transcribe-stream"
    }

    case status
    case dashboardPage
    case login(username: String, password: String)
    case nativeRefresh(refreshToken: String, provider: String)
    case nativeToken(code: String, verifier: String)
    case identity
    case profilesActive
    case ticket
    case profileTicket(profile: String, socket: Socket = .gateway)
    case deleteProfile(name: String)
    case uploadImage(profile: String, filename: String, dataURL: String)
    case transcribe(profile: String, dataURL: String, mimeType: String)
    case downloadArtifact(path: String, profile: String, sessionID: String?)
    case environment(profile: String)
    case setEnvironment(key: String, value: String, profile: String?)
    case removeEnvironment(key: String, profile: String)
    case checkProviderKey(key: String, value: String)
    case providerAccounts(profile: String)
    case startProviderSignIn(provider: String, profile: String)
    case pollProviderSignIn(provider: String, session: String, profile: String)
    case cancelProviderSignIn(session: String, profile: String)
    case disconnectProvider(provider: String, profile: String)
    case customEndpoints(profile: String)
    case saveCustomEndpoint([String: BotJSON], profile: String)
    case checkCustomEndpoint([String: BotJSON])
    case removeCustomEndpoint(id: String, profile: String)
    case installPlugin(identifier: String, ref: String? = nil)
    case removePlugin(name: String)
    case screenCapabilities
    case screenStatus
    case screenObserve
    case screenAcquire(viewerID: String)
    case screenRelease(viewerID: String?)
    case setPlugin(name: String, enabled: Bool)
    case restartGateway(profile: String? = nil)
    case messagingPlatforms(profile: String)
    case messagingAccess(profile: String)
    case approveMessagingAccess(platform: String, requestID: String, profile: String)
    case revokeMessagingAccess(platform: String, userID: String, profile: String)
    case memoryStatus(profile: String)
    case pluginCatalog
    case agentCatalog(includeEntries: Bool = true)
    case addAgent(HermesAgent, profile: String, title: String, usesModelKey: Bool)
    case agentSetup(id: String, profile: String? = nil)
    case pushPairing
    case pluginCapabilities
    case deviceAccessSetup(profile: String)
    case registerDevice(id: String, profile: String, registration: BotJSON)
    case claimDeviceRequests(deviceID: String, profile: String, token: String)
    case answerDeviceRequest(id: String, deviceID: String, profile: String, token: String, lease: String, result: BotJSON)
    case companionProviderQuota(provider: String, profile: String, refresh: Bool)
    case restartDashboard
    case pluginsHub
    case sessionMessages(key: String, profile: String, offset: Int? = nil, limit: Int = transcriptPageSize)
    case sessionTimeline(key: String, profile: String, after: Int)
    case sessionMessagesAround(key: String, profile: String, rowID: Int)
    case sessionMessagesForward(key: String, profile: String, offset: Int)
    case sessionList(profile: String, offset: Int, archived: Bool = false, scheduled: Bool = false, limit: Int? = nil)
    case sessionScan(profile: String, offset: Int)
    case updateSession(key: String, profile: String, change: HermesSessionChange, identity: HermesSessionWriteIdentity?)
    case sessionMutationSnapshot(key: String, profile: String)
    case sessionExport(key: String, profile: String)
    case sessionRow(key: String, profile: String)
    case importSessions(body: Data, identity: HermesSessionWriteIdentity)
    case sessionSearch(query: String, profile: String, limit: Int = sessionSearchLimit, scheduled: Bool = false)
    case cronJobs(profile: String?)
    case cronCreate(profile: String?, fields: [String: BotJSON])
    case cronUpdate(id: String, profile: String?, updates: [String: BotJSON])
    case cronPause(id: String, profile: String?)
    case cronResume(id: String, profile: String?)
    case cronDelete(id: String, profile: String?)
    case cronTrigger(id: String, profile: String?)
    case cronCancel(id: String, profile: String?)
    case cronRuns(id: String, profile: String?, limit: Int)
    case cronDeliveryTargets(profile: String?)
    case skills(profile: String?)
    case setSkill(name: String, enabled: Bool, profile: String?)
    case skillContent(name: String, profile: String?)
    case fsList(path: String, profile: String? = nil)
    case fsReadText(path: String, profile: String? = nil)
    case fsStat(path: String, profile: String)
    case gitRoot(path: String, profile: String? = nil)
    case gitStatus(repository: String)
    case gitWorktrees(repository: String)
    case gitChanges(repository: String)
    case gitDiff(repository: String, file: String, staged: Bool)
    case gitFileDiff(repository: String, file: String)
    case gitBranchChanges(repository: String)
    case gitBranchDiff(repository: String, file: String)
    case gitTurnChanges(repository: String, base: String)
    case gitTurnDiff(repository: String, file: String, base: String)
    case gitStage(repository: String, file: String)
    case gitUnstage(repository: String, file: String?)
    case gitRevert(repository: String, file: String)
    case gitCommit(repository: String, message: String)
    case gitPush(repository: String)
    case gitHead(repository: String)
    case gitCommitContext(repository: String)
    case gitBranches(repository: String)
    case gitSwitchBranch(repository: String, branch: String)
    case gitFetch(repository: String)
    case gitPull(repository: String)
    case gitCreateBranch(repository: String, name: String)
    case gitShipInfo(repository: String)
    case gitPullRequests(repository: String, branch: String)
    case gitCreatePullRequest(repository: String)
    case filesRead(path: String)
    case filesUpload(path: String, text: String)
    case config(profile: String, includeDefaults: Bool = true)
    case setPlatformNote(profile: String)
    case setModelRouting(HermesModelRouting.Edit, profile: String)
    case profileSoul(name: String)
    case setProfileSoul(name: String, content: String)
    case analyticsUsage(days: Int, profile: String)
    case analyticsModels(days: Int, profile: String)
    case kanbanConfig
    case kanbanBoards
    case kanbanBoard(board: String, tenant: String?, includeArchived: Bool)
    case kanbanStats(board: String)
    case kanbanAssignees(board: String)
    case kanbanTask(id: String, board: String)
    case kanbanTaskLog(id: String, board: String, tailBytes: Int)
    case kanbanCreateTask(board: String, body: [String: BotJSON])
    case kanbanUpdateTask(id: String, board: String, body: [String: BotJSON])
    case kanbanComment(id: String, board: String, body: String)
    case kanbanLink(board: String, parent: String, child: String)
    case kanbanUnlink(board: String, parent: String, child: String)
    case kanbanBulk(board: String, body: [String: BotJSON])
    case kanbanReclaim(id: String, board: String, reason: String)
    case kanbanTerminateRun(runID: Int, board: String, reason: String)
    case kanbanDispatch(board: String, dryRun: Bool)
    case kanbanCreateBoard(body: [String: BotJSON])
    case kanbanEditBoard(slug: String, body: [String: BotJSON])
    case kanbanArchiveBoard(slug: String)
    case kanbanSwitchBoard(slug: String)
    case kanbanModelOptions
    case updateCheck(force: Bool)
    case updateApply
    case updateForce(actionID: String?)
    case updateCancel(actionID: String?)
    case updateStatus
    case updateReceipt
    case health
    case migrationPlan
    case migrateGateway

    func request(base: URL) throws -> URLRequest {
        guard case .downloadArtifact(let path, let profile, let sessionID) = self else {
            return try Self.wire(self).request(base: base)
        }
        guard !profile.isEmpty, sessionID?.isEmpty != true else { throw BotArtifactFailure.invalidReference }
        let query = ["path": try BotArtifactReference.path(path, address: base), "profile": profile, "session_id": sessionID]
            as KeyValuePairs
        var request = try Wire.get("api/fs/download", query: query).request(base: base)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private struct Wire {
        let method: String
        let path: [String]
        let query: [URLQueryItem]
        var body: Data?
        let fields: [String: BotJSON]?
        let isAdmissible: Bool
        var deviceToken: String?

        static func get(_ path: String..., query: KeyValuePairs<String, String?> = [:], when isAdmissible: Bool = true) -> Self {
            Self("GET", path, query, nil, isAdmissible)
        }

        static func send(_ method: String, _ path: String..., query: KeyValuePairs<String, String?> = [:],
                         body: [String: BotJSON?]? = nil, when isAdmissible: Bool = true) -> Self {
            Self(method, path, query, body, isAdmissible)
        }

        private init(_ method: String, _ path: [String], _ query: KeyValuePairs<String, String?>,
                     _ fields: [String: BotJSON?]?, _ isAdmissible: Bool) {
            self.method = method
            self.path = path
            self.query = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
            self.fields = fields?.compactMapValues { $0 }
            self.isAdmissible = isAdmissible && path.dropFirst().allSatisfy(HermesREST.isSegment)
        }

        func request(base: URL) throws -> URLRequest {
            guard isAdmissible else { throw BotFailure.invalidAddress }
            var request = URLRequest(url: try HermesREST.url(path.reduce(base) { $0.appendingPathComponent($1) }, query))
            request.httpMethod = method
            if let deviceToken { request.setValue(deviceToken, forHTTPHeaderField: HermesREST.deviceTokenHeader) }
            guard let body = try body ?? fields.map({ try JSONEncoder().encode(BotJSON.object($0)) }) else { return request }
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return request
        }
    }

    private static func wire(_ rest: Self) -> Wire {
        switch rest {
        case .status: return .get("api/status")
        case .dashboardPage: return .get("")
        case .login(let username, let password):
            return .send("POST", "auth/password-login",
                         body: ["provider": .string("basic"), "username": .string(username), "password": .string(password)])
        case .nativeRefresh(let refreshToken, let provider):
            return .send("POST", "auth/native/refresh",
                         body: ["refresh_token": .string(refreshToken), "provider": .string(provider)])
        case .nativeToken(let code, let verifier):
            return .send("POST", "auth/native/token", body: ["code": .string(code), "code_verifier": .string(verifier)])
        case .identity: return .get("api/auth/me")
        case .profilesActive: return .get("api/profiles/active")
        case .ticket: return .send("POST", "api/auth/ws-ticket", body: [:])
        case .profileTicket(let profile, let socket):
            return .send("POST", "api/webapp/socket-ticket", query: ["socket": socket.rawValue, "profile": profile])
        case .deleteProfile(let name): return .send("DELETE", "api/profiles", name)
        case .uploadImage(let profile, let filename, let dataURL):
            return .send("POST", "api/chat/image-upload", query: ["profile": profile],
                         body: ["filename": .string(filename), "data_url": .string(dataURL)], when: !profile.isEmpty)
        case .transcribe(let profile, let dataURL, let mimeType):
            return .send("POST", "api/audio/transcribe", query: ["profile": present(profile)],
                         body: ["data_url": .string(dataURL), "mime_type": .string(mimeType)])
        case .environment(let profile): return .get("api/env", query: ["profile": present(profile)])
        case .setEnvironment(let key, let value, let profile):
            return .send("PUT", "api/env",
                         body: ["key": .string(key), "value": .string(value), "profile": present(profile).map(BotJSON.string)])
        case .removeEnvironment(let key, let profile):
            return .send("DELETE", "api/env", body: ["key": .string(key), "profile": .string(profile)])
        case .checkProviderKey(let key, let value):
            return .send("POST", "api/providers/validate", body: ["key": .string(key), "value": .string(value)])
        case .providerAccounts(let profile): return .get("api/providers/oauth", query: ["profile": present(profile)])
        case .startProviderSignIn(let provider, let profile):
            return .send("POST", "api/providers/oauth", provider, "start", query: ["profile": profile], when: !profile.isEmpty)
        case .pollProviderSignIn(let provider, let session, let profile):
            return .get("api/providers/oauth", provider, "poll", session,
                        query: ["profile": profile, "wait": "10"], when: !profile.isEmpty)
        case .cancelProviderSignIn(let session, let profile):
            return .send("DELETE", "api/providers/oauth/sessions", session, query: ["profile": profile], when: !profile.isEmpty)
        case .disconnectProvider(let provider, let profile):
            return .send("DELETE", "api/providers/oauth", provider, query: ["profile": profile], when: !profile.isEmpty)
        case .customEndpoints(let profile): return .get(customEndpoints, query: ["profile": profile], when: !profile.isEmpty)
        case .saveCustomEndpoint(let body, let profile):
            return .send("POST", customEndpoints, query: ["profile": profile], body: body, when: !profile.isEmpty)
        case .checkCustomEndpoint(let body): return .send("POST", customEndpoints + "/validate", body: body)
        case .removeCustomEndpoint(let id, let profile):
            return .send("DELETE", customEndpoints + "/" + id, query: ["profile": profile],
                         when: !profile.isEmpty && !["", ".", ".."].contains(id) && !id.contains("/"))
        case .installPlugin(let identifier, let ref):
            return .send("POST", "api/dashboard/agent-plugins/install",
                         body: ["identifier": .string(identifier), "enable": .bool(true), "force": .bool(true),
                                "ref": ref.map(BotJSON.string)])
        case .removePlugin(let name): return .send("DELETE", "api/dashboard/agent-plugins", name)
        case .screenCapabilities: return .get(screenRoute + "capabilities")
        case .screenStatus: return .get(screenRoute + "status")
        case .screenObserve: return .send("POST", screenRoute + "observe", body: [:])
        case .screenAcquire(let viewerID):
            return .send("POST", screenRoute + "lease/acquire", body: ["viewer_id": .string(viewerID)])
        case .screenRelease(let viewerID):
            return .send("POST", screenRoute + "lease/release",
                         body: ["force": .bool(true), "viewer_id": viewerID.map(BotJSON.string)])
        case .setPlugin(let name, let enabled):
            return .send("POST", "api/dashboard/agent-plugins", name, enabled ? "enable" : "disable", body: [:])
        case .restartGateway(let profile):
            return .send("POST", "api/gateway/restart", query: ["profile": present(profile)], body: [:])
        case .messagingPlatforms(let profile): return .get("api/messaging/platforms", query: ["profile": present(profile)])
        case .messagingAccess(let profile): return .get("api/pairing", query: ["profile": profile], when: !profile.isEmpty)
        case .approveMessagingAccess(let platform, let requestID, let profile):
            return .send("POST", "api/pairing/approve",
                         body: ["platform": .string(platform), "request_id": .string(requestID), "profile": .string(profile)],
                         when: !platform.isEmpty && !requestID.isEmpty && !profile.isEmpty)
        case .revokeMessagingAccess(let platform, let userID, let profile):
            return .send("POST", "api/pairing/revoke",
                         body: ["platform": .string(platform), "user_id": .string(userID), "profile": .string(profile)],
                         when: !platform.isEmpty && !userID.isEmpty && !profile.isEmpty)
        case .memoryStatus(let profile): return .get("api/memory", query: ["profile": present(profile)])
        case .pluginCatalog: return .get("api/dashboard/plugins/catalog")
        case .agentCatalog(let includeEntries):
            return .get("api/profiles/catalog", query: ["include_entries": includeEntries ? nil : "false"])
        case .addAgent(let agent, let profile, let title, let usesModelKey):
            return .send("POST", "api/profiles/catalog", body: [
                "id": .string(agent.id), "name": .string(profile), "display_name": .string(title),
                "expected_version": present(agent.version).map(BotJSON.string), "expected_sha": present(agent.commit).map(BotJSON.string),
                "use_model_key": usesModelKey ? .bool(true) : nil
            ], when: BotProfileName.isValid(profile))
        case .agentSetup(let id, let profile): return .get("api/profiles/catalog/setup", query: ["id": id, "name": profile])
        case .pushPairing: return .get("api/plugins/hermex-push/pairing")
        case .pluginCapabilities: return .get("api/plugins/hermex-push/capabilities")
        case .deviceAccessSetup(let profile): return .get(deviceRoute + "setup", query: ["profile": present(profile)])
        case .registerDevice(let id, let profile, let registration):
            return .send("PUT", deviceRoute + "devices", id, query: ["profile": present(profile)], body: registration.fields,
                         when: registration.fields != nil)
        case .claimDeviceRequests(let deviceID, let profile, let token):
            var wire = Wire.send("POST", deviceRoute + "devices", deviceID, "pending",
                                 query: ["profile": present(profile)], body: [:])
            wire.deviceToken = token
            return wire
        case .answerDeviceRequest(let id, let deviceID, let profile, let token, let lease, let result):
            var wire = Wire.send("POST", deviceRoute + "devices", deviceID, "results", id,
                                 query: ["profile": present(profile)],
                                 body: ["lease": .string(lease), "result": result])
            wire.deviceToken = token
            return wire
        case .companionProviderQuota(let provider, let profile, let refresh):
            return .get("api/plugins/hermex-push/provider-quota",
                        query: ["provider": provider, "profile": profile, "refresh": refresh ? "1" : nil])
        case .restartDashboard: return .send("POST", "api/plugins/hermex-push/restart", body: [:])
        case .pluginsHub: return .get("api/dashboard/plugins/hub")
        case .sessionMessages(let key, let profile, let offset, let limit):
            return .get("api/sessions", key, "messages", query: [
                "profile": profile, "order": offset.map { _ in "latest" }, "limit": offset.map { _ in String(limit) },
                "offset": offset.map(String.init), "include_compacted": offset.map { _ in "true" }
            ], when: !profile.isEmpty && (offset ?? 0) >= 0)
        case .sessionTimeline(let key, let profile, let after):
            return .get("api/sessions", key, "timeline", query: ["profile": profile, "after_row_id": String(after), "limit": "500"],
                        when: !profile.isEmpty && after >= 0)
        case .sessionMessagesAround(let key, let profile, let rowID):
            return .get("api/sessions", key, "messages", "around",
                        query: ["profile": profile, "row_id": String(rowID), "limit": String(promptPageSize)],
                        when: !profile.isEmpty && rowID > 0)
        case .sessionMessagesForward(let key, let profile, let offset):
            return .get("api/sessions", key, "messages", query: [
                "profile": profile, "order": "oldest", "limit": String(promptPageSize + 2), "offset": String(offset),
                "include_compacted": "true"
            ], when: !profile.isEmpty && offset >= 0)
        case .sessionList(let profile, let offset, let archived, let scheduled, let limit):
            return .get("api/sessions", query: [
                "profile": profile, "order": "recent", "archived": archived ? "only" : "exclude",
                "limit": String(limit ?? sessionPageSize), "offset": String(offset), "min_messages": archived ? nil : "1",
                "sources": scheduled ? "cron" : nil,
                "exclude_sources": (scheduled || archived ? "" : "cron,") + "kanban,oneshot,subagent,tool"
            ], when: !profile.isEmpty && offset >= 0)
        case .sessionScan(let profile, let offset):
            return .get("api/sessions", query: [
                "profile": profile, "order": "created", "archived": "include", "limit": String(sessionPageSize),
                "offset": String(offset)
            ], when: !profile.isEmpty && offset >= 0)
        case .updateSession(let key, let profile, let change, let identity):
            return .send("PATCH", "api/sessions", key,
                         body: [change.field: change.value, "profile": .string(profile)].merging(identity?.fields ?? [:]) { $1 },
                         when: !profile.isEmpty)
        case .sessionMutationSnapshot(let key, let profile):
            return .get("api/sessions", key, "mutation-snapshot", query: ["profile": profile], when: !profile.isEmpty)
        case .sessionExport(let key, let profile):
            return .get("api/sessions", key, "export", query: ["profile": profile], when: !profile.isEmpty)
        case .sessionRow(let key, let profile):
            return .get("api/sessions", key, query: ["profile": profile], when: !profile.isEmpty)
        case .importSessions(let body, let identity):
            var wire = Wire.send("POST", "api/sessions/import", when: body.first == UInt8(ascii: "{"))
            wire.body = Data("{".utf8) + identity.leadingMembers + body.dropFirst()
            return wire
        case .sessionSearch(let query, let profile, let limit, let scheduled):
            return .get("api/sessions/search", query: [
                "q": query, "profile": profile, "limit": String(limit), "sources": scheduled ? "cron" : nil,
                "exclude_sources": (scheduled ? "" : "cron,") + "kanban,oneshot,subagent,tool"
            ], when: !query.isEmpty && !profile.isEmpty)
        case .cronJobs(let profile): return .get("api/cron/jobs", query: ["profile": present(profile)])
        case .cronCreate(let profile, let fields):
            return .send("POST", "api/cron/jobs", query: ["profile": present(profile)], body: fields)
        case .cronUpdate(let id, let profile, let updates):
            return .send("PUT", "api/cron/jobs", id, query: ["profile": present(profile)], body: ["updates": .object(updates)])
        case .cronPause(let id, let profile):
            return .send("POST", "api/cron/jobs", id, "pause", query: ["profile": present(profile)])
        case .cronResume(let id, let profile):
            return .send("POST", "api/cron/jobs", id, "resume", query: ["profile": present(profile)])
        case .cronDelete(let id, let profile): return .send("DELETE", "api/cron/jobs", id, query: ["profile": present(profile)])
        case .cronTrigger(let id, let profile):
            return .send("POST", "api/cron/jobs", id, "trigger", query: ["profile": present(profile)])
        case .cronCancel(let id, let profile):
            return .send("POST", "api/cron/jobs", id, "cancel", query: ["profile": present(profile)])
        case .cronRuns(let id, let profile, let limit):
            return .get("api/cron/jobs", id, "runs", query: ["profile": present(profile), "limit": String(limit)])
        case .cronDeliveryTargets(let profile): return .get("api/cron/delivery-targets", query: ["profile": present(profile)])
        case .skills(let profile): return .get("api/skills", query: ["profile": present(profile)])
        case .setSkill(let name, let enabled, let profile):
            return .send("PUT", "api/skills/toggle",
                         body: ["name": .string(name), "enabled": .bool(enabled), "profile": present(profile).map(BotJSON.string)])
        case .skillContent(let name, let profile):
            return .get("api/skills/content", query: ["name": name, "profile": present(profile)])
        case .fsList(let path, let profile): return .get("api/fs/list", query: ["path": path, "profile": profile])
        case .fsStat(let path, let profile): return .get("api/fs/stat", query: ["path": path, "profile": profile])
        case .fsReadText(let path, let profile): return .get("api/fs/read-text", query: ["path": path, "profile": profile])
        case .gitRoot(let path, let profile): return .get("api/fs/git-root", query: ["path": path, "profile": profile])
        case .gitStatus(let repository): return .get("api/git/status", query: ["path": repository])
        case .gitWorktrees(let repository): return .get("api/git/worktrees", query: ["path": repository])
        case .gitChanges(let repository): return .get("api/git/review/list", query: ["path": repository, "scope": "uncommitted"])
        case .gitDiff(let repository, let file, let staged):
            return .get("api/git/review/diff",
                        query: ["path": repository, "file": file, "scope": "uncommitted", "staged": staged ? "true" : "false"])
        case .gitFileDiff(let repository, let file): return .get("api/git/file-diff", query: ["path": repository, "file": file])
        case .gitBranchChanges(let repository): return .get("api/git/review/list", query: ["path": repository, "scope": "branch"])
        case .gitBranchDiff(let repository, let file):
            return .get("api/git/review/diff", query: ["path": repository, "file": file, "scope": "branch"])
        case .gitTurnChanges(let repository, let base):
            return .get("api/git/review/list", query: ["path": repository, "scope": "lastTurn", "base": base])
        case .gitTurnDiff(let repository, let file, let base):
            return .get("api/git/review/diff", query: ["path": repository, "file": file, "scope": "lastTurn", "base": base])
        case .gitStage(let repository, let file): return gitWrite("stage", repository, file)
        case .gitUnstage(let repository, let file): return gitWrite("unstage", repository, file)
        case .gitRevert(let repository, let file): return gitWrite("revert", repository, file)
        case .gitCommit(let repository, let message):
            return .send("POST", "api/git/review/commit",
                         body: ["path": .string(repository), "message": .string(message), "push": .bool(false)])
        case .gitPush(let repository): return .send("POST", "api/git/review/push", body: ["path": .string(repository)])
        case .gitHead(let repository): return .get("api/git/review/rev-parse", query: ["path": repository])
        case .gitCommitContext(let repository): return .get("api/git/review/commit-context", query: ["path": repository])
        case .gitBranches(let repository): return .get("api/git/branches", query: ["path": repository])
        case .gitSwitchBranch(let repository, let branch):
            return .send("POST", "api/git/branch/switch", body: ["path": .string(repository), "branch": .string(branch)],
                         when: !repository.isEmpty && isBranchName(branch))
        case .gitFetch(let repository): return pluginGit("fetch", repository)
        case .gitPull(let repository): return pluginGit("pull", repository)
        case .gitCreateBranch(let repository, let name):
            return .send("POST", "api/plugins/hermex-push/git/branch", body: ["path": .string(repository), "name": .string(name)],
                         when: !repository.isEmpty && isBranchName(name))
        case .gitShipInfo(let repository): return .get("api/git/review/ship-info", query: ["path": repository])
        case .gitPullRequests(let repository, let branch):
            return .send("POST", "api/git/review/pr-list",
                         body: ["path": .string(repository), "branches": .array([.string(branch)])])
        case .gitCreatePullRequest(let repository):
            return .send("POST", "api/git/review/create-pr", body: ["path": .string(repository)])
        case .filesRead(let path): return .get("api/files/read", query: ["path": path])
        case .filesUpload(let path, let text):
            return .send("POST", "api/files/upload", body: [
                "path": .string(path), "overwrite": .bool(true),
                "data_url": .string("data:text/plain;base64," + Data(text.utf8).base64EncodedString())
            ])
        case .config(let profile, let includeDefaults):
            return .get("api/config", query: ["profile": profile, "include_defaults": includeDefaults ? nil : "false"],
                        when: !profile.isEmpty)
        case .setPlatformNote(let profile):
            let note: BotJSON = .object([HermesCall.source: .object(["append": .string(platformNote)])])
            return .send("PUT", "api/config", query: ["profile": profile], body: ["config": .object(["platform_hints": note])],
                        when: !profile.isEmpty)
        case .setModelRouting(let edit, let profile):
            return .send("PUT", "api/config", query: ["profile": profile], body: ["config": .object(edit.config)],
                         when: !profile.isEmpty)
        case .profileSoul(let name): return .get("api/profiles", name, "soul")
        case .setProfileSoul(let name, let content):
            return .send("PUT", "api/profiles", name, "soul", body: ["content": .string(content)])
        case .analyticsUsage(let days, let profile):
            return .get("api/analytics/usage",
                        query: ["days": String(days), "profile": profile], when: (1...365).contains(days) && !profile.isEmpty)
        case .analyticsModels(let days, let profile):
            return .get("api/analytics/models",
                        query: ["days": String(days), "profile": profile], when: (1...365).contains(days) && !profile.isEmpty)
        case .kanbanConfig: return .get(kanban, "config")
        case .kanbanBoards: return .get(kanban, "boards")
        case .kanbanBoard(let board, let tenant, let includeArchived):
            return .get(kanban, "board",
                        query: ["board": board, "tenant": present(tenant), "include_archived": includeArchived ? "true" : nil])
        case .kanbanStats(let board): return .get(kanban, "stats", query: ["board": board])
        case .kanbanAssignees(let board): return .get(kanban, "assignees", query: ["board": board])
        case .kanbanTask(let id, let board): return .get(kanban, "tasks", id, query: ["board": board])
        case .kanbanTaskLog(let id, let board, let tailBytes):
            return .get(kanban, "tasks", id, "log", query: ["board": board, "tail": String(tailBytes)])
        case .kanbanCreateTask(let board, let body): return .send("POST", kanban, "tasks", query: ["board": board], body: body)
        case .kanbanUpdateTask(let id, let board, let body):
            return .send("PATCH", kanban, "tasks", id, query: ["board": board], body: body)
        case .kanbanComment(let id, let board, let body):
            return .send("POST", kanban, "tasks", id, "comments", query: ["board": board], body: ["body": .string(body)])
        case .kanbanLink(let board, let parent, let child):
            return .send("POST", kanban, "links", query: ["board": board],
                         body: ["parent_id": .string(parent), "child_id": .string(child)])
        case .kanbanUnlink(let board, let parent, let child):
            return .send("DELETE", kanban, "links", query: ["board": board, "parent_id": parent, "child_id": child])
        case .kanbanBulk(let board, let body): return .send("POST", kanban, "tasks", "bulk", query: ["board": board], body: body)
        case .kanbanReclaim(let id, let board, let reason):
            return .send("POST", kanban, "tasks", id, "reclaim", query: ["board": board], body: ["reason": .string(reason)])
        case .kanbanTerminateRun(let runID, let board, let reason):
            return .send("POST", kanban, "runs", String(runID), "terminate", query: ["board": board],
                         body: ["reason": .string(reason)])
        case .kanbanDispatch(let board, let dryRun):
            return .send("POST", kanban, "dispatch",
                         query: ["board": board, "dry_run": dryRun ? "true" : "false",
                                 "max": String(KanbanDispatchRequest.maximum)],
                         body: [:])
        case .kanbanCreateBoard(let body): return .send("POST", kanban, "boards", body: body)
        case .kanbanEditBoard(let slug, let body): return .send("PATCH", kanban, "boards", slug, body: body)
        case .kanbanArchiveBoard(let slug): return .send("DELETE", kanban, "boards", slug, query: ["delete": "false"])
        case .kanbanSwitchBoard(let slug): return .send("POST", kanban, "boards", slug, "switch", body: [:])
        case .kanbanModelOptions: return .get(kanban, "model-options")
        case .updateCheck(let force): return .get("api/hermes/update/check", query: ["force": force ? "true" : nil])
        case .updateApply: return .send("POST", "api/hermes/update")
        case .updateForce(let actionID):
            return .send("POST", "api/hermes/update", body: ["escalate": .bool(true), "action_id": actionID.map(BotJSON.string)])
        case .updateCancel(let actionID):
            return .send("POST", "api/hermes/update/cancel", body: ["action_id": actionID.map(BotJSON.string)])
        case .updateStatus: return .get("api/actions/hermes-update/status", query: ["lines": "40"])
        case .updateReceipt: return .get("api/hermes/update/receipt")
        case .health: return .get("api/health")
        case .migrationPlan: return .get("api/gateway/migrate/plan")
        case .migrateGateway: return .send("POST", "api/gateway/migrate")
        case .downloadArtifact: return .get("", when: false)
        }
    }

    private static let kanban = "api/plugins/kanban"
    private static let customEndpoints = "api/providers/custom-endpoints"
    private static let screenRoute = "api/plugins/\(HermexScreenPlugin.name)/"
    private static let deviceRoute = "api/plugins/\(HermesDeviceAccessPlugin.name)/"

    private static func present(_ value: String?) -> String? { value?.isEmpty == true ? nil : value }

    private static func pluginGit(_ route: String, _ repository: String) -> Wire {
        .send("POST", "api/plugins/hermex-push/git", route, body: ["path": .string(repository)], when: !repository.isEmpty)
    }

    private static func gitWrite(_ route: String, _ repository: String, _ file: String?) -> Wire {
        .send("POST", "api/git/review", route, body: ["path": .string(repository), "file": file.map { .string(":(literal)" + $0) }],
             when: !repository.isEmpty && file.map(isGitFile) != false)
    }

    private static func url(_ url: URL, _ query: [URLQueryItem], scheme: String? = nil) throws -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw BotFailure.invalidAddress }
        if let scheme { parts.scheme = scheme }
        if !query.isEmpty {
            parts.queryItems = query
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw BotFailure.invalidAddress }
        return url
    }

    enum UpgradePass: Equatable, Sendable {
        case ticket(String)
        case pageToken(String)

        var queryItem: URLQueryItem {
            switch self {
            case .ticket(let ticket): URLQueryItem(name: "ticket", value: ticket)
            case .pageToken(let token): URLQueryItem(name: "token", value: token)
            }
        }
    }

    private static func upgrade(_ base: URL, _ path: String, _ query: [URLQueryItem]) throws -> URLRequest {
        URLRequest(url: try url(base.appendingPathComponent(path), query, scheme: base.scheme == "https" ? "wss" : "ws"))
    }

    static func audioStreamUpgrade(base: URL, socket: Socket, profile: String, isPreview: Bool = false, pass: UpgradePass) throws -> URLRequest {
        guard socket != .gateway, !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw BotFailure.invalidAddress }
        let mode = isPreview ? [URLQueryItem(name: "mode", value: "preview")] : []
        return try upgrade(base, "api/audio/\(socket.rawValue)",
                           [URLQueryItem(name: "profile", value: profile)] + mode + [pass.queryItem])
    }

    static func gatewayUpgrade(base: URL, pass: UpgradePass, profile: String? = nil) throws -> URLRequest {
        var query: [URLQueryItem] = []
        if case .pageToken = pass { query.append(pass.queryItem) }
        if let profile { query.append(URLQueryItem(name: "profile", value: profile)) }
        var request = try upgrade(base, "api/ws", query)
        if case .ticket(let ticket) = pass {
            request.setValue("hermes-gateway-v1, hermes-gateway-ticket." + ticket, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }
        return request
    }

    static func kanbanEventsUpgrade(base: URL, board: String, since: Int, pass: UpgradePass) throws -> URLRequest {
        try upgrade(base, "api/plugins/kanban/events", [
            URLQueryItem(name: "board", value: board), URLQueryItem(name: "since", value: String(max(0, since))), pass.queryItem
        ])
    }

    static func screenUpgrade(base: URL, ticket: String) throws -> URLRequest {
        try upgrade(base, "api/display/ws", [URLQueryItem(name: "display_ticket", value: ticket)])
    }

    static func screenPluginUpgrade(base: URL, streamTicket: String, pass: UpgradePass) throws -> URLRequest {
        try upgrade(base, screenRoute + "stream", [pass.queryItem, URLQueryItem(name: "stream_ticket", value: streamTicket)])
    }

    static func pageToken(in page: Data) -> String? {
        guard let html = String(data: page, encoding: .utf8),
              let match = html.firstMatch(of: /__HERMES_SESSION_TOKEN__\s*=\s*"([^"\\]+)"/) else { return nil }
        return String(match.1)
    }

    static func withholdsPageToken(_ page: Data) -> Bool {
        guard pageToken(in: page) == nil, let html = String(data: page, encoding: .utf8) else { return false }
        return html.contains(/__HERMES_AUTH_REQUIRED__\s*=\s*false/)
    }

    static let deviceTokenHeader = "X-Hermes-Mobile-Device-Token"

    static func isGitFile(_ file: String) -> Bool {
        guard !file.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var parts = file.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 1, parts.last == "" { parts.removeLast() }
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func isBranchName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard let first = scalars.first, let last = scalars.last,
              !"-./".unicodeScalars.contains(first), !"-./".unicodeScalars.contains(last) else { return false }
        return scalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
            default: scalar.properties.numericType != nil || "_./-".unicodeScalars.contains(scalar)
            }
        } && !["--", "//", ".."].contains { name.contains($0) }
    }

    static func isSegment(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_-".unicodeScalars.contains($0) }
    }
}

struct HermesSessionWriteIdentity: Equatable, Sendable {
    var requestID = UUID()
    let expectedRevision: Int

    fileprivate var fields: [String: BotJSON] {
        ["request_id": .string(requestID.uuidString), "expected_revision": .number(Double(expectedRevision))]
    }

    var leadingMembers: Data {
        Data(#""request_id":"\#(requestID.uuidString)","expected_revision":\#(expectedRevision),"#.utf8)
    }
}

enum HermesSessionChange: Equatable, Sendable {
    case unread(Bool)
    case pinned(Bool)
    case archived(Bool)
    case title(String)

    fileprivate var field: String {
        switch self {
        case .unread: return "unread"
        case .pinned: return "pinned"
        case .archived: return "archived"
        case .title: return "title"
        }
    }

    fileprivate var value: BotJSON {
        switch self {
        case .unread(let flag), .pinned(let flag), .archived(let flag): return .bool(flag)
        case .title(let title): return .string(title)
        }
    }
}
