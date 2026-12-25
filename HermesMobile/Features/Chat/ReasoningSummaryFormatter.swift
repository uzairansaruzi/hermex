import Foundation

enum ReasoningSummaryFormatter {
    static let characterLimit = 80
    static let scanLimit = characterLimit * 4
    static let tailLimit = 2_000

    static func summary(for text: String) -> String {
        let prefix = text.prefix(scanLimit)
        if let first = prefix.split(maxSplits: 1, whereSeparator: \.isNewline).first,
           let heading = boldHeading(first) {
            return oneLine(heading)
        }
        return oneLine(stripMarkup(prefix))
    }

    static func latestThought(in text: String) -> String {
        let lines = completeTail(of: text)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

        if let heading = lines.reversed().lazy.compactMap(boldHeading).first {
            return oneLine(heading)
        }

        var paragraph: [Substring] = []
        for line in lines.reversed() {
            if line.allSatisfy(\.isWhitespace) {
                if paragraph.isEmpty { continue }
                break
            }
            paragraph.insert(line, at: 0)
        }
        let stripped = stripMarkup(Substring(paragraph.joined(separator: "\n"))).drop(while: \.isWhitespace)
        return oneLine(stripped[..<(sentenceEnd(in: stripped) ?? stripped.endIndex)])
    }

    private static func completeTail(of text: String) -> Substring {
        let tail = text.suffix(tailLimit)
        guard tail.startIndex > text.startIndex,
              !text[text.index(before: tail.startIndex)].isNewline else { return tail }

        let restart = [tail.firstIndex(where: \.isNewline), sentenceEnd(in: tail)]
            .compactMap { $0 }
            .first { tail[$0...].contains { !$0.isWhitespace } }
        return restart.map { tail[$0...] } ?? tail
    }

    private static func boldHeading(_ line: Substring) -> String? {
        let trimmed = line.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix("**"), let text = parse(trimmed) else { return nil }
        let bold = text.runs.prefix { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        return bold.isEmpty ? nil : plain(text, bold)
    }

    private static func sentenceEnd(in text: Substring) -> Substring.Index? {
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            switch text[index] {
            case "。", "！", "？":
                return next
            case ".", "!", "?":
                if next == text.endIndex || text[next].isWhitespace { return next }
            default:
                break
            }
            index = next
        }
        return nil
    }

    static func stripMarkup(_ text: Substring) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { stripInlineMarkup(stripLeadingMarkers($0)) }
            .joined(separator: "\n")
    }

    private static func stripLeadingMarkers(_ line: Substring) -> Substring {
        var rest = line.drop(while: \.isWhitespace)
        if rest.hasPrefix("> ") { rest = rest.dropFirst(2) }

        let hashes = rest.prefix(while: { $0 == "#" })
        if !hashes.isEmpty, rest.dropFirst(hashes.count).first == " " {
            return rest.dropFirst(hashes.count + 1)
        }
        if ["- ", "* ", "+ "].contains(where: { rest.hasPrefix($0) }) {
            return rest.dropFirst(2)
        }
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        let afterDigits = rest.dropFirst(digits.count)
        if !digits.isEmpty, afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
            return afterDigits.dropFirst(2)
        }
        return rest
    }

    private static func stripInlineMarkup(_ line: Substring) -> String {
        parse(line).map { plain($0, $0.runs) } ?? String(line)
    }

    private static func parse(_ line: Substring) -> AttributedString? {
        let betweenWords = #"(?<=[A-Za-z0-9]\*{0,2})\*(?=\*{0,2}[A-Za-z0-9])"#
        let inFilePattern = #"(?<=/\*?)\*(?=\*?/)|(?<=/)\*(?=\.?\w)"#
        let literal = line.replacingOccurrences(of: "\(betweenWords)|\(inFilePattern)", with: "\u{E001}", options: .regularExpression)
            .replacingOccurrences(of: "_", with: "\u{E000}")
        return try? AttributedString(markdown: literal, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }

    private static func plain(_ text: AttributedString, _ runs: some Sequence<AttributedString.Runs.Run>) -> String {
        runs.map { run in
            let part = String(text.characters[run.range])
            guard run.inlinePresentationIntent?.contains(.code) != true else { return part }
            return part.replacingOccurrences(of: #"\*\*|`"#, with: "", options: .regularExpression)
        }
        .joined()
        .replacingOccurrences(of: "\u{E000}", with: "_")
        .replacingOccurrences(of: "\u{E001}", with: "*")
    }

    private static func oneLine(_ text: some StringProtocol) -> String {
        var result = ""
        var count = 0
        var pendingSpace = false

        for character in text {
            if character.isNewline {
                pendingSpace = !result.isEmpty
                continue
            }

            if pendingSpace {
                result.append(" ")
                count += 1
                pendingSpace = false
            }

            result.append(character)
            count += 1

            if count > characterLimit {
                return String(result.prefix(characterLimit)) + "..."
            }
        }

        return result.trimmingCharacters(in: .whitespaces)
    }
}
