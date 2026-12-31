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
        guard toolCall.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "clarify",
              let preview = toolCall.preview
        else {
            return nil
        }
        self.init(preview: preview)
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
            if entry["status"] == nil, answers == [Self.legacyTimeoutResponse] {
                hasLegacyTimeout = true
                answer = .unanswered
            } else if !answers.isEmpty {
                answer = .submitted(answers)
            } else {
                answer = entry["status"] == .string("skipped") ? .skipped : .unanswered
            }
            exchanges.append(Exchange(question: question, answer: answer))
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
