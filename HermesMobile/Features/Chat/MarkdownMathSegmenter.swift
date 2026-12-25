import Foundation

enum MarkdownMathSegment: Equatable {
    case markdown(String)
    case displayMath(String)
}

enum MarkdownMathLayout: Equatable {
    case plain(String)
    case segmented([MarkdownMathSegment])
}

struct MarkdownMathSegmenter {
    static func segments(in content: String) -> [MarkdownMathSegment] {
        guard MarkdownMathFormatter.mayContainMath(content) else {
            return [.markdown(content)]
        }
        let characters = Array(content)
        guard characters.count >= 4 else {
            return [.markdown(MarkdownMathFormatter.inlineMathImages(in: content))]
        }

        let protected = MarkdownMathProtection.mask(for: characters)
        var segments: [MarkdownMathSegment] = []
        var cursor = 0
        var index = 0
        var exhausted = Set<DisplayDelimiter>()

        while index < characters.count {
            guard let delimiter = DisplayDelimiter.allCases.first(where: { $0.matches(in: characters, at: index, protected: protected) }),
                  !exhausted.contains(delimiter) else {
                index += 1
                continue
            }
            let start = index + DisplayDelimiter.length
            guard let closeIndex = (start..<characters.count).first(where: {
                delimiter.matches(closing: true, in: characters, at: $0, protected: protected)
            }) else {
                exhausted.insert(delimiter)
                index += 1
                continue
            }
            let latex = String(characters[start..<closeIndex])
            if delimiter == .dollars, latex.contains(where: \.isWhitespace),
               !MarkdownMathFormatter.looksLikeMath(latex) {
                index = closeIndex + DisplayDelimiter.length
                continue
            }

            appendMarkdown(String(characters[cursor..<index]), to: &segments)
            appendDisplayMath(latex, to: &segments)
            index = closeIndex + DisplayDelimiter.length
            cursor = index
        }

        appendMarkdown(String(characters[cursor...]), to: &segments)
        return segments.isEmpty ? [.markdown(MarkdownMathFormatter.inlineMathImages(in: content))] : segments
    }

    private static func appendMarkdown(
        _ markdown: String,
        to segments: inout [MarkdownMathSegment]
    ) {
        let rendered = MarkdownMathFormatter.inlineMathImages(in: markdown)
        guard !rendered.isEmpty else { return }
        segments.append(.markdown(rendered))
    }

    private static func appendDisplayMath(
        _ latex: String,
        to segments: inout [MarkdownMathSegment]
    ) {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        segments.append(.displayMath(trimmed))
    }
}

private enum DisplayDelimiter: CaseIterable, Hashable {
    case dollars
    case brackets

    static let length = 2

    func matches(closing: Bool = false, in characters: [Character], at index: Int, protected: [Bool]) -> Bool {
        switch self {
        case .dollars:
            MarkdownMathProtection.matches("$", "$", in: characters, at: index, protected: protected)
        case .brackets:
            MarkdownMathProtection.matches("\\", closing ? "]" : "[", in: characters, at: index, protected: protected)
        }
    }
}

enum MarkdownMathProtection {
    static func mask(for characters: [Character]) -> [Bool] {
        let fenced = fencedCodeMask(for: characters)
        let inline = inlineCodeMask(for: characters, existingMask: fenced)
        return zip(fenced, inline).map { $0 || $1 }
    }

    static func matches(
        _ first: Character, _ second: Character? = nil,
        in characters: [Character],
        at index: Int,
        protected: [Bool]
    ) -> Bool {
        guard characters[index] == first, !protected[index] else { return false }
        if let second {
            guard index + 1 < characters.count, !protected[index + 1], characters[index + 1] == second else { return false }
        }
        return !isEscaped(characters, at: index)
    }

    private static func isEscaped(_ characters: [Character], at index: Int) -> Bool {
        characters[..<index].reversed().prefix { $0 == "\\" }.count % 2 == 1
    }

    private static func fencedCodeMask(for characters: [Character]) -> [Bool] {
        var mask = Array(repeating: false, count: characters.count)
        var lineStart = 0
        var fenceStart: Int?
        var fenceCharacter: Character?

        while lineStart < characters.count {
            let lineEnd = characters[lineStart...].firstIndex(where: \.isNewline) ?? characters.count
            let nextLineStart = min(lineEnd + 1, characters.count)

            if let marker = fenceMarker(in: characters[lineStart..<lineEnd]) {
                if let start = fenceStart, marker == fenceCharacter {
                    mark(&mask, start..<nextLineStart)
                    fenceStart = nil
                    fenceCharacter = nil
                } else if fenceStart == nil {
                    fenceStart = lineStart
                    fenceCharacter = marker
                }
            }

            lineStart = nextLineStart
        }

        if let start = fenceStart {
            mark(&mask, start..<characters.count)
        }

        return mask
    }

    private static func inlineCodeMask(for characters: [Character], existingMask: [Bool]) -> [Bool] {
        var mask = Array(repeating: false, count: characters.count)
        var index = 0

        while index < characters.count {
            guard characters[index] == "`", !existingMask[index] else {
                index += 1
                continue
            }

            let runLength = backtickRunLength(in: characters, at: index)
            if let closeIndex = closingBacktickRun(
                in: characters,
                from: index + runLength,
                length: runLength,
                existingMask: existingMask
            ) {
                mark(&mask, index..<(closeIndex + runLength))
                index = closeIndex + runLength
            } else {
                index += runLength
            }
        }

        return mask
    }

    private static func fenceMarker(in line: ArraySlice<Character>) -> Character? {
        let text = line.drop(while: \.isWhitespace)
        guard let marker = text.first, marker == "`" || marker == "~", text.prefix(while: { $0 == marker }).count >= 3
        else { return nil }
        return marker
    }

    private static func closingBacktickRun(
        in characters: [Character],
        from startIndex: Int,
        length: Int,
        existingMask: [Bool]
    ) -> Int? {
        (startIndex..<characters.count).first {
            characters[$0] == "`" && !existingMask[$0] && backtickRunLength(in: characters, at: $0) == length
        }
    }

    private static func backtickRunLength(in characters: [Character], at index: Int) -> Int {
        characters[index...].prefix { $0 == "`" }.count
    }

    private static func mark(_ mask: inout [Bool], _ range: Range<Int>) {
        for index in range where mask.indices.contains(index) {
            mask[index] = true
        }
    }
}

extension [MarkdownMathSegment] {
    var containsMath: Bool {
        contains {
            if case .displayMath = $0 { return true }
            return false
        }
    }
}

enum MarkdownMathLayoutCache {
    private static let cache = MemoCache<MarkdownMathLayout>(countLimit: 240)

    static func layout(for content: String) -> MarkdownMathLayout {
        cache.value(for: content) { uncachedLayout(for: content) }
    }

    static func uncachedLayout(for content: String) -> MarkdownMathLayout {
        if MarkdownMathFormatter.mayContainDisplayMath(content) {
            let segments = MarkdownMathSegmenter.segments(in: content)
            if segments.containsMath { return .segmented(segments) }
        }
        return .plain(MarkdownMathFormatter.inlineMathImages(in: content))
    }

    static func removeAll() {
        cache.removeAll()
    }

    static func hasCachedLayout(for content: String) -> Bool {
        cache.contains(content)
    }
}
