import Foundation

@MainActor final class HermesGitClient: GitDataClient {
    typealias MessageWriter = @MainActor @Sendable (_ diff: String, _ recent: String, _ avoid: String?) async throws -> String
    typealias Dispatch = @MainActor @Sendable () throws -> Void
    typealias WriteOwner = @MainActor @Sendable () throws -> Dispatch

    let context: HermesWorkspaceContext
    nonisolated let reviewScope: String
    private let http: HermesConnection
    private let writeMessage: MessageWriter?
    private let writeOwner: WriteOwner?
    let writeLock: GitWriteLock?
    private var root: String?
    private let checkoutRoot: String?

    static let maximumDiffBytes = 512 * 1024
    static let messageDiffCharacters = 12_000
    static let selectedDiffCharacters = 120_000

    init(context: HermesWorkspaceContext, http: HermesConnection, writeMessage: MessageWriter? = nil,
         writeOwner: WriteOwner? = nil, root: String? = nil) {
        self.context = context
        self.root = root
        checkoutRoot = root
        reviewScope = "\(context.server.absoluteString)|hermes|\(context.profile)|\(context.storedKey)|\(context.cwd)"
        self.http = http
        self.writeMessage = writeMessage
        self.writeOwner = writeOwner
        self.writeLock = GitWriteLock()
    }

    nonisolated var isHermes: Bool { true }

    func info() async throws -> GitInfo? {
        guard let root = try await repositoryRoot() else { return nil }
        let summary = try Self.json(try await send(.gitStatus(repository: root)))
        guard summary.fields != nil else { return nil }
        return GitInfo(branch: Self.branch(summary), dirty: summary["changed"].integer ?? 0,
                       ahead: summary["ahead"].integer, behind: summary["behind"].integer, isGit: true)
    }

    func hasRepository() async throws -> Bool {
        try Self.json(try await send(.gitRoot(path: context.cwd, profile: context.profile)))["root"].text?.isEmpty == false
    }

    func status() async throws -> GitStatus? {
        guard let root = try await repositoryRoot() else { return Self.notARepository }
        return try await currentStatus(root)
    }

    private func currentStatus(_ root: String) async throws -> GitStatus {
        async let summary = send(.gitStatus(repository: root))
        async let changes = send(.gitChanges(repository: root))
        let (summaryBody, changesBody) = try await (summary, changes)
        return Self.status(summary: try Self.json(summaryBody), changes: try Self.json(changesBody))
    }

    func diff(for file: GitFile) async throws -> GitDiff? {
        guard let root = try await repositoryRoot(), let path = readablePath(of: file) else { return nil }
        let wholeChange = file.staged == true && file.unstaged == nil
        let kind = wholeChange ? nil : file.preferredDiffKind
        let target = readTarget(path, root: root)
        let request: HermesREST = wholeChange ? .gitFileDiff(repository: root, file: target)
            : .gitDiff(repository: root, file: target, staged: kind == "staged")
        let text = try Self.json(try await send(request))["diff"].text
        if wholeChange, text?.isEmpty != false, file.changeKind == .added {
            return try await currentContent(of: path, root: root)
        }
        guard try await isCheckoutsOwn(diff: text, of: file, isFromHistory: kind == "staged", path: path, root: root) else { return nil }
        return Self.diff(text, path: path, kind: kind)
    }

    func branchReview() async throws -> GitBranchReview? {
        guard let root = try await repositoryRoot() else { return nil }
        async let summary = send(.gitStatus(repository: root))
        async let changes = send(.gitBranchChanges(repository: root))
        let (summaryBody, changesBody) = try await (summary, changes)
        return Self.branchReview(summary: try Self.json(summaryBody), changes: try Self.json(changesBody))
    }

    func headSHA() async throws -> String? {
        guard let root = try await repositoryRoot() else { return nil }
        return Self.text(try Self.json(try await send(.gitHead(repository: root)))["sha"])
    }

    func changes(since base: String) async throws -> [GitFile]? {
        guard let root = try await repositoryRoot() else { return nil }
        let changes = try Self.json(try await send(.gitTurnChanges(repository: root, base: base)))
        guard Self.text(changes["base"]) == base else { return nil }
        return (changes["files"].list ?? []).compactMap { row in
            guard let path = row["path"].text, !path.isEmpty else { return nil }
            let untracked = row["status"].text == "?"
            return GitFile(path: path, status: untracked ? "?" : nil, staged: nil, unstaged: nil, untracked: untracked,
                           conflict: nil, additions: row["added"].integer, deletions: row["removed"].integer)
        }
    }

    func diff(for file: GitFile, in scope: GitReviewScope) async throws -> GitDiff? {
        let request: (_ root: String, _ path: String) -> HermesREST
        switch scope {
        case .uncommitted: return try await diff(for: file)
        case .branch: request = { .gitBranchDiff(repository: $0, file: $1) }
        case .since(let base): request = { .gitTurnDiff(repository: $0, file: $1, base: base) }
        }
        guard let root = try await repositoryRoot(), let path = readablePath(of: file) else { return nil }
        var text = try Self.json(try await send(request(root, readTarget(path, root: root))))["diff"].text
        if case .since = scope, file.untracked == true, text?.isEmpty != false {
            text = try Self.json(try await send(.gitFileDiff(repository: root, file: path)))["diff"].text
        }
        if checkoutRoot != nil, text?.isEmpty != false { return nil }
        guard try await isCheckoutsOwn(diff: text, of: file, isFromHistory: true, path: path, root: root) else { return nil }
        return Self.diff(text, path: path, kind: nil)
    }

    private func readablePath(of file: GitFile) -> String? {
        guard checkoutRoot != nil else { return file.displayPath }
        guard let path = file.path, HermesREST.isGitFile(path), let last = path.unicodeScalars.last,
              !last.properties.isWhitespace, last.properties.generalCategory != .control else { return nil }
        return path
    }

    private func readTarget(_ path: String, root: String) -> String {
        checkoutRoot == nil ? path : Self.join(root, path)
    }

    nonisolated static func join(_ root: String, _ path: String) -> String {
        let endsInSeparator = root.hasSuffix("/") || (!root.hasPrefix("/") && root.hasSuffix("\\"))
        return endsInSeparator ? root + path : root + "/" + path
    }

    nonisolated static func hostSpelling(of path: String, in root: String) -> String {
        let joined = join(root, path)
        return root.hasPrefix("/") ? joined : joined.replacingOccurrences(of: "/", with: "\\")
    }

    private func isCheckoutsOwn(diff: String?, of file: GitFile, isFromHistory: Bool, path: String,
                                root: String) async throws -> Bool {
        guard checkoutRoot != nil, let diff, diff.utf8.count <= Self.maximumDiffBytes else { return true }
        let header = diff[..<(diff.range(of: "\n@@")?.lowerBound ?? diff.endIndex)]
        let isWholeFile = !isFromHistory && header.split(separator: "\n").contains("--- /dev/null")
        if isWholeFile, file.status == "M" || file.status == "T" { return false }
        do {
            if isWholeFile || path.contains("%") { return try await ownText(of: path, root: root) != nil }
            if isFromHistory || diff.isEmpty { return true }
            return try await isOwned(path, root: root)
        } catch is HermesGitUnavailable { return false }
    }

    private func isOwned(_ path: String, root: String) async throws -> Bool {
        let reply = try Self.json(try await send(.gitRoot(path: Self.join(root, path), profile: context.profile)))
        return reply["root"].text?.hasSameBytes(as: root) == true
    }

    private func ownText(of path: String, root: String) async throws -> BotJSON? {
        let target = Self.join(root, path)
        guard checkoutRoot != nil else { return try Self.json(try await send(.fsReadText(path: target))) }
        let file = try Self.json(try await send(.fsReadText(path: target, profile: context.profile)))
        guard file["path"].text?.hasSameBytes(as: Self.hostSpelling(of: path, in: root)) == true else { return nil }
        return try await isOwned(path, root: root) ? file : nil
    }

    nonisolated static func branchReview(summary: BotJSON, changes: BotJSON) -> GitBranchReview? {
        guard summary.fields != nil else { return nil }
        let files = (changes["files"].list ?? []).compactMap { row -> GitFile? in
            guard let path = row["path"].text, !path.isEmpty else { return nil }
            return GitFile(path: path, status: nil, staged: nil, unstaged: nil, untracked: nil, conflict: nil,
                           additions: row["added"].integer, deletions: row["removed"].integer)
        }
        return GitBranchReview(files: files, base: text(changes["base"]), branch: summary["branch"].text,
                               detached: summary["detached"].flag == true)
    }

    private static func diff(_ text: String?, path: String, kind: String?) -> GitDiff {
        let tooLarge = (text?.utf8.count ?? 0) > maximumDiffBytes
        return GitDiff(kind: kind, binary: isBinary(text ?? ""),
                       tooLarge: tooLarge, diff: tooLarge ? nil : text)
    }

    private func currentContent(of path: String, root: String) async throws -> GitDiff? {
        guard let file = try await ownText(of: path, root: root) else { return nil }
        let binary = file["binary"].flag == true
        let tooLarge = file["truncated"].flag == true
        let diff = file["text"].text.map { text in
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            return "diff --git a/\(path) b/\(path)\n--- /dev/null\n+++ b/\(path)\n"
                + (lines.isEmpty ? "" : "@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+\($0)\n" }.joined())
        }
        return GitDiff(kind: nil, binary: binary, tooLarge: tooLarge,
                       diff: binary || tooLarge ? nil : diff)
    }

    func rowPath(forToolPath path: String) -> String? {
        guard let root else { return path }
        return Self.rowPath(path, folder: context.cwd, root: root)
    }

    nonisolated static func rowPath(_ path: String, folder: String, root: String) -> String? {
        let target = canonicalAlias(components(path.hasPrefix("/") ? path : folder + "/" + path))
        let rootParts = canonicalAlias(components(root))
        let folderParts = canonicalAlias(components(folder))
        let folderSpelling = (0...min(rootParts.count, folderParts.count)).reversed().lazy
            .map { Array(folderParts.prefix($0)) }
            .first { !$0.isEmpty && rootParts.suffix($0.count).elementsEqual($0) }
        for base in [rootParts, folderSpelling].compactMap({ $0 }) where target.count > base.count && target.starts(with: base) {
            return target.dropFirst(base.count).joined(separator: "/")
        }
        return nil
    }

    nonisolated static func contains(_ folder: String, in root: String) -> Bool {
        canonicalAlias(components(folder)).starts(with: canonicalAlias(components(root)))
    }

    private nonisolated static func canonicalAlias(_ parts: [String]) -> [String] {
        guard parts.count >= 2, parts[0] == "private", parts[1] == "tmp" || parts[1] == "var" else { return parts }
        return Array(parts.dropFirst())
    }

    private nonisolated static func components(_ path: String) -> [String] {
        path.split(separator: "/").reduce(into: []) { parts, part in
            switch part {
            case ".": break
            case "..": _ = parts.popLast()
            default: parts.append(String(part))
            }
        }
    }

    nonisolated static func status(summary: BotJSON, changes: BotJSON) -> GitStatus {
        guard summary.fields != nil else { return notARepository }
        var flags: [String: BotJSON] = [:]
        for entry in summary["files"].list ?? [] {
            if let path = entry["path"].text { flags[path] = entry }
        }
        let rows = changes["files"].list
        let files = (rows ?? []).compactMap { row -> GitFile? in
            guard let path = row["path"].text, !path.isEmpty else { return nil }
            let flag = flags[path]
            let letter = row["status"].text
            return GitFile(path: path, status: letter, staged: row["staged"].flag ?? flag?["staged"].flag,
                           unstaged: flag?["unstaged"].flag, untracked: flag?["untracked"].flag ?? (letter == "?"),
                           conflict: flag?["conflicted"].flag ?? (letter == "U"),
                           additions: row["added"].integer, deletions: row["removed"].integer)
        }
        let totals = GitTotals(changed: summary["changed"].integer ?? files.count, untracked: summary["untracked"].integer,
                               conflicts: summary["conflicted"].integer)
        return GitStatus(isGit: true, branch: branch(summary), ahead: summary["ahead"].integer,
                         behind: summary["behind"].integer, totals: totals, files: files, truncated: rows == nil ? nil : false,
                         detached: summary["detached"].flag)
    }

    private nonisolated static let notARepository = GitStatus(isGit: false, branch: nil, ahead: nil,
                                                              behind: nil, totals: nil, files: nil, truncated: nil)

    private nonisolated static func branch(_ summary: BotJSON) -> String? {
        summary["branch"].text ?? (summary["detached"].flag == true ? "HEAD" : nil)
    }

    private nonisolated static func isBinary(_ text: String) -> Bool {
        !text.contains("\n@@") && text.split(separator: "\n").contains { $0.hasPrefix("Binary files ") && $0.hasSuffix(" differ") }
    }

    func stage(_ files: [GitFile]) async throws -> GitStatus? {
        try await writing(files) { root, rows, dispatch in
            guard !rows.contains(where: { $0.conflict == true }) else { throw HermesGitRefusal.conflictedStage }
            for row in rows where row.staged != true || row.unstaged != false {
                try await self.write(.gitStage(repository: root, file: row.path ?? ""), dispatch)
            }
        }
    }

    func unstage(_ files: [GitFile]) async throws -> GitStatus? {
        try await writing(files) { root, rows, dispatch in
            guard !rows.contains(where: Self.isRename) else { throw HermesGitRefusal.renamedUnstage }
            for row in rows where row.staged == true {
                try await self.write(.gitUnstage(repository: root, file: row.path ?? ""), dispatch)
            }
        }
    }

    func discard(_ files: [GitFile], deleteUntracked: Bool) async throws -> GitStatus? {
        try await writing(files) { root, rows, dispatch in
            guard !rows.contains(where: { $0.conflict == true }) else { throw HermesGitRefusal.conflictedDiscard }
            guard !rows.contains(where: Self.isRename) else { throw HermesGitRefusal.renamedDiscard }
            for row in rows where deleteUntracked || !Self.isNew(row) {
                let path = row.path ?? ""
                if row.staged == true { try await self.write(.gitUnstage(repository: root, file: path), dispatch) }
                try await self.write(.gitRevert(repository: root, file: path), dispatch)
            }
        }
    }

    func commit(message: String, only files: [GitFile]?) async throws -> GitCommitResponse {
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        if let files { return try await commitSelected(files, message: message, root: root, dispatch: dispatch) }
        let summary = try Self.json(try await send(.gitStatus(repository: root)))
        guard (summary["conflicted"].integer ?? 0) == 0 else { throw HermesGitRefusal.conflictedCommit }
        guard (summary["staged"].integer ?? 0) > 0 else { throw HermesGitRefusal.nothingStaged }
        try await write(.gitCommit(repository: root, message: message), dispatch, deadline: .provisioning)
        return try await committed(root)
    }

    private func commitSelected(_ files: [GitFile], message: String, root: String,
                                dispatch: @escaping Dispatch) async throws -> GitCommitResponse {
        let current = try await currentStatus(root)
        let rows = current.files ?? []
        guard (current.totals?.conflicts ?? 0) == 0, !rows.contains(where: { $0.conflict == true }) else {
            throw HermesGitRefusal.conflictedCommitSelected
        }
        let selected = try Self.rows(for: files, in: rows).compactMap(\.path)
        guard !selected.isEmpty else { throw HermesGitRefusal.nothingStaged }
        let staged = rows.filter { $0.staged == true }
        guard !staged.contains(where: { $0.unstaged != false || Self.isRename($0) }) else {
            throw HermesGitRefusal.partlyStagedSelection
        }
        let restaged = try Self.rows(for: staged, in: rows).compactMap(\.path)
        guard Self.text(try Self.json(try await send(.gitHead(repository: root)))["sha"]) != nil else {
            throw HermesGitRefusal.firstCommitSelected
        }
        let sentBefore = sentWrites
        do {
            try await write(.gitUnstage(repository: root, file: nil), dispatch)
            for path in selected { try await write(.gitStage(repository: root, file: path), dispatch) }
            let summary = try Self.json(try await send(.gitStatus(repository: root)))
            guard (summary["staged"].integer ?? 0) > 0 else { throw HermesGitRefusal.nothingStaged }
            try await write(.gitCommit(repository: root, message: message), dispatch, deadline: .provisioning)
        } catch {
            guard sentWrites > sentBefore else { throw error }
            do {
                try await write(.gitUnstage(repository: root, file: nil), dispatch)
                for path in restaged { try await write(.gitStage(repository: root, file: path), dispatch) }
            } catch {
                throw HermesGitRefusal.restoreFailed
            }
            throw error
        }
        var restored = true
        for path in restaged where !selected.contains(path) {
            do { try await write(.gitStage(repository: root, file: path), dispatch) } catch { restored = false }
        }
        return try await committed(root, stagingRestored: restored)
    }

    private func committed(_ root: String, stagingRestored: Bool = true) async throws -> GitCommitResponse {
        let sha = (try? Self.json(try await send(.gitHead(repository: root)))).flatMap { Self.text($0["sha"]) }
        return GitCommitResponse(commit: sha.map { String($0.prefix(7)) },
                                 status: try? await status(), git: nil, stagingNotRestored: !stagingRestored)
    }

    func push() async throws -> GitRemoteActionResponse {
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        let summary = try Self.json(try await send(.gitStatus(repository: root)))
        guard summary["detached"].flag != true else { throw HermesGitRefusal.detachedHead }
        try await write(.gitPush(repository: root), dispatch, deadline: .provisioning)
        return GitRemoteActionResponse(ok: true, message: nil, status: try? await status())
    }

    static let syncRoutes = ["POST /git/fetch", "POST /git/pull", "POST /git/branch"]

    func supportsSync() async -> Bool {
        guard let routes = try? await BotDashboardClient(http: http).companionRoutes() else { return false }
        return Self.syncRoutes.allSatisfy(routes.supports)
    }

    func fetch() async throws -> GitRemoteActionResponse {
        try await sync(HermesREST.gitFetch)
    }

    func pull() async throws -> GitRemoteActionResponse {
        try await sync(HermesREST.gitPull)
    }

    private func sync(_ request: (String) -> HermesREST) async throws -> GitRemoteActionResponse {
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        try await write(request(root), dispatch, deadline: .provisioning)
        return GitRemoteActionResponse(ok: true, message: nil, status: try? await status())
    }

    func suggestMessage(for files: [GitFile]?, avoiding previous: String?) async throws -> GitCommitMessageResponse {
        guard let writeMessage else { throw HermesGitRefusal.noMessage }
        let root = try await writableRoot()
        let context = try Self.json(try await send(.gitCommitContext(repository: root)))
        var diff = context["diff"].text ?? ""
        if let files {
            diff = ""
            for file in files where diff.count < Self.selectedDiffCharacters {
                let path = file.path ?? file.displayPath
                let change = try Self.json(try await send(.gitFileDiff(repository: root, file: path)))["diff"].text ?? ""
                diff += change.isEmpty && file.changeKind == .added
                    ? try await currentContent(of: path, root: root)?.diff ?? "" : change
            }
            diff = String(diff.prefix(Self.selectedDiffCharacters))
        }
        guard !diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HermesGitRefusal.noMessage }
        let text: String
        do { text = try await writeMessage(diff, context["recent"].text ?? "", previous) } catch is CancellationError {
            throw CancellationError()
        } catch { throw HermesGitRefusal.noMessage }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw HermesGitRefusal.noMessage }
        return GitCommitMessageResponse(message: message, truncated: diff.count > Self.messageDiffCharacters)
    }

    func branches() async throws -> GitBranches? {
        guard let root = try await repositoryRoot() else { return nil }
        let rows = try Self.json(try await send(.gitBranches(repository: root)))["branches"].list ?? []
        let refs = { (remote: Bool) in
            rows.compactMap { row -> GitBranchRef? in
                guard (row["isRemote"].flag == true) == remote, let name = Self.text(row["name"]),
                      !remote || Self.shortName(name) != nil else { return nil }
                return GitBranchRef(name: name, subject: nil, ahead: nil, behind: nil, isDefault: row["isDefault"].flag)
            }
        }
        return GitBranches(current: nil, detached: nil, local: refs(false), remote: refs(true))
    }

    func checkout(_ target: GitCheckoutTarget, stashingChanges: Bool) async throws -> GitCheckoutResponse {
        if let name = target.newBranch {
            guard HermesREST.isBranchName(name), !stashingChanges else { throw HermesGitRefusal.failed }
            let dispatch = try beginWrite()
            let root = try await writableRoot()
            try await write(.gitCreateBranch(repository: root, name: name), dispatch, deadline: .provisioning)
            return Self.switched(to: name, status: try? await status())
        }
        let remote = target.mode != .local
        let branch = remote ? Self.shortName(target.ref) : target.ref
        guard let branch, HermesREST.isBranchName(branch), !stashingChanges else {
            throw HermesGitRefusal.failed
        }
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        if remote {
            let rows = try Self.json(try await send(.gitBranches(repository: root)))["branches"].list ?? []
            let named = rows.filter { row in
                Self.text(row["name"]).flatMap { row["isRemote"].flag == true ? Self.shortName($0) : $0 } == branch
            }
            guard named.count == 1, named[0]["isRemote"].flag == true, Self.text(named[0]["name"]) == target.ref else {
                throw HermesGitRefusal.failed
            }
        }
        let summary = try Self.json(try await send(.gitStatus(repository: root)))
        guard summary["changed"].integer == 0 else { throw HermesGitRefusal.uncommittedSwitch }
        try await write(.gitSwitchBranch(repository: root, branch: branch), dispatch, deadline: .provisioning)
        return Self.switched(to: branch, status: try? await status())
    }

    func shipInfo() async throws -> GitShipInfo {
        guard let root = try await repositoryRoot() else { return .unavailable }
        return try await shipInfo(root)
    }

    private func shipInfo(_ root: String) async throws -> GitShipInfo {
        let info = try Self.json(try await send(.gitShipInfo(repository: root)))
        return GitShipInfo(ghReady: info["ghReady"].flag == true, pullRequest: Self.pullRequest(info["pr"]))
    }

    func checkoutHead() async throws -> HermesCheckoutHead {
        let found = try Self.json(try await send(.gitRoot(path: context.cwd, profile: context.profile)))["root"].text
        guard found?.hasSameBytes(as: context.cwd) == true else { throw HermesCheckoutFailure.removed }
        let checkouts = try Self.json(try await send(.gitWorktrees(repository: context.cwd)))["worktrees"].list ?? []
        let own = checkouts.filter { $0["path"].text.map(spelledLikeCheckout)?.hasSameBytes(as: context.cwd) == true }
        guard own.count == 1 else { throw HermesGitUnavailable() }
        switch (Self.text(own[0]["branch"]), own[0]["detached"].flag) {
        case (let branch?, false): return .branch(branch)
        case (nil, true):
            guard let sha = try await headSHA() else { throw HermesGitUnavailable() }
            return .detached(sha: sha)
        default: throw HermesGitUnavailable()
        }
    }

    private func spelledLikeCheckout(_ path: String) -> String {
        context.cwd.hasPrefix("/") ? path : path.replacingOccurrences(of: "/", with: "\\")
    }

    func pullRequest(on branch: String) async throws -> GitPullRequest? {
        let reply = try Self.json(try await send(.gitPullRequests(repository: context.cwd, branch: branch)))
        guard let row = reply["prs"].list?.first(where: { $0["branch"].text?.hasSameBytes(as: branch) == true }) else { return nil }
        return Self.pullRequest(row)
    }

    func createPullRequest(expectedBranch: String? = nil) async throws -> GitPullRequest? {
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        let summary = try Self.json(try await send(.gitStatus(repository: root)))
        guard summary["detached"].flag != true else { throw HermesGitRefusal.detachedHead }
        if let expectedBranch, summary["branch"].text != expectedBranch { throw HermesGitRefusal.pullRequestFailed }
        let created: URL?
        do {
            let body = try await write(.gitCreatePullRequest(repository: root), dispatch, deadline: .provisioning) { detail in
                let exists = detail?.localizedCaseInsensitiveContains("already exists") == true
                return exists ? PullRequestExists() as any Error : HermesGitRefusal.pullRequestFailed
            }
            created = (try? Self.json(body)).flatMap { Self.text($0["url"]) }.flatMap(URL.init(string:)).flatMap(Self.webLink)
        } catch is PullRequestExists {
            guard let existing = try await shipInfo(root).pullRequest else { throw HermesGitRefusal.pullRequestFailed }
            return existing
        }
        let fallback = created.flatMap(Self.openPullRequest)
        if let read = try? await shipInfo(root).pullRequest,
           fallback == nil || read.number == fallback?.number {
            return read
        }
        return fallback
    }

    private struct PullRequestExists: Error {}

    private nonisolated static func pullRequest(_ pr: BotJSON) -> GitPullRequest? {
        guard let number = pr["number"].integer, number > 0,
              let url = Self.text(pr["url"]).flatMap(URL.init(string:)).flatMap(webLink)
        else { return nil }
        return GitPullRequest(number: number, url: url, state: Self.text(pr["state"]).flatMap { GitPullRequest.State(rawValue: $0.uppercased()) },
                              title: Self.text(pr["title"]))
    }

    private nonisolated static func openPullRequest(at url: URL) -> GitPullRequest? {
        guard let number = Int(url.lastPathComponent), number > 0 else { return nil }
        return GitPullRequest(number: number, url: url, state: .open)
    }

    private nonisolated static func webLink(_ url: URL) -> URL? {
        InAppBrowserPolicy.opensInApp(url) ? url : nil
    }

    private nonisolated static func switched(to branch: String, status: GitStatus?) -> GitCheckoutResponse {
        GitCheckoutResponse(message: nil, status: status, git: nil, branches: nil, currentBranch: branch,
                            restoreFailed: nil, restoreError: nil)
    }

    private nonisolated static func shortName(_ ref: String) -> String? {
        guard let slash = ref.firstIndex(of: "/"), slash != ref.startIndex else { return nil }
        let name = ref[ref.index(after: slash)...]
        return name.isEmpty || name == "HEAD" ? nil : String(name)
    }

    private nonisolated static func isNew(_ file: GitFile) -> Bool {
        file.untracked == true || file.changeKind == .added
    }

    private nonisolated static func isRename(_ file: GitFile) -> Bool {
        ["R", "C"].contains((file.status ?? "").uppercased().first.map(String.init) ?? "")
    }

    private nonisolated static func text(_ value: BotJSON) -> String? {
        value.text.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func writing(_ files: [GitFile],
                         _ writes: (String, [GitFile], @escaping Dispatch) async throws -> Void) async throws -> GitStatus? {
        let dispatch = try beginWrite()
        let root = try await writableRoot()
        let rows = try Self.rows(for: files, in: try await currentStatus(root).files ?? [])
        try await writes(root, rows, dispatch)
        return try? await status()
    }

    private nonisolated static func rows(for files: [GitFile], in current: [GitFile]) throws -> [GitFile] {
        try files.compactMap { file in
            guard let path = file.path, HermesREST.isGitFile(path) else { throw HermesGitRefusal.failed }
            let matches = current.filter { $0.path == path }
            guard matches.count < 2 else { throw HermesGitRefusal.failed }
            return matches.first
        }
    }

    private func beginWrite() throws -> Dispatch {
        guard let writeOwner else { return Self.unowned }
        return try writeOwner()
    }

    private static let unowned: Dispatch = {}

    private func writableRoot() async throws -> String {
        guard let root = try await repositoryRoot() else { throw HermesGitUnavailable() }
        return root
    }

    @discardableResult
    private func write(_ rest: HermesREST, _ dispatch: @escaping Dispatch,
                       deadline: HermesConnection.Deadline = .standard,
                       refusal: (_ detail: String?) -> any Error = { _ in HermesGitRefusal.failed }) async throws -> Data {
        try await send(rest, deadline: deadline, refusal: refusal) { [weak self] in
            try dispatch()
            self?.sentWrites += 1
        }
    }

    private var sentWrites = 0

    private func repositoryRoot() async throws -> String? {
        if let root { return root }
        let found = try Self.json(try await send(.gitRoot(path: context.cwd)))["root"].text
        root = found.flatMap { $0.isEmpty ? nil : $0 }
        return root
    }

    private func send(_ rest: HermesREST, deadline: HermesConnection.Deadline = .standard,
                      refusal: (_ detail: String?) -> any Error = { _ in HermesGitUnavailable() },
                      validateDispatch: Dispatch? = nil) async throws -> Data {
        let reply = try await http.answer(rest, deadline: deadline, validateDispatch: validateDispatch)
        do { return try HermesConnection.accepted(reply) } catch let refused as HermesRefusal {
            throw refusal(refused.detail)
        } catch let error as APIError {
            if case .http = error { throw refusal(nil) }
            throw error
        }
    }

    private nonisolated static func json(_ body: Data) throws -> BotJSON {
        try HermesConnection.decode(BotJSON.self, body)
    }
}

enum HermesCheckoutHead: Equatable, Sendable {
    case branch(String)
    case detached(sha: String)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.branch(let left), .branch(let right)), (.detached(let left), .detached(let right)): left.hasSameBytes(as: right)
        default: false
        }
    }
}

extension String {
    func hasSameBytes(as other: String) -> Bool { utf8.elementsEqual(other.utf8) }
}

enum HermesCheckoutFailure: LocalizedError, Equatable {
    case removed
    case branchChanged

    var errorDescription: String? {
        switch self {
        case .removed: String(localized: "Checkout removed on the host")
        case .branchChanged: String(localized: "Checkout switched to another branch")
        }
    }
}

@MainActor final class HermesCheckoutReader: GitDataClient {
    let head: HermesCheckoutHead
    nonisolated let reviewScope: String
    var onFailure: ((HermesCheckoutFailure) -> Void)?
    private let git: HermesGitClient
    private var ambiguousPaths: Set<String> = []

    init(git: HermesGitClient) async throws {
        self.git = git
        reviewScope = git.reviewScope
        head = try await git.checkoutHead()
    }

    nonisolated var isHermes: Bool { true }

    private func confirmed<Value>(_ read: () async throws -> Value) async throws -> Value {
        let value: Value
        do { value = try await read() } catch {
            try await confirmHead()
            throw error
        }
        try await confirmHead()
        return value
    }

    private func confirmHead() async throws {
        do {
            guard try await git.checkoutHead() == head else { throw HermesCheckoutFailure.branchChanged }
        } catch let failure as HermesCheckoutFailure {
            onFailure?(failure)
            throw failure
        }
    }

    func changes() async throws -> (status: GitStatus?, branch: GitBranchReview?) {
        try await confirmed {
            let (status, branch) = (try await ownStatus(), try await ownBranchReview())
            ambiguousPaths = Self.repeatedPaths(status?.files).union(Self.repeatedPaths(branch?.files))
            return (status, branch)
        }
    }

    private static func repeatedPaths(_ files: [GitFile]?) -> Set<String> {
        var seen: Set<String> = []
        return Set((files ?? []).compactMap(\.path).filter { !seen.insert($0).inserted })
    }

    private func requireHead(branch: String?, detached: Bool) throws {
        let matches = switch head {
        case .branch: !detached && branch.map(HermesCheckoutHead.branch) == head
        case .detached: detached
        }
        guard matches else { throw HermesGitUnavailable() }
    }

    private func ownStatus() async throws -> GitStatus? {
        let status = try await git.status()
        if let status { try requireHead(branch: status.branch, detached: status.detached == true) }
        return status
    }

    private func ownBranchReview() async throws -> GitBranchReview? {
        let review = try await git.branchReview()
        if let review { try requireHead(branch: review.branch, detached: review.detached) }
        return review
    }

    func pullRequest() async throws -> GitPullRequest? {
        guard case .branch(let branch) = head else { return nil }
        return try await confirmed { try await git.pullRequest(on: branch) }
    }

    func info() async throws -> GitInfo? { try await confirmed { try await git.info() } }
    func status() async throws -> GitStatus? { try await confirmed { try await ownStatus() } }
    func branchReview() async throws -> GitBranchReview? { try await confirmed { try await ownBranchReview() } }
    func diff(for file: GitFile) async throws -> GitDiff? { try await diff(for: file, in: .uncommitted) }
    func diff(for file: GitFile, in scope: GitReviewScope) async throws -> GitDiff? {
        if let path = file.path, ambiguousPaths.contains(path) { return nil }
        let file = scope == .uncommitted ? Self.comparedWithHead(file) : file
        return try await confirmed { try await git.diff(for: file, in: scope) }
    }

    private static func comparedWithHead(_ file: GitFile) -> GitFile {
        guard file.staged == true, file.unstaged == true, file.conflict != true, let path = file.path else { return file }
        return GitFile(path: path, status: file.status, staged: true, unstaged: nil, untracked: file.untracked,
                       conflict: file.conflict, additions: file.additions, deletions: file.deletions)
    }

    func branches() async throws -> GitBranches? { nil }
    func supportsSync() async -> Bool { false }

    func stage(_ files: [GitFile]) async throws -> GitStatus? { throw HermesGitRefusal.failed }
    func unstage(_ files: [GitFile]) async throws -> GitStatus? { throw HermesGitRefusal.failed }
    func discard(_ files: [GitFile], deleteUntracked: Bool) async throws -> GitStatus? { throw HermesGitRefusal.failed }
    func commit(message: String, only files: [GitFile]?) async throws -> GitCommitResponse { throw HermesGitRefusal.failed }
    func push() async throws -> GitRemoteActionResponse { throw HermesGitRefusal.failed }
    func fetch() async throws -> GitRemoteActionResponse { throw HermesGitRefusal.failed }
    func pull() async throws -> GitRemoteActionResponse { throw HermesGitRefusal.failed }
    func suggestMessage(for files: [GitFile]?, avoiding previous: String?) async throws -> GitCommitMessageResponse {
        throw HermesGitRefusal.failed
    }
    func checkout(_ target: GitCheckoutTarget, stashingChanges: Bool) async throws -> GitCheckoutResponse {
        throw HermesGitRefusal.failed
    }
}

struct HermesGitUnavailable: LocalizedError, Equatable {
    var errorDescription: String? { String(localized: "Repository status unavailable") }
}

enum HermesGitRefusal: LocalizedError, Equatable {
    case conflictedStage
    case conflictedDiscard
    case conflictedCommit
    case conflictedCommitSelected
    case nothingStaged
    case detachedHead
    case noMessage
    case renamedDiscard
    case renamedUnstage
    case partlyStagedSelection
    case firstCommitSelected
    case turnRunning
    case restoreFailed
    case uncommittedSwitch
    case pullRequestFailed
    case failed

    var errorDescription: String? {
        switch self {
        case .conflictedStage: String(localized: "Conflicted files cannot be staged from this panel")
        case .conflictedDiscard: String(localized: "Conflicted files cannot be discarded from this panel")
        case .conflictedCommit: String(localized: "Resolve conflicts before committing")
        case .conflictedCommitSelected: String(localized: "Resolve conflicts before committing selected files")
        case .nothingStaged: String(localized: "Stage changes before committing")
        case .detachedHead: String(localized: "Cannot push from a detached HEAD")
        case .noMessage: String(localized: "No commit message could be generated.")
        case .renamedDiscard: String(localized: "Renamed files cannot be discarded from this panel")
        case .renamedUnstage: String(localized: "Renamed files cannot be unstaged from this panel")
        case .partlyStagedSelection:
            String(localized: "Fully stage or fully unstage partly staged or renamed files before committing selected files")
        case .firstCommitSelected: String(localized: "Make the first commit with Commit, then commit selected files")
        case .turnRunning: String(localized: "Wait for the active response to finish before changing this repository.")
        case .restoreFailed: String(localized: "Git couldn’t finish this change, and the staged files couldn’t be restored.")
        case .uncommittedSwitch: String(localized: "Commit or discard first.")
        case .pullRequestFailed: String(localized: "GitHub did not open the pull request. Check the branch on the host.")
        case .failed: String(localized: "Git couldn’t finish this change on your Hermes host.")
        }
    }
}
