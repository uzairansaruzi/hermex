import XCTest
@testable import HermesMobile

final class ClarifyResultTests: XCTestCase {
    private let batchPreview = """
    {"responses":[{"id":"env","question":"Which environment?","choices_offered":["Staging","Production"],"user_response":"Staging"},{"question":"Which checks should run?","choices_offered":["Lint","Unit tests","UI tests"],"user_response":["Lint","Unit tests"],"future_field":1},{"question":"Branch name?","choices_offered":null,"user_response":""}],"timed_out":true,"notice":"The phone went offline."}
    """

    func testAnsweredClarifyRowAndCopyReadAsQuestionAndAnswer() throws {
        let toolCall = ToolCall(
            name: "clarify",
            preview: batchPreview,
            args: ["questions": .array([.object(["question": .string("Which environment?")])])],
            isCompleted: true
        )

        let row = try XCTUnwrap(ToolCallSummaryFormatter.row(for: toolCall, isLive: false))
        let detail = try XCTUnwrap(row.detail)
        XCTAssertTrue(detail.contains("Which environment?"))
        XCTAssertTrue(detail.contains("Staging"))

        let copy = ToolCallSummaryFormatter.copyText(for: toolCall)
        XCTAssertTrue(copy.contains("Lint, Unit tests"))
        XCTAssertEqual(copy.components(separatedBy: "Which environment?").count, 2, "Copied text names each question once.")
        XCTAssertTrue(copy.contains("The phone went offline."))
        XCTAssertFalse(copy.contains("user_response"))
        XCTAssertFalse(copy.contains("?."), "A question's own mark ends it; no second period.")
    }

    func testBatchReadsEveryExchangeAndHowTheWaitEnded() throws {
        let result = try XCTUnwrap(ClarifyResult(preview: batchPreview))

        XCTAssertEqual(result.exchanges.map(\.question), ["Which environment?", "Which checks should run?", "Branch name?"])
        XCTAssertEqual(result.exchanges.map(\.answer), [.submitted(["Staging"]), .submitted(["Lint", "Unit tests"]), .unanswered])
        XCTAssertEqual(result.lines(toolCallID: "call-1").compactMap(\.note), ["The phone went offline."])
    }

    func testMissingAnswersKeepSubmittedOnesAndSayHowTheWaitEnded() throws {
        func result(outcome: String) throws -> ClarifyResult {
            try XCTUnwrap(ClarifyResult(preview: """
            {"responses":[{"question":"Database?","choices_offered":["Postgres","SQLite"],"status":"answered","user_response":"Postgres"},{"question":"Checks?","choices_offered":["Lint","Unit tests"],"status":"answered","user_response":["Lint","Unit tests"]},{"question":"Branch name?","choices_offered":null,"status":"skipped","user_response":null},{"question":"Which region?","choices_offered":null,"status":"unanswered","user_response":null}],"outcome":"\(outcome)"}
            """))
        }

        let timedOut = try result(outcome: "timed_out")
        XCTAssertEqual(timedOut.exchanges.map(\.answer), [
            .submitted(["Postgres"]), .submitted(["Lint", "Unit tests"]), .skipped, .unanswered
        ])
        XCTAssertNotEqual(timedOut.exchanges[2].answerText, timedOut.exchanges[3].answerText)

        let cancelled = try result(outcome: "cancelled")
        XCTAssertEqual(cancelled.exchanges, timedOut.exchanges)
        let timeoutNote = try XCTUnwrap(timedOut.note)
        let cancelledNote = try XCTUnwrap(cancelled.note)
        XCTAssertNotEqual(cancelledNote, timeoutNote)
        XCTAssertNil(try result(outcome: "undelivered").note)
        XCTAssertNil(try result(outcome: "submitted").note)
    }

    func testFoldedTurnShowsEachAnswerOnceAndOnlyWhileFolded() {
        let groups = [ToolCallGroup(anchorMessageID: "a1", toolCalls: [
            ToolCall(id: "call-1", name: "clarify", preview: batchPreview, args: nil, isCompleted: true),
            ToolCall(id: "call-2", name: "terminal", preview: batchPreview, args: nil, isCompleted: true),
            ToolCall(
                id: "call-3",
                name: "clarify",
                preview: #"{"question":"Ship it?","choices_offered":null,"user_response":"Yes"}"#,
                args: nil,
                isCompleted: true
            )
        ])]
        let folded = TranscriptTurnFoldRowState(fold: nil, isExpanded: false, hidesBubble: false, hidesActivity: true)
        let expanded = TranscriptTurnFoldRowState(fold: nil, isExpanded: true, hidesBubble: false, hidesActivity: false)
        func lines(_ foldState: TranscriptTurnFoldRowState?, cardsOn: Bool = true) -> [String] {
            ChatTranscriptMessageBlock.foldedQuestionLines(
                in: groups,
                foldState: foldState,
                showsThinkingAndToolCards: cardsOn
            ).map(\.id)
        }

        XCTAssertEqual(lines(folded), ["call-1#0", "call-1#1", "call-1#2", "call-3#0"])
        XCTAssertEqual(lines(expanded), [])
        XCTAssertEqual(lines(nil), [])
        XCTAssertEqual(lines(folded, cardsOn: false), [])
    }

    func testLegacyTimeoutSentinelReadsAsUnansweredTimeout() throws {
        let sentinel = #""The user did not provide a response within the time limit. Use your best judgement to make the choice and proceed.""#
        for answer in [sentinel, "[\(sentinel)]"] {
            let result = try XCTUnwrap(ClarifyResult(
                preview: #"{"question":"Ship it?","choices_offered":["Yes","No"],"user_response":\#(answer)}"#
            ))
            XCTAssertEqual(result.exchanges, [ClarifyResult.Exchange(question: "Ship it?", answer: .unanswered, choices: ["Yes", "No"], wasMissed: true)])
            XCTAssertEqual(result.outcome, .timedOut)
        }
    }

    func testOnlyQuestionsMissedInTheNewestTimedOutBatchStayOpen() {
        func batch(_ id: String, _ questions: [(text: String, status: String)], outcome: String) -> ToolCallGroup {
            let responses = questions.map { #"{"question":"\#($0.text)","choices_offered":null,"status":"\#($0.status)","user_response":null}"# }
            return ToolCallGroup(anchorMessageID: "after-\(id)", toolCalls: [ToolCall(
                id: id, name: "clarify", preview: #"{"responses":[\#(responses.joined(separator: ","))],"outcome":"\#(outcome)"}"#,
                args: nil, isCompleted: true
            )])
        }
        func open(_ groups: [ToolCallGroup], live: [ToolCall] = [], later: [String] = []) -> [String] {
            let messages = groups.map { ChatMessage(role: "assistant", content: "Done", timestamp: nil, messageId: $0.anchorMessageID) }
                + later.enumerated().map { ChatMessage(role: "user", content: $1, timestamp: nil, messageId: "u\($0)") }
            return MissedQuestions(completed: groups, live: .live(anchorMessageID: nil, toolCalls: live),
                                   messages: messages, messageOffset: nil)?.open(queued: []).map(\.text) ?? []
        }
        let missed = batch("c1", [("Region?", "unanswered"), ("Which Region?", "unanswered"), ("Color?", "unanswered"),
                                  ("Branch?", "skipped"), ("Port?", "cancelled")], outcome: "timed_out")
        XCTAssertEqual(open([missed]), ["Region?", "Which Region?", "Color?"])

        for outcome in ["submitted", "cancelled"] {
            XCTAssertEqual(open([missed, batch("c2", [("Size?", "unanswered")], outcome: outcome)]), [], outcome)
        }
        XCTAssertEqual(open([missed], live: [ToolCall(name: "clarify", preview: nil, args: nil)]), [])

        XCTAssertEqual(open([missed], later: ["For “Which Region?”, use the one from Color?"]), ["Region?", "Color?"])
        XCTAssertEqual(open([missed], later: ["For “Region?”, use Oregon.\n\nFor “Color?”, use red."]), ["Which Region?"])
        XCTAssertEqual(open([missed], later: ["Never mind"]), [])

        let twins = batch("c3", [("Region?", "unanswered"), ("Region?", "unanswered"), ("Region? (2)", "unanswered")], outcome: "timed_out")
        XCTAssertEqual(open([twins], later: ["For “Region? (2)”, use Oregon."]), ["Region? (1)", "Region? (3)"])
        let sameOnceQuoted = batch("c4", [("Which @diff?", "unanswered"), ("Which @ diff?", "unanswered"), ("Which @diff? (2)", "unanswered")], outcome: "timed_out")
        XCTAssertEqual(open([sameOnceQuoted], later: ["For “Which @ diff? (3)”, use main."]), ["Which @diff? (1)", "Which @diff? (2)"])
    }

    func testAMissedQuestionNeverOffersACredential() {
        let ordinary = ["Rotate the token?", "What's next: A, B or C?", "npm_config_registry", "ssh://git@github.com/org/repo",
                        "https://example.com/a?page=2", "@scope/pkg@1.2.3", "2e0157dd930767521e3f9ed1a7f61a7b59a0576d", "pypi-packages", "MAX_TOKENS=4096", "Use --token or --api-key?",
                        "Test with curl -I?", "Run mysql -e 'SELECT 1'?", "Use Python 3\nDeployToStagingFirst"]
        let secrets = ["Use sk-proj-abc123DEF456ghi789", "https://ada:hunter2@example.com/x", "postgres://:hunter2@db/app",
                       "API_KEY=abcdef", "password: hunter2", "curl -H 'Authorization: Bearer abcdef1234567890'",
                       "deploy --token abc123def", "ghp_abcdefghijKLMNOPQRSTuvwxyzABCDEFGHIJ",
                       #"{"password":"correcthorsebatterystaple"}"#, "deploy --password correcthorsebatterystaple", "sk-pr\u{200B}oj-abc123DEF456ghi789", "https://x.test/cb?sig=a1b2c3d4",
                       "docker login -u me -p hunter2", "curl -u alice:'hunter2' https://example.org", "curl -x ada:hunter2@proxy:8080 https://example.org", "sk-proj-\nabCd12_xyZ345-abcDeF_12345678901", #"{"password":"\\secretpath"}"#, "wget --password ' hunter2' https://example.org", "curl -HX-Auth-Token:abcdef https://example.org", "curl -sLb sid=hunter2 https://example.org", "sshpass -v -p hunter2 ssh ada@example.org", "mysql -uroot -Nphunter2", "redis-cli \\\n -a hunter2", #"["--password", "hunter2"]"#, #"{"api_key": 918273645546372819}"#,
                       "Authorization: Bearer abc.def-ghi_jkl", "API Key = 9f8e7d6c",
                       "Use SECRET_KEY=correcthorsebatterystaple for Django?", #"Use {"password":"$ecret123"} now?"#,
                       "Open http://127.0.0.1:9120/#hermes-session=x2aF8e54-JjadbmNV9a4sN_dh87HkxC1?"]
        func offered(_ question: String, _ choices: [String]) -> [MissedQuestions.Question] {
            let result = JSONValue.object(["outcome": .string("timed_out"), "responses": .array([.object([
                "question": .string(question), "choices_offered": .array(choices.map(JSONValue.string)),
                "status": .string("unanswered"), "user_response": .null
            ])])])
            let call = ToolCall(id: "c1", name: "clarify", preview: result.compactJSONString, args: nil, isCompleted: true)
            return MissedQuestions(completed: [], live: .live(anchorMessageID: nil, toolCalls: [call]),
                                   messages: [], messageOffset: nil)?.open(queued: []) ?? []
        }
        XCTAssertEqual(offered("Which one?", ordinary + secrets).first?.choices, ordinary)
        XCTAssertEqual(offered("Keep \(secrets[1])?", ["Yes"]), [])
    }

    func testUnrecognizedResultsKeepTheGenericRow() throws {
        let previews = [
            #"{"error":"No question provided."}"#,
            #"{"responses":[{"question":"Which?","user_response":3}]}"#,
            #"{"responses":[]}"#,
            #"{"responses":[{"question":"Which?","status":"answered"}]}"#,
            #"{"responses":[{"question":"Which?","status":"answered","user_response":null}]}"#,
            #"{"output":"done","exit_code":0}"#
        ]
        for preview in previews {
            let toolCall = ToolCall(name: "clarify", preview: preview, args: nil, isCompleted: true)
            let row = try XCTUnwrap(ToolCallSummaryFormatter.row(for: toolCall, isLive: false), preview)
            XCTAssertNil(row.clarify, preview)
        }

        let otherTool = ToolCall(name: "terminal", preview: batchPreview, args: nil, isCompleted: true)
        XCTAssertNil(try XCTUnwrap(ToolCallSummaryFormatter.row(for: otherTool, isLive: false)).clarify)
    }
}
