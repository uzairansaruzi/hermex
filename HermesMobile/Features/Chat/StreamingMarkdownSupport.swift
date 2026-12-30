import Foundation

struct StreamingMarkdownChunk: Identifiable, Equatable {
    let id: Int
    let text: String
}

struct StreamingMarkdownBlockSegments: Equatable {
    let stableChunks: [StreamingMarkdownChunk]
    let active: Substring
    let pendingTableStart: String.Index?

    var activeMarkdown: String { String(active) }

    func streamingMarkdown(releasedTableStart: String.Index?) -> String {
        guard let pendingTableStart, pendingTableStart != releasedTableStart else { return activeMarkdown }
        return String(active[..<pendingTableStart])
    }
}

enum StreamingMarkdownBlockSplitter {
    static let stableChunkTargetUTF8Count = 6_000

    static func split(_ text: String) -> StreamingMarkdownBlockSegments {
        var lineStart = text.startIndex
        var chunkStart = text.startIndex
        var blockStart = text.startIndex
        var pendingRowStart: String.Index?
        var openFence: FenceRun?
        var stableChunks: [StreamingMarkdownChunk] = []

        while lineStart < text.endIndex {
            let lineEnd = lineEnd(in: text, from: lineStart)
            let nextLineStart = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
            let hasLineBreak = lineEnd < text.endIndex
            let trimmedLine = trimmed(text[lineStart..<lineEnd])

            var stableBoundary: String.Index?
            if let fence = openFence {
                if fence.isClosed(by: trimmedLine) {
                    openFence = nil
                    stableBoundary = nextLineStart
                }
            } else if let fence = FenceRun(openingLine: trimmedLine) {
                openFence = fence
            } else if hasLineBreak {
                if trimmedLine.isEmpty || isStableSingleLineBlock(trimmedLine) {
                    stableBoundary = nextLineStart
                }
            } else if trimmedLine == "|" {
                pendingRowStart = lineStart
            }

            if let stableBoundary {
                blockStart = stableBoundary
                if shouldSealChunk(in: text, from: chunkStart, to: stableBoundary) {
                    appendChunk(in: text, from: chunkStart, to: stableBoundary, into: &stableChunks)
                    chunkStart = stableBoundary
                }
            }

            lineStart = nextLineStart
        }

        return StreamingMarkdownBlockSegments(
            stableChunks: stableChunks,
            active: text[chunkStart...],
            pendingTableStart: pendingTableStart(in: text[blockStart...], rowStart: pendingRowStart)
        )
    }

    private static func pendingTableStart(in block: Substring, rowStart: String.Index?) -> String.Index? {
        let canHoldHeader = block.utf8.count <= 512
        guard block == "|" || block.hasPrefix("| "), canHoldHeader || rowStart != nil else { return nil }
        let lines = block.split(maxSplits: 2, omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        let hasBody = lines.count == 3
        guard hasBody ? rowStart != nil : canHoldHeader else { return nil }
        let header = trimmed(lines[0]).dropFirst()
        var escaped = false
        var cells = header.split(omittingEmptySubsequences: false) { character in
            defer { escaped = !escaped && character == "\\" }
            return !escaped && character == "|"
        }
        guard let first = cells.first, hasBody || first.utf8.count <= 32 else { return nil }
        if lines.count == 1 { return block.startIndex }
        if cells.last?.isEmpty == true { cells.removeLast() }
        guard !cells.isEmpty else { return nil }

        var separator = trimmed(lines[1])
        if separator.first == "|" { separator.removeFirst() }
        if separator.last == "|" { separator.removeLast() }
        let markers = separator.split(separator: "|", omittingEmptySubsequences: false)
        if hasBody {
            guard markers.count == cells.count, markers.allSatisfy({ trimmed($0).wholeMatch(of: /:?-+:?/) != nil })
            else { return nil }
            return rowStart
        }
        guard separator.allSatisfy({ "|-: \t".contains($0) }) else { return nil }
        return markers.count(where: { $0.contains("-") }) < cells.count ? block.startIndex : nil
    }

    private static func lineEnd(in text: String, from start: String.Index) -> String.Index {
        let utf8 = text.utf8
        guard let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) else { return text.endIndex }
        guard newline != start else { return newline }
        let previous = utf8.index(before: newline)
        return utf8[previous] == UInt8(ascii: "\r") ? previous : newline
    }

    private static func shouldSealChunk(
        in text: String,
        from start: String.Index,
        to boundary: String.Index
    ) -> Bool {
        guard boundary < text.endIndex else { return false }
        return text.utf8.distance(from: start, to: boundary) >= stableChunkTargetUTF8Count
    }

    private static func appendChunk(
        in text: String,
        from start: String.Index,
        to end: String.Index,
        into chunks: inout [StreamingMarkdownChunk]
    ) {
        guard start < end else { return }
        guard !trimmed(text[start..<end]).isEmpty else { return }
        chunks.append(
            StreamingMarkdownChunk(
                id: chunks.count,
                text: String(text[start..<end])
            )
        )
    }

    private static func trimmed(_ line: Substring) -> Substring {
        let scalars = line.unicodeScalars
        let isContent: (Unicode.Scalar) -> Bool = { !whitespacesAndNewlines.contains($0) }
        guard let first = scalars.firstIndex(where: isContent),
              let last = scalars.lastIndex(where: isContent)
        else { return "" }
        return Substring(scalars[first...last])
    }

    private static let whitespacesAndNewlines = CharacterSet.whitespacesAndNewlines

    private struct FenceRun {
        let character: Character
        let length: Int

        init?(openingLine: Substring) {
            guard let first = openingLine.first, first == "`" || first == "~" else { return nil }
            let length = openingLine.prefix(while: { $0 == first }).count
            guard length >= 3 else { return nil }
            character = first
            self.length = length
        }

        func isClosed(by trimmedLine: Substring) -> Bool {
            let run = trimmedLine.prefix(while: { $0 == character }).count
            return run >= length && run == trimmedLine.count
        }
    }

    private static func isStableSingleLineBlock(_ trimmedLine: Substring) -> Bool {
        let headingMarkerCount = trimmedLine.prefix(while: { $0 == "#" }).count
        let isHeading = (1...6).contains(headingMarkerCount)
            && trimmedLine.dropFirst(headingMarkerCount).first?.isWhitespace == true
        return isHeading || trimmedLine == "---" || trimmedLine == "***"
    }
}
