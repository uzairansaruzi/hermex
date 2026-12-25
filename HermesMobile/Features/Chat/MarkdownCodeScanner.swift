import Foundation

enum MarkdownCodeScanner {
    static func lines(in markdown: String) -> [(text: String, isFenced: Bool)] {
        var lines: [(text: String, isFenced: Bool)] = []
        var openFence: Character?
        var index = markdown.startIndex

        while index < markdown.endIndex {
            let range = markdown.lineRange(for: index..<index)
            let line = String(markdown[range])
            let marker = fenceMarker(in: line)
            lines.append((line, openFence != nil || marker != nil))
            if openFence == nil {
                openFence = marker
            } else if marker == openFence {
                openFence = nil
            }
            index = range.upperBound
        }

        return lines
    }

    static func inlineCodeRanges(in line: String) -> [Range<String.Index>] {
        guard line.utf8.contains(UInt8(ascii: "`")) else { return [] }
        return inlineCode.matches(in: line, range: NSRange(line.startIndex..., in: line))
            .compactMap { Range($0.range, in: line) }
    }

    private static func fenceMarker(in line: String) -> Character? {
        guard !line.hasPrefix("    ") else { return nil }
        let text = line.drop { $0 == " " }
        return ["`", "~"].first { text.hasPrefix(String(repeating: $0, count: 3)) }
    }

    private static let inlineCode = try! NSRegularExpression(
        pattern: "(?<!`)(`+)(?!`).*?(?<!`)\\1(?!`)", options: .dotMatchesLineSeparators
    )
}
