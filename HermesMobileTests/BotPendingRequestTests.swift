import XCTest
@testable import HermesMobile

@MainActor final class BotPendingRequestParsingTests: XCTestCase {
    func testApprovalKeepsTheHostsOwnChoiceSet() {
        let request = BotApprovalRequest(BotFixtureWire.approval())
        XCTAssertEqual(request?.requestID, "req-1")
        XCTAssertEqual(request?.command, "rm -rf build")
        XCTAssertEqual(request?.consequence, "recursive delete")
        XCTAssertEqual(request?.choices, [.once, .session, .always, .deny])
    }

    func testAPromptDeadlineRoundsDownAndRefusesContradictoryTiming() throws {
        let opened = Date(timeIntervalSince1970: 1_798_755_437.827878)
        func deadline(_ changes: [String: BotJSON] = [:], receivedAfter delay: TimeInterval = 0) -> BotPromptDeadline? {
            let fields: [String: BotJSON] = [
                "timeout_s": .number(300), "created_at": .number(opened.timeIntervalSince1970),
                "deadline_at": .number(opened.timeIntervalSince1970 + 300)
            ]
            return BotPromptDeadline(.object(fields.merging(changes) { $1 }), receivedAt: opened.addingTimeInterval(delay))
        }

        let reliable = try XCTUnwrap(deadline())
        let updates = Array(sequence(first: opened) { reliable.nextChange(after: $0) })
        XCTAssertEqual(updates.map { reliable.timeLeft(at: $0) },
                       [.minutes(4), .minutes(3), .minutes(2), .minutes(1), .underOneMinute, .underThirtySeconds, nil])
        XCTAssertEqual(updates.last, reliable.endsAt)

        XCTAssertEqual(deadline(["remaining_s": .number(200)], receivedAfter: 160), reliable, "a late snapshot never extends it")
        XCTAssertNil(deadline(receivedAfter: -30), "this phone's clock is behind the host's")
        XCTAssertNil(deadline(["remaining_s": .number(200)], receivedAfter: 10), "this phone's clock is behind the host's")
        XCTAssertNil(deadline(["timeout_s": .number(90)]))
        XCTAssertNil(deadline(["deadline_at": .null]))
        XCTAssertNil(deadline(["timeout_s": .null, "deadline_at": .number(1e30)]))
        let year = 365 * 24 * 60
        let longest = deadline(["timeout_s": .null, "deadline_at": .number(opened.timeIntervalSince1970 + Double(year * 60))])
        XCTAssertEqual(longest?.timeLeft(at: opened), .minutes(year - 1), "the longest wait a host supports is still shown")
        XCTAssertNil(deadline(["approval_kind": .string("schedule"), "optional": .bool(true)]))
    }

    func testApprovalRebuildsOmittedChoicesFromTheHostsFlags() {
        XCTAssertEqual(
            BotApprovalRequest(.object(["request_id": .string("a")]))?.choices,
            [.once, .session, .always, .deny]
        )
        XCTAssertEqual(
            BotApprovalRequest(.object(["request_id": .string("a"), "allow_permanent": .bool(false)]))?.choices,
            [.once, .session, .deny]
        )
        XCTAssertEqual(
            BotApprovalRequest(.object(["request_id": .string("a"), "smart_denied": .bool(true)]))?.choices,
            [.once, .deny]
        )
    }

    func testAnApprovalWhoseChoicesAreAllUnknownOffersOnlyDeny() {
        let request = BotApprovalRequest(.object([
            "request_id": .string("req-9"), "command": .string("rm -rf /"),
            "choices": .array([.string("allow_forever"), .string("nope")]),
            "allow_permanent": .bool(true)
        ]))
        XCTAssertEqual(request?.choices, [.deny])
        XCTAssertEqual(
            BotApprovalRequest(.object(["request_id": .string("req-10"), "choices": .array([])]))?.choices,
            [.deny]
        )
        XCTAssertEqual(
            BotApprovalRequest(.object(["request_id": .string("req-2"), "choices": .array([.string("once"), .string("teleport")])]))?.choices,
            [.once, .deny]
        )
    }

    func testAPresentButMalformedChoicesOffersOnlyDeny() {
        for malformed: BotJSON in [.null, .string("once"), .object(["once": .bool(true)]), .number(1)] {
            let request = BotApprovalRequest(.object([
                "request_id": .string("req-11"), "choices": malformed, "allow_permanent": .bool(true)
            ]))
            XCTAssertEqual(request?.choices, [.deny], "\(malformed)")
        }
    }

    func testSandboxApprovalsNameTheirFolderOrSiteAndOfferNoSessionChoice() {
        let all: BotJSON = .array(["once", "session", "always", "deny"].map(BotJSON.string))
        let folder = BotApprovalRequest(.object([
            "request_id": .string("f"), "kind": .string("access"), "path": .string("~/Projects/my  app"),
            "access": .string("read_write"), "risk": .string("Can delete files."), "choices": all
        ]))
        XCTAssertEqual(folder?.target, .folder(path: "~/Projects/my  app", access: .readWrite))
        XCTAssertEqual(folder?.risk, "Can delete files.")
        XCTAssertEqual(folder?.choices, [.once, .always, .deny])

        let site = BotApprovalRequest(.object([
            "request_id": .string("s"), "kind": .string("network"), "host": .string("api.keenable.ai"), "label": .string(" ")
        ]))
        XCTAssertEqual(site?.target, .site("api.keenable.ai"))

        let future = BotApprovalRequest(.object([
            "request_id": .string("p"), "kind": .string("printer"), "command": .string("lp doc"), "risk": .string("x"), "choices": all
        ]))
        XCTAssertNil(future?.target)
        XCTAssertNil(future?.risk)
        XCTAssertEqual(future?.choices, [.once, .session, .always, .deny])
    }

    func testApprovalWithoutARequestIDIsNotShown() {
        XCTAssertNil(BotApprovalRequest(.object(["command": .string("rm -rf /")])))
        XCTAssertNil(BotApprovalRequest(.object(["request_id": .string("")])))
        XCTAssertNil(BotApprovalRequest(.null))
    }

    func testApprovalReadsPatternKeysAndToolName() {
        let mixed = BotApprovalRequest(.object([
            "request_id": .string("a"), "pattern_key": .string("tirith:shortened_url"),
            "pattern_keys": .array([.string("tirith:shortened_url"), .string("recursive delete")]),
            "tool_name": .string("terminal")
        ]))
        XCTAssertEqual(mixed?.patternKeys, ["tirith:shortened_url", "recursive delete"])
        XCTAssertEqual(mixed?.toolName, "terminal")

        let single = BotApprovalRequest(.object([
            "request_id": .string("b"), "pattern_key": .string("recursive delete"), "pattern_keys": .array([])
        ]))
        XCTAssertEqual(single?.patternKeys, ["recursive delete"])
        XCTAssertNil(single?.toolName)

        XCTAssertEqual(BotApprovalRequest(.object(["request_id": .string("c")]))?.patternKeys, [])
    }

    func testSingleQuestionCarriesNoQuestionIDAndStripsTheRecommendationLabel() {
        let request = BotQuestionRequest(BotFixtureWire.clarify())
        XCTAssertEqual(request?.requestID, "clr-1")
        XCTAssertEqual(request?.isBatch, false)
        XCTAssertNil(request?.questions.first?.wireID)
        XCTAssertEqual(request?.questions.first?.prompt, "Which mailbox first?")
        XCTAssertEqual(request?.questions.first?.choices.map(\.label), ["Primary", "Follow-ups"])
        XCTAssertEqual(request?.questions.first?.choices.map(\.wireLabel), ["Primary (Recommended)", "Follow-ups"])
        XCTAssertEqual(request?.questions.first?.choices.map(\.isRecommended), [true, false])
    }

    func testOpenEndedQuestionHasNoChoices() {
        let request = BotQuestionRequest(.object([
            "request_id": .string("clr-2"), "question": .string("What should I name it?"), "choices": .null
        ]))
        XCTAssertEqual(request?.questions.first?.choices, [])
        XCTAssertEqual(request?.questions.first?.allowsMultipleChoices, false)
    }

    func testBatchQuestionsKeepWireIDsOrderAndLockedAnswers() {
        let request = BotQuestionRequest(.object([
            "request_id": .string("clr-3"),
            "questions": .array([
                .object(["qid": .string("q0"), "question": .string("Which mailbox?"),
                         "choices": .array([.string("Primary")]), "multi_select": .bool(false)]),
                .object(["qid": .string("q1"), "question": .string("Newsletters?"),
                         "choices": .array([.string("Archive"), .string("Unsubscribe")]), "multi_select": .bool(true)])
            ]),
            "answers": .object(["q0": .string("Primary")])
        ]))
        XCTAssertEqual(request?.isBatch, true)
        XCTAssertEqual(request?.questions.map(\.wireID), ["q0", "q1"])
        XCTAssertEqual(request?.questions.map(\.isAnswered), [true, false])
        XCTAssertEqual(request?.unansweredCount, 1)
        XCTAssertEqual(request?.questions.last?.allowsMultipleChoices, true)
    }

    func testQuestionWithNoReadableContentIsNotShown() {
        XCTAssertNil(BotQuestionRequest(.object(["request_id": .string("clr-4")])))
        XCTAssertNil(BotQuestionRequest(.object(["request_id": .string("clr-4"), "question": .string("   ")])))
        XCTAssertNil(BotQuestionRequest(.object(["question": .string("orphan")])))
        XCTAssertNil(BotQuestionRequest(.null))
    }

    func testMultiSelectAnswerIsAJSONArrayString() {
        let answer = BotQuestionAnswer(questionID: "q1", selections: ["Archive", "Unsubscribe"])
        XCTAssertEqual(answer.text, #"["Archive","Unsubscribe"]"#)
    }

    private func frame(_ method: String, id: String = "srq-1", params: [String: BotJSON] = [:]) -> BotJSON {
        .object(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method),
                 "params": .object(params.merging(["session_id": .string("runtime")]) { _, new in new })])
    }

    func testCredentialKindsMapFromTheirServerRequests() {
        for kind in BotCredentialRequest.Kind.allCases {
            let request = BotServerRequest(frame(kind.rawValue, params: [
                "env_var": .string("OPENAI_API_KEY"), "prompt": .string("Paste the key")
            ]))
            XCTAssertEqual(request?.pending, .credential(BotCredentialRequest(
                kind: kind, requestID: "srq-1", envVar: "OPENAI_API_KEY", prompt: "Paste the key"
            )))
        }
    }

    func testARequestWithoutAnIDOrSessionIsDropped() {
        let params = BotJSON.object(["session_id": .string("runtime")])
        XCTAssertNil(BotServerRequest(.object(["method": .string("sudo"), "params": params])))
        XCTAssertNil(BotServerRequest(.object(["id": .string(""), "method": .string("sudo"), "params": params])))
        XCTAssertNil(BotServerRequest(.object(["id": .string("srq-1"), "method": .string("sudo"), "params": .object([:])])))
    }

    func testVaultPromptsAreAnswerableCredentialsWithTheirParams() {
        let unlock = BotServerRequest(frame("vault.unlock_prompt", params: [
            "backend": .string("onepassword"), "display_name": .string("1Password")
        ]))?.pending
        XCTAssertEqual(unlock, .credential(BotCredentialRequest(
            kind: .vaultUnlock, requestID: "srq-1", envVar: nil, prompt: nil, displayName: "1Password"
        )))
        let save = BotServerRequest(frame("vault.save_login", params: [
            "origin": .string("https://github.com"), "site": .string("github.com")
        ]))?.pending
        XCTAssertEqual(save, .credential(BotCredentialRequest(
            kind: .vaultSaveLogin, requestID: "srq-1", envVar: nil, prompt: nil,
            origin: "https://github.com", site: "github.com"
        )))
        let code = BotServerRequest(frame("vault.code", params: ["site": .string("github.com"), "hint": .string("")]))?.pending
        XCTAssertEqual(code, .credential(BotCredentialRequest(
            kind: .vaultCode, requestID: "srq-1", envVar: nil, prompt: nil, site: "github.com"
        )))
        for pending in [unlock, save, code] {
            XCTAssertEqual(pending.map(HermesChatRequests.isAnsweredHere), true)
        }
        guard case .credential(let hinted)? = BotServerRequest(frame("vault.code", params: [
            "hint": .string("Check your authenticator app")
        ]))?.pending else { return XCTFail("Expected a code request") }
        XCTAssertEqual(hinted.detail, "Check your authenticator app")
    }

    func testASaveLoginValueIsOneJSONStringThatNeedsBothFields() throws {
        XCTAssertNil(BotCredentialRequest.saveLoginValue(identifier: "", password: "hunter2"))
        XCTAssertNil(BotCredentialRequest.saveLoginValue(identifier: "  ", password: "hunter2"))
        XCTAssertNil(BotCredentialRequest.saveLoginValue(identifier: "tomsmith", password: ""))
        let password = #"Super "Secret" \Password!"#
        let value = try XCTUnwrap(BotCredentialRequest.saveLoginValue(identifier: " tomsmith ", password: password))
        let login = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: String]
        XCTAssertEqual(login, ["identifier": "tomsmith", "password": password])
    }

    func testDesktopTaskKindsMapFromTheirServerRequests() {
        let expected: [String: BotDesktopTaskRequest.Kind] = [
            "terminal.read": .terminalRead, "window.read": .windowRead, "preview.read": .previewRead,
            "preview.act": .previewAct, "tour": .tour
        ]
        XCTAssertEqual(Set(expected.values), Set(BotDesktopTaskRequest.Kind.allCases))
        for (method, kind) in expected {
            XCTAssertEqual(BotServerRequest(frame(method))?.pending,
                           .desktopTask(BotDesktopTaskRequest(kind: kind, requestID: "srq-1")))
        }
    }
}

enum BotConnectionFixture {
    static let deadline = 1_900_000_000.0

    static func gmail(state: String = "pending") -> BotJSON {
        .object(["name": .string("gmail"), "kind": .string("connector"), "action": .string("connect"),
                 "state": .string(state), "connect_url": .string("https://accounts.example/oauth?op=1"),
                 "detail": .string("Read, label and archive mail.")])
    }

    static func github(state: String = "pending") -> BotJSON {
        .object(["name": .string("github"), "kind": .string("mcp"), "action": .string("install"),
                 "state": .string(state),
                 "required_env": .array([
                    .object(["name": .string("GITHUB_TOKEN"), "required": .bool(true), "secret": .bool(true),
                             "default": .string(""), "prompt": .string("A fine-grained token")]),
                    .object(["name": .string("GITHUB_HOST"), "required": .bool(false), "secret": .bool(false),
                             "default": .string("github.com")])
                 ])])
    }

    static func operation(_ id: String = "op-1", seq: Int = 1, settled: Bool? = nil,
                          targets: [BotJSON] = [gmail(), github()]) -> BotJSON {
        var fields: [String: BotJSON] = [
            "op_id": .string(id), "seq": .number(Double(seq)), "deadline_at": .number(deadline),
            "timeout_seconds": .number(300), "targets": .array(targets), "tool_call_id": .string("call-1")
        ]
        if let settled { fields["settled"] = .bool(settled) }
        return .object(fields)
    }

    static func event(_ type: String, seq: Int, payload: BotJSON) -> BotJSON {
        .object(["session_id": .string("runtime"), "seq": .number(Double(seq)), "type": .string(type), "payload": payload])
    }
}

extension BotPendingRequestParsingTests {
    func testConnectionOperationReadsEveryHostShapeTolerantly() throws {
        var payload = BotConnectionFixture.operation(seq: 7, settled: false, targets: [
            BotConnectionFixture.gmail(),
            BotConnectionFixture.github(),
            .object(["name": .string("linear"), "kind": .string("mcp"), "action": .string("authorize"),
                     "state": .string("initiated"), "connect_url": .string("https://mcp.linear.app/authorize")]),
            .object(["name": .string("notion"), "kind": .string("mcp"), "action": .string("enable"), "state": .string("pending")]),
            .object(["name": .string("future"), "kind": .string("hologram"), "action": .string("beam"), "state": .string("paused"),
                     "connect_url": .string("https://example.com")]),
            .object(["kind": .string("connector"), "state": .string("pending")]),
            BotConnectionFixture.gmail(state: "connected")
        ]).fields!
        payload["target"] = .string("gmail"); payload["from"] = .string("pending"); payload["to"] = .string("initiated")
        payload["actor"] = .string("backend_watcher"); payload["detail"] = .string("change detail, not a row")
        let operation = try XCTUnwrap(BotConnectionOperation(.object(payload)))

        XCTAssertEqual(operation.opID, "op-1")
        XCTAssertEqual(operation.seq, 7)
        XCTAssertEqual(operation.deadline, Date(timeIntervalSince1970: BotConnectionFixture.deadline))
        XCTAssertFalse(operation.isSettled)
        XCTAssertEqual(operation.targets.map(\.name), ["gmail", "github", "linear", "notion", "future"])
        XCTAssertEqual(operation.targets[0].state, .pending)
        XCTAssertEqual(operation.targets[0].detail, "Read, label and archive mail.")

        let github = operation.targets[1]
        XCTAssertEqual(github.requiredEnv.map(\.name), ["GITHUB_TOKEN", "GITHUB_HOST"])
        XCTAssertTrue(github.requiredEnv[0].isSecret)
        XCTAssertNil(github.requiredEnv[0].defaultValue)
        XCTAssertEqual(github.requiredEnv[1].defaultValue, "github.com")
        XCTAssertFalse(github.requiredEnv[1].isRequired)
        XCTAssertEqual(operation.targets[3].requiredEnv, [])

        let future = operation.targets[4]
        XCTAssertNil(future.kind); XCTAssertNil(future.action); XCTAssertNil(future.state)
        XCTAssertFalse(future.canSkip); XCTAssertFalse(future.canConnect)
        XCTAssertNil(future.linkToOpen); XCTAssertFalse(future.finishesOnTheMac)

        var teleport = BotConnectionFixture.gmail().fields!
        teleport["action"] = .string("teleport")
        let unknownAction = try XCTUnwrap(BotConnectionOperation.Target(.object(teleport)))
        XCTAssertNil(unknownAction.action)
        XCTAssertFalse(unknownAction.canSkip)
        XCTAssertNil(unknownAction.linkToOpen)
    }

    func testAConnectionOperationWithoutAnIdCounterDeadlineOrRowIsNotShown() {
        var valid = BotConnectionFixture.operation().fields!
        for key in ["op_id", "seq", "deadline_at", "targets"] {
            var broken = valid; broken.removeValue(forKey: key)
            XCTAssertNil(BotConnectionOperation(.object(broken)), key)
        }
        valid["targets"] = .array([.object(["kind": .string("mcp")])])
        XCTAssertNil(BotConnectionOperation(.object(valid)))
        XCTAssertNil(BotConnectionOperation(.null))
    }

    func testConnectionRowsOfferOnlyWhatTheHostAllows() throws {
        func row(_ json: BotJSON) throws -> BotConnectionOperation.Target {
            try XCTUnwrap(BotConnectionOperation.Target(json))
        }
        let gmail = try row(BotConnectionFixture.gmail())
        XCTAssertEqual(gmail.linkToOpen, URL(string: "https://accounts.example/oauth?op=1"))
        XCTAssertFalse(gmail.canConnect)
        XCTAssertTrue(gmail.canSkip)
        for state in ["failed", "expired"] {
            let dead = try row(BotConnectionFixture.gmail(state: state))
            XCTAssertNil(dead.linkToOpen, state)
            XCTAssertTrue(dead.canSkip, state)
        }
        for state in ["connected", "skipped", "not_connected", "unavailable"] {
            XCTAssertFalse(try row(BotConnectionFixture.gmail(state: state)).canSkip, state)
        }
        var app = BotConnectionFixture.gmail().fields!
        app["connect_url"] = .string("hermes-desktop://connections/done")
        XCTAssertNil(try row(.object(app)).linkToOpen)

        let linear = try row(.object(["name": .string("linear"), "kind": .string("mcp"), "action": .string("authorize"),
                                      "state": .string("initiated"), "connect_url": .string("https://mcp.linear.app/a")]))
        XCTAssertNil(linear.linkToOpen)
        XCTAssertTrue(linear.finishesOnTheMac)
        XCTAssertFalse(linear.canConnect)
        XCTAssertTrue(linear.canSkip)
        var oauthInstall = BotConnectionFixture.github(state: "initiated").fields!
        oauthInstall["connect_url"] = .string("https://auth.example/authorize")
        XCTAssertTrue(try row(.object(oauthInstall)).finishesOnTheMac)

        let github = try row(BotConnectionFixture.github())
        XCTAssertTrue(github.canConnect)
        XCTAssertFalse(github.accepts([:]))
        XCTAssertFalse(github.accepts(["GITHUB_TOKEN": ""]))
        XCTAssertTrue(github.accepts(["GITHUB_TOKEN": "ghp_1"]))
        XCTAssertTrue(github.accepts(["GITHUB_TOKEN": "ghp_1", "GITHUB_HOST": "ghe.example"]))
        XCTAssertFalse(github.accepts(["GITHUB_TOKEN": "ghp_1", "PATH": "/tmp"]))
        XCTAssertTrue(try row(BotConnectionFixture.github(state: "failed")).canConnect)
        XCTAssertFalse(try row(BotConnectionFixture.github(state: "initiated")).canConnect)
        let enable = try row(.object(["name": .string("notion"), "kind": .string("mcp"), "action": .string("enable"),
                                      "state": .string("pending")]))
        XCTAssertTrue(enable.accepts([:]))
    }

    func testConnectionFieldsSendTheirDefaultUntouched() throws {
        let linear = try XCTUnwrap(BotConnectionOperation.Target(.object([
            "name": .string("linear"), "kind": .string("mcp"), "action": .string("install"), "state": .string("pending"),
            "required_env": .array([.object(["name": .string("LINEAR_URL"), "required": .bool(true),
                                             "secret": .bool(false), "default": .string("https://api.linear.app")])])
        ])))
        XCTAssertEqual(linear.env(from: [:]), ["LINEAR_URL": "https://api.linear.app"])
        XCTAssertTrue(linear.accepts(linear.env(from: [:])))
        XCTAssertEqual(linear.env(from: ["LINEAR_URL": " https://linear.example "]), ["LINEAR_URL": "https://linear.example"])
        XCTAssertFalse(linear.accepts(linear.env(from: ["LINEAR_URL": " "])))

        let github = try XCTUnwrap(BotConnectionOperation.Target(BotConnectionFixture.github()))
        XCTAssertEqual(github.env(from: ["GITHUB_TOKEN": "ghp_1"]), ["GITHUB_TOKEN": "ghp_1", "GITHUB_HOST": "github.com"])
        XCTAssertEqual(github.env(from: ["GITHUB_TOKEN": "ghp_1", "GITHUB_HOST": ""]), ["GITHUB_TOKEN": "ghp_1"])
    }

    func testConnectionAnswersUseTheHostsResultShape() {
        XCTAssertEqual(BotConnectionOperation.Answer.skip(target: "gmail").result,
                       .object(["targets": .array([.object(["name": .string("gmail"), "status": .string("skipped")])])]))
        XCTAssertEqual(BotConnectionOperation.Answer.connect(target: "notion", env: [:]).result,
                       .object(["targets": .array([.object(["name": .string("notion"), "status": .string("approved")])])]))
        XCTAssertEqual(BotConnectionOperation.Answer.connect(target: "github", env: ["GITHUB_TOKEN": "ghp_1"]).result,
                       .object(["targets": .array([.object(["name": .string("github"), "status": .string("approved"),
                                                            "env": .object(["GITHUB_TOKEN": .string("ghp_1")])])])]))
        XCTAssertEqual(BotConnectionOperation.Answer.continueWithout.result, .object(["settled_by": .string("continue")]))
    }

    func testOnlyANewerFrameOfTheSameOperationReplacesIt() throws {
        let held = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation(seq: 3)))
        let older = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation(seq: 2, targets: [BotConnectionFixture.gmail(state: "connected")])))
        let equal = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation(seq: 3, targets: [BotConnectionFixture.gmail(state: "connected")])))
        let foreign = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation("op-2", seq: 9)))
        let newer = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation(seq: 4, targets: [BotConnectionFixture.gmail(state: "connected")])))
        XCTAssertEqual(held.applying(older), held)
        XCTAssertEqual(held.applying(equal), held)
        XCTAssertEqual(held.applying(foreign), held)
        XCTAssertEqual(held.applying(newer), newer)
    }
}

@MainActor final class ApprovalScopeTests: XCTestCase {
    private static let allChoices = ["once", "session", "always", "deny"]

    private func botLine(keys: [String], description: String, command: String = "rm -rf ./build",
                         choices: [String] = allChoices, toolName: String? = nil) -> AttributedString? {
        var fields: [String: BotJSON] = [
            "request_id": .string("req-1"), "command": .string(command), "description": .string(description),
            "pattern_keys": .array(keys.map(BotJSON.string)), "choices": .array(choices.map(BotJSON.string))
        ]
        fields["tool_name"] = toolName.map(BotJSON.string)
        return BotApprovalRequest(.object(fields))?.scopeLine
    }

    private func botText(keys: [String], description: String, command: String = "rm -rf ./build",
                         choices: [String] = allChoices, toolName: String? = nil) -> String? {
        botLine(keys: keys, description: description, command: command, choices: choices, toolName: toolName)
            .map { String($0.characters) }
    }

    private func sessionsText(keys: [String], description: String, command: String = "rm -rf ./build") -> String? {
        let pending = PendingApproval(command: command, description: description, patternKeys: keys)
        return ApprovalPromptState(sessionID: "s1", pending: pending, pendingCount: 1)
            .scopeLine.map { String($0.characters) }
    }

    func testNoLineWithoutAllowSessionOrWithoutKeys() {
        XCTAssertNil(botLine(keys: ["recursive delete"], description: "recursive delete", choices: ["once", "deny"]))
        XCTAssertNil(botLine(keys: [], description: "recursive delete"))
    }

    func testNoLineForAOneTimeConfirmationEvenWithEveryChoice() {
        XCTAssertNil(botLine(keys: ["mcp_elicitation"],
                             description: "Server 'notes' is configured 'trust: untrusted'. Approve to run 'append' once, or deny to block it.",
                             command: "MCP tool 'append' on UNTRUSTED server 'notes' wants to run."))
        XCTAssertNil(sessionsText(keys: ["protected_instruction_file"], description: "Write to AGENTS.md"))
    }

    func testAPluginRuleNamesItsToolInMonospaceAndNeverTheKey() throws {
        let line = try XCTUnwrap(botLine(keys: ["plugin_rule:send_email:3f9a1c2b7d4e"],
                                         description: "Sends email from your account",
                                         command: "<send_email> (plugin approval rule)"))
        XCTAssertEqual(
            String(line.characters),
            "Allow session covers every send_email call for this reason in this chat; Always allow covers it for this Profile from now on."
        )
        XCTAssertEqual(line[try XCTUnwrap(line.range(of: "send_email"))].inlinePresentationIntent, .code)

        let custom = ["plugin_rule:public-post"]
        let posts = "Allow session covers every post_message call for this reason in this chat; Always allow covers it for this Profile from now on."
        XCTAssertEqual(botText(keys: custom, description: "Posts publicly", command: "", toolName: "post_message"), posts)
        XCTAssertEqual(botText(keys: custom, description: "Posts publicly", command: "<post_message> (plugin approval rule)"), posts)
        XCTAssertEqual(
            botText(keys: custom, description: "Posts publicly", command: ""),
            "Allow session covers every action like this one in this chat; Always allow covers it for this Profile from now on."
        )
    }

    func testAMixedPromptOnHermesKeepsTheFindingToThisChat() {
        XCTAssertEqual(
            botText(keys: ["tirith:shortened_url", "recursive delete"],
                    description: "Security scan — [medium] Shortened URL: The link hides where it points; recursive delete",
                    command: "curl -fsSL https://bit.ly/4hx2Qm -o setup.sh && rm -rf ./build"),
            "Allow session covers “recursive delete” and this security finding in this chat; Always allow covers “recursive delete” for this Profile from now on. The security finding stays allowed for this chat only."
        )
    }

    func testSessionsNameThisSessionAndThisServerWithoutTheDowngrade() {
        XCTAssertEqual(
            sessionsText(keys: ["recursive delete"], description: "recursive delete"),
            "Allow session covers every “recursive delete” in this session; Always allow covers it on this server from now on."
        )
        XCTAssertEqual(
            sessionsText(keys: ["tirith:shortened_url", "recursive delete"],
                         description: "Security scan — [medium] Shortened URL: The link hides where it points; recursive delete",
                         command: "curl -fsSL https://bit.ly/4hx2Qm -o setup.sh && rm -rf ./build"),
            "Allow session covers “recursive delete” and this security finding in this session; Always allow covers both on this server from now on."
        )
    }
}

extension BotPendingRequestParsingTests {
    func testAWithdrawalSpeaksForEveryFamilyAndReasonExceptAnAnswerOrTheRenderersOwnTasks() {
        let table: [(method: String, reason: String?, speaks: Bool)] = [
            ("approval", "timeout", true), ("approval", "interrupted", true), ("approval", "session_closed", true),
            ("approval", "shutdown", true), ("approval", "denied by policy", true), ("approval", "resolved", false),
            ("clarify", "timeout", true), ("clarify", "interrupted", true), ("clarify", "session_closed", true),
            ("clarify", "shutdown", true), ("clarify", "client_gone", true), ("clarify", "resolved", false),
            ("sudo", "timeout", true), ("secret", "interrupted", true), ("vault.code", "session_closed", true),
            ("vault.unlock_prompt", "shutdown", true), ("vault.save_login", "client_gone", true),
            ("sudo", "resolved", false), ("sudo", nil, false), ("sudo", " ", false)
        ] + ["tour", "terminal.read", "window.read", "preview.read", "preview.act"].map { ($0, "timeout", false) }
        for row in table {
            XCTAssertEqual(BotRequestWithdrawal(method: row.method, reason: row.reason)?.message != nil, row.speaks,
                           "\(row.method) \(row.reason ?? "nil")")
        }
    }
}

extension BotPendingRequestParsingTests {
    func testAPartialHostDiffMarksItsGapAndStopsCountingLinesThere() throws {
        let review = try XCTUnwrap(review(["file_diff": .object([
            "path": .string("/workspace/AGENTS.md"), "partial": .bool(true),
            "diff": .string("@@ -7,3 +7,3 @@\n keep\n-old\n+ne\n ⋯\n+⋯w\n--- flag\n@@ -90 +90 @@\n+last\n")
        ])]))
        XCTAssertEqual(diff(review), ["= Lines 7-9", "7   keep", "8 - old", "8 + ne", "~ ", "+ ⋯w", "- -- flag", "= Line 90", "90 + last"])
    }

    func testAHostWrappedPatchNamesEveryFileAndInventsNoLineNumbers() throws {
        let review = try XCTUnwrap(review(["file_diff": .object([
            "path": .string("/w/AGENTS.md, /w/SOUL.md"), "partial": .bool(false),
            "diff": .string("@@ -1,6 +1,6 @@\n \n *** Update File: AGENTS.md\n-old\n+new\n *** Update File: SOUL.md\n+more")
        ])]))
        XCTAssertEqual(review.change?.paths, ["/w/AGENTS.md", "/w/SOUL.md"])
        XCTAssertEqual(diff(review), ["  ", "  *** Update File: AGENTS.md", "- old", "+ new", "  *** Update File: SOUL.md", "+ more"])
    }

    func testAnEditorProposalNumbersLinesOnlyWhenItHoldsTheWholeFile() throws {
        let old = (1...9).map { "line \($0)\n" }.joined()
        let new = old.replacingOccurrences(of: "line 8", with: "line eight")
        let whole = try XCTUnwrap(review(["edit": proposal(old: .string(old), new: new)]))
        XCTAssertEqual(diff(whole), ["= Lines 5-9", "5   line 5", "6   line 6", "7   line 7", "8 - line 8", "8 + line eight", "9   line 9"])

        let excerpt = try XCTUnwrap(review(["edit": proposal(old: .string("a\nb"), new: "a\nc", arguments: ["old_string": .string("a\nb")])]))
        XCTAssertEqual(diff(excerpt), ["  a", "- b", "+ c"])
        XCTAssertEqual(excerpt.change?.isExcerpt, true)

        let patch = try XCTUnwrap(review(["edit": proposal(old: .string(old), new: "*** Update File: /a\n@@\n-line 8\n+line eight", paths: ["/a"])]))
        XCTAssertEqual(diff(patch), ["= *** Update File: /a", "= @@", "- line 8", "+ line eight"])
    }

    func testUnreadableReviewDetailsLeaveThePlainApproval() {
        let approval = BotApprovalRequest(.object([
            "request_id": .string("a"), "command": .string("ls"), "choices": .array([.string("once"), .string("deny")]),
            "edit": .object(["path": .string("/a"), "new_text": .string("b")]),
            "file_diff": .string("+a"), "effect": .object(["action": .string("teleport")]), "why": .number(1),
            "runs_on": .bool(true), "boundary": .array([])
        ]))
        XCTAssertEqual(approval?.command, "ls")
        XCTAssertEqual(approval?.choices, [.once, .deny])
        XCTAssertNil(approval?.review)
    }

    func testAnUnreadableListEntryNeverMakesDetailsLookComplete() {
        let effect = review(["effect": .object([
            "action": .string("send"), "recipients": .array([.string("maya@trailclub.example"), .null])
        ])])
        XCTAssertNil(effect)

        let mounts = review(["runs_on": .string("docker"), "boundary": .object([
            "mounts": .object(["scope": .string("listed"), "paths": .array([.null])])
        ])])
        XCTAssertEqual(mounts?.machine?.isolation?.files, .unknown)
    }

    private func review(_ fields: [String: BotJSON]) -> ApprovalReview? {
        BotApprovalRequest(.object(fields.merging(["request_id": .string("a")]) { $1 }))?.review
    }

    private func proposal(old: BotJSON, new: String, paths: [String] = [], arguments: [String: BotJSON] = [:]) -> BotJSON {
        .object(["path": .string("/a"), "old_text": old, "new_text": .string(new), "paths": .array(paths.map(BotJSON.string)),
                 "arguments": .object(arguments)])
    }

    private func diff(_ review: ApprovalReview) -> [String] {
        guard let content = review.change?.content else { return [] }
        return ApprovalDiff(content).lines.map { line in
            let marker: String
            switch line.kind {
            case .added: marker = "+"
            case .removed: marker = "-"
            case .context: marker = " "
            case .heading: marker = "="
            case .gap: marker = "~"
            }
            return (line.number.map { "\($0) " } ?? "") + marker + " " + line.text
        }
    }
}
