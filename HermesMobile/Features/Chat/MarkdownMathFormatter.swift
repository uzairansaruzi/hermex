import Foundation

struct MarkdownMathFormatter {
    static func inlineMathImages(in markdown: String) -> String {
        replacingInlineMath(in: markdown) { latex in
            guard latex.utf8.count <= 512 else { return nil }
            let encoded = Data(latex.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            return "![\u{FFFC}](hermex-math:///" + encoded + ")"
        }
    }

    static func mayContainMath(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            switch (previous, byte) {
            case (0x5C, 0x28), (0x5C, 0x5B):
                return true
            case (0x24, 0x30...0x39), (0x24, 0x20), (0x24, 0x09), (0x24, 0x0A):
                break
            case (0x24, _):
                return true
            default:
                break
            }
            previous = byte
        }
        return false
    }

    static func mayContainDisplayMath(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            switch (previous, byte) {
            case (0x24, 0x24), (0x5C, 0x5B):
                return true
            default:
                previous = byte
            }
        }
        return false
    }

    private static func replacingInlineMath(in markdown: String, render: (String) -> String?) -> String {
        guard mayContainMath(markdown) else { return markdown }
        let characters = Array(markdown)
        guard characters.count >= 3 else { return markdown }

        let protected = MarkdownMathProtection.mask(for: characters)
        var result = ""
        var index = 0
        var exhaustedParens = false

        while index < characters.count {
            if exhaustedParens, characters[index].isNewline { exhaustedParens = false }
            guard !protected[index], characters[index] == "$" || characters[index] == "\\",
                  let delimiter = InlineDelimiter.allCases.first(where: { $0.matches(in: characters, at: index, protected: protected) }),
                  !(delimiter == .parens && exhaustedParens) else {
                result.append(characters[index])
                index += 1
                continue
            }
            let start = index + delimiter.length
            guard let closeIndex = closingInlineDelimiter(
                in: characters, from: start, protected: protected, delimiter: delimiter
            ) else {
                if delimiter == .parens { exhaustedParens = true }
                result.append(characters[index])
                index += 1
                continue
            }

            let latex = String(characters[start..<closeIndex])
            let isShellPath = delimiter == .dollar && (latex.hasSuffix("/") || latex.hasSuffix(":"))
            if !isShellPath, looksLikeMath(latex) {
                result += render(latex) ?? String(characters[index..<(closeIndex + delimiter.length)])
                index = closeIndex + delimiter.length
            } else {
                result.append(characters[index])
                index += 1
            }
        }

        return result
    }

    private static func closingInlineDelimiter(
        in characters: [Character],
        from startIndex: Int,
        protected: [Bool],
        delimiter: InlineDelimiter
    ) -> Int? {
        for index in startIndex..<characters.count {
            if characters[index].isNewline { return nil }
            if delimiter.matches(closing: true, in: characters, at: index, protected: protected) { return index }
            if delimiter == .dollar, MarkdownMathProtection.matches("$", in: characters, at: index, protected: protected) {
                return nil
            }
        }
        return nil
    }

    static func looksLikeMath(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.range(of: #"^[A-Za-z](?:_[A-Za-z0-9]+|\^[A-Za-z0-9]+)?$"#, options: .regularExpression) != nil {
            return true
        }
        if looksLikeAssignment(trimmed) { return true }
        if trimmed.first == "(", trimmed.last == ")",
           trimmed.range(of: #"^\(\s*[+-]?\d+(?:\.\d+)?(?:\s*,\s*[+-]?\d+(?:\.\d+)?)+\s*\)$"#,
                         options: .regularExpression) != nil { return true }
        if trimmed.contains("\\") || trimmed.contains("^") || trimmed.contains("_") { return true }
        return trimmed.range(of: #"[A-Za-z0-9]\s*[=<>+\-*/|]\s*[A-Za-z0-9]"#, options: .regularExpression) != nil
    }

    private static func looksLikeAssignment(_ value: String) -> Bool {
        let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }

        let lhs = parts[0].trimmingCharacters(in: .whitespaces)
        guard lhs.range(
            of: #"^[A-Za-z](?:_[A-Za-z0-9]+|\^[A-Za-z0-9]+)?$"#,
            options: .regularExpression
        ) != nil else {
            return false
        }

        let rhs = parts[1].trimmingCharacters(in: .whitespaces)
        guard !rhs.isEmpty else { return false }

        let allowedSymbols = CharacterSet(charactersIn: #"\_^,+-*/.=<>|[](){}"#)
            .union(.alphanumerics)
            .union(.whitespaces)
        guard rhs.unicodeScalars.allSatisfy(allowedSymbols.contains) else { return false }

        var stack: [Character] = []
        let closingForOpening: [Character: Character] = ["[": "]", "(": ")", "{": "}"]
        let openingsForClosing: [Character: Character] = ["]": "[", ")": "(", "}": "{"]

        for character in rhs {
            if closingForOpening[character] != nil {
                stack.append(character)
            } else if let opening = openingsForClosing[character] {
                guard stack.popLast() == opening else { return false }
            }
        }

        guard stack.isEmpty else { return false }
        return rhs.range(of: #"[0-9\\_^,+\-*/<>|]"#, options: .regularExpression) != nil
    }
}

private enum InlineDelimiter: CaseIterable {
    case dollar
    case parens

    var length: Int { self == .dollar ? 1 : 2 }

    func matches(closing: Bool = false, in characters: [Character], at index: Int, protected: [Bool]) -> Bool {
        if self == .parens {
            return MarkdownMathProtection.matches("\\", closing ? ")" : "(", in: characters, at: index, protected: protected)
        }
        guard MarkdownMathProtection.matches("$", in: characters, at: index, protected: protected) else { return false }
        let before = index > 0 ? characters[index - 1] : nil
        let after = index + 1 < characters.count ? characters[index + 1] : nil
        guard before != "$", after != "$" else { return false }
        return closing ? before?.isWhitespace != true : after?.isNumber != true && after?.isWhitespace != true
    }
}
