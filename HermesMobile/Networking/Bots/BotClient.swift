import Foundation

@MainActor final class BotClient: BotTransport {
    private var gateway: HermesGateway
    private let profile: String?
    private let speechSocketFactory: ((URLRequest) -> any BotSocket)?
    let consumerID: Int
    let http: HermesConnection
    private var attempt = 0
    private var imageUploads: [UUID: Task<BotUploadedImage, Error>] = [:]
    private var artifactTasks: [UUID: Task<Data, Error>] = [:]
    private let mediaFiles = NSHashTable<HermesMediaFile>.weakObjects()
    var replayEpoch: String? { gateway.replayEpoch }
    var speaksCanonicalProtocol: Bool { gateway.speaksCanonicalProtocol }
    var serverVersion: String? { http.serverVersion }
    var serverInstallID: String? { http.serverInstallID }
    var unavailableMethods: Set<String> { http.unavailableMethods }
    var lastAttempt: HermesAttemptRecord? { http.lastAttempt }
    var onEvent: ((BotJSON) -> Void)?
    var onDisconnect: ((Error) -> Void)?
    var onSpeechInvalidated: (() -> Void)?

    convenience init(saved connection: BotConnection, server: URL, profile: String? = nil) {
        self.init(http: HermesConnections.shared.connection(for: connection, server: server), profile: profile)
    }

    convenience init(connection: BotConnection, configuration: URLSessionConfiguration = .ephemeral,
                     rpcDeadline: Duration = .seconds(30), heartbeatInterval: Duration = .seconds(15),
                     socketFactory: ((URLRequest) -> any BotSocket)? = nil) {
        self.init(http: HermesConnection(connection: connection, configuration: configuration, gateway: .init(
            rpcDeadline: rpcDeadline, heartbeatInterval: heartbeatInterval, socketFactory: socketFactory)))
    }

    init(http: HermesConnection, profile: String? = nil, speechSocketFactory: ((URLRequest) -> any BotSocket)? = nil) {
        self.http = http
        self.profile = profile
        self.speechSocketFactory = speechSocketFactory
        gateway = http.gateway
        consumerID = http.makeConsumerID()
    }

    func connect() async throws {
        close()
        let attempt = self.attempt
        do {
            if let profile {
                try await http.signIn()
                guard attempt == self.attempt else { throw BotFailure.stale }
                gateway = http.gateway(profile: profile)
            }
            try await gateway.join(self)
        }
        catch { throw attempt == self.attempt ? error : BotFailure.stale }
        guard attempt == self.attempt else { throw BotFailure.stale }
        guard !Task.isCancelled else { close(); throw BotFailure.stale }
    }

    func call(_ call: HermesCall, validateDispatch: (() throws -> Void)? = nil) async throws -> BotJSON {
        try await gateway.send(call, for: consumerID, validateDispatch: validateDispatch)
    }

    func respond(toRequest id: String, result: BotJSON, validateDispatch: (() throws -> Void)?) async throws {
        try await gateway.respond(toRequest: id, result: result, for: consumerID, validateDispatch: validateDispatch)
    }

    private func artifactRequest(path: String, context: BotArtifactContext) throws -> URLRequest {
        guard context.connectionID == http.connection.id, gateway.isAttached(consumerID) else { throw BotFailure.stale }
        return try HermesREST.downloadArtifact(path: path, profile: context.profile, sessionID: context.sessionID)
            .request(base: http.connection.address)
    }

    func artifactData(path: String, context: BotArtifactContext, limit: Int?) async throws -> Data {
        let request = try artifactRequest(path: path, context: context)
        let attempt = self.attempt
        let id = UUID()
        let http = self.http
        let task = Task {
            try await http.authorized(request, deadline: limit == nil ? .transfer : .standard,
                                      validateDispatch: { try self.checkOwner(attempt) }) { request, session in
                try await BotArtifactDownload.data(session: session, request: request, limit: limit, allowsEmpty: limit == nil)
            }
        }
        artifactTasks[id] = task
        defer { artifactTasks[id] = nil }
        return try await withTaskCancellationHandler {
            let data = try await task.value
            try checkOwner(attempt)
            return data
        } onCancel: { task.cancel() }
    }

    func mediaFile(path: String, context: BotArtifactContext,
                   validate: @escaping @MainActor @Sendable () throws -> Void) throws -> HermesMediaFile {
        let request = try artifactRequest(path: path, context: context)
        let attempt = self.attempt
        let media = HermesMediaFile(request: request, fileExtension: URL(fileURLWithPath: path).pathExtension, http: http) {
            [weak self] in
            guard let self else { throw BotFailure.stale }
            try self.checkOwner(attempt)
            try validate()
        }
        mediaFiles.add(media)
        return media
    }

    func keepPlatformNote(profile: String) async {
        await http.keepPlatformNote(profile: profile)
    }

    func deleteProfile(_ name: String) async throws {
        guard BotProfileName.isValid(name) else { throw BotFailure.stale }
        guard try await read(.deleteProfile(name: name), as: BotJSON.self)["ok"].flag == true else { throw BotFailure.unsupported }
    }

    func currentProfile() async throws -> String {
        guard let profile = try await read(.profilesActive, as: BotJSON.self)["current"].text, !profile.isEmpty
        else { throw BotFailure.unsupported }
        return profile
    }

    func sessionTimeline(_ key: String, profile: String, after: Int) async throws -> HermesPromptTimelinePage {
        let reply = try await promptRead(.sessionTimeline(key: key, profile: profile, after: after), key: key, profile: profile)
        return try HermesPromptTimelinePage(reply)
    }

    func promptWindow(_ key: String, profile: String, start: HermesPromptWindow.Start) async throws -> HermesPromptWindow {
        let request: HermesREST = switch start {
        case .prompt(let id): .sessionMessagesAround(key: key, profile: profile, rowID: id)
        case .after(_, let offset): .sessionMessagesForward(key: key, profile: profile, offset: offset)
        }
        let reply = try await promptRead(request, key: key, profile: profile)
        return try HermesPromptWindow(reply, start: start)
    }

    private func promptRead(_ request: HermesREST, key: String, profile: String) async throws -> BotJSON {
        let (data, status) = try await reply(request)
        let body = try? JSONDecoder().decode(BotJSON.self, from: data)
        if status == 404 {
            throw body?.isMissingRoute == true ? HermesPromptReadError.unavailable : HermesPromptReadError.missing
        }
        guard status == 200 else { throw BotFailure.rejected(status) }
        guard let body else { throw BotFailure.unsupported }
        if let owner = body["profile"].text, owner != profile { throw BotFailure.wrongIdentity }
        if let session = body["session_id"].text, session != key { throw BotFailure.wrongIdentity }
        return body
    }

    func sessionMessages(_ key: String, profile: String, offset: Int?, limit: Int) async throws -> [BotJSON]? {
        guard let page = try await found(.sessionMessages(key: key, profile: profile, offset: offset, limit: limit)) else { return nil }
        guard let messages = page["messages"].list else { throw BotFailure.unsupported }
        return messages
    }

    func speechSocket(profile: String) async throws -> any BotSocket {
        guard !http.isRetired, self.profile == nil || self.profile == profile else {
            onSpeechInvalidated?()
            throw BotFailure.stale
        }
        http.trackSpeech(of: self)
        let upgrade = try await http.audioStreamUpgrade(.speakStream, profile: profile)
        try Task.checkCancellation()
        guard !http.isRetired else { throw BotFailure.stale }
        if let speechSocketFactory { return speechSocketFactory(upgrade) }
        let task = http.socketTask(with: upgrade, deadline: .transfer)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
        return NativeBotSocket(task: task, label: "c\(http.serial) speech")
    }

    func sessionPage(profile: String, offset: Int, limit: Int, archived: Bool, scheduled: Bool) async throws -> HermesSessionPage {
        try await read(.sessionList(profile: profile, offset: offset, archived: archived, scheduled: scheduled, limit: limit))
    }

    func archivedSessionCount(profile: String) async throws -> Int {
        let page = try await sessionPage(profile: profile, offset: 0, limit: 0, archived: true, scheduled: false)
        guard let total = page.total else { throw BotFailure.unsupported }
        return total
    }

    func sessionScanPage(profile: String, offset: Int) async throws -> HermesScanPage {
        try await read(.sessionScan(profile: profile, offset: offset))
    }

    @discardableResult
    func updateSession(_ change: HermesSessionChange, key: String, profile: String) async throws -> String? {
        try await update(change, key: key, profile: profile, validateDispatch: {})
    }

    func updateSession(_ change: HermesSessionChange, key: String, profile: String,
                       validateDispatch: @escaping @MainActor () throws -> Void) async throws {
        _ = try await update(change, key: key, profile: profile, validateDispatch: validateDispatch)
    }

    private func update(_ change: HermesSessionChange, key: String, profile: String,
                        validateDispatch: @escaping @MainActor () throws -> Void) async throws -> String? {
        let attempt = self.attempt
        let identity = try await writeIdentity(key: key, profile: profile, attempt: attempt)
        let (data, status) = try await reply(.updateSession(key: key, profile: profile, change: change, identity: identity),
                                             attempt: attempt, validateDispatch: validateDispatch)
        let body = try? JSONDecoder().decode(BotJSON.self, from: data)
        guard status == 200 else {
            if status == 400, let detail = body?["detail"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                throw HermesSessionRefusal(message: detail)
            }
            if let refusal = HermesSessionFenceRefusal(detail: body?["detail"].text) { throw refusal }
            throw BotFailure.rejected(status)
        }
        return body?["title"].text
    }

    private func writeIdentity(key: String, profile: String, attempt: Int) async throws -> HermesSessionWriteIdentity? {
        let (data, status) = try await reply(.sessionMutationSnapshot(key: key, profile: profile), attempt: attempt)
        let body = try? JSONDecoder().decode(BotJSON.self, from: data)
        if status == 404, body?.isMissingRoute == true { return nil }
        guard status == 200 else { throw BotFailure.rejected(status) }
        guard body?["exists"] != .bool(false) else { throw BotFailure.rejected(404) }
        guard let revision = body?["runtime_revision"].integer, revision >= 0 else { throw BotFailure.unsupported }
        return HermesSessionWriteIdentity(expectedRevision: revision)
    }

    func exportSession(key: String, profile: String) async throws -> Data {
        try await body(.sessionExport(key: key, profile: profile), deadline: .provisioning)
    }

    func sessionRow(key: String, profile: String) async throws -> BotJSON? {
        guard let row = try await found(.sessionRow(key: key, profile: profile)) else { return nil }
        guard row.fields != nil else { throw BotFailure.unsupported }
        return row
    }

    func sessionRowProvingAbsence(key: String, profile: String) async throws -> BotJSON? {
        let (data, status) = try await reply(.sessionRow(key: key, profile: profile))
        let body = try? JSONDecoder().decode(BotJSON.self, from: data)
        if status == 404 && body?.isMissingSession(in: profile) == true || status == 503 && body?.isUninitializedSessionStore == true { return nil }
        guard status == 200 else { throw BotFailure.rejected(status) }
        guard let body, body.fields != nil else { throw BotFailure.unsupported }
        return body
    }

    func importSessions(body: Data) async throws -> BotJSON {
        let request = HermesREST.importSessions(body: body, identity: HermesSessionWriteIdentity(expectedRevision: 0))
        let (data, status) = try await reply(request, deadline: .provisioning)
        let body = try? JSONDecoder().decode(BotJSON.self, from: data)
        guard status == 200 else {
            let entries = (body?["detail"]["errors"].list ?? []).compactMap { error -> HermesSessionRefusal.Entry? in
                guard let index = error["index"].integer, let reason = error["error"].text else { return nil }
                return HermesSessionRefusal.Entry(index: index, sessionID: error["session_id"].text, reason: reason)
            }
            let detail = body?["detail"].text ?? entries.first?.reason
            if status == 400, let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                throw HermesSessionRefusal(message: detail, entries: entries)
            }
            if status == 409, let refusal = HermesSessionFenceRefusal(detail: body?["detail"].text) { throw refusal }
            throw BotFailure.rejected(status)
        }
        guard let body, body.fields != nil else { throw BotFailure.unsupported }
        return body
    }

    func searchSessions(query: String, profile: String, limit: Int, scheduled: Bool) async throws -> [HermesSessionSearchResult] {
        try await read(.sessionSearch(query: query, profile: profile, limit: limit, scheduled: scheduled), as: HermesSessionSearch.self).results
    }

    private func reply(_ request: HermesREST, attempt: Int? = nil,
                       deadline: HermesConnection.Deadline = .standard,
                       validateDispatch: (@MainActor () throws -> Void)? = nil) async throws -> (body: Data, status: Int) {
        guard gateway.isAttached(consumerID) else { throw BotFailure.stale }
        let attempt = attempt ?? self.attempt
        let reply = try await http.reply(request, deadline: deadline, validateDispatch: {
            try self.checkOwner(attempt)
            try validateDispatch?()
        })
        try checkOwner(attempt)
        return reply
    }

    private func body(_ request: HermesREST, deadline: HermesConnection.Deadline = .standard) async throws -> Data {
        let (data, status) = try await reply(request, deadline: deadline)
        guard status == 200 else { throw BotFailure.rejected(status) }
        return data
    }

    private func read<T: Decodable>(_ request: HermesREST, as type: T.Type = T.self) async throws -> T {
        let data = try await body(request)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw BotFailure.unsupported }
        return value
    }

    private func found(_ request: HermesREST) async throws -> BotJSON? {
        do { return try await read(request) } catch BotFailure.rejected(404) { return nil }
    }

    var attachedRuntimes: Set<String> { http.attachedRuntimes }
    func release(profile: String, sessionID: String) { gateway.release(consumerID, from: .init(profile: profile, id: sessionID)) }

    func uploadImage(data: Data, filename: String, context: BotArtifactContext) async throws -> BotUploadedImage {
        guard context.connectionID == http.connection.id, gateway.isAttached(consumerID) else { throw BotFailure.stale }
        let attempt = self.attempt
        let id = UUID()
        let http = self.http
        let task = Task {
            try await BotAttachmentUpload.image(data: data, filename: filename, profile: context.profile, via: http,
                                                validateDispatch: { try self.checkOwner(attempt) })
        }
        imageUploads[id] = task
        defer { imageUploads[id] = nil }
        return try await withTaskCancellationHandler {
            let image = try await task.value
            try checkOwner(attempt)
            return image
        } onCancel: { task.cancel() }
    }

    private func checkOwner(_ attempt: Int) throws {
        guard attempt == self.attempt, !Task.isCancelled else { throw BotFailure.stale }
    }

    func close() {
        endLocalWork()
        gateway.leave(self)
    }

    func socketEnded(_ error: Error) {
        endLocalWork()
        onDisconnect?(error)
    }

    private func endLocalWork() {
        attempt += 1
        for task in imageUploads.values { task.cancel() }
        imageUploads.removeAll()
        for task in artifactTasks.values { task.cancel() }
        artifactTasks.removeAll()
        for media in mediaFiles.allObjects { media.end() }
        mediaFiles.removeAllObjects()
    }
}
