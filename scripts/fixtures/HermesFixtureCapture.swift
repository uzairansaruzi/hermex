import Foundation

@main
struct HermesFixtureCapture {
    static let title = "hermex-fixture-capture"

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            guard let root = arguments.first else { throw Failure("usage: HermesFixtureCapture <repo-root> [--local [--gateway]] [--keep-raw <file> | --from-raw <file>]") }
            let options = try Options(Array(arguments.dropFirst()))
            let mode = Mode(local: options.local, gateway: options.gateway)
            let repo = URL(fileURLWithPath: root)
            let pin = try Pin(repo.appendingPathComponent("HERMES_AGENT_TESTED_SHA"))
            var secrets = try Secrets.fromEnvironment()
            let raw: JSON
            if let source = options.fromRaw {
                raw = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: source))
            } else {
                (raw, secrets.ticket) = try await Capture(secrets: secrets, pin: pin, mode: mode).run()
                if let keep = options.keepRaw {
                    try writePrivately(encode(raw), to: keep)
                    print("Kept the unsanitized capture at \(keep.path); move it to the Trash when done.")
                }
            }
            let files = try Sanitizer.fixtures(raw: raw, pin: pin, mode: mode)
            try LeakCheck.verify(files, raw: raw, secrets: secrets, mode: mode)
            let directory = repo.appendingPathComponent("HermesMobileTests/Fixtures/HermesAgent")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (name, data) in files { try data.write(to: directory.appendingPathComponent(name), options: .atomic) }
            print("Wrote \(files.count) fixtures to HermesMobileTests/Fixtures/HermesAgent.")
        } catch {
            FileHandle.standardError.write(Data("capture-hermes-fixtures: \(error)\n".utf8))
            exit(1)
        }
    }

    static func writePrivately(_ data: Data, to file: URL) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { throw Failure("cannot create \(file.path)") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fchmod(descriptor, 0o600) == 0 else { throw Failure("cannot restrict \(file.path)") }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    static func encode(_ value: JSON) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "\\[\n\n *\\]", with: "[]", options: .regularExpression)
            .replacingOccurrences(of: "\\{\n\n *\\}", with: "{}", options: .regularExpression)
        return Data((text + "\n").utf8)
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Options {
    var local = false
    var gateway = false
    var keepRaw: URL?
    var fromRaw: URL?
    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            if flag == "--local" { local = true; continue }
            if flag == "--gateway" { gateway = true; continue }
            guard let value = rest.popFirst() else { throw Failure("\(flag) needs a file") }
            switch flag {
            case "--keep-raw": keepRaw = URL(fileURLWithPath: value)
            case "--from-raw": fromRaw = URL(fileURLWithPath: value)
            default: throw Failure("unknown option \(flag)")
            }
        }
        if keepRaw != nil, fromRaw != nil { throw Failure("--keep-raw and --from-raw are exclusive") }
        if gateway, !local { throw Failure("--gateway records scripts/local-hermes --gateway, so it needs --local") }
    }
}

struct Mode {
    let local: Bool
    var gateway = false
    var profile: String { local ? "default" : "hermex-fixtures" }
    static let sibling = "fixtures-sibling"
    var prompt: String { local ? "Run the quick check." : "Reply with exactly: ok. Do not use tools." }
    var keptStrings: Set<String> {
        if gateway {
            return Sanitizer.keptStrings.union(["replay_epoch", "epoch", "subscription_id", "admission_id", "prompt_id",
                                                "kind", "choices", "command", "submission_id", "input_id", "outcome",
                                                "reason", "message", "question", "description", "operation",
                                                "branched_session_id", "deleted_ids", "headline", "key", "value", "scope",
                                                "provider", "controls", "detail", "field"])
        }
        return local ? Sanitizer.keptStrings.union(["command", "description", "choices", "name", "request_id"]) : Sanitizer.keptStrings
    }
}

struct Pin {
    let sha: String
    let release: String
    init(_ file: URL) throws {
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        guard lines.count >= 2 else { throw Failure("HERMES_AGENT_TESTED_SHA needs a commit and a release line") }
        sha = lines[0]; release = lines[1]
    }
}

struct Secrets {
    let address: URL
    let host: String
    let username: String
    let password: String
    var ticket: String?

    static func fromEnvironment() throws -> Secrets {
        let env = ProcessInfo.processInfo.environment
        guard let text = env["HERMEX_CAPTURE_ADDRESS"], let address = URL(string: text), let host = address.host,
              let username = env["HERMEX_CAPTURE_USERNAME"], !username.isEmpty,
              let password = env["HERMEX_CAPTURE_PASSWORD"], !password.isEmpty
        else { throw Failure("missing hermex-bot credentials; see the header of scripts/capture-hermes-fixtures") }
        return Secrets(address: address, host: host, username: username, password: password)
    }
}

indirect enum JSON: Codable, Equatable {
    case object([String: JSON]), array([JSON]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v):
            if let whole = Int64(exactly: v) { try c.encode(whole) } else { try c.encode(v) }
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    subscript(_ key: String) -> JSON { if case .object(let v) = self { return v[key] ?? .null }; return .null }
    var text: String? { if case .string(let v) = self { return v }; return nil }
    var list: [JSON]? { if case .array(let v) = self { return v }; return nil }
    var fields: [String: JSON]? { if case .object(let v) = self { return v }; return nil }
    var flag: Bool? { if case .bool(let v) = self { return v }; return nil }
    var integer: Int? { if case .number(let v) = self { return Int(exactly: v) }; return nil }
}

final class Capture {
    private let secrets: Secrets
    private let pin: Pin
    private let mode: Mode
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private(set) var frames: [JSON] = []
    private var nextID = 0
    private(set) var readyPayload = JSON.null
    private var canonical: Bool { readyPayload["session_authority"].flag == true }

    init(secrets: Secrets, pin: Pin, mode: Mode) { self.secrets = secrets; self.pin = pin; self.mode = mode }

    func run() async throws -> (JSON, String) {
        let status = try await http("api/status")
        guard status["version"].text == pin.release else {
            throw Failure("the host reports \(status["version"].text ?? "no version"), the pin is \(pin.release). Update HERMES_AGENT_TESTED_SHA to the host's commit and release first.")
        }
        guard status["auth_required"].flag == true, status["auth_providers"].list?.contains(.string("basic")) == true else {
            throw Failure("the host has no basic auth gate")
        }
        _ = try await http("auth/password-login", body: .object([
            "provider": .string("basic"), "username": .string(secrets.username), "password": .string(secrets.password)
        ]))
        guard try await http("api/auth/me")["provider"].text == "basic" else { throw Failure("unexpected identity provider") }
        defer { socket?.cancel(with: .normalClosure, reason: nil) }
        let ticket = try await openSocket()
        if mode.gateway { return (try await CanonicalCapture(capture: self, mode: mode, status: status).run(), ticket) }
        let profiles = try await call("profiles.list", ["include_sessions": .bool(true)])

        var runtimes: [String] = []
        var stored: String?
        var created: [String: JSON] = ["profile": .string(mode.profile), "hidden": .bool(true), "follow_profile_config": .bool(true)]
        if canonical {
            created["source"] = .string("gui")
            created["request_id"] = .string(UUID().uuidString)
        } else {
            created["title"] = .string(HermesFixtureCapture.title)
            created["close_on_disconnect"] = .bool(true)
        }
        let submission = UUID().uuidString
        do {
            let create = try await call("session.create", created)
            if let runtime = create["session_id"].text { runtimes.append(runtime) }
            stored = create["stored_session_id"].text
            guard let runtime = runtimes.first, let storedID = stored else { throw Failure("session.create returned no ids") }
            print("Disposable session: stored id \(storedID).")
            let firstFrame = frames.count
            var submitted: [String: JSON] = ["session_id": .string(runtime), "text": .string(mode.prompt), "queued": .bool(true)]
            if canonical {
                submitted["profile"] = .string(mode.profile)
                submitted["submission_id"] = .string(submission)
            }
            _ = try await call("prompt.submit", submitted)
            try await waitForSettledTurn(runtime: runtime, from: firstFrame)
            let freshBreakdown = mode.local ? try await reply("session.context_breakdown", ["session_id": .string(runtime)]) : .null
            let visible = try await listed(storedID, includeHidden: false)
            let listedWithHidden = try await listed(storedID, includeHidden: true)
            guard !visible, listedWithHidden else {
                throw Failure("hidden check failed: \(visible ? "listed" : "absent") without include_hidden, \(listedWithHidden ? "listed" : "absent") with it")
            }
            print("Hidden check passed: absent without include_hidden, listed with it.")
            var resumed: [String: JSON] = ["profile": .string(mode.profile), "session_id": .string(storedID)]
            resumed[canonical ? "source" : "close_on_disconnect"] = canonical ? .string("gui") : .bool(false)
            let resume = try await call("session.resume", resumed)
            if let id = resume["session_id"].text, !runtimes.contains(id) { runtimes.append(id) }
            guard resume["running"].flag == false else { throw Failure("session.resume reports the turn still running") }
            let reopenedBreakdown = mode.local
                ? try await reply("session.context_breakdown", ["session_id": resume["session_id"]]) : .null
            let analytics = mode.local ? try await readAnalytics() : .null
            try await cleanUp(runtimes: runtimes, stored: storedID, submission: submission)
            return (.object([
                "status": status, "profiles": profiles, "resume": resume, "runtime_id": .string(runtime), "frames": .array(frames),
                "analytics": analytics, "context_breakdown": .object(["fresh": freshBreakdown, "reopened": reopenedBreakdown]),
                "captured_at": .string(ISO8601DateFormatter().string(from: Date()))
            ]), ticket)
        } catch {
            do {
                if socket?.state != .running { _ = try await openSocket() }
                if canonical, stored == nil { stored = try await call("session.create", created)["stored_session_id"].text }
                try await cleanUp(runtimes: runtimes, stored: stored, submission: submission)
            } catch let cleanup {
                throw Failure("\(error); cleanup also failed (\(cleanup)). Remove by hand: runtime ids \(runtimes), stored id \(stored ?? "none")")
            }
            throw error
        }
    }

    private func readAnalytics() async throws -> JSON {
        let query = [URLQueryItem(name: "days", value: "30"), URLQueryItem(name: "profile", value: mode.profile)]
        return .object([
            "usage": try await http("api/analytics/usage", query: query),
            "models": try await http("api/analytics/models", query: query),
            "insights": try await call("insights.get", ["days": .number(30), "profile": .string(mode.profile)])
        ])
    }

    func openSocket() async throws -> String {
        guard let ticket = try await http("api/auth/ws-ticket", body: .object([:]))["ticket"].text, !ticket.isEmpty else {
            throw Failure("no socket ticket")
        }
        var parts = URLComponents(url: secrets.address.appendingPathComponent("api/ws"), resolvingAgainstBaseURL: false)!
        parts.scheme = secrets.address.scheme == "https" ? "wss" : "ws"
        let task = session.webSocketTask(with: parts.url!, protocols: ["hermes-gateway-v1", "hermes-gateway-ticket." + ticket])
        task.maximumMessageSize = 16 * 1024 * 1024
        socket?.cancel(with: .normalClosure, reason: nil)
        task.resume()
        socket = task
        let ready = try await receive(timeout: 30)
        guard ready["params"]["type"].text == "gateway.ready" else { throw Failure("the socket did not open with gateway.ready") }
        readyPayload = ready["params"]["payload"]
        _ = try await call("client.capabilities", ["server_requests": .bool(true)])
        return ticket
    }

    private func cleanUp(runtimes: [String], stored: String?, submission: String) async throws {
        if canonical { try await deleteCanonical(stored, submission: submission) } else { try await deleteLegacy(runtimes: runtimes, stored: stored) }
        guard let stored else { return }
        guard try await !listed(stored, includeHidden: true) else { throw Failure("session.list still returns the disposable session") }
        print("Disposable session \(stored) closed and deleted.")
    }

    private func deleteCanonical(_ stored: String?, submission: String) async throws {
        guard let stored else { return }
        let profile = JSON.string(mode.profile), session = JSON.string(stored)
        for attempt in 1...5 {
            let fence = try await reply("session.resume", ["profile": profile, "session_id": session,
                                                           "source": .string("gui"), "omit_messages": .bool(true)])
            if fence["error"]["data"]["reason"].text == "not_found" { return }
            if let code = fence["error"]["code"].integer { throw RPCFailure(method: "session.resume", code: code) }
            let snapshot = fence["result"]
            guard snapshot["session_id"].text == stored else { throw Failure("session.resume answered for another session") }
            if let queued = snapshot["pending"].list?.first(where: { $0["input_id"].text == submission && $0["status"].text == "queued" }) {
                _ = try await reply("prompt.cancel", ["profile": profile, "session_id": session, "admission_id": queued["admission_id"]])
            } else if snapshot["running"].flag == true {
                _ = try await reply("session.interrupt", ["profile": profile, "session_id": session,
                                                          "execution_generation": snapshot["execution_generation"]])
            } else {
                let deleted = try await reply("session.mutate", [
                    "profile": profile, "session_id": session, "request_id": .string(UUID().uuidString),
                    "expected_revision": snapshot["revision"], "expected_generation": snapshot["execution_generation"],
                    "operation": .string("delete"), "payload": .object([:])
                ])
                guard let code = deleted["error"]["code"].integer else { return }
                let retried = ["session_busy", "revision_conflict", "stale_generation"]
                guard attempt < 5, retried.contains(deleted["error"]["data"]["reason"].text ?? "") else {
                    throw RPCFailure(method: "session.mutate", code: code)
                }
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw Failure("the disposable session stayed busy")
    }

    private func deleteLegacy(runtimes: [String], stored: String?) async throws {
        for runtime in runtimes { _ = try await call("session.close", ["session_id": .string(runtime)]) }
        guard let stored else { return }
        for attempt in 1...5 {
            do {
                _ = try await call("session.delete", ["profile": .string(mode.profile), "session_id": .string(stored)])
                break
            } catch let failure as RPCFailure where failure.code == 4007 {
                break
            } catch let failure as RPCFailure where failure.code == 4023 && attempt < 5 {
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func listed(_ stored: String, includeHidden: Bool) async throws -> Bool {
        for scope in canonical ? ["live", "stored"] : [nil] {
            var params: [String: JSON] = ["profile": .string(mode.profile), "include_hidden": .bool(includeHidden)]
            if let scope { params["scope"] = .string(scope) }
            let reply = try await call("session.list", params)
            guard let rows = reply["sessions"].list else { throw Failure("session.list returned no sessions array") }
            if rows.contains(where: { $0["id"].text == stored }) { return true }
        }
        return false
    }

    private func waitForSettledTurn(runtime: String, from start: Int) async throws {
        let deadline = Date().addingTimeInterval(180)
        var index = start
        var completed = false
        var approved: Set<String> = []
        while true {
            while index < frames.count {
                let frame = frames[index]
                let params = frame["params"]
                index += 1
                if mode.local, frame["method"].text == "approval", params["session_id"].text == runtime,
                   let request = params["request_id"].text, approved.insert(request).inserted {
                    _ = try await call("approval.respond", [
                        "session_id": .string(runtime), "request_id": .string(request), "choice": .string("once")
                    ])
                }
                guard frame["method"].text == "event", params["session_id"].text == runtime else { continue }
                if params["type"].text == "message.complete" { completed = true }
                if completed, params["type"].text == "session.info", params["payload"]["running"].flag == false { return }
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw Failure("the turn did not settle within 180 s") }
            frames.append(try await receive(timeout: remaining))
        }
    }

    func http(_ path: String, query: [URLQueryItem] = [], body: JSON? = nil) async throws -> JSON {
        var parts = URLComponents(url: secrets.address.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 20
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("\(path) answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(JSON.self, from: data)
    }

    func refusal(_ path: String, body: JSON, expected: Int) async throws -> JSON {
        var request = URLRequest(url: secrets.address.appendingPathComponent(path))
        request.timeoutInterval = 20
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == expected else { throw Failure("\(path) answered HTTP \(status), not the \(expected) it refuses with") }
        return .object(["status": .number(Double(status)), "body": (try? JSONDecoder().decode(JSON.self, from: data)) ?? .null])
    }

    func call(_ method: String, _ params: [String: JSON]) async throws -> JSON {
        let reply = try await reply(method, params)
        if let code = reply["error"]["code"].integer { throw RPCFailure(method: method, code: code) }
        return reply["result"]
    }

    func reply(_ method: String, _ params: [String: JSON]) async throws -> JSON {
        guard let socket else { throw Failure("no socket") }
        nextID += 1
        let id = nextID
        let frame = JSON.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params)])
        try await socket.send(.string(String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)))
        while true {
            let reply = try await receive(timeout: 30)
            guard reply["id"].integer == id, reply["method"] == .null else { frames.append(reply); continue }
            return reply
        }
    }

    func readFrames(from start: Int, until stop: (JSON) -> Bool) async throws {
        if frames.dropFirst(start).contains(where: stop) { return }
        let deadline = Date().addingTimeInterval(180)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw Failure("the awaited frame did not arrive within 180 s") }
            let frame = try await receive(timeout: remaining)
            frames.append(frame)
            if stop(frame) { return }
        }
    }

    private func receive(timeout: TimeInterval) async throws -> JSON {
        guard let socket else { throw Failure("no socket") }
        return try await withThrowingTaskGroup(of: JSON.self) { group in
            group.addTask {
                let data: Data
                switch try await socket.receive() {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: throw Failure("unknown socket frame")
                }
                return try JSONDecoder().decode(JSON.self, from: data)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                socket.cancel(with: .goingAway, reason: nil)
                throw Failure("the host was silent for \(Int(timeout)) s")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

struct RPCFailure: Error, CustomStringConvertible {
    let method: String
    let code: Int
    var description: String { "\(method) failed with JSON-RPC error \(code)" }
}

enum Sanitizer {
    static let placeholder = "fixture-redacted"
    static let keptStrings: Set<String> = [
        "id", "session_id", "stored_session_id", "session_key", "resolved_id",
        "jsonrpc", "method", "type", "status", "role", "version"
    ]
    static let identities: Set<String> = ["install_id", "installation_id", "authority_gateway_id"]
    static let paths: Set<String> = ["path", "cwd", "hermes_home", "config_path", "env_path", "git_repo_root"]
    static let emptied: Set<String> = ["mcp_servers", "tools", "skills"]

    static func fixtures(raw: JSON, pin: Pin, mode: Mode) throws -> [String: Data] {
        let status = raw["status"]
        guard status["version"].text == pin.release else { throw Failure("the capture is from \(status["version"].text ?? "an unknown release"), the pin is \(pin.release)") }
        if mode.gateway { return try CanonicalCapture.fixtures(raw: raw, pin: pin, mode: mode) }
        guard let runtime = raw["runtime_id"].text, let frames = raw["frames"].list else { throw Failure("the capture has no turn") }
        let turn = try settledTurn(frames, runtime: runtime, mode: mode)
        let stamp: [String: JSON] = [
            "hermes_agent_sha": .string(pin.sha), "version": .string(pin.release),
            "captured_at": .string(raw["captured_at"].text ?? ISO8601DateFormatter().string(from: Date()))
        ]
        if mode.local {
            let file = stamp.merging(["frames": clean(.array(turn), transcript: true, mode: mode)]) { $1 }
            guard let analytics = raw["analytics"].fields else { throw Failure("the capture has no analytics; record it again") }
            let reads = analytics.mapValues { clean($0, transcript: false, mode: mode, keeping: ["day", "provider"]) }
            return [
                "turn-tool-approval-frames.json": try HermesFixtureCapture.encode(.object(file)),
                "analytics.json": try HermesFixtureCapture.encode(.object(stamp.merging(reads) { $1 })),
                "context-breakdown.json": try contextBreakdown(raw, stamp: stamp, mode: mode)
            ]
        }

        var statusFields = status.fields ?? [:]
        for key in ["profiles", "gateway_shared_with"] where statusFields[key]?.list != nil {
            statusFields[key] = .array([.string(mode.profile)])
        }
        if let parked = statusFields["parked_profiles"]?.list {
            statusFields["parked_profiles"] = .array(parked.filter { $0.text == mode.profile })
        }
        if statusFields["gateway_platforms"]?.fields != nil { statusFields["gateway_platforms"] = .object([:]) }

        var roster = raw["profiles"].fields ?? [:]
        let rows = roster["profiles"]?.list?.filter { $0["name"].text == mode.profile } ?? []
        guard rows.count == 1, rows[0]["canonical_session"].fields != nil else {
            throw Failure("profiles.list has no \(mode.profile) row with a canonical_session")
        }
        roster["profiles"] = .array(rows)

        return [
            "manifest.json": try HermesFixtureCapture.encode(.object(stamp)),
            "status.json": try HermesFixtureCapture.encode(clean(.object(statusFields), transcript: false, mode: mode)),
            "profiles-list.json": try HermesFixtureCapture.encode(clean(.object(roster), transcript: false, mode: mode)),
            "session-resume.json": try HermesFixtureCapture.encode(clean(raw["resume"], transcript: true, mode: mode)),
            "turn-frames.json": try HermesFixtureCapture.encode(clean(.array(turn), transcript: true, mode: mode))
        ]
    }

    static func contextBreakdown(_ raw: JSON, stamp: [String: JSON], mode: Mode) throws -> Data {
        guard let reads = raw["context_breakdown"].fields, !reads.isEmpty, reads.values.allSatisfy({ $0 != .null }) else {
            throw Failure("the capture has no context_breakdown; record it again")
        }
        let cleaned = reads.mapValues { clean($0, transcript: false, mode: mode, keeping: ["label", "context_source"]) }
        return try HermesFixtureCapture.encode(.object(stamp.merging(cleaned) { $1 }))
    }

    static func settledTurn(_ frames: [JSON], runtime: String, mode: Mode) throws -> [JSON] {
        var kept: [JSON] = []
        var completed = false
        var approvals = 0
        for frame in frames {
            let params = frame["params"]
            guard params["session_id"].text == runtime else { continue }
            if mode.local, frame["method"].text == "approval", frame["id"] != .null {
                approvals += 1
                kept.append(frame)
                continue
            }
            guard frame["method"].text == "event", frame["id"] == .null else {
                throw Failure("the host sent a \(frame["method"].text ?? "") request during the \(mode.local ? "local" : "canned") turn")
            }
            let type = params["type"].text ?? ""
            let refused = mode.local ? ["clarify."] : ["tool.", "approval.", "clarify."]
            if refused.contains(where: type.hasPrefix) || type.hasSuffix(".request") {
                throw Failure("the \(mode.local ? "local" : "canned") turn emitted \(type); the fixture must not contain it")
            }
            kept.append(frame)
            if type == "message.complete" { completed = true }
            if completed, type == "session.info", params["payload"]["running"].flag == false {
                guard !mode.local || approvals == 1 else { throw Failure("the local turn sent \(approvals) approval requests, not one") }
                return kept
            }
        }
        throw Failure("the capture never settled")
    }

    static func clean(_ value: JSON, key: String? = nil, transcript: Bool, mode: Mode, keeping extra: Set<String> = []) -> JSON {
        if let key, emptied.contains(key) {
            if value.list != nil { return .array([]) }
            if value.fields != nil { return .object([:]) }
        }
        switch value {
        case .object(let fields):
            return .object(fields.reduce(into: [:]) {
                $0[$1.key] = clean($1.value, key: $1.key, transcript: transcript, mode: mode, keeping: extra)
            })
        case .array(let items):
            return .array(items.map { clean($0, key: key, transcript: transcript, mode: mode, keeping: extra) })
        case .string(let text):
            guard let key else { return .string(placeholder) }
            if identities.contains(key) { return .string("fixture-install") }
            if paths.contains(key) { return .string("/fixture/\(key)") }
            if text == mode.profile || (mode.gateway && text == Mode.sibling) || mode.keptStrings.contains(key) || extra.contains(key) || (transcript && key == "text")
                || (key == "auth_providers") { return .string(text) }
            return .string(placeholder)
        default:
            return value
        }
    }
}

enum LeakCheck {
    static func verify(_ files: [String: Data], raw: JSON, secrets: Secrets, mode: Mode) throws {
        let output = files.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        var forbidden = [secrets.host, secrets.username, secrets.password, "/Users/"]
        if let ticket = secrets.ticket { forbidden.append(ticket) }
        for key in Sanitizer.identities { forbidden += values(of: key, in: raw) }
        for path in (raw["profiles"]["profiles"].list ?? []).compactMap({ $0["path"].text }) {
            forbidden.append(path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path)
        }
        for value in forbidden where !value.isEmpty && output.range(of: value, options: .caseInsensitive) != nil {
            throw Failure("a sanitized fixture still contains a secret value; nothing was written")
        }
        let others = (raw["status"]["profiles"].list ?? []).compactMap(\.text).filter { $0 != mode.profile }
        for name in others {
            let word = "(?<![A-Za-z0-9_.-])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z0-9_-])"
            if output.range(of: word, options: .regularExpression) != nil {
                throw Failure("a sanitized fixture names a Profile other than \(mode.profile); nothing was written")
            }
        }
    }

    private static func values(of key: String, in value: JSON) -> [String] {
        switch value {
        case .object(let fields):
            return fields.flatMap { ($0.key == key ? [$0.value.text].compactMap { $0 } : []) + values(of: key, in: $0.value) }
        case .array(let items): return items.flatMap { values(of: key, in: $0) }
        default: return []
        }
    }
}

struct CanonicalCapture {
    let capture: Capture
    let mode: Mode
    let status: JSON

    static let files: [(name: String, key: String)] = [
        ("canonical-status-signed-out.json", "status"), ("canonical-status-signed-in.json", "status_signed_in"),
        ("canonical-refresh-refused.json", "refresh_refused"),
        ("canonical-ready.json", "ready"), ("canonical-create.json", "create"),
        ("canonical-resume-idle.json", "resume_idle"), ("canonical-resume-repeat.json", "resume_repeat"),
        ("canonical-resume-running.json", "resume_running"),
        ("canonical-replay.json", "replay"), ("canonical-replay-epoch-mismatch.json", "replay_epoch_mismatch"),
        ("canonical-replay-gap.json", "replay_gap"), ("canonical-detach.json", "detach"),
        ("canonical-profile-create.json", "profile_create"),
        ("canonical-receipts.json", "receipts"), ("canonical-resume-queued.json", "resume_queued"),
        ("canonical-withdrawn-complete.json", "withdrawn_complete"), ("canonical-stale-generation.json", "stale_generation"),
        ("canonical-second-turn-start.json", "second_turn_start"),
        ("canonical-clarify-lifecycle.json", "clarify_lifecycle"),
        ("canonical-mutations.json", "mutations"), ("canonical-settings.json", "settings"),
        ("canonical-queued-controls.json", "queued_controls")
    ]

    func run() async throws -> JSON {
        var ready = capture.readyPayload.fields ?? [:]
        guard ready["session_authority"]?.flag == true else {
            throw Failure("gateway.ready has no session_authority; start scripts/local-hermes --gateway")
        }
        ready["skin"] = nil
        let socketEpoch = ready["replay_epoch"] ?? .null
        let signedIn = try await capture.http("api/status")
        guard signedIn["install_id"].text?.isEmpty == false, status["install_id"] == .null else {
            throw Failure("the Webapp should name its install only once signed in")
        }
        let refused = try await capture.refusal("auth/native/refresh", body: .object([
            "refresh_token": .string(UUID().uuidString), "provider": .string("basic")
        ]), expected: 401)
        let profile = JSON.string(mode.profile)

        let create = try await capture.call("session.create", ["profile": profile, "source": .string("gui")])
        guard let session = create["session_id"].text else { throw Failure("session.create returned no session_id") }
        print("Canonical session: \(session).")
        func resume() async throws -> JSON {
            try await capture.call("session.resume", ["profile": profile, "session_id": .string(session),
                                                      "source": .string("gui"), "omit_messages": .bool(true)])
        }
        func breakdown() async throws -> JSON {
            try await capture.reply("session.context_breakdown", ["profile": profile, "session_id": .string(session)])
        }
        let unrunBreakdown = try await breakdown()
        let idle = try await resume()
        let repeated = try await resume()
        guard idle["subscription_id"] == repeated["subscription_id"] else { throw Failure("a second resume changed the subscription") }

        let submitted = capture.frames.count
        _ = try await capture.call("prompt.submit", ["profile": profile, "session_id": .string(session),
                                                     "text": .string(mode.prompt), "submission_id": .string(UUID().uuidString)])
        try await capture.readFrames(from: submitted) { Self.event($0, of: session) == "approval.request" }
        let running = try await resume()
        guard running["running"].flag == true, let prompt = running["prompts"].list?.first else {
            throw Failure("the resume during the turn shows no running turn waiting on its approval")
        }
        _ = try await capture.call("approval.respond", [
            "profile": profile, "session_id": .string(session), "execution_generation": prompt["execution_generation"],
            "prompt_id": prompt["prompt_id"], "choice": .string("once")
        ])
        try await capture.readFrames(from: submitted) { Self.event($0, of: session) == "message.complete" }

        func replay(_ epoch: JSON, from cursor: Int) async throws -> JSON {
            try await capture.call("session.events.since", ["profile": profile, "session_id": .string(session),
                                                            "last_seen": .number(Double(cursor)), "replay_epoch": epoch])
        }
        let ranBreakdown = try await breakdown()
        let ownEpoch = running["replay_epoch"]
        let replayed = try await replay(ownEpoch, from: 0)
        let mismatch = try await replay(socketEpoch, from: 0)
        let gap = try await replay(ownEpoch, from: (replayed["latest_seq"].integer ?? 0) + 100)
        guard replayed["snapshot_required"].flag == false, mismatch["snapshot_required"].flag == true,
              gap["snapshot_required"].flag == true else { throw Failure("the replays did not answer as the contract says") }

        let detach: [String: JSON] = ["profile": profile, "session_id": .string(session), "subscription_id": running["subscription_id"]]
        let detached = try await capture.call("session.detach", detach)
        let stale = try await capture.call("session.detach", detach)

        do { _ = try await capture.call("profiles.create", ["name": .string(Mode.sibling)]) }
        catch let failure as RPCFailure where failure.code == 4062 {}
        let sibling = try await capture.call("session.create", ["profile": .string(Mode.sibling), "source": .string("gui")])
        let turns = try await captureTurns()
        let mutations = try await captureMutations()
        let settings = try await captureSettings()
        let queuedControls = try await captureQueuedControls()

        return .object([
            "status": status, "status_signed_in": signedIn, "refresh_refused": refused,
            "ready": .object(ready), "create": create, "resume_idle": idle, "resume_repeat": repeated,
            "resume_running": running, "replay": replayed, "replay_epoch_mismatch": mismatch,
            "replay_gap": gap, "detach": .array([detached, stale]), "profile_create": sibling,
            "context_breakdown": .object(["unrun": unrunBreakdown, "ran": ranBreakdown]),
            "captured_at": .string(ISO8601DateFormatter().string(from: Date()))
        ].merging(turns) { $1 }.merging(["mutations": mutations, "settings": settings, "queued_controls": queuedControls]) { $1 })
    }

    private func captureSettings() async throws -> JSON {
        let profile = JSON.string(mode.profile)
        guard let session = try await capture.call("session.create", ["profile": profile, "source": .string("gui")])["session_id"].text
        else { throw Failure("session.create returned no session_id") }
        let snapshot = try await capture.call("session.resume", ["profile": profile, "session_id": .string(session),
                                                                 "source": .string("gui"), "omit_messages": .bool(true)])
        func set(_ key: String, _ value: String, scope: String? = nil) async throws -> JSON {
            var params: [String: JSON] = ["profile": profile, "session_id": .string(session), "key": .string(key), "value": .string(value)]
            if let scope { params["scope"] = .string(scope) }
            return try await capture.reply("config.set", params)
        }
        let model = try await capture.reply("session.mutate", [
            "profile": profile, "session_id": .string(session), "request_id": .string(UUID().uuidString),
            "expected_revision": snapshot["revision"], "expected_generation": snapshot["execution_generation"],
            "operation": .string("model"), "payload": .object(["model": .string("hermex-stub"), "provider": .string("custom")])
        ])
        let configModel = try await set("model", "hermex-stub --provider custom --session", scope: "session")
        return .object([
            "model": model, "config_set_model": configModel, "fast_normal": try await set("fast", "normal"),
            "fast_scoped": try await set("fast", "fast", scope: "session"),
            "reasoning": try await set("reasoning", "high", scope: "session"),
            "personality": try await set("personality", "none"), "approval_mode": try await set("approvals.mode", "manual")
        ])
    }

    private func captureMutations() async throws -> JSON {
        let profile = JSON.string(mode.profile)
        guard let session = try await capture.call("session.create", ["profile": profile, "source": .string("gui")])["session_id"].text
        else { throw Failure("session.create returned no session_id") }
        func settle(_ text: String) async throws {
            let start = capture.frames.count
            _ = try await capture.call("prompt.submit", ["profile": profile, "session_id": .string(session), "text": .string(text),
                                                         "queued": .bool(true), "submission_id": .string(UUID().uuidString)])
            try await capture.readFrames(from: start) { Self.event($0, of: session) == "approval.request" }
            guard let asked = capture.frames.dropFirst(start).last(where: { Self.event($0, of: session) == "approval.request" }) else {
                throw Failure("no approval")
            }
            _ = try await capture.call("approval.respond", [
                "profile": profile, "session_id": .string(session), "execution_generation": asked["params"]["payload"]["execution_generation"],
                "prompt_id": asked["params"]["payload"]["prompt_id"], "choice": .string("once")
            ])
            try await capture.readFrames(from: start) {
                Self.event($0, of: session) == "session.info" && $0["params"]["payload"]["running"].flag == false
                    && capture.frames.dropFirst(start).contains { Self.event($0, of: session) == "message.complete" }
            }
        }
        func fences() async throws -> (revision: JSON, generation: JSON) {
            let snapshot = try await capture.call("session.resume", ["profile": profile, "session_id": .string(session),
                                                                     "source": .string("gui"), "omit_messages": .bool(true)])
            return (snapshot["revision"], snapshot["execution_generation"])
        }
        func mutate(_ operation: String, _ payload: [String: JSON], revision: JSON, generation: JSON?) async throws -> JSON {
            var params: [String: JSON] = ["profile": profile, "session_id": .string(session), "request_id": .string(UUID().uuidString),
                                          "expected_revision": revision, "operation": .string(operation), "payload": .object(payload)]
            if let generation { params["expected_generation"] = generation }
            return try await capture.reply("session.mutate", params)
        }
        try await settle(mode.prompt)
        try await settle("Then run it again.")
        let rows = try await capture.http("api/sessions/\(session)/messages")["messages"].list ?? []
        guard let firstReply = rows.first(where: { $0["role"].text == "assistant" })?["id"],
              let lastPrompt = rows.last(where: { $0["role"].text == "user" })?["id"] else { throw Failure("the turns saved no rows") }

        let run = UUID().uuidString.prefix(8)
        var fence = try await fences()
        let renamed = try await mutate("rename", ["title": .string("Renamed \(run)")], revision: fence.revision, generation: nil)
        let conflict = try await mutate("rename", ["title": .string("Again \(run)")], revision: fence.revision, generation: nil)
        fence = try await fences()
        let staleRewind = try await mutate("rewind", ["target_message_id": lastPrompt], revision: fence.revision,
                                           generation: .number(Double((fence.generation.integer ?? 1) - 1)))
        let branched = try await mutate("branch", ["title": .string("Branched \(run)"), "through_message_id": firstReply],
                                        revision: fence.revision, generation: fence.generation)
        fence = try await fences()
        let rewound = try await mutate("rewind", ["target_message_id": lastPrompt], revision: fence.revision, generation: fence.generation)
        fence = try await fences()
        let compacted = try await mutate("compress", [:], revision: fence.revision, generation: fence.generation)

        let start = capture.frames.count
        _ = try await capture.call("prompt.submit", ["profile": profile, "session_id": .string(session), "text": .string(mode.prompt),
                                                     "queued": .bool(true), "submission_id": .string(UUID().uuidString)])
        try await capture.readFrames(from: start) { Self.event($0, of: session) == "approval.request" }
        fence = try await fences()
        let busy = try await mutate("delete", [:], revision: fence.revision, generation: fence.generation)
        _ = try await capture.call("session.interrupt", ["profile": profile, "session_id": .string(session),
                                                         "execution_generation": fence.generation])
        try await capture.readFrames(from: start) {
            Self.event($0, of: session) == "session.info" && $0["params"]["payload"]["running"].flag == false
                && capture.frames.dropFirst(start).contains { Self.event($0, of: session) == "message.complete" }
        }
        fence = try await fences()
        let deleted = try await mutate("delete", [:], revision: fence.revision, generation: fence.generation)

        let titled = try await capture.call("session.create", ["profile": profile, "title": .string("Bot Chat"), "hidden": .bool(true),
                                                               "follow_profile_config": .bool(true), "source": .string("gui")])
        let expected: [(String, Bool)] = [
            ("rename", renamed["result"] != .null), ("revision conflict", conflict["error"]["data"]["reason"].text == "revision_conflict"),
            ("stale rewind", staleRewind["error"]["data"]["reason"].text == "stale_generation"), ("branch", branched["result"] != .null),
            ("rewind", rewound["result"] != .null), ("compress", compacted["result"] != .null), ("busy delete", busy["error"] != .null),
            ("delete", deleted["result"] != .null)
        ]
        if let wrong = expected.first(where: { !$0.1 })?.0 { throw Failure("the \(wrong) edit did not answer as the contract says") }
        return .object([
            "rows": .array(rows.map { .object(["id": $0["id"], "role": $0["role"]]) }),
            "rename": renamed, "revision_conflict": conflict, "stale_generation": staleRewind, "branch": branched,
            "rewind": rewound, "compress": compacted, "busy_delete": busy, "delete": deleted, "titled_create": titled
        ])
    }

    private func captureQueuedControls() async throws -> JSON {
        let profile = JSON.string(mode.profile)
        guard let session = try await capture.call("session.create", ["profile": profile, "source": .string("gui")])["session_id"].text
        else { throw Failure("session.create returned no session_id") }
        func submit(_ text: String) async throws -> JSON {
            try await capture.call("prompt.submit", ["profile": profile, "session_id": .string(session), "text": .string(text),
                                                     "queued": .bool(true), "submission_id": .string(UUID().uuidString)])
        }
        func event(_ type: String, from start: Int, where match: (JSON) -> Bool = { _ in true }) async throws -> JSON {
            let found = { (frame: JSON) in Self.event(frame, of: session) == type && match(frame["params"]) }
            try await capture.readFrames(from: start, until: found)
            guard let frame = capture.frames.dropFirst(start).first(where: found) else { throw Failure("no \(type)") }
            return frame["params"]
        }
        let start = capture.frames.count
        _ = try await submit(mode.prompt)
        let approval = try await event("approval.request", from: start)
        let edited = try await submit("Then the tests")
        let steered = try await submit("And the docs")
        let queued = try await capture.call("session.resume", ["profile": profile, "session_id": .string(session),
                                                               "source": .string("gui"), "omit_messages": .bool(true)])
        guard queued["pending"].list?.filter({ $0["status"].text == "queued" }).allSatisfy({ $0["controls"] == .array([.string("steer"), .string("replace")]) }) == true
        else { throw Failure("the queued rows do not offer steer and replace") }
        let replaced = try await capture.call("prompt.replace_queued", [
            "profile": profile, "session_id": .string(session), "admission_id": edited["admission_id"],
            "submission_id": .string(UUID().uuidString), "text": .string("Then the lint")
        ])
        let steer = try await capture.call("prompt.steer_queued", ["profile": profile, "session_id": .string(session),
                                                                   "admission_id": steered["admission_id"]])
        var asked = approval
        var answered: Set<String> = []
        while let prompt = asked["payload"]["prompt_id"].text, answered.insert(prompt).inserted {
            _ = try await capture.call("approval.respond", [
                "profile": profile, "session_id": .string(session), "execution_generation": asked["payload"]["execution_generation"],
                "prompt_id": asked["payload"]["prompt_id"], "choice": .string("once")
            ])
            let next = try await event("approval.request", from: start) {
                $0["admission_id"] == replaced["admission_id"] || !answered.contains($0["payload"]["prompt_id"].text ?? "")
            }
            guard next["admission_id"] != replaced["admission_id"] else { break }
            asked = next
        }
        let refused = try await capture.reply("prompt.steer_queued", ["profile": profile, "session_id": .string(session),
                                                                      "admission_id": replaced["admission_id"]])
        guard refused["error"]["data"]["reason"].text == "admission_started" else { throw Failure("a started prompt's steer was not refused") }
        let cancelled = try await capture.call("prompt.cancel", ["profile": profile, "session_id": .string(session),
                                                                 "admission_id": replaced["admission_id"]])
        return .object(["pending": queued["pending"], "replace": replaced, "steer": steer, "cancel": cancelled,
                        "refusal": refused["error"]])
    }

    private func captureTurns() async throws -> [String: JSON] {
        let profile = JSON.string(mode.profile)
        func session() async throws -> String {
            guard let id = try await capture.call("session.create", ["profile": profile, "source": .string("gui")])["session_id"].text
            else { throw Failure("session.create returned no session_id") }
            return id
        }
        func submit(_ session: String, _ text: String) async throws -> JSON {
            try await capture.call("prompt.submit", ["profile": profile, "session_id": .string(session), "text": .string(text),
                                                     "queued": .bool(true), "submission_id": .string(UUID().uuidString)])
        }
        func event(_ type: String, of session: String, from start: Int, where match: (JSON) -> Bool = { _ in true }) async throws -> JSON {
            let found = { (frame: JSON) in Self.event(frame, of: session) == type && match(frame["params"]) }
            try await capture.readFrames(from: start, until: found)
            guard let frame = capture.frames.dropFirst(start).first(where: found) else { throw Failure("no \(type)") }
            return frame["params"]
        }

        let running = try await session()
        let start = capture.frames.count
        let idle = try await submit(running, mode.prompt)
        let approval = try await event("approval.request", of: running, from: start)
        let behind = try await submit(running, "Then the tests")
        let newest = try await submit(running, "And the docs")
        let queued = try await capture.call("session.resume", ["profile": profile, "session_id": .string(running),
                                                               "source": .string("gui"), "omit_messages": .bool(true)])
        guard queued["pending"].list?.count == 3, let generation = queued["execution_generation"].integer else {
            throw Failure("the resume does not list the running turn and two queued sends")
        }
        let cancelled = try await capture.call("prompt.cancel", ["profile": profile, "session_id": .string(running),
                                                                 "admission_id": newest["admission_id"]])
        let withdrawn = try await event("message.complete", of: running, from: start) { $0["admission_id"] == newest["admission_id"] }
        let stale = try await capture.reply("session.interrupt", ["profile": profile, "session_id": .string(running),
                                                                  "execution_generation": .number(Double(generation - 1))])
        guard stale["error"]["data"]["reason"].text == "stale_generation" else { throw Failure("an older generation's stop was not refused as stale") }
        _ = try await capture.call("approval.respond", [
            "profile": profile, "session_id": .string(running), "execution_generation": approval["payload"]["execution_generation"],
            "prompt_id": approval["payload"]["prompt_id"], "choice": .string("once")
        ])
        let next = try await event("message.start", of: running, from: start) { $0["admission_id"] == behind["admission_id"] }
        guard next["execution_generation"].integer == generation + 1 else { throw Failure("the next turn kept the generation") }
        _ = try await capture.call("session.interrupt", ["profile": profile, "session_id": .string(running),
                                                         "execution_generation": next["execution_generation"]])

        let asking = try await session()
        let askStart = capture.frames.count
        _ = try await submit(asking, "Please clarify")
        let question = try await event("clarify.request", of: asking, from: askStart)
        let answer = try await capture.call("clarify.respond", [
            "profile": profile, "session_id": .string(asking), "execution_generation": question["payload"]["execution_generation"],
            "prompt_id": question["payload"]["prompt_id"], "answer": .string("Lint")
        ])
        let answered = try await event("clarify.settled", of: asking, from: askStart)

        return [
            "receipts": .object(["idle": idle, "behind_running": behind, "cancelled": cancelled]),
            "resume_queued": queued, "withdrawn_complete": withdrawn, "stale_generation": stale["error"],
            "second_turn_start": next,
            "clarify_lifecycle": .array([question, answer, answered])
        ]
    }

    static func event(_ frame: JSON, of session: String) -> String? {
        guard frame["method"].text == "event", frame["params"]["session_id"].text == session else { return nil }
        return frame["params"]["type"].text
    }

    static func fixtures(raw: JSON, pin: Pin, mode: Mode) throws -> [String: Data] {
        let stamp: [String: JSON] = [
            "hermes_agent_sha": .string(pin.sha), "version": .string(pin.release),
            "captured_at": .string(raw["captured_at"].text ?? ISO8601DateFormatter().string(from: Date()))
        ]
        var files: [String: Data] = [:]
        for (name, key) in Self.files {
            guard raw[key] != .null else { throw Failure("the capture has no \(key); record it again") }
            let file = stamp.merging(["reply": Sanitizer.clean(raw[key], transcript: true, mode: mode)]) { $1 }
            files[name] = try HermesFixtureCapture.encode(.object(file))
        }
        files["canonical-context-breakdown.json"] = try Sanitizer.contextBreakdown(raw, stamp: stamp, mode: mode)
        return files
    }
}
