import Foundation

struct ClarifyResult: Equatable {
    enum Answer: Equatable {
        case submitted([String])
        case skipped
        case unanswered
    }

    enum Outcome: String {
        case submitted, cancelled, undelivered
        case timedOut = "timed_out"
    }

    struct Exchange: Equatable {
        let question: String
        let answer: Answer
        var choices: [String] = []
        var wasMissed = false

        var isAnswered: Bool {
            if case .submitted = answer { true } else { false }
        }

        var answerText: String {
            switch answer {
            case .submitted(let answers): answers.formatted(.list(type: .and, width: .narrow))
            case .skipped: String(localized: "Skipped")
            case .unanswered: String(localized: "No answer")
            }
        }

        var spokenText: String {
            let answer = answerText
            if let last = question.last, ".?!…。？！؟۔".contains(last) {
                return String(localized: "Question: \(question) Answer: \(answer)")
            }
            return String(localized: "Question: \(question). Answer: \(answer)")
        }
    }

    struct Line: Identifiable, Equatable {
        let id: String
        let exchange: Exchange
        let note: String?
    }

    let exchanges: [Exchange]
    let outcome: Outcome?
    let notice: String?

    static let legacyTimeoutResponse = "The user did not provide a response within the time limit. "
        + "Use your best judgement to make the choice and proceed."

    init?(toolCall: ToolCall) {
        guard Self.isClarify(toolCall), let preview = toolCall.preview else { return nil }
        self.init(preview: preview)
    }

    static func isClarify(_ toolCall: ToolCall) -> Bool {
        toolCall.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "clarify"
    }

    init?(preview: String) {
        guard case .object(let object)? = ToolCallDisplayFormatter.parsedJSONValue(from: preview),
              object["error"] == nil || object["error"] == .null
        else {
            return nil
        }

        let entries: [[String: JSONValue]]
        if case .array(let responses)? = object["responses"] {
            var objects: [[String: JSONValue]] = []
            for response in responses {
                guard case .object(let entry) = response else { return nil }
                objects.append(entry)
            }
            entries = objects
        } else {
            entries = [object]
        }

        var exchanges: [Exchange] = []
        var hasLegacyTimeout = object["timed_out"] == .bool(true)
        for entry in entries {
            guard case .string(let rawQuestion)? = entry["question"],
                  let question = rawQuestion.nonEmpty,
                  let answers = Self.answers(in: entry),
                  !answers.isEmpty || entry["status"] != .string("answered")
            else {
                return nil
            }
            let answer: Answer
            var wasMissed = answers.isEmpty && (entry["status"] == .string("unanswered")
                || entry["status"] == nil && object["timed_out"] == .bool(true))
            if entry["status"] == nil, answers == [Self.legacyTimeoutResponse] {
                hasLegacyTimeout = true
                wasMissed = true
                answer = .unanswered
            } else if !answers.isEmpty {
                answer = .submitted(answers)
            } else {
                answer = entry["status"] == .string("skipped") ? .skipped : .unanswered
            }
            exchanges.append(Exchange(question: question, answer: answer, choices: Self.choices(in: entry),
                                      wasMissed: wasMissed))
        }
        guard !exchanges.isEmpty else { return nil }

        self.exchanges = exchanges
        if case .string(let outcome)? = object["outcome"] {
            self.outcome = Outcome(rawValue: outcome)
        } else {
            self.outcome = hasLegacyTimeout ? .timedOut : nil
        }
        if case .string(let notice)? = object["notice"] {
            self.notice = notice.nonEmpty
        } else {
            self.notice = nil
        }
    }

    var note: String? {
        if let notice { return notice }
        return switch outcome {
        case .timedOut: String(localized: "Timed out waiting for an answer.")
        case .cancelled: String(localized: "The request was cancelled.")
        case .submitted, .undelivered, nil: nil
        }
    }

    func lines(toolCallID: String) -> [Line] {
        exchanges.enumerated().map { index, exchange in
            Line(
                id: "\(toolCallID)#\(index)",
                exchange: exchange,
                note: index == exchanges.count - 1 ? note : nil
            )
        }
    }

    static func lines(in groups: [ToolCallGroup]) -> [Line] {
        groups.flatMap(\.toolCalls).flatMap { toolCall in
            ClarifyResult(toolCall: toolCall)?.lines(toolCallID: toolCall.presentationID) ?? []
        }
    }

    private static func choices(in entry: [String: JSONValue]) -> [String] {
        guard case .array(let items)? = entry["choices_offered"] else { return [] }
        return items.enumerated().compactMap { index, item in
            guard case .string(let choice) = item else { return nil }
            return BotQuestionRequest.Choice(id: index, wireLabel: choice).label.nonEmpty
        }
    }

    private static func answers(in entry: [String: JSONValue]) -> [String]? {
        switch entry["user_response"] {
        case .null?:
            return []
        case nil:
            return [.string("skipped"), .string("unanswered")].contains(entry["status"]) ? [] : nil
        case .string(let answer)?:
            return answer.nonEmpty.map { [$0] } ?? []
        case .array(let items)?:
            var answers: [String] = []
            for item in items {
                guard case .string(let answer) = item else { return nil }
                if let answer = answer.nonEmpty { answers.append(answer) }
            }
            return answers
        case .number?, .bool?, .object?:
            return nil
        }
    }
}

struct MissedQuestions: Equatable {
    struct Question: Identifiable, Equatable {
        let id: String
        let batch: Batch
        let text: String
        let choices: [String]
    }

    struct Batch: Equatable {
        let id: String
        let callID: String

        var isLive: Bool { id == callID }
    }

    private struct Prompt: Equatable {
        let messageID: String?
        let text: String
    }

    private let questions: [Question]
    private let isOnlyBatchWithItsCallID: Bool
    private let laterPrompts: [Prompt]

    static func newestCall(completed: [ToolCallGroup], live: ToolCallGroup) -> ToolCall? {
        (completed + [live]).last { $0.toolCalls.contains(where: ClarifyResult.isClarify) }?
            .toolCalls.last(where: ClarifyResult.isClarify)
    }

    init?(completed: [ToolCallGroup], live: ToolCallGroup, messages: [ChatMessage], messageOffset: Int?,
          promptsBeforeLiveCall: Set<String> = []) {
        guard let group = (completed + [live]).last(where: { $0.toolCalls.contains(where: ClarifyResult.isClarify) }),
              let call = group.toolCalls.last(where: ClarifyResult.isClarify),
              let result = ClarifyResult(toolCall: call), result.outcome == .timedOut else { return nil }
        let batch = Batch(id: call.id, callID: call.callID)
        let labels = Self.labels(for: result.exchanges.map(\.question))
        questions = result.lines(toolCallID: call.presentationID).enumerated().compactMap { index, line in
            guard line.exchange.wasMissed, !ChatFollowUp.showsCredential(line.exchange.question) else { return nil }
            return Question(id: line.id, batch: batch, text: labels[index],
                            choices: line.exchange.choices.filter { !ChatFollowUp.showsCredential($0) })
        }
        guard !questions.isEmpty else { return nil }
        isOnlyBatchWithItsCallID = (completed + [live]).flatMap(\.toolCalls)
            .count { $0.callID == call.callID && ClarifyResult.isClarify($0) } == 1
        guard let anchor = group.anchorMessageID else {
            laterPrompts = call.rowID.map { row in
                messages.filter { ($0.rowID ?? .max) > row }.compactMap { message in
                    message.sentPromptText.map { Prompt(messageID: message.messageId, text: $0) }
                }
            } ?? []
            return
        }
        guard let start = messages.indices.last(where: {
            TranscriptTurnClassifier.anchorID(for: messages[$0], at: $0, messageOffset: messageOffset) == anchor
        }) else { return nil }
        let earlier = batch.isLive ? promptsBeforeLiveCall : []
        laterPrompts = messages[start...].filter { $0.messageId.map(earlier.contains) != true }.compactMap { message in
            message.sentPromptText.map { Prompt(messageID: message.messageId, text: $0) }
        }
    }

    private static func labels(for texts: [String]) -> [String] {
        let quoted = texts.map(ChatFollowUp.quotable)
        var taken = Set(quoted)
        return zip(texts, quoted).map { text, quote in
            guard quoted.count(where: { $0 == quote }) > 1 else { return text }
            var number = 1
            while !taken.insert(ChatFollowUp.quotable("\(text) (\(number))")).inserted { number += 1 }
            return "\(text) (\(number))"
        }
    }

    func open(queued: [String], excluding messageID: String? = nil) -> [Question] {
        var open = questions
        for prompt in laterPrompts.filter({ messageID == nil || $0.messageID != messageID }).map(\.text) + queued {
            let answered = answeredQuestions(in: prompt)
            guard !answered.isEmpty else { return [] }
            open.removeAll { answered.contains($0.text) }
        }
        return open
    }

    func isOpen(_ question: Question, queued: [String], excluding messageID: String?) -> Bool {
        open(queued: queued, excluding: messageID).contains { $0.text == question.text && isSameBatch($0.batch, as: question.batch) }
    }

    func saved(_ question: Question) -> Question? {
        guard question.batch.isLive else { return nil }
        return questions.first {
            $0.text == question.text && !$0.batch.isLive && isSameBatch($0.batch, as: question.batch)
        }
    }

    private func isSameBatch(_ current: Batch, as prepared: Batch) -> Bool {
        prepared.isLive ? current.callID == prepared.callID && isOnlyBatchWithItsCallID : current.id == prepared.id
    }

    private func answeredQuestions(in prompt: String) -> Set<String> {
        var answered: Set<String> = []
        var rest = prompt[...]
        while let first = firstQuestion(in: rest) {
            answered.insert(first.text)
            guard let lineEnd = rest[first.range.upperBound...].firstIndex(where: \.isNewline) else { break }
            rest = rest[lineEnd...]
        }
        return answered
    }

    private func firstQuestion(in prompt: Substring) -> (text: String, range: Range<Substring.Index>)? {
        questions.compactMap { question in
            prompt.range(of: ChatFollowUp.quotable(question.text)).map { (question.text, $0) }
        }
        .min { ($0.1.lowerBound, $1.1.upperBound) < ($1.1.lowerBound, $0.1.upperBound) }
        .map { (text: $0.0, range: $0.1) }
    }
}

struct ChatFollowUp: Equatable, Identifiable {
    enum Target: Equatable {
        case question(MissedQuestions.Question)
        case approval(requestsSeen: Int, after: PromptMark)
    }

    struct PromptMark: Equatable {
        let lastRowID: Int
        let laterPrompts: [String]
    }

    struct LostSend: Equatable {
        let followUpID: UUID
        let text: String
        let lastRowID: Int
        let unsavedCopies: Int
        let queuedIDs: Set<String>
    }

    let id = UUID()
    var target: Target
    let title: String
    var text: String
    var isSending = false
    var liveCallMark: PromptMark?
    var isFromReplacedChat = false

    init(answering question: MissedQuestions.Question, choice: String) {
        self.init(answering: question, response: Self.quotable(choice))
    }

    init(answering question: MissedQuestions.Question, response: String) {
        target = .question(question)
        title = question.text
        text = String(localized: "For “\(Self.quotable(question.text))”, use \(response).")
    }

    init(askingAgainFor expired: Target) {
        target = expired
        title = String(localized: "Expired approval")
        text = String(localized: "Please send a new approval request for the action whose approval timed out, only if it is still needed. Do not run it before I approve.")
    }

    static func quotable(_ hostText: String) -> String {
        hostText.replacingOccurrences(of: "(?<![A-Za-z0-9_/])@(?=\\S)", with: "@ ", options: .regularExpression)
    }

    static func showsCredential(_ hostText: String) -> Bool {
        let plain = hostText.replacingOccurrences(of: terminalEscapes, with: "", options: .regularExpression)
        let visible = String(String.UnicodeScalarView(plain.unicodeScalars.filter {
            $0.properties.generalCategory != .format && ($0.properties.generalCategory != .control || $0.properties.isWhitespace)
        }))
        let joined = visible.components(separatedBy: .controlCharacters).joined()
        func shows(_ shape: String, in text: String) -> Bool { text.range(of: shape, options: .regularExpression) != nil }
        return shows(mixedToken, in: visible) || credentialShapes.contains { shows($0, in: visible) || shows($0, in: joined) }
    }

    private static let terminalEscapes = #"(?:\x1B\[|\x9B)[0-?]*[ -/]*[@-~]|\x1BO.|\x1B[ -/]*[0-~]"#

    private static let mixedToken = #"(?<![A-Za-z0-9])(?=[A-Za-z0-9]*[a-z])(?=[A-Za-z0-9]*[A-Z])(?=[A-Za-z0-9]*[0-9])[A-Za-z0-9]{20,}"#

    private static let credentialShapes = [
        #"(?<![A-Za-z0-9])(?:gh[pousr]_|pplx-|fc-|[sr]k_(?:live|test)_|hf_|r8_|npm_|do[op]_v1_|exa_|gsk_|syt_|retaindb_|hsk-|mem0_|brv_|ntn_|glsa_)[A-Za-z0-9]{10,}"#,
        #"(?<![A-Za-z0-9])(?:(?:ctx7)?sk-|sk_|github_pat_|xapp-|xox[baprs]-|fal_|bb_live_|pypi-|tvly-|GR1348941|gl(?:pat|oas|dt|rt|rtr|cbt|ptt|ft|imt|agent|soat|ffct|wt)-)[A-Za-z0-9_-](?:\.?[A-Za-z0-9_-]){9,}"#,
        #"(?<![A-Za-z0-9])(?:(?:GOCSPX|pk-lf)-[A-Za-z0-9_-]{8,}|glc_eyJ[A-Za-z0-9+/]{20,})"#,
        #"(?<![A-Za-z0-9])(?:(?:AIza|ya29\.|1//0|gAAAA|am_|xai-|fw[-_]|fpk_|SG\.|AQ\.|eyJ)[A-Za-z0-9_.-]{20,}|(?:AKIA|ASIA)[A-Z0-9]{16})"#,
        #"(?<![A-Za-z0-9])(?:(?:ctx7)?sk-|[srg]s?k_|gh[pousr]_|github_pat_|xapp-|xox[baprs]-|AIza|GOCSPX-|ya29\.|AQ\.|1//0|AKIA|ASIA|SG\.|hf_|r8_|npm_|pypi-|do[op]_v1_|gl(?:pat|oas|dt|rt|rtr|cbt|ptt|ft|imt|agent|soat|ffct|wt)-|gl(?:sa|c)_|pplx-|fal_|fc-|bb_live_|gAAAA|am_|tvly-|exa_|syt_|retaindb_|hsk-|mem0_|brv_|xai-|ntn_|fw[-_]|fpk_|pk-lf-|eyJ)(?=[A-Za-z0-9_.-]*[0-9])[A-Za-z0-9_.-]{10,}"#,
        #"(?i)(?:pass|pw|(?!(?<=max[_-])tokens)token|secret|credential|auth|cookie|key|signature)[\w.-]*(?:[ _]material)?["']?\s*=\s*\S"#,
        #"(?i)(?:--[a-z-]*(?:key|token|secret|password)\s+|(?:(?:api|access|secret|private|auth)[ _-]?key|token|secret|credential)["']?\s*:\s*|_key\s*=\s*)["'\s\\]*(?=[^\s"']*[0-9])(?=[^\s"']*[A-Za-z])[^\s"']{6,}"#,
        #"(?i)(?<![\w-])--?(?:(?:[a-z0-9]+-)*(?:tls)?(?:password|passwd|passphrase|pass|bearer)|token|api[-_]?key|client[-_]?secret|access[-_]?key|account[-_]?key|auth[-_]?token|session[-_]?token|secret|credential)s?(?:["']?\s*=|["']\s*,|["']?\s++(?!(?-i:or|and|vs)[\]).,:;]*(?:\s|$)|-))\s*\S"#,
        #"(?i)["'][\w.-]*(?:pass|pw|(?!(?<=max[_-])tokens)token|secret|credential|auth|bearer|cookie|key)[\w.-]*\\*["']\s*:\s*\S"#,
        #"(?im)^[ \t]*(?:[0-9]+[ \t]*[:|\t-][ \t]*)?(?:(?:db[ \t]+)?field[ \t]+)?[\w.-]*(?:passw(?:or)?d|passphrase|pwd|(?!(?<=max[_-])tokens)token|secret|credential|(?:api|access|private|signing|encryption|master|hmac)[ _.-]?key|client[ _.-]?key[ _.-]?data)[\w.-]*["']?:[ \t]*\S"#,
        #"(?i)(?:passw(?:or)?d|passphrase|pwd)["']?\s*:\s*["'\s\\]*(?=[^\s"']*[0-9])[^\s"']{4,}"#,
        #"(?i)[?&#][\w-]*(?:key|sig|signature|x-(?:amz|goog)-signature|code|jwt|session|ticket)=[^\s&]|hermes-session=\S|eyJ[A-Za-z0-9_-]{10}"#,
        #"(?i)//[^/\s?#@"]*:[^\s@]+@|://[^/\s?#@":]{8,}@"#,
        #"(?i)\b(?:bearer|basic)\s+(?=[^\s]*[0-9=])[A-Za-z0-9._~+/=-]{12,}"#,
        #"(?i)hooks\.slack(?:-gov)?\.com\.?(?::[0-9]+)?/(?:services|workflows|triggers)/\S|discord(?:app)?\.com\.?(?::[0-9]+)?/api/(?:v[0-9]+/)?webhooks/\S|(?:webhook|outlook)\.office\.com\.?(?::[0-9]+)?/webhook\S"#,
        #"\b(?i:curl)\b[\s\S]*["',\s](?:(?:-[0-46aBfgGiIjJklLMnNOpqRsSvZ]*[uUE]|--(?:proxy-)?(?:user|cert)(?![a-z-]))[\s\S]*:|(?:-[0-46aBfgGiIjJklLMnNOpqRsSvZ]*b|--cookie(?![a-z-]))[\s\S]*=|(?:-[0-46aBfgGiIjJklLMnNOpqRsSvZ]*x|--(?:pre)?proxy(?![a-z-]))[\s\S]*@)"#,
        #"\b(?i:sshpass)\b(?:(?!\b(?:ssh|scp|sftp|rsync)\b)[\s\S])*["',\s]-[ev]*p|\b(?i:redis-cli)\b[\s\S]*["',\s]-a["',\s]"#,
        #"\b(?i:mysql[a-z]*|mariadb[a-z-]*)\b[\s\S]*["',\s]-[ABCEGHLNnqrstTUvVwWX]*p(?:["']\s*)?[^\s"',]"#,
        #"(?i)\blogin\b[\s\S]*["'\s]-p"#,
        #"(?i)(?:\b|-H)(?:(?:proxy-)?authorization|(?:set-)?cookie|[a-z_-]*api[_-]?key|x-[a-z-]*(?:key|token))["']?\s*:\s*\S"#,
        #"(?i)\b(?:pwd|password)\s*=\s*\{[^}\s]"#,
        #"\$(?:argon2[a-z]*|2[abxy]|[156]|scrypt|pbkdf2[\w-]*)\$"#,
        #"(?<![A-Za-z0-9_.-])[0-9a-f]{32}\.[A-Za-z0-9]{16}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY|AGE-SECRET-KEY-1"#,
        #"[0-9]{8,}:[A-Za-z0-9_-]{30,}"#,
        #"(?<![0-9A-Za-z_.])\+[1-9][0-9]{6,14}(?![A-Za-z0-9])"#
    ]
}
