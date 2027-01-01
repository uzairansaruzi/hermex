import XCTest
@testable import HermesMobile

@MainActor final class HermesWorkspaceFileClientTests: XCTestCase {
    func testWorkspaceReadsUseTheChatProfileForGatewayAndSSHChats() async throws {
        for (reported, configured) in [(nil as String?, "local"), ("local", "local"), ("ssh", "ssh")] {
            let context = Self.context(terminalBackend: reported)
            let client = Self.client(context: context) { request in
                guard Self.query(request)?.contains(URLQueryItem(name: "profile", value: context.profile)) == true else { return nil }
                switch request.url?.path {
                case "/api/config": return .json(200, .object(["terminal": .object(["backend": .string(configured)])]))
                case "/api/fs/list": return Self.listing(context.cwd, [("a+b.txt", false)])
                case "/api/fs/read-text" where Self.queryPath(request) == context.cwd + "/a+b.txt":
                    return .json(200, .object(["text": .string("From this workspace")]))
                default: return nil
                }
            }

            XCTAssertTrue(context.supportsFileBrowser)
            XCTAssertFalse(client.supportsFileMentions)
            let root = try await client.directoryList(path: FileTree.rootPath)
            XCTAssertEqual(client.supportsFileMentions, configured == "local")
            let file = try await client.file(path: XCTUnwrap(root.entries?.first?.path))
            XCTAssertEqual(file.content, "From this workspace")
        }
    }

    func testABackendSwitchToSSHWithdrawsFileMentions() async throws {
        let context = Self.context(terminalBackend: nil)
        var backend = "local"
        let client = Self.client(context: context) { request in
            switch request.url?.path {
            case "/api/config": return .json(200, .object(["terminal": .object(["backend": .string(backend)])]))
            case "/api/fs/list": return Self.listing(context.cwd, [("notes.md", false)])
            default: return nil
            }
        }
        _ = try await client.directoryList(path: FileTree.rootPath)
        XCTAssertTrue(client.supportsFileMentions)

        backend = "ssh"
        _ = try? await client.directoryList(path: FileTree.rootPath)
        XCTAssertFalse(client.supportsFileMentions)
    }

    func testAMentionNeedsAFileTheLocalWorkspaceStillLists() async throws {
        let context = Self.context(cwd: "/Users/agent/caf\u{e9}", terminalBackend: nil)
        let otherSpelling = "/Users/agent/cafe\u{301}"
        var hostHasStat = true
        let resolvedPaths = [
            "/reports/ridge.html": "/private\(context.cwd)/reports/ridge.html",
            "/reports/inner-link.html": "/private\(context.cwd)/drafts/final.html",
            "/reports/outer-link.html": "/private\(context.cwd)-other/reports/outer-link.html",
            "/reports/twin-link.html": "\(otherSpelling)/reports/twin-link.html",
            "/reports/linked-twin.html": "/private\(otherSpelling)/reports/linked-twin.html",
            "/reports/r\u{e9}sum\u{e9}.html": "\(context.cwd)/reports/r\u{e9}sum\u{e9}.html"
        ]
        let client = Self.client(context: context) { request in
            switch request.url?.path {
            case "/api/config": return .json(200, .object(["terminal": .object(["backend": .string("local")])]))
            case "/api/fs/stat" where !hostHasStat:
                return .json(404, .object(["detail": .string("No such API endpoint: /api/fs/stat")]))
            case "/api/fs/stat", "/api/fs/read-text":
                let path = Self.queryPath(request).map { String($0.dropFirst(context.cwd.count)) }
                guard let resolved = path.flatMap({ resolvedPaths[$0] }) else {
                    return .json(404, .object(["detail": .string("File not found")]))
                }
                return .json(200, .object(["path": .string(resolved)]))
            case "/api/fs/list" where Self.queryPath(request) == context.cwd:
                return Self.listing(context.cwd, [("reports", true)])
            case "/api/fs/list" where Self.queryPath(request) == context.cwd + "/reports":
                return Self.listing(context.cwd + "/reports", [
                    ("ridge.html", false), ("inner-link.html", false), ("outer-link.html", false),
                    ("broken-link.html", false), ("drafts", true), ("twin-link.html", false), ("linked-twin.html", false),
                    ("re\u{301}sume\u{301}.html", false)
                ])
            case "/api/fs/list": return .json(200, .object(["entries": .array([]), "error": .string("ENOENT")]))
            default: return nil
            }
        }
        let report = try XCTUnwrap(WorkspaceFileMention(path: "reports/ridge.html"))
        let innerLink = try XCTUnwrap(WorkspaceFileMention(path: "reports/inner-link.html"))
        for hasStat in [true, false] {
            hostHasStat = hasStat
            try await client.confirmMention(report)
            try await client.confirmMention(innerLink)

            for path in ["reports/deleted.html", "reports/broken-link.html", "reports/outer-link.html", "reports/drafts", "gone/ridge.html",
                         "reports/twin-link.html", "reports/linked-twin.html", "reports/r\u{e9}sum\u{e9}.html"] {
                let mention = try XCTUnwrap(WorkspaceFileMention(path: path))
                await XCTAssertThrowsErrorAsync(try await client.confirmMention(mention), BotArtifactFailure.unavailable, path)
            }
        }

        let reopened = Self.client(context: context) { request in
            switch request.url?.path {
            case "/api/config": return .json(200, .object(["terminal": .object(["backend": .string("ssh")])]))
            case "/api/fs/list": return Self.listing(context.cwd + "/reports", [("ridge.html", false)])
            default: return nil
            }
        }
        await XCTAssertThrowsErrorAsync(try await reopened.confirmMention(report), BotArtifactFailure.unavailable,
                                        "An SSH file has no local reference")
    }

    func testMissingSessionBackendCannotExposeHostFilesFromASandbox() async {
        let client = Self.client(context: Self.context(terminalBackend: nil)) { request in
            request.url?.path == "/api/config" ? .json(200, .object(["terminal": .object(["backend": .string("docker")])])) : nil
        }
        await XCTAssertThrowsErrorAsync(try await client.directoryList(path: FileTree.rootPath),
                                        BotArtifactFailure.unavailable, "A sandbox can have the same folder name as the dashboard host")
        await XCTAssertThrowsErrorAsync(try await client.file(path: "Notes/result.txt"),
                                        BotArtifactFailure.unavailable, "A search hit can open before the root listing finishes")
        XCTAssertTrue(Self.fileRequests.isEmpty)
    }

    func testProfileSwitchCannotOpenTheLocalNamesakeOfAnSSHFile() async throws {
        var backend = "ssh"
        let client = Self.client(context: Self.context(terminalBackend: nil)) { request in
            switch request.url?.path {
            case "/api/config": return .json(200, .object(["terminal": .object(["backend": .string(backend)])]))
            case "/api/fs/list": return Self.listing(Self.cwd, [("report.txt", false)])
            case "/api/fs/download": return .body(200, Data("local copy".utf8))
            default: return nil
            }
        }
        let listing = try await client.directoryList(path: FileTree.rootPath)
        let path = try XCTUnwrap(listing.entries?.first?.path)
        HermesHostFixture.script { backend = "local" }

        await XCTAssertThrowsErrorAsync(try await client.rawFileData(path: path),
                                        BotArtifactFailure.unavailable, "The selected row belongs to the SSH workspace")
        XCTAssertEqual(HermesHostFixture.count("/api/fs/download"), 0)
    }

    func testAListingComposesTheHostPathAndBuildsChildPathsFromNames() async throws {
        let client = Self.client { request in
            guard request.url?.path == "/api/fs/list" else { return nil }
            return Self.listing(Self.queryPath(request) ?? "", [("src", true), ("a+b.txt", false)])
        }

        let root = try await client.directoryList(path: FileTree.rootPath)
        let nested = try await client.directoryList(path: "src/c++")

        XCTAssertEqual(Self.fileRequests.map(Self.queryPath), [Self.cwd, Self.cwd + "/src/c++"])
        XCTAssertEqual(root.entries?.map(\.path), ["src", "a+b.txt"])
        XCTAssertEqual(root.entries?.map(\.isBrowsableDirectory), [true, false])
        XCTAssertEqual(nested.entries?.map(\.path), ["src/c++/src", "src/c++/a+b.txt"])
    }

    func testAnUnreadableFolderThrowsItsCode() async throws {
        let codes = ["ENOENT": true, "ENOTDIR": true, "EACCES": false]
        for (code, isMissing) in codes {
            let client = Self.client { request in
                request.url?.path == "/api/fs/list" ? .json(200, .object(["entries": .array([]), "error": .string(code)])) : nil
            }
            do {
                _ = try await client.directoryList(path: FileTree.rootPath)
                XCTFail("Expected \(code) to fail the listing")
            } catch let failure as WorkspaceFolderReadFailure {
                XCTAssertEqual(failure.code, code)
                XCTAssertEqual(failure.isMissing, isMissing, code)
            }
        }
    }

    func testAPathTheHermesHostWouldTrimNeverRequestsTheUnspacedSibling() async throws {
        let client = Self.client { _ in .body(200, Data("wrong sibling".utf8)) }
        await XCTAssertThrowsErrorAsync(try await client.file(path: "report.txt "),
                                        BotArtifactFailure.unavailable, "The host can return report.txt for this selection")
        await XCTAssertThrowsErrorAsync(try await client.rawFileData(path: "report.txt\u{1F}"),
                                        BotArtifactFailure.unavailable, "Python also strips the ASCII unit separator")
        XCTAssertTrue(Self.fileRequests.isEmpty)
        XCTAssertEqual(try HermesWorkspaceFileClient.hostPath(" draft/ report.txt", in: Self.cwd),
                       Self.cwd + "/ draft/ report.txt")
    }

    func testAPathOutsideTheFolderIsRefusedBeforeAnyRequest() async {
        let client = Self.client { _ in .json(200, .object(["entries": .array([])])) }

        for path in ["/etc", "../outside", "src/../../outside", "~/.ssh", "", "/", "./", "src/..\u{0}"] {
            await XCTAssertThrowsErrorAsync(try await client.directoryList(path: path), BotArtifactFailure.invalidReference, path.debugDescription)
            await XCTAssertThrowsErrorAsync(try await client.rawFileData(path: path), BotArtifactFailure.invalidReference, path.debugDescription)
        }
        XCTAssertEqual(Self.fileRequests.count, 0)
    }

    func testATruncatedFileKeepsItsTextAndRelativePath() async throws {
        let client = Self.client { request in
            request.url?.path == "/api/fs/read-text" ? .json(200, .object([
                "text": .string("let a = 1\nlet b = 2\n"), "binary": .bool(false), "truncated": .bool(true),
                "byteSize": .number(900_000), "language": .string("swift"), "mimeType": .string("text/x-swift"),
                "path": .string("/private" + Self.cwd + "/Sources/App.swift")
            ])) : nil
        }

        let file = try await client.file(path: "Sources/App.swift")

        XCTAssertEqual(Self.fileRequests.map(Self.queryPath), [Self.cwd + "/Sources/App.swift"])
        XCTAssertEqual(file.content, "let a = 1\nlet b = 2\n")
        XCTAssertEqual(file.path, "Sources/App.swift")
        XCTAssertEqual(file.language, "swift")
        XCTAssertEqual(file.size, 900_000)
        XCTAssertNil(file.lines)
        XCTAssertTrue(file.isTruncated)
        XCTAssertFalse(file.isBinary)
    }

    func testABinaryFileHasNoTextAndAWholeFileCountsLines() async throws {
        let client = Self.client { request in
            guard request.url?.path == "/api/fs/read-text" else { return nil }
            let binary = Self.queryPath(request)?.hasSuffix(".bin") == true
            return .json(200, .object([
                "text": .string(binary ? "\u{FFFD}\u{FFFD}" : "one\ntwo\nthree"), "binary": .bool(binary),
                "truncated": .bool(false), "byteSize": .number(13), "language": .string("text")
            ]))
        }

        let binary = try await client.file(path: "blob.bin")
        let text = try await client.file(path: "notes.txt")

        XCTAssertTrue(binary.isBinary)
        XCTAssertNil(binary.content)
        XCTAssertEqual(text.content, "one\ntwo\nthree")
        XCTAssertEqual(text.lines, 3)
        XCTAssertFalse(text.isTruncated)
    }

    func testALineCountIgnoresAFinalNewline() {
        let counts = ["": 0, "one": 1, "one\n": 1, "one\ntwo\nthree\n": 3, "one\r\ntwo\r\n": 2, "one\r\ntwo": 2, "\n": 1]
        for (text, lines) in counts {
            XCTAssertEqual(HermesWorkspaceFileClient.lineCount(text), lines, text.debugDescription)
        }
    }

    func testExportDownloadsTheFileRatherThanItsPreviewText() async throws {
        let client = Self.client { request in
            switch request.url?.path {
            case "/api/fs/read-text": .json(200, .object([
                "text": .string("caf\u{FFFD}\n"), "binary": .bool(false), "truncated": .bool(false), "byteSize": .number(5)
            ]))
            case "/api/fs/download": .json(200, .string("original bytes"))
            default: nil
            }
        }
        let viewModel = FilePreviewViewModel(files: client, path: "notes.txt")

        await viewModel.load()
        let export = try await viewModel.exportPayload()

        XCTAssertEqual(export.data, Data(#""original bytes""#.utf8))
        XCTAssertEqual(Self.fileRequests.map { $0.url?.path }, ["/api/fs/read-text", "/api/fs/download"])
        XCTAssertEqual(Self.fileRequests.last.flatMap(Self.queryPath), Self.cwd + "/notes.txt")
    }

    func testASymlinkedFolderOpensAsNoPreview() async {
        let client = Self.client { request in
            request.url?.path.hasPrefix("/api/fs/") == true
                ? .json(400, .object(["detail": .string("Path points to a directory")])) : nil
        }
        for (path, route) in [("linked-src", "/api/fs/read-text"), ("linked.png", "/api/fs/download"),
                              ("linked.pdf", "/api/fs/download")] {
            let viewModel = FilePreviewViewModel(files: client, path: path)

            await viewModel.load()

            XCTAssertEqual(Self.fileRequests.last?.url?.path, route, path)
            XCTAssertNil(viewModel.errorMessage, path)
            guard case let .unavailable(message) = viewModel.preview else {
                XCTFail("Expected No Preview for \(path), got \(String(describing: viewModel.preview))")
                continue
            }
            XCTAssertEqual(message, "Preview is not available for this file type.", path)
        }
    }

    func testAnEmptyFileExportsZeroBytes() async throws {
        let client = Self.client { request in
            switch request.url?.path {
            case "/api/fs/read-text": .json(200, .object([
                "text": .string(""), "binary": .bool(false), "truncated": .bool(false), "byteSize": .number(0)
            ]))
            case "/api/fs/download": .body(200, Data())
            default: nil
            }
        }
        let viewModel = FilePreviewViewModel(files: client, path: "notes.txt")

        await viewModel.load()
        let export = try await viewModel.exportPayload()

        XCTAssertEqual(export.data, Data())
        XCTAssertEqual(Self.fileRequests.map { $0.url?.path }, ["/api/fs/read-text", "/api/fs/download"])
        await XCTAssertThrowsErrorAsync(try await client.mediaData(path: "/tmp/empty.png"),
                                        BotArtifactFailure.unavailable, "Expected an empty MEDIA download to fail")
    }

    func testChatOutputsExportWholeFilesWhenPreviewsRejectTheirSize() async throws {
        let context = Self.context(terminalBackend: "docker")
        for (name, bytes) in [("empty.txt", Data()), ("large.csv", Data("a,b,c".utf8))] {
            let path = "/workspace/" + name
            let client = Self.client(context: context, previewLimit: 3) { request in
                request.url?.path == "/api/fs/download" ? .body(200, bytes) : nil
            }
            let model = BotArtifactPreviewModel()
            await model.load(name: name) { try await client.mediaData(path: path) }
            XCTAssertNotNil(model.errorMessage)

            let original = try await model.prepareExport {
                try await client.mediaExportFile(path: path, name: name)
            }

            XCTAssertEqual(try Data(contentsOf: original.file.url), bytes)
            XCTAssertEqual(original.filename, name)
            XCTAssertNil(model.fileURL)
            let query = try XCTUnwrap(Self.fileRequests.last.flatMap(Self.query))
            XCTAssertTrue(query.contains(URLQueryItem(name: "session_id", value: context.storedKey)))
        }
    }

    func testOnlyAnUnexplainedRefusalBlamesTheProxy() async {
        func failures(_ client: HermesWorkspaceFileClient) async -> (read: Error?, download: Error?) {
            var read: Error?, download: Error?
            do { _ = try await client.file(path: "x") } catch { read = error }
            do { _ = try await client.rawFileData(path: "x") } catch { download = error }
            return (read, download)
        }
        let reason = "Path is outside the managed read boundary"
        let explained = await failures(Self.client { request in
            request.url?.path.hasPrefix("/api/fs/") == true ? .json(403, .object(["detail": .string(reason)])) : nil
        })
        XCTAssertEqual(explained.read as? HermesRefusal, HermesRefusal(detail: reason))
        XCTAssertEqual(explained.download as? BotArtifactFailure, .unavailable)

        let unexplained = await failures(Self.client { request in
            request.url?.path.hasPrefix("/api/fs/") == true ? .json(403, .object([:])) : nil
        })
        XCTAssertEqual(unexplained.read as? BotFailure, .rejected(403))
        XCTAssertEqual(unexplained.download as? BotFailure, .rejected(403))
    }

    func testARefusalThatNamesAHostPathIsNotShown() async {
        let details = [
            "File not found": "The server rejected the request: File not found",
            "[Errno 63] File name too long: '\(Self.cwd)/x'": BotArtifactFailure.unavailable.localizedDescription
        ]
        for (detail, shown) in details {
            let client = Self.client { request in
                request.url?.path == "/api/fs/read-text" ? .json(404, .object(["detail": .string(detail)])) : nil
            }
            do {
                _ = try await client.file(path: "x")
                XCTFail("Expected the read to fail")
            } catch {
                XCTAssertEqual(error.localizedDescription, shown)
                XCTAssertFalse(error.localizedDescription.contains(Self.cwd))
            }
        }
    }

    func testFileDownloadsSendTheHostPathAndMediaKeepsTheStoredKey() async throws {
        let client = Self.client { request in
            request.url?.path == "/api/fs/download" ? .json(200, .string("bytes")) : nil
        }

        let file = try await client.rawFileData(path: "out/a+b.png")
        let preview = try await client.rawFilePreviewData(path: "out/a+b.png")
        let media = try await client.mediaData(path: "/tmp/hermes/screenshot.png")

        XCTAssertEqual(file, Data(#""bytes""#.utf8))
        XCTAssertEqual(preview, Data(#""bytes""#.utf8))
        XCTAssertEqual(media, Data(#""bytes""#.utf8))
        let fileQuery = [URLQueryItem(name: "path", value: Self.cwd + "/out/a+b.png"), URLQueryItem(name: "profile", value: "research")]
        XCTAssertEqual(Self.fileRequests.map(Self.query), [
            fileQuery, fileQuery,
            [URLQueryItem(name: "path", value: "/tmp/hermes/screenshot.png"), URLQueryItem(name: "profile", value: "research"),
             URLQueryItem(name: "session_id", value: "20261008_101500_abc123")]
        ])
        XCTAssertTrue(Self.fileRequests.first?.url?.query(percentEncoded: true)?.contains("a%2Bb.png") == true)
    }

    func testOnlyPreviewDownloadsStopAtTheCap() async throws {
        let client = Self.client(previewLimit: 4) { request in
            request.url?.path == "/api/fs/download" ? .body(200, Data(count: 5)) : nil
        }

        let export = try await client.rawFileData(path: "archive.zip")
        XCTAssertEqual(export.count, 5)
        await XCTAssertThrowsErrorAsync(try await client.imagePreviewData(path: "huge.png"),
                                        BotArtifactFailure.tooLarge, "Expected an image preview past the cap to stop")
    }

    func testTheScopeSeparatesServerProfileSessionAndFolder() {
        let http = HermesConnection(connection: Self.record, configuration: .ephemeral)
        let base = Self.context()
        let contexts = [
            base,
            Self.context(server: URL(string: "https://other.example")!),
            Self.context(profile: "default"),
            Self.context(storedKey: "20261008_101600_def456"),
            Self.context(cwd: "/Users/agent/projects/other")
        ]

        let scopes = Set(contexts.map { HermesWorkspaceFileClient(context: $0, http: http).scope })

        XCTAssertEqual(scopes.count, contexts.count)
        XCTAssertEqual(HermesWorkspaceFileClient(context: base, http: http).scope,
                       HermesWorkspaceFileClient(context: Self.context(), http: http).scope)
    }

    nonisolated static let cwd = "/Users/agent/projects/app"
    nonisolated private static let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                                          username: "user", password: "secret")

    nonisolated static func context(server: URL = URL(string: "https://webui.example")!, profile: String = "research",
                        storedKey: String = "20261008_101500_abc123", cwd: String = cwd,
                        terminalBackend: String? = "local") -> HermesWorkspaceContext {
        HermesWorkspaceContext(server: server, profile: profile, storedKey: storedKey, cwd: cwd, terminalBackend: terminalBackend)
    }

    static func client(context: HermesWorkspaceContext = context(), previewLimit: Int = BotArtifactBuffer.maximumBytes,
                       _ script: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> HermesWorkspaceFileClient {
        let configuration = HermesHostFixture.configuration { request in
            if request.url?.path == "/api/config", context.isLocal {
                return .json(200, .object(["terminal": .object(["backend": .string("local")])]))
            }
            return script(request)
        }
        return HermesWorkspaceFileClient(context: context, http: HermesConnection(connection: record, configuration: configuration),
                                         previewLimit: previewLimit)
    }

    nonisolated static func listing(_ directory: String, _ entries: [(String, Bool)]) -> HermesHostFixture.Reply {
        .json(200, .object(["entries": .array(entries.map { name, isDirectory in
            .object(["name": .string(name), "path": .string("/private\(directory)/\(name)"), "isDirectory": .bool(isDirectory)])
        })]))
    }

    static var fileRequests: [URLRequest] {
        HermesHostFixture.requests.filter { $0.url?.path.hasPrefix("/api/fs/") == true }
    }

    nonisolated static func queryPath(_ request: URLRequest) -> String? {
        query(request)?.first { $0.name == "path" }?.value
    }

    nonisolated private static func query(_ request: URLRequest) -> [URLQueryItem]? {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
    }
}
