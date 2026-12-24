import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class ContractReadinessTests: XCTestCase {
    func testEndpointContractMatrixMatchesPinnedUpstreamPaths() throws {
        let contracts: [EndpointContract] = [
            .init(name: "health", endpoint: .health, path: "/health"),
            .init(name: "auth status", endpoint: .authStatus, path: "/api/auth/status"),
            .init(name: "login", endpoint: .login, path: "/api/auth/login"),
            .init(name: "logout", endpoint: .logout, path: "/api/auth/logout"),
            .init(name: "sessions", endpoint: .sessions(), path: "/api/sessions"),
            .init(
                name: "sessions including archived",
                endpoint: .sessions(includeArchived: true, archivedLimit: 3),
                path: "/api/sessions",
                query: ["include_archived": "1", "archived_limit": "3"]
            ),
            .init(
                name: "sessions including archived without limit",
                endpoint: .sessions(includeArchived: true),
                path: "/api/sessions",
                query: ["include_archived": "1"]
            ),
            .init(
                name: "session search",
                endpoint: .sessionsSearch(query: "billing plan", content: true, depth: 5),
                path: "/api/sessions/search",
                query: ["q": "billing plan", "content": "1", "depth": "5"]
            ),
            .init(
                name: "session detail",
                endpoint: .session(id: "session-123", includeMessages: true, messageLimit: 50, messageBefore: 100),
                path: "/api/session",
                query: ["session_id": "session-123", "messages": "1", "msg_limit": "50", "msg_before": "100"]
            ),
            .init(
                name: "session detail cold load expand_renderable",
                endpoint: .session(id: "session-123", includeMessages: true, messageLimit: 50, messageBefore: nil, expandRenderable: true),
                path: "/api/session",
                query: ["session_id": "session-123", "messages": "1", "msg_limit": "50", "expand_renderable": "1"]
            ),
            .init(
                name: "session status",
                endpoint: .sessionStatus(id: "session-123"),
                path: "/api/session/status",
                query: ["session_id": "session-123"]
            ),
            .init(name: "import external session", endpoint: .importCLISession, path: "/api/session/import_cli"),
            .init(name: "new session", endpoint: .newSession, path: "/api/session/new"),
            .init(name: "rename session", endpoint: .renameSession, path: "/api/session/rename"),
            .init(name: "delete session", endpoint: .deleteSession, path: "/api/session/delete"),
            .init(name: "pin session", endpoint: .pinSession, path: "/api/session/pin"),
            .init(name: "archive session", endpoint: .archiveSession, path: "/api/session/archive"),
            .init(name: "branch session", endpoint: .branchSession, path: "/api/session/branch"),
            .init(name: "compress session", endpoint: .compressSession, path: "/api/session/compress"),
            .init(name: "clear session", endpoint: .clearSession, path: "/api/session/clear"),
            .init(name: "undo session", endpoint: .undoSession, path: "/api/session/undo"),
            .init(name: "retry session", endpoint: .retrySession, path: "/api/session/retry"),
            .init(name: "truncate session", endpoint: .truncateSession, path: "/api/session/truncate"),
            .init(name: "update session", endpoint: .updateSession, path: "/api/session/update"),
            .init(name: "move session", endpoint: .moveSession, path: "/api/session/move"),
            .init(
                name: "session yolo",
                endpoint: .sessionYolo(sessionID: "session-123"),
                path: "/api/session/yolo",
                query: ["session_id": "session-123"]
            ),
            .init(name: "projects", endpoint: .projects, path: "/api/projects"),
            .init(name: "create project", endpoint: .createProject, path: "/api/projects/create"),
            .init(name: "rename project", endpoint: .renameProject, path: "/api/projects/rename"),
            .init(name: "delete project", endpoint: .deleteProject, path: "/api/projects/delete"),
            .init(name: "chat start", endpoint: .chatStart, path: "/api/chat/start"),
            .init(
                name: "chat stream",
                endpoint: .chatStream(streamID: "stream-123"),
                path: "/api/chat/stream",
                query: ["stream_id": "stream-123"]
            ),
            .init(
                name: "chat stream replay",
                endpoint: .chatStream(streamID: "stream-123", replayAfterSeq: 4),
                path: "/api/chat/stream",
                query: ["stream_id": "stream-123", "replay": "1", "after_seq": "4"]
            ),
            .init(
                name: "chat cancel",
                endpoint: .chatCancel(streamID: "stream-123"),
                path: "/api/chat/cancel",
                query: ["stream_id": "stream-123"]
            ),
            .init(
                name: "chat stream status",
                endpoint: .chatStreamStatus(streamID: "stream-123"),
                path: "/api/chat/stream/status",
                query: ["stream_id": "stream-123"]
            ),
            .init(name: "chat steer", endpoint: .chatSteer, path: "/api/chat/steer"),
            .init(name: "goal", endpoint: .submitGoal, path: "/api/goal"),
            .init(
                name: "approval pending",
                endpoint: .approvalPending(sessionID: "session-123"),
                path: "/api/approval/pending",
                query: ["session_id": "session-123"]
            ),
            .init(
                name: "approval stream",
                endpoint: .approvalStream(sessionID: "session-123"),
                path: "/api/approval/stream",
                query: ["session_id": "session-123"]
            ),
            .init(name: "approval respond", endpoint: .approvalRespond, path: "/api/approval/respond"),
            .init(
                name: "clarification pending",
                endpoint: .clarifyPending(sessionID: "session-123"),
                path: "/api/clarify/pending",
                query: ["session_id": "session-123"]
            ),
            .init(
                name: "clarification stream",
                endpoint: .clarifyStream(sessionID: "session-123"),
                path: "/api/clarify/stream",
                query: ["session_id": "session-123"]
            ),
            .init(name: "clarification respond", endpoint: .clarifyRespond, path: "/api/clarify/respond"),
            .init(name: "btw", endpoint: .btw, path: "/api/btw"),
            .init(name: "background", endpoint: .background, path: "/api/background"),
            .init(
                name: "background status",
                endpoint: .backgroundStatus(sessionID: "session-123"),
                path: "/api/background/status",
                query: ["session_id": "session-123"]
            ),
            .init(name: "workspaces", endpoint: .workspaces, path: "/api/workspaces"),
            .init(
                name: "workspace suggestions",
                endpoint: .workspaceSuggestions(prefix: "/Users/uzair"),
                path: "/api/workspaces/suggest",
                query: ["prefix": "/Users/uzair"]
            ),
            .init(name: "workspace add", endpoint: .workspaceAdd, path: "/api/workspaces/add"),
            .init(name: "workspace remove", endpoint: .workspaceRemove, path: "/api/workspaces/remove"),
            .init(name: "workspace rename", endpoint: .workspaceRename, path: "/api/workspaces/rename"),
            .init(name: "workspace reorder", endpoint: .workspaceReorder, path: "/api/workspaces/reorder"),
            .init(
                name: "directory list root",
                endpoint: .directoryList(sessionID: "session-123", path: nil),
                path: "/api/list",
                query: ["session_id": "session-123"]
            ),
            .init(
                name: "directory list nested",
                endpoint: .directoryList(sessionID: "session-123", path: "Sources/App.swift"),
                path: "/api/list",
                query: ["session_id": "session-123", "path": "Sources/App.swift"]
            ),
            .init(
                name: "file",
                endpoint: .file(sessionID: "session-123", path: "Sources/App.swift"),
                path: "/api/file",
                query: ["session_id": "session-123", "path": "Sources/App.swift"]
            ),
            .init(
                name: "raw file",
                endpoint: .rawFile(sessionID: "session-123", path: "Assets/icon.png"),
                path: "/api/file/raw",
                query: ["session_id": "session-123", "path": "Assets/icon.png"]
            ),
            .init(
                name: "media",
                endpoint: .media(sessionID: "session-123", path: "Assets/icon.png"),
                path: "/api/media",
                query: ["session_id": "session-123", "path": "Assets/icon.png"]
            ),
            .init(name: "models", endpoint: .models, path: "/api/models"),
            .init(name: "models live", endpoint: .modelsLive, path: "/api/models/live"),
            .init(name: "commands", endpoint: .commands, path: "/api/commands"),
            .init(name: "default model", endpoint: .defaultModel, path: "/api/default-model"),
            .init(name: "reasoning", endpoint: .reasoning(), path: "/api/reasoning"),
            .init(
                name: "reasoning scoped to model",
                endpoint: .reasoning(model: "gpt-5.4", provider: "openai"),
                path: "/api/reasoning",
                query: ["model": "gpt-5.4", "provider": "openai"]
            ),
            .init(name: "personalities", endpoint: .personalities, path: "/api/personalities"),
            .init(name: "set personality", endpoint: .setPersonality, path: "/api/personality/set"),
            .init(name: "profiles", endpoint: .profiles, path: "/api/profiles"),
            .init(name: "switch profile", endpoint: .switchProfile, path: "/api/profile/switch"),
            .init(name: "create profile", endpoint: .createProfile, path: "/api/profile/create"),
            .init(name: "providers", endpoint: .providers, path: "/api/providers"),
            .init(name: "settings", endpoint: .settings, path: "/api/settings"),
            .init(
                name: "insights",
                endpoint: .insights(days: 30),
                path: "/api/insights",
                query: ["days": "30"]
            ),
            .init(name: "crons", endpoint: .crons, path: "/api/crons"),
            .init(name: "cron create", endpoint: .cronCreate, path: "/api/crons/create"),
            .init(name: "cron update", endpoint: .cronUpdate, path: "/api/crons/update"),
            .init(name: "cron delete", endpoint: .cronDelete, path: "/api/crons/delete"),
            .init(name: "cron run", endpoint: .cronRun, path: "/api/crons/run"),
            .init(
                name: "cron run detail",
                endpoint: .cronRunDetail(jobID: "job-123", filename: "2026-09-03T07-00-00.md"),
                path: "/api/crons/run",
                query: ["job_id": "job-123", "filename": "2026-09-03T07-00-00.md"]
            ),
            .init(
                name: "cron history",
                endpoint: .cronHistory(jobID: "job-123", offset: 50, limit: 50),
                path: "/api/crons/history",
                query: ["job_id": "job-123", "offset": "50", "limit": "50"]
            ),
            .init(name: "cron pause", endpoint: .cronPause, path: "/api/crons/pause"),
            .init(name: "cron resume", endpoint: .cronResume, path: "/api/crons/resume"),
            .init(name: "cron status", endpoint: .cronStatus, path: "/api/crons/status"),
            .init(
                name: "cron output",
                endpoint: .cronOutput(jobID: "job-123", limit: 5),
                path: "/api/crons/output",
                query: ["job_id": "job-123", "limit": "5"]
            ),
            .init(
                name: "cron delivery options",
                endpoint: .cronDeliveryOptions,
                path: "/api/crons/delivery-options"
            ),
            .init(name: "cron recent", endpoint: .cronRecent, path: "/api/crons/recent"),
            .init(name: "memory", endpoint: .memory, path: "/api/memory"),
            .init(name: "memory write", endpoint: .memoryWrite, path: "/api/memory/write"),
            .init(name: "skills", endpoint: .skills, path: "/api/skills"),
            .init(
                name: "skill content",
                endpoint: .skillContent(name: "swiftui-ui-patterns", file: nil),
                path: "/api/skills/content",
                query: ["name": "swiftui-ui-patterns"]
            ),
            .init(
                name: "skill linked file",
                endpoint: .skillContent(name: "swiftui-ui-patterns", file: "references/navigation.md"),
                path: "/api/skills/content",
                query: ["name": "swiftui-ui-patterns", "file": "references/navigation.md"]
            ),
            .init(name: "upload", endpoint: .upload, path: "/api/upload")
        ]

        let baseURL = URL(string: "https://example.test")!

        for contract in contracts {
            let url = contract.endpoint.url(relativeTo: baseURL)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false), contract.name)

            XCTAssertEqual(components.path, contract.path, contract.name)
            XCTAssertEqual(queryDictionary(from: components), contract.query, contract.name)
        }
    }

    func testQueryValuesEscapePlus() throws {
        let url = Endpoint.file(sessionID: "s1", path: "src/C++ notes/a+b.md")
            .url(relativeTo: URL(string: "https://example.test")!)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)

        XCTAssertFalse(query.contains("+"))
        XCTAssertTrue(query.contains("path=src/C%2B%2B%20notes/a%2Bb.md"))
    }

    func testJSONPostRequestsOmitBrowserCSRFHeaders() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session/pin")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

            return apiTestJSONResponse("""
            {
              "ok": true,
              "session": {
                "session_id": "abc123",
                "pinned": true
              }
            }
            """, for: request)
        }

        let response = try await client.pinSession(id: "abc123", pinned: true)

        XCTAssertEqual(response.ok, true)
    }

    private func makeClient(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> APIClient {
        MockURLProtocol.requestHandler = handler

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        return APIClient(baseURL: URL(string: "https://example.test")!, session: session)
    }

    private func queryDictionary(from components: URLComponents) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
}

private struct EndpointContract {
    let name: String
    let endpoint: Endpoint
    let path: String
    let query: [String: String]

    init(name: String, endpoint: Endpoint, path: String, query: [String: String] = [:]) {
        self.name = name
        self.endpoint = endpoint
        self.path = path
        self.query = query
    }
}
