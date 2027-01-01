import Foundation
import Observation
import os

struct ChatDraftAttachment: Equatable, Sendable {
    let id: UUID
    let name: String
    let mime: String
    let size: Int?
    let isImage: Bool
    let file: String?
    var isClipboardPaste = false
}

struct ChatDraftSettings: Codable, Equatable, Sendable {
    var modelID: String?
    var modelProviderID: String?
    var reasoningEffort: String?
    var profileName: String?
    var workspacePath: String?

    var isEmpty: Bool {
        normalized() == ChatDraftSettings()
    }

    func normalized() -> ChatDraftSettings {
        return ChatDraftSettings(
            modelID: modelID?.nonEmpty,
            modelProviderID: modelProviderID?.nonEmpty,
            reasoningEffort: reasoningEffort?.nonEmpty,
            profileName: profileName?.nonEmpty,
            workspacePath: workspacePath?.nonEmpty
        )
    }
}

struct ChatDraft: Equatable, Sendable {
    var text = ""
    var quotes: [ComposerQuote] = []
    var attachments: [ChatDraftAttachment] = []
    var settings: ChatDraftSettings?
    var botSubmissionUncertain = false
    var lastUsedAt: Date?
    var sharedImportIDs: Set<String> = []
    var textOrigin: ImportedTextOrigin?
    var waitingSend: WaitingSend?
    var replyFolder: String?

    struct WaitingSend: Equatable, Sendable {
        var text: String
        var createdAt: Date
    }

    var isEmpty: Bool {
        text.isEmpty && quotes.isEmpty && attachments.isEmpty && (settings?.isEmpty ?? true) && !botSubmissionUncertain
            && waitingSend == nil
    }
}

extension ChatDraftAttachment: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        mime = try container.decode(String.self, forKey: .mime)
        size = try container.decodeIfPresent(Int.self, forKey: .size)
        isImage = try container.decodeIfPresent(Bool.self, forKey: .isImage) ?? false
        file = try container.decodeIfPresent(String.self, forKey: .file)
        isClipboardPaste = try container.decodeIfPresent(Bool.self, forKey: .isClipboardPaste) ?? false
    }

    init(pending: PendingAttachment) {
        self.init(
            id: pending.id,
            name: pending.name,
            mime: pending.mime,
            size: pending.size,
            isImage: pending.isImage,
            file: pending.draftFileName,
            isClipboardPaste: pending.isClipboardPaste
        )
    }
}

struct HermesReplySource: Hashable, Sendable {
    let sessionKey: String
    let messageID: String
}

struct HermesTaskRunSource: Hashable, Sendable {
    let taskID: String
    let evidence: Set<String>

    func isProvenSameRun(as other: HermesTaskRunSource) -> Bool {
        guard taskID == other.taskID, !evidence.isDisjoint(with: other.evidence) else { return false }
        let known = evidence.union(other.evidence)
        return Set(known.map { $0.prefix { $0 != ":" } }).count == known.count
    }
}

enum HermesNewChatSource: Hashable, Sendable {
    case reply(HermesReplySource)
    case taskRun(HermesTaskRunSource)
}

struct ChatDraftKey: Hashable, Sendable {
    enum Context: Hashable, Sendable {
        case session(String)
        case bot(connectionID: UUID, profile: String)
        case hermesSession(connectionID: UUID, profile: String, key: String?, cwd: String?)
        case hermesReply(connectionID: UUID, profile: String, reply: HermesReplySource)
        case hermesTaskRun(connectionID: UUID, profile: String, run: HermesTaskRunSource)
        case newChat
    }

    let serverID: String
    let context: Context

    static func session(server: URL, sessionID: String) -> Self {
        Self(serverID: server.absoluteString, context: .session(sessionID))
    }

    static func session(server: URL, session: SessionSummary) -> Self {
        let sessionID = session.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .session(server: server, sessionID: sessionID.isEmpty ? session.id : sessionID)
    }

    static func bot(server: URL, connectionID: UUID, profile: String) -> Self {
        Self(serverID: server.absoluteString, context: .bot(connectionID: connectionID, profile: profile))
    }

    static func hermesSession(server: URL, connectionID: UUID, profile: String, key: String?, cwd: String? = nil) -> Self {
        hermesSession(serverID: server.absoluteString, connectionID: connectionID, profile: profile, key: key, cwd: cwd)
    }

    fileprivate static func hermesSession(serverID: String, connectionID: UUID, profile: String, key: String?,
                                          cwd: String?) -> Self {
        Self(serverID: serverID, context: .hermesSession(
            connectionID: connectionID, profile: profile, key: key, cwd: key == nil && cwd?.isEmpty == false ? cwd : nil))
    }

    static func hermesReply(server: URL, connectionID: UUID, profile: String, reply: HermesReplySource) -> Self {
        Self(serverID: server.absoluteString,
             context: .hermesReply(connectionID: connectionID, profile: profile, reply: reply))
    }

    var isSourcedNewChat: Bool {
        switch context {
        case .hermesReply, .hermesTaskRun: true
        case .session, .bot, .hermesSession, .newChat: false
        }
    }

    fileprivate var replySourceKey: Self? {
        guard case .hermesReply(let connectionID, let profile, let reply) = context else { return nil }
        return .hermesSession(serverID: serverID, connectionID: connectionID, profile: profile, key: reply.sessionKey, cwd: nil)
    }

    static func hermesTaskRun(server: URL, connectionID: UUID, profile: String, run: HermesTaskRunSource) -> Self {
        Self(serverID: server.absoluteString,
             context: .hermesTaskRun(connectionID: connectionID, profile: profile, run: run))
    }

    static func newChat(server: URL) -> Self {
        Self(serverID: server.absoluteString, context: .newChat)
    }
}

protocol ChatDraftPersisting: Sendable {
    func load() async throws -> [ChatDraftKey: ChatDraft]
    func write(_ drafts: [ChatDraftKey: ChatDraft]) async throws
}

actor ChatDraftFilePersistence: ChatDraftPersisting {
    private struct Document: Codable {
        let version: Int?
        let drafts: [Lossy<Record>]?
    }

    private struct Lossy<Value: Codable>: Codable {
        let value: Value?

        init(_ value: Value) {
            self.value = value
        }

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }

        func encode(to encoder: Encoder) throws {
            try value?.encode(to: encoder)
        }
    }

    private struct QuoteRecord: Codable {
        let id: UUID
        let text: String
    }

    private struct Record: Codable {
        let serverID: String?
        let context: String?
        let sessionID: String?
        let text: String?
        let quotes: [Lossy<QuoteRecord>]?
        let attachments: [Lossy<ChatDraftAttachment>]?
        let settings: ChatDraftSettings?
        var connectionID: UUID?
        var profile: String?
        var cwd: String?
        var replyID: String?
        var taskID: String?
        var runEvidence: [String]?
        var botSubmissionUncertain: Bool?
        var sharedImportIDs: [String]?
        var textOrigin: String?
        var waitingSendText: String?
        var waitingSendCreatedAt: Date?

        let lastUsedAt: Date?

        private static let uncertainContexts: Set = ["bot", "hermesSession", "hermesReply", "hermesTaskRun"]

        private enum CodingKeys: String, CodingKey {
            case serverID
            case context
            case sessionID
            case text
            case quotes
            case attachments
            case settings, connectionID, profile, cwd, replyID, taskID, runEvidence, botSubmissionUncertain, lastUsedAt, sharedImportIDs, textOrigin
            case waitingSendText, waitingSendCreatedAt
        }

        init(key: ChatDraftKey, draft: ChatDraft) {
            serverID = key.serverID
            switch key.context {
            case .session(let sessionID):
                context = "session"
                self.sessionID = sessionID
            case .bot(let connectionID, let profile):
                context = "bot"
                sessionID = nil
                self.connectionID = connectionID
                self.profile = profile
            case .hermesSession(let connectionID, let profile, let key, let cwd):
                context = "hermesSession"
                sessionID = key
                self.connectionID = connectionID
                self.profile = profile
                self.cwd = cwd
            case .hermesReply(let connectionID, let profile, let reply):
                context = "hermesReply"
                sessionID = reply.sessionKey
                replyID = reply.messageID
                cwd = draft.replyFolder
                self.connectionID = connectionID
                self.profile = profile
            case .hermesTaskRun(let connectionID, let profile, let run):
                context = "hermesTaskRun"
                sessionID = nil
                taskID = run.taskID
                runEvidence = run.evidence.sorted()
                cwd = draft.replyFolder
                self.connectionID = connectionID
                self.profile = profile
            case .newChat:
                context = "newChat"
                sessionID = nil
            }
            lastUsedAt = draft.lastUsedAt
            botSubmissionUncertain = draft.botSubmissionUncertain
            text = draft.text
            quotes = draft.quotes.map { Lossy(QuoteRecord(id: $0.id, text: $0.text)) }
            attachments = draft.attachments.map { Lossy($0) }
            settings = draft.settings
            sharedImportIDs = draft.sharedImportIDs.isEmpty ? nil : draft.sharedImportIDs.sorted()
            textOrigin = draft.textOrigin?.rawValue
            waitingSendText = draft.waitingSend?.text
            waitingSendCreatedAt = draft.waitingSend?.createdAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            lastUsedAt = try? container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
            serverID = (try? container.decodeIfPresent(String.self, forKey: .serverID)) ?? nil
            context = (try? container.decodeIfPresent(String.self, forKey: .context)) ?? nil
            sessionID = (try? container.decodeIfPresent(String.self, forKey: .sessionID)) ?? nil
            connectionID = try? container.decodeIfPresent(UUID.self, forKey: .connectionID)
            profile = try? container.decodeIfPresent(String.self, forKey: .profile)
            cwd = (try? container.decodeIfPresent(String.self, forKey: .cwd)) ?? nil
            replyID = (try? container.decodeIfPresent(String.self, forKey: .replyID)) ?? nil
            taskID = (try? container.decodeIfPresent(String.self, forKey: .taskID)) ?? nil
            runEvidence = (try? container.decodeIfPresent([String].self, forKey: .runEvidence)) ?? nil
            botSubmissionUncertain = (try? container.decodeIfPresent(Bool.self, forKey: .botSubmissionUncertain))
                ?? (context.map(Self.uncertainContexts.contains) == true && container.contains(.botSubmissionUncertain))
            text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? nil
            quotes = (try? container.decodeIfPresent([Lossy<QuoteRecord>].self, forKey: .quotes)) ?? nil
            attachments = (try? container.decodeIfPresent([Lossy<ChatDraftAttachment>].self, forKey: .attachments)) ?? nil
            settings = (try? container.decodeIfPresent(ChatDraftSettings.self, forKey: .settings)) ?? nil
            sharedImportIDs = (try? container.decodeIfPresent([String].self, forKey: .sharedImportIDs)) ?? nil
            textOrigin = (try? container.decodeIfPresent(String.self, forKey: .textOrigin)) ?? nil
            waitingSendText = (try? container.decodeIfPresent(String.self, forKey: .waitingSendText)) ?? nil
            waitingSendCreatedAt = (try? container.decodeIfPresent(Date.self, forKey: .waitingSendCreatedAt)) ?? nil
        }

        var draft: (key: ChatDraftKey, draft: ChatDraft)? {
            guard
                let serverID = serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
                !serverID.isEmpty,
                let context
            else {
                return nil
            }

            let key: ChatDraftKey
            switch context {
            case "session":
                guard
                    let sessionID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !sessionID.isEmpty
                else {
                    return nil
                }
                key = ChatDraftKey(serverID: serverID, context: .session(sessionID))
            case "bot":
                guard let connectionID, let profile, !profile.isEmpty else { return nil }
                key = ChatDraftKey(serverID: serverID, context: .bot(connectionID: connectionID, profile: profile))
            case "hermesSession":
                guard let connectionID, let profile, !profile.isEmpty else { return nil }
                let session = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
                key = .hermesSession(serverID: serverID, connectionID: connectionID, profile: profile,
                                     key: session?.isEmpty == false ? session : nil, cwd: cwd)
            case "hermesReply":
                guard let connectionID, let profile, !profile.isEmpty, let sessionID, !sessionID.isEmpty,
                      let replyID, !replyID.isEmpty else { return nil }
                key = ChatDraftKey(serverID: serverID, context: .hermesReply(
                    connectionID: connectionID, profile: profile,
                    reply: HermesReplySource(sessionKey: sessionID, messageID: replyID)))
            case "hermesTaskRun":
                guard let connectionID, let profile, !profile.isEmpty, let taskID, !taskID.isEmpty, let runEvidence, !runEvidence.isEmpty
                else { return nil }
                key = ChatDraftKey(serverID: serverID, context: .hermesTaskRun(
                    connectionID: connectionID, profile: profile,
                    run: HermesTaskRunSource(taskID: taskID, evidence: Set(runEvidence))))
            case "newChat":
                key = ChatDraftKey(serverID: serverID, context: .newChat)
            default:
                return nil
            }

            let draft = ChatDraft(
                text: text ?? "",
                quotes: (quotes ?? []).compactMap(\.value).map { ComposerQuote(id: $0.id, text: $0.text) },
                attachments: (attachments ?? []).compactMap(\.value),
                settings: settings,
                botSubmissionUncertain: Self.uncertainContexts.contains(context) && (botSubmissionUncertain ?? false),
                lastUsedAt: lastUsedAt,
                sharedImportIDs: Set(sharedImportIDs ?? []),
                textOrigin: textOrigin.flatMap(ImportedTextOrigin.init(rawValue:)),
                waitingSend: waitingSendText.flatMap { $0.isEmpty ? nil : .init(text: $0, createdAt: waitingSendCreatedAt ?? .distantPast) },
                replyFolder: context == "hermesReply" || context == "hermesTaskRun" ? cwd : nil
            )
            guard !draft.isEmpty else { return nil }
            return (key, draft)
        }
    }

    private static let currentVersion = 4
    private static let readableVersions: Set<Int> = [1, 2, 3, currentVersion]
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HermesMobile",
        category: "ChatDraftStore"
    )

    private let fileManager = FileManager.default
    private let fileURL: URL

    init(directoryURL: URL? = nil) {
        fileURL = (directoryURL ?? .applicationSupportDirectory)
            .appendingPathComponent("ChatDrafts", isDirectory: true)
            .appendingPathComponent("drafts.json", isDirectory: false)
    }

    func load() async throws -> [ChatDraftKey: ChatDraft] {
        guard fileManager.fileExists(atPath: fileURL.path) else { return [:] }

        do {
            let data = try Data(contentsOf: fileURL)
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.version.map(Self.readableVersions.contains) == true else { return [:] }

            return (document.drafts ?? []).reduce(into: [:]) { result, record in
                guard let draft = record.value?.draft else { return }
                result[draft.key] = draft.draft
            }
        } catch {
            Self.logger.warning("Could not read persisted chat drafts: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func write(_ drafts: [ChatDraftKey: ChatDraft]) async throws {
        let nonEmptyDrafts = drafts.filter { !$0.value.isEmpty }
        let records = nonEmptyDrafts
            .map { Record(key: $0.key, draft: $0.value) }
            .sorted {
                let lhs = ($0.serverID ?? "", $0.context ?? "", $0.sessionID ?? "")
                let rhs = ($1.serverID ?? "", $1.context ?? "", $1.sessionID ?? "")
                return lhs < rhs
            }
        let data = try JSONEncoder().encode(
            Document(version: Self.currentVersion, drafts: records.map { Lossy($0) })
        )
        let directoryURL = fileURL.deletingLastPathComponent()

        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

@MainActor
final class ChatDraftStore {
    static let shared = ChatDraftStore(attachmentStore: ChatDraftAttachmentStore.shared)
    static let maximumAttachmentCount = 10

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HermesMobile",
        category: "ChatDraftStore"
    )

    private let persistence: any ChatDraftPersisting
    private let attachmentStore: (any ChatDraftAttachmentStoring)?
    private let debounceDuration: Duration
    private let attachmentSweepMaxAge: TimeInterval
    private var drafts: [ChatDraftKey: ChatDraft] = [:]
    private var changesBeforeLoad: [(inout [ChatDraftKey: ChatDraft]) -> Void] = []
    private var deletedSessionKeys: Set<ChatDraftKey> = []
    private var sendingSourcedDrafts: [ChatDraftKey] = []
    private var loadTask: Task<[ChatDraftKey: ChatDraft], any Error>?
    private var persistTask: Task<Void, Never>?
    private var isLoaded = false
    private let retainedByteLimit: Int
    private var retentionLeases: [WeakDraftAttachmentLease] = []
    private var retiringAttachmentFiles: Set<String> = []
    private var uncommittedStagedFiles: Set<String> = []
    private var storageBusy = false
    private var storageWaiters: [CheckedContinuation<Void, Never>] = []


    init(
        persistence: any ChatDraftPersisting = ChatDraftFilePersistence(),
        attachmentStore: (any ChatDraftAttachmentStoring)? = nil,
        debounceDuration: Duration = .milliseconds(200),
        attachmentSweepMaxAge: TimeInterval = 24 * 60 * 60,
        retainedByteLimit: Int = 200 * 1024 * 1024
    ) {
        self.retainedByteLimit = retainedByteLimit
        self.persistence = persistence
        self.attachmentStore = attachmentStore
        self.debounceDuration = debounceDuration
        self.attachmentSweepMaxAge = attachmentSweepMaxAge
    }

    func draft(for key: ChatDraftKey) async -> ChatDraft? {
        await loadIfNeeded()
        await lockStorage()
        defer { unlockStorage() }
        return drafts[key]
    }

    func load() async throws {
        await loadIfNeeded()
        guard isLoaded else { throw ChatDraftStorageError.unavailable }
    }

    func savedTaskRun(matching source: HermesTaskRunSource, server: URL, connectionID: UUID,
                      profile: String) -> HermesTaskRunSource? {
        let matches = drafts.compactMap { key, draft -> HermesTaskRunSource? in
            guard key.serverID == server.absoluteString, !draft.isEmpty,
                  case .hermesTaskRun(connectionID, profile, let run) = key.context,
                  run.isProvenSameRun(as: source) else { return nil }
            return run
        }
        if matches.contains(source) { return source }
        guard matches.count == 1, let saved = matches.first else { return nil }
        guard !source.evidence.isSubset(of: saved.evidence) else { return saved }
        let proven = HermesTaskRunSource(taskID: source.taskID, evidence: saved.evidence.union(source.evidence))
        let key = { ChatDraftKey.hermesTaskRun(server: server, connectionID: connectionID, profile: profile, run: $0) }
        moveDraft(from: key(saved), to: key(proven))
        return proven
    }

    @Observable fileprivate final class SessionDraftChanges {
        var revision = 0
    }

    private let sessionDraftChanges = SessionDraftChanges()

    var sessionDraftRevision: Int { sessionDraftChanges.revision }

    struct DraftRow: Hashable, Sendable {
        let profile: String
        let key: String
    }

    func hermesSessionDraftKeys(server: URL, connectionID: UUID) async -> Set<DraftRow> {
        await loadIfNeeded()
        let serverID = server.absoluteString
        var rows: Set<DraftRow> = []
        for (key, draft) in drafts where key.serverID == serverID && !draft.isEmpty {
            guard case .hermesSession(connectionID, let profile, let stored?, _) = key.context else { continue }
            rows.insert(DraftRow(profile: profile, key: stored))
        }
        return rows
    }

    func hasReplyDraft(for key: ChatDraftKey) -> Bool {
        _ = sessionDraftChanges.revision
        return drafts[key]?.isEmpty == false
    }

    func isSendingReplyDraft(for key: ChatDraftKey) -> Bool {
        _ = sessionDraftChanges.revision
        return sendingSourcedDrafts.contains(key)
    }

    func isSendingTaskRun(matching source: HermesTaskRunSource, server: URL, connectionID: UUID, profile: String) -> Bool {
        _ = sessionDraftChanges.revision
        return sendingSourcedDrafts.contains { key in
            guard key.serverID == server.absoluteString,
                  case .hermesTaskRun(connectionID, profile, let run) = key.context else { return false }
            return run.isProvenSameRun(as: source)
        }
    }

    func beginSourcedSend(for key: ChatDraftKey) {
        guard key.isSourcedNewChat else { return }
        sendingSourcedDrafts.append(key)
        sessionDraftChanges.revision &+= 1
    }

    func endSourcedSend(for key: ChatDraftKey) {
        guard let index = sendingSourcedDrafts.firstIndex(of: key) else { return }
        sendingSourcedDrafts.remove(at: index)
        sessionDraftChanges.revision &+= 1
    }

    func replyFolder(for key: ChatDraftKey) -> String? { drafts[key]?.replyFolder }

    func setReplyFolder(_ folder: String, for key: ChatDraftKey) {
        guard key.isSourcedNewChat, drafts[key] != nil else { return }
        updateDraft(for: key) { $0.replyFolder = folder }
    }

    func setDraft(_ text: String, for key: ChatDraftKey) {
        updateDraft(for: key) { $0.text = text }
    }

    func setBotSubmissionUncertain(_ uncertain: Bool, for key: ChatDraftKey) {
        switch key.context {
        case .bot, .hermesSession, .hermesReply, .hermesTaskRun: break
        case .session, .newChat: return
        }
        updateDraft(for: key) { $0.botSubmissionUncertain = uncertain }
    }

    func holdWaitingSend(_ send: ChatDraft.WaitingSend, replacing submitted: String, for key: ChatDraftKey) {
        updateDraft(for: key) { draft in
            draft.waitingSend = send
            if draft.text == submitted { draft.text = "" }
        }
    }

    func removeWaitingSend(for key: ChatDraftKey) {
        updateDraft(for: key) { $0.waitingSend = nil }
    }

    @discardableResult
    func returnWaitingSend(for key: ChatDraftKey) -> ChatDraft? {
        guard let waiting = drafts[key]?.waitingSend else { return drafts[key] }
        updateDraft(for: key) { draft in
            draft.text = [waiting.text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            draft.waitingSend = nil
        }
        return drafts[key]
    }

    func discardBotDrafts(server: URL, connectionID: UUID? = nil, profile: String? = nil) async {
        await loadIfNeeded()
        await discardDrafts { key in
            guard key.serverID == server.absoluteString else { return false }
            let id: UUID, name: String
            switch key.context {
            case .bot(let keyConnection, let keyProfile), .hermesSession(let keyConnection, let keyProfile, _, _),
                 .hermesReply(let keyConnection, let keyProfile, _),
                 .hermesTaskRun(let keyConnection, let keyProfile, _):
                (id, name) = (keyConnection, keyProfile)
            case .session, .newChat: return false
            }
            return (connectionID == nil || id == connectionID) && (profile == nil || name == profile)
        }
    }

    func setQuotes(_ quotes: [ComposerQuote], for key: ChatDraftKey) {
        updateDraft(for: key) { $0.quotes = quotes }
    }

    func setContent(_ content: ComposerDraftContent, for key: ChatDraftKey) {
        updateDraft(for: key) { draft in
            draft.text = content.text
            draft.quotes = content.quotes
        }
    }

    func setAttachments(
        _ attachments: [ChatDraftAttachment], replacing previous: [ChatDraftAttachment]? = nil, for key: ChatDraftKey
    ) {
        updateDraft(for: key) { draft in
            var unseen: [ChatDraftAttachment] = []
            if let previous {
                let seen = Set((previous + attachments).map(\.id))
                unseen = draft.attachments.filter { !seen.contains($0.id) }
            }
            draft.attachments = attachments + unseen
        }
    }

    func parkQueuedMessages(_ queued: [QueuedSlashMessage], for key: ChatDraftKey) -> ChatDraft? {
        guard !deletedSessionKeys.contains(key) else { return nil }
        let queuedTexts = queued.map(\.text)
        let queuedAttachments = queued.flatMap(\.attachments)
            .map(ChatDraftAttachment.init(pending:))
            .filter { $0.file != nil }
        updateDraft(for: key) { draft in
            draft.text = (queuedTexts + [draft.text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            var attachmentIDs = Set(draft.attachments.map(\.id))
            draft.attachments += queuedAttachments.filter { attachmentIDs.insert($0.id).inserted }
        }
        return drafts[key]
    }

    func appendShare(
        _ shareID: String, text: String, files: [(data: Data, name: String, mime: String, image: Bool)],
        to key: ChatDraftKey, maximumFileBytes: Int, origin: ImportedTextOrigin? = nil,
        admitting fits: ([ChatDraftAttachment]) throws -> Void = { _ in }
    ) async throws {
        await loadIfNeeded()
        guard isLoaded else { throw ChatDraftStorageError.unavailable }
        func isHere() -> Bool { drafts[key]?.sharedImportIDs.contains(shareID) == true }
        let lease = makeAttachmentLease(key: key)
        var records: [ChatDraftAttachment] = []
        func deleteCopies() async {
            for file in records.compactMap(\.file) {
                lease.files.remove(file)
                await deleteAttachmentIfUnreferenced(file)
            }
        }
        do {
            for file in files where !isHere() {
                let id = UUID()
                let copy = try await stageAttachment(
                    data: file.data, filename: file.name, lease: lease, attachmentID: id, maximumFileBytes: maximumFileBytes
                )
                records.append(ChatDraftAttachment(id: id, name: file.name, mime: file.mime, size: file.data.count,
                                                   isImage: file.image, file: copy))
            }
            if !isHere() { try Task.checkCancellation() }
        } catch {
            await deleteCopies()
            throw error
        }
        guard !isHere() else {
            await deleteCopies()
            try await flush()
            guard isHere() else { throw ChatDraftStorageError.unavailable }
            return
        }
        if !records.isEmpty {
            do { try fits((drafts[key]?.attachments ?? []) + records) } catch {
                await deleteCopies()
                throw error
            }
        }
        let unsent = drafts[key]?.text ?? ""
        let earlierOrigin = drafts[key]?.textOrigin
        updateDraft(for: key) { draft in
            let earlier = origin != nil ? draft.text : draft.text.trimmingCharacters(in: .newlines)
            if !text.isEmpty { draft.text = earlier.isEmpty ? text : earlier + "\n\n" + text }
            draft.attachments += records
            draft.sharedImportIDs.insert(shareID)
            if let origin { draft.textOrigin = origin }
        }
        let merged = drafts[key]?.text
        let ids = Set(records.map(\.id))
        do {
            try await flush()
            guard isHere(), ids.isSubset(of: Set(drafts[key]?.attachments.map(\.id) ?? [])),
                  text.isEmpty || drafts[key]?.text.contains(text) == true else {
                throw ChatDraftStorageError.unavailable
            }
        } catch {
            updateDraft(for: key) { draft in
                draft.sharedImportIDs.remove(shareID)
                draft.attachments.removeAll { ids.contains($0.id) }
                if draft.text == merged { draft.text = unsent }
                if origin != nil { draft.textOrigin = earlierOrigin }
            }
            if (try? await flush()) != nil {
                await deleteCopies()
            } else {
                uncommittedStagedFiles.subtract(records.compactMap(\.file))
            }
            throw error
        }
        if !records.isEmpty {
            await commitStagedAttachments(records.compactMap(\.file))
            withExtendedLifetime(lease) {}
        }
    }

    func setTextOrigin(_ origin: ImportedTextOrigin?, for key: ChatDraftKey) {
        guard drafts[key]?.textOrigin != origin else { return }
        updateDraft(for: key) { $0.textOrigin = origin }
    }

    func setSettings(_ settings: ChatDraftSettings, for key: ChatDraftKey) {
        let normalized = settings.normalized()
        updateDraft(for: key) { draft in
            draft.settings = normalized.isEmpty ? nil : normalized
        }
    }

    func discardDraft(for key: ChatDraftKey) async {
        deletedSessionKeys.insert(key)
        await loadIfNeeded()
        await discardDrafts(matching: { $0 == key })
    }

    func discardReplyDrafts(quoting session: SessionSummary, server: URL, connectionID: UUID, profile: String) async {
        let keys = [session.sessionId, session.hermes?.lineageRoot, session.hermes?.botChatRoot].compactMap { $0 }
        let sources = Set(keys.map {
            ChatDraftKey.hermesSession(server: server, connectionID: connectionID, profile: profile, key: $0)
        })
        deletedSessionKeys.formUnion(sources)
        await loadIfNeeded()
        var leasedFiles: Set<String> = []
        for lease in retentionLeases.compactMap(\.value) where lease.key?.replySourceKey.map(sources.contains) == true {
            leasedFiles.formUnion(lease.files.union(lease.filesByAttachmentID.values))
            lease.files = []
            lease.filesByAttachmentID = [:]
        }
        await discardDrafts { $0.replySourceKey.map(sources.contains) == true }
        for file in leasedFiles { await deleteAttachmentIfUnreferenced(file) }
    }

    func discardDrafts(for server: URL) async {
        await loadIfNeeded()
        let serverID = server.absoluteString
        await discardDrafts(matching: { $0.serverID == serverID })
    }

    func clearDraft(for key: ChatDraftKey) {
        setContent(.empty, for: key)
    }

    func retainRejectedAttachments(_ attachments: [ChatDraftAttachment], for key: ChatDraftKey) {
        guard !attachments.isEmpty, !deletedSessionKeys.contains(key) else { return }
        updateDraft(for: key) { draft in
            let existingIDs = Set(draft.attachments.map(\.id))
            draft.attachments += attachments.filter { !existingIDs.contains($0.id) }
        }
    }

    func resolveSubmission(
        submitted: ComposerDraftContent,
        current: ComposerDraftContent,
        didStart: Bool,
        draftWasEdited: Bool,
        preserveRejectedSubmission: Bool = false,
        for key: ChatDraftKey
    ) -> ComposerDraftContent {
        if !didStart, preserveRejectedSubmission {
            let text = current.text.isEmpty || (!draftWasEdited && current.text == submitted.text)
                ? submitted.text
                : [submitted.text, current.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let quotes = submitted.quotes + current.quotes.filter { !submitted.quotes.contains($0) }
            let recovered = ComposerDraftContent(text: text, quotes: quotes)
            setContent(recovered, for: key)
            return recovered
        }
        if didStart {
            updateDraft(for: key) { $0.attachments = [] }
        }

        guard !draftWasEdited else { return current }

        if didStart {
            if current.isEmpty { setContent(.empty, for: key) }
            return current
        }

        if current.isEmpty {
            setContent(submitted, for: key)
            return submitted
        }
        return current
    }

    func resolveConsumedInput(
        submitted: ComposerDraftContent,
        current: ComposerDraftContent,
        draftWasEdited: Bool,
        preserveRejectedSubmission: Bool = false,
        for key: ChatDraftKey
    ) -> ComposerDraftContent {
        if preserveRejectedSubmission {
            return resolveSubmission(
                submitted: submitted, current: current, didStart: false,
                draftWasEdited: draftWasEdited && current.text != submitted.text,
                preserveRejectedSubmission: true, for: key
            )
        }
        guard !draftWasEdited, current == submitted else { return current }
        clearDraft(for: key)
        return .empty
    }

    @discardableResult
    func moveDraft(from sourceKey: ChatDraftKey, to targetKey: ChatDraftKey) -> ChatDraft {
        let now = Date()
        if !isLoaded {
            changesBeforeLoad.append { Self.applyMove(from: sourceKey, to: targetKey, in: &$0, timestamp: now) }
        }
        for lease in retentionLeases.compactMap(\.value) where lease.key == sourceKey {
            lease.key = targetKey
        }
        let movedDraft = Self.applyMove(from: sourceKey, to: targetKey, in: &drafts, timestamp: now)
        sessionDraftChanges.revision &+= 1
        schedulePersist()
        return movedDraft
    }

    @discardableResult
    private static func applyMove(
        from sourceKey: ChatDraftKey, to targetKey: ChatDraftKey, in storage: inout [ChatDraftKey: ChatDraft],
        timestamp: Date
    ) -> ChatDraft {
        var movedDraft = storage[sourceKey] ?? storage[targetKey] ?? ChatDraft()
        movedDraft.lastUsedAt = timestamp
        storage.removeValue(forKey: sourceKey)
        if movedDraft.isEmpty {
            storage.removeValue(forKey: targetKey)
        } else {
            storage[targetKey] = movedDraft
        }
        return movedDraft
    }

    func transferDraft(from source: ChatDraftKey, to destination: ChatDraftKey) async throws -> ChatDraftTransfer {
        await loadIfNeeded()
        guard var moved = drafts[source] else { return .nothingToMove }
        moved.settings = nil
        moved.botSubmissionUncertain = false
        guard !moved.isEmpty else { return .nothingToMove }
        func holdsMoved(_ key: ChatDraftKey) -> Bool { drafts[key].map { Self.sameContent($0, moved) } ?? false }

        var copied = false
        if let existing = drafts[destination], !existing.isEmpty {
            guard holdsMoved(destination) else { return .conflict }
        } else {
            updateDraft(for: destination) { $0 = moved }
            do {
                try await flush()
            } catch {
                if holdsMoved(destination) { updateDraft(for: destination) { $0 = ChatDraft() } }
                try? await flush()
                throw error
            }
            guard holdsMoved(destination) else { return .conflict }
            copied = true
        }
        guard holdsMoved(source), let original = drafts[source] else { return .conflict }
        updateDraft(for: source) { $0 = ChatDraft() }
        do {
            try await flush()
        } catch {
            if drafts[source] == nil {
                drafts[source] = original
                sessionDraftChanges.revision &+= 1
            }
            try? await flush()
            throw error
        }
        return copied ? .moved : .alreadyMoved
    }

    private static func sameContent(_ lhs: ChatDraft, _ rhs: ChatDraft) -> Bool {
        lhs.text == rhs.text && lhs.quotes == rhs.quotes && lhs.attachments == rhs.attachments
    }

    func makeAttachmentLease(key: ChatDraftKey? = nil) -> ChatDraftAttachmentLease {
        retentionLeases.removeAll { $0.value == nil }
        let lease = ChatDraftAttachmentLease(key: key)
        retentionLeases.append(WeakDraftAttachmentLease(value: lease))
        return lease
    }

    func markUsed(_ key: ChatDraftKey) async {
        await loadIfNeeded()
        guard drafts[key] != nil else { return }
        drafts[key]?.lastUsedAt = Date()
        schedulePersist()
    }

    private var protectedAttachmentFiles: Set<String> {
        retentionLeases.removeAll { $0.value == nil }
        return retentionLeases.compactMap(\.value).reduce(into: Set<String>()) { files, lease in
            files.formUnion(lease.files)
            files.formUnion(lease.filesByAttachmentID.values)
            if let key = lease.key {
                files.formUnion(drafts[key]?.attachments.compactMap(\.file) ?? [])
            }
        }
    }

    func stageAttachment(
        data: Data, filename: String, lease: ChatDraftAttachmentLease,
        attachmentID: UUID = UUID(), maximumFileBytes: Int = PendingAttachment.maximumUploadBytes
    ) async throws -> String {
        guard data.count <= maximumFileBytes,
              data.count <= retainedByteLimit,
              let attachmentStore else { throw ChatDraftStorageError.unavailable }
        lease.slotIDs.insert(attachmentID)
        var didStage = false
        defer { if !didStage { lease.slotIDs.remove(attachmentID) } }
        await loadIfNeeded()
        await lockStorage()
        defer { unlockStorage() }
        try Task.checkCancellation()
        guard isLoaded else { throw ChatDraftStorageError.unavailable }
        if let key = lease.key {
            var ids = Set(drafts[key]?.attachments.map(\.id) ?? [])
            for owner in retentionLeases.compactMap(\.value) where owner.key == key {
                ids.formUnion(owner.slotIDs)
            }
            ids.remove(attachmentID)
            guard ids.count < Self.maximumAttachmentCount else { throw ChatDraftStorageError.attachmentLimit }
        }
        let inventory = try await attachmentStore.retainedFileBytes()
        let required = inventory.values.reduce(0, +) + data.count - retainedByteLimit
        if required > 0 {
            guard evictionCandidates(freeing: required, from: inventory).bytes >= required else {
                throw ChatDraftStorageError.unavailable
            }
        }
        try Task.checkCancellation()
        let file = try await attachmentStore.save(data: data, suggestedFilename: filename)
        if let source = lease.key?.replySourceKey, deletedSessionKeys.contains(source) {
            await attachmentStore.delete(named: file)
            throw ChatDraftStorageError.unavailable
        }
        lease.files.insert(file)
        uncommittedStagedFiles.insert(file)
        didStage = true
        return file
    }

    func commitStagedAttachments(_ files: some Sequence<String>) async {
        uncommittedStagedFiles.subtract(files)
        await trimRetainedAttachments()
    }

    private func trimRetainedAttachments() async {
        await loadIfNeeded()
        await lockStorage()
        defer { unlockStorage() }
        guard isLoaded, let attachmentStore else { return }
        for _ in 0..<3 {
            guard let inventory = try? await attachmentStore.retainedFileBytes() else { return }
            let committed = inventory.filter { !uncommittedStagedFiles.contains($0.key) }
            let required = committed.values.reduce(0, +) - retainedByteLimit
            guard required > 0 else { return }
            let selected = evictionCandidates(freeing: required, from: committed).files
            guard !selected.isEmpty else { return }
            let references = drafts.mapValues(\.attachments)
            var trimmed = drafts
            for key in trimmed.keys {
                trimmed[key]?.attachments.removeAll { $0.file.map(selected.contains) == true }
            }
            do {
                try await persistence.write(trimmed)
            } catch {
                Self.logger.warning("Could not trim retained draft attachments: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard drafts.mapValues(\.attachments) == references, protectedAttachmentFiles.isDisjoint(with: selected) else {
                try? await persistence.write(drafts)
                continue
            }
            let before = drafts
            for key in drafts.keys {
                drafts[key]?.attachments.removeAll { $0.file.map(selected.contains) == true }
            }
            drafts = drafts.filter { !$0.value.isEmpty }
            if drafts.count != before.count { sessionDraftChanges.revision &+= 1 }
            if drafts != trimmed { try? await persistence.write(drafts) }
            retiringAttachmentFiles = selected
            defer { retiringAttachmentFiles = [] }
            for file in selected.sorted() {
                await attachmentStore.delete(named: file)
            }
            return
        }
    }

    private func evictionCandidates(freeing required: Int, from inventory: [String: Int]) -> (files: Set<String>, bytes: Int) {
        let protected = protectedAttachmentFiles
        var recency: [String: Date] = [:]
        var position: [String: Int] = [:]
        for draft in drafts.values {
            for (index, attachment) in draft.attachments.enumerated() {
                guard let file = attachment.file, !protected.contains(file) else { continue }
                recency[file] = max(recency[file] ?? .distantPast, draft.lastUsedAt ?? .distantPast)
                position[file] = min(position[file] ?? index, index)
            }
        }
        let referenced = Set(drafts.values.flatMap { $0.attachments.compactMap(\.file) })
        for file in inventory.keys where !referenced.contains(file) && !protected.contains(file) {
            recency[file] = .distantPast
            position[file] = -1
        }
        let ordered = recency.keys.sorted {
            if recency[$0] != recency[$1] { return recency[$0]! < recency[$1]! }
            if position[$0] != position[$1] { return position[$0]! < position[$1]! }
            return $0 < $1
        }
        var selected: Set<String> = []
        var reclaimed = 0
        for file in ordered where reclaimed < required {
            guard let bytes = inventory[file], bytes > 0 else { continue }
            selected.insert(file)
            reclaimed += bytes
        }
        return (selected, reclaimed)
    }

    func replaceAttachmentRecord(_ record: ChatDraftAttachment, for key: ChatDraftKey) {
        updateDraft(for: key) { draft in
            guard let index = draft.attachments.firstIndex(where: { $0.id == record.id }) else { return }
            draft.attachments[index] = record
        }
    }

    func removeAttachmentReference(id: UUID, for key: ChatDraftKey) {
        updateDraft(for: key) { $0.attachments.removeAll { $0.id == id } }
    }

    func deleteAttachmentIfUnreferenced(_ file: String) async {
        uncommittedStagedFiles.remove(file)
        await loadIfNeeded()
        await lockStorage()
        defer { unlockStorage() }
        guard isLoaded, let attachmentStore else { return }
        do { try await persistence.write(drafts) } catch { return }
        guard !drafts.values.contains(where: { $0.attachments.contains { $0.file == file } }),
              !protectedAttachmentFiles.contains(file) else { return }
        await attachmentStore.delete(named: file)
    }

    private func lockStorage() async {
        if !storageBusy { storageBusy = true; return }
        await withCheckedContinuation { storageWaiters.append($0) }
    }

    private func unlockStorage() {
        if storageWaiters.isEmpty { storageBusy = false }
        else { storageWaiters.removeFirst().resume() }
    }

    func flush() async throws {
        persistTask?.cancel()
        persistTask = nil
        try await persistNow()
    }

    private func persistNow() async throws {
        await loadIfNeeded()
        await lockStorage()
        defer { unlockStorage() }
        guard isLoaded else { throw ChatDraftStorageError.unavailable }
        try await persistence.write(drafts)
    }

    @discardableResult
    private static func applyUpdate(
        for key: ChatDraftKey,
        in storage: inout [ChatDraftKey: ChatDraft],
        retiring: Set<String> = [],
        timestamp: Date,
        mutate: (inout ChatDraft) -> Void
    ) -> Bool {
        var draft = storage[key] ?? ChatDraft()
        mutate(&draft)
        draft.attachments.removeAll { $0.file.map(retiring.contains) == true }

        if draft.isEmpty {
            guard storage[key] != nil else { return false }
            storage.removeValue(forKey: key)
            return true
        }
        guard storage[key] != draft else { return false }
        draft.lastUsedAt = timestamp
        storage[key] = draft
        return true
    }

    private func updateDraft(for key: ChatDraftKey, mutate: @escaping (inout ChatDraft) -> Void) {
        if let source = key.replySourceKey, deletedSessionKeys.contains(source) { return }
        let now = Date()
        if !isLoaded {
            changesBeforeLoad.append { Self.applyUpdate(for: key, in: &$0, timestamp: now, mutate: mutate) }
        }
        let listed = drafts[key]?.isEmpty == false
        if Self.applyUpdate(for: key, in: &drafts, retiring: retiringAttachmentFiles, timestamp: now, mutate: mutate) {
            if listed != (drafts[key]?.isEmpty == false) {
                switch key.context {
                case .hermesSession(_, _, .some, _), .hermesReply: sessionDraftChanges.revision &+= 1
                case .hermesSession, .hermesTaskRun, .session, .bot, .newChat: break
                }
            }
            schedulePersist()
        }
    }

    private func discardDrafts(matching shouldDiscard: @escaping (ChatDraftKey) -> Bool) async {
        if !isLoaded {
            changesBeforeLoad.append { storage in
                for key in storage.keys where shouldDiscard(key) {
                    storage.removeValue(forKey: key)
                }
            }
        }
        let discardedKeys = drafts.keys.filter(shouldDiscard)
        guard !discardedKeys.isEmpty else { return }

        let discardedDrafts = discardedKeys.compactMap { drafts.removeValue(forKey: $0) }
        sessionDraftChanges.revision &+= 1
        let stillReferencedFiles = Set(drafts.values.flatMap { $0.attachments.compactMap(\.file) })
        let filesToDelete = Set(discardedDrafts.flatMap { $0.attachments.compactMap(\.file) })
            .subtracting(stillReferencedFiles)
        schedulePersist()

        for fileName in filesToDelete.sorted() {
            await deleteAttachmentIfUnreferenced(fileName)
        }
    }

    private func loadIfNeeded() async {
        guard !isLoaded else { return }
        let task = loadTask ?? Task { [persistence] in try await persistence.load() }
        loadTask = task
        let result = await task.result
        if loadTask == task { loadTask = nil }
        guard !isLoaded, let persistedDrafts = try? result.get() else { return }

        var merged = persistedDrafts
        let pendingChanges = changesBeforeLoad
        changesBeforeLoad = []
        for change in pendingChanges {
            change(&merged)
        }
        drafts = merged
        isLoaded = true
        sessionDraftChanges.revision &+= 1
        if !pendingChanges.isEmpty, drafts != persistedDrafts {
            schedulePersist()
        }
        sweepOrphanedAttachmentFiles()
    }

    private func sweepOrphanedAttachmentFiles() {
        guard let attachmentStore else { return }

        Task {
            await lockStorage()
            defer { unlockStorage() }
            let referencedFiles = Set(drafts.values.flatMap { $0.attachments.compactMap(\.file) })
                .union(protectedAttachmentFiles)
            await attachmentStore.sweep(keepingReferenced: referencedFiles, olderThan: attachmentSweepMaxAge)
        }
    }

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: debounceDuration)
                try Task.checkCancellation()
                try await persistNow()
            } catch is CancellationError {
                return
            } catch {
                Self.logger.warning("Could not persist chat drafts: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

@MainActor
final class ChatDraftAttachmentLease {
    var key: ChatDraftKey?
    var files: Set<String> = []
    var slotIDs: Set<UUID> = []
    var filesByAttachmentID: [UUID: String] = [:]
    init(key: ChatDraftKey? = nil) { self.key = key }
}

private struct WeakDraftAttachmentLease {
    weak var value: ChatDraftAttachmentLease?
}

enum ChatDraftTransfer: Equatable, Sendable {
    case moved
    case alreadyMoved
    case nothingToMove
    case conflict
}

enum ChatDraftStorageError: Error, LocalizedError {
    case unavailable
    case attachmentLimit

    var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "Attachment storage is busy. Try again shortly.")
        case .attachmentLimit: return String(localized: "A draft can have up to 10 attachments.")
        }
    }
}
