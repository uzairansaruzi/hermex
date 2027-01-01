import Foundation

struct HermesWorkspaceContext: Hashable, Sendable {
    let server: URL
    let profile: String
    let storedKey: String
    let cwd: String
    let terminalBackend: String?

    var isLocal: Bool { terminalBackend == "local" }
    var supportsFileBrowser: Bool { !profile.isEmpty && (terminalBackend == nil || isLocal || terminalBackend == "ssh") }
}

@MainActor final class HermesWorkspaceFileClient: WorkspaceFileClient {
    let context: HermesWorkspaceContext
    nonisolated let scope: String
    nonisolated let opensTopLevelFolders = false
    private let http: HermesConnection
    private let previewLimit: Int
    private var expectedBackend: String?
    private var confirmedBackend: String?
    private var backendCheck = 0

    init(context: HermesWorkspaceContext, http: HermesConnection, previewLimit: Int = BotArtifactBuffer.maximumBytes,
         requiresLocalBackend: Bool = false) {
        self.context = context
        expectedBackend = requiresLocalBackend ? "local" : context.terminalBackend
        self.http = http
        self.previewLimit = previewLimit
        scope = "\(context.server.absoluteString)|hermes|\(context.profile)|\(context.storedKey)|\(context.cwd)"
    }

    private func checkedBackend() async throws -> String {
        backendCheck += 1
        let check = backendCheck
        confirmedBackend = nil
        let config = try Self.json(try await send(.config(profile: context.profile)))
        try Task.checkCancellation()
        guard let backend = config["terminal"]["backend"].text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              backend == "local" || backend == "ssh",
              expectedBackend == nil || expectedBackend == backend else { throw BotArtifactFailure.unavailable }
        expectedBackend = backend
        if check == backendCheck { confirmedBackend = backend }
        return backend
    }

    var supportsFileMentions: Bool { confirmedBackend == "local" }

    func allowsWorkspaceSearch() async throws -> Bool {
        guard context.supportsFileBrowser, expectedBackend != "ssh" else { return false }
        return try await checkedBackend() == "local"
    }

    func confirmMention(_ mention: WorkspaceFileMention) async throws {
        do {
            let folder = try await directoryList(path: FileTree.parentPath(of: mention.path))
            let isListed = folder.entries?.contains {
                $0.path?.hasSameBytes(as: mention.path) == true && !$0.isBrowsableDirectory
            } == true
            guard isListed, supportsFileMentions else { throw BotArtifactFailure.unavailable }
        } catch is WorkspaceFolderReadFailure {
            throw BotArtifactFailure.unavailable
        }
        let path = try Self.hostPath(mention.path, in: context.cwd)
        var reply = try await answer(.fsStat(path: path, profile: context.profile))
        if reply.status == 404, (try? Self.json(reply.body))?.isMissingRoute == true {
            reply = try await answer(.fsReadText(path: path, profile: context.profile))
        }
        let file: BotJSON
        do { file = try Self.json(HermesConnection.accepted(reply)) } catch is HermesRefusal { throw BotArtifactFailure.unavailable }
        guard let resolved = file["path"].text, try await workspaceContains(resolvedPath: resolved) else {
            throw BotArtifactFailure.unavailable
        }
    }

    private func workspaceContains(resolvedPath: String) async throws -> Bool {
        if Self.isPath(resolvedPath, inside: context.cwd) { return true }
        let root = try Self.hostPath(FileTree.rootPath, in: context.cwd)
        let listing = try Self.json(try await send(.fsList(path: root, profile: context.profile)))
        let resolvedRoot = listing["entries"].list?.lazy.compactMap { row -> String? in
            guard let name = row["name"].text, Self.isName(name),
                  let path = row["path"].text, path.hasSuffix("/" + name) else { return nil }
            return String(path.dropLast(name.count))
        }.first
        return resolvedRoot.map { Self.isPath(resolvedPath, inside: $0) } ?? false
    }

    nonisolated private static func isPath(_ path: String, inside folder: String) -> Bool {
        guard path.hasPrefix("/"), folder.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/"), folderParts = folder.split(separator: "/")
        return !parts.contains("..") && parts.count > folderParts.count
            && parts.starts(with: folderParts, by: { $0.utf8.elementsEqual($1.utf8) })
    }

    private func workspacePath(_ path: String) async throws -> String {
        let resolved = try Self.hostPath(path, in: context.cwd)
        if context.supportsFileBrowser { _ = try await checkedBackend() }
        return resolved
    }

    func directoryList(path: String) async throws -> DirectoryListResponse {
        guard context.supportsFileBrowser else { throw BotArtifactFailure.unavailable }
        let folder = try await workspacePath(path)
        let reply = try Self.json(try await send(.fsList(path: folder, profile: context.profile)))
        if let code = reply["error"].text, !code.isEmpty { throw WorkspaceFolderReadFailure(code: code) }
        guard let rows = reply["entries"].list else { throw APIError.decoding(underlying: BotFailure.unsupported) }
        let entries = rows.compactMap { row -> WorkspaceEntry? in
            guard let name = row["name"].text, Self.isName(name) else { return nil }
            let isDirectory = row["isDirectory"].flag == true
            return WorkspaceEntry(name: name, path: path == FileTree.rootPath ? name : path + "/" + name,
                                  type: isDirectory ? "dir" : "file", isDirectory: isDirectory)
        }
        return DirectoryListResponse(entries: entries)
    }

    func file(path: String) async throws -> FileResponse {
        let body: Data
        do {
            let file = try await workspacePath(path)
            body = try await send(.fsReadText(path: file, profile: context.profile))
        } catch let refusal as HermesRefusal where refusal.detail == "Path points to a directory" {
            throw BotArtifactFailure.folder
        }
        let reply = try Self.json(body)
        let isBinary = reply["binary"].flag == true
        let isTruncated = reply["truncated"].flag == true
        let text = isBinary ? nil : reply["text"].text
        return FileResponse(
            content: text, path: path,
            language: reply["language"].text, size: reply["byteSize"].integer,
            lines: isTruncated ? nil : text.map(Self.lineCount),
            isBinary: isBinary, isTruncated: isTruncated, isPreviewOnly: true
        )
    }

    func rawFileData(path: String) async throws -> Data {
        try await download(workspacePath(path), inSession: false, limit: nil, allowsEmpty: true)
    }

    func rawFilePreviewData(path: String) async throws -> Data {
        try await download(workspacePath(path), inSession: false, limit: previewLimit)
    }

    func imagePreviewData(path: String) async throws -> Data {
        try await rawFilePreviewData(path: path)
    }

    func mediaData(path: String) async throws -> Data {
        try await download(path, inSession: true, limit: previewLimit)
    }

    func mediaExportData(path: String) async throws -> Data {
        try await download(path, inSession: true, limit: nil, allowsEmpty: true)
    }

    func mediaExportFile(path: String, name: String) async throws -> QuickLookTemporaryFile {
        let request = try downloadRequest(path, inSession: true)
        return try await http.authorized(request, deadline: .transfer) { request, session in
            try await HermesFileDownload.file(session: session, request: request, name: name) { _ in }
        }
    }

    nonisolated static func hostPath(_ path: String, in cwd: String) throws -> String {
        let root = cwd.count > 1 && cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        if let last = (path == FileTree.rootPath ? root : path).unicodeScalars.last,
           last.properties.isWhitespace || (0x1C...0x1F).contains(last.value) {
            throw BotArtifactFailure.unavailable
        }
        if path == FileTree.rootPath { return root }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0"), !parts.contains(".."),
              parts.contains(where: { !$0.isEmpty && $0 != "." }) else { throw BotArtifactFailure.invalidReference }
        return (root == "/" ? "" : root) + "/" + path
    }

    private func downloadRequest(_ path: String, inSession: Bool) throws -> URLRequest {
        try HermesREST.downloadArtifact(path: path, profile: context.profile, sessionID: inSession ? context.storedKey : nil)
            .request(base: http.connection.address)
    }

    private func download(_ path: String, inSession: Bool, limit: Int?, allowsEmpty: Bool = false) async throws -> Data {
        let request = try downloadRequest(path, inSession: inSession)
        return try await http.authorized(request, deadline: limit == nil ? .transfer : .standard) { request, session in
            try await BotArtifactDownload.data(session: session, request: request, limit: limit, allowsEmpty: allowsEmpty)
        }
    }

    private func answer(_ rest: HermesREST) async throws -> (body: Data, status: Int) {
        var request = try rest.request(base: http.connection.address)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await http.answer(request)
    }

    private func send(_ rest: HermesREST) async throws -> Data {
        let reply = try await answer(rest)
        do { return try HermesConnection.accepted(reply) } catch let refusal as HermesRefusal {
            throw refusal.detail.contains(where: { $0 == "/" || $0 == "\\" }) ? BotArtifactFailure.unavailable : refusal
        }
    }

    nonisolated static func lineCount(_ text: String) -> Int {
        let newlines = text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return text.isEmpty || text.utf8.last == 0x0A ? newlines : newlines + 1
    }

    static func isName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains { $0 == "/" || $0 == "\\" || $0 == "\0" }
    }

    private static func json(_ body: Data) throws -> BotJSON {
        try HermesConnection.decode(BotJSON.self, body)
    }
}
