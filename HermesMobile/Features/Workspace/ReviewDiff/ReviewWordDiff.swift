import Foundation

enum ReviewWordDiff {
    static let maxLineLength = 1000
    static let maxRangeCount = 4
    static let maxCoverage = 0.45

    struct Pair: Equatable {
        var deletion: [Range<Int>]
        var addition: [Range<Int>]
    }

    static func annotate(_ rows: inout [ReviewDiffRow]) {
        var index = 0
        while index < rows.count {
            var deleted: [Int] = []
            var added: [Int] = []
            while index < rows.count, rows[index].line?.change == .deletion {
                deleted.append(index)
                index += 1
            }
            while index < rows.count, rows[index].line?.change == .addition {
                added.append(index)
                index += 1
            }
            if deleted.isEmpty, added.isEmpty {
                index += 1
                continue
            }
            for (deletedIndex, addedIndex) in zip(deleted, added) {
                guard let deletedLine = rows[deletedIndex].line, let addedLine = rows[addedIndex].line,
                      !deletedLine.content.isEmpty, !addedLine.content.isEmpty else { continue }
                let pair = ranges(deletion: deletedLine.content, addition: addedLine.content)
                if !pair.deletion.isEmpty {
                    rows[deletedIndex] = rows[deletedIndex].replacingWordDiffRanges(pair.deletion)
                }
                if !pair.addition.isEmpty {
                    rows[addedIndex] = rows[addedIndex].replacingWordDiffRanges(pair.addition)
                }
            }
        }
    }

    static func ranges(deletion: String, addition: String) -> Pair {
        guard !(deletion.isEmpty && addition.isEmpty),
              deletion.count <= maxLineLength, addition.count <= maxLineLength else {
            return Pair(deletion: [], addition: [])
        }

        let old = tokenize(deletion)
        let new = tokenize(addition)
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }

        let deletionRanges = trimmed(ranges(of: removed, in: old), in: deletion)
        let additionRanges = trimmed(ranges(of: inserted, in: new), in: addition)
        return Pair(
            deletion: passesGates(deletionRanges, in: deletion) ? deletionRanges : [],
            addition: passesGates(additionRanges, in: addition) ? additionRanges : []
        )
    }

    private static func ranges(of changed: Set<Int>, in tokens: [String]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for (index, token) in tokens.enumerated() {
            let end = start + token.count
            if changed.contains(index) {
                if let last = ranges.last, start - last.upperBound <= 1 {
                    ranges[ranges.count - 1] = last.lowerBound..<end
                } else {
                    ranges.append(start..<end)
                }
            }
            start = end
        }
        return ranges
    }

    private static func trimmed(_ ranges: [Range<Int>], in content: String) -> [Range<Int>] {
        let characters = Array(content)
        return ranges.compactMap { range in
            var start = max(0, range.lowerBound)
            var end = min(characters.count, range.upperBound)
            while start < end, characters[start].isWhitespace { start += 1 }
            while end > start, characters[end - 1].isWhitespace { end -= 1 }
            return end > start ? start..<end : nil
        }
    }

    private static func passesGates(_ ranges: [Range<Int>], in content: String) -> Bool {
        guard !ranges.isEmpty, ranges.count <= maxRangeCount else { return false }
        let characters = Array(content)
        let meaningful = characters.filter { !$0.isWhitespace }.count
        guard meaningful > 0 else { return false }
        let highlighted = ranges.reduce(0) { total, range in
            total + characters[range].filter { !$0.isWhitespace }.count
        }
        return Double(highlighted) / Double(meaningful) <= maxCoverage
    }

    static func tokenize(_ text: String) -> [String] {
        enum Run { case word, space, other }
        var tokens: [String] = []
        var current = ""
        var currentRun: Run?
        for character in text {
            let run: Run
            if character.isLetter || character.isNumber || character == "_" {
                run = .word
            } else if character.isWhitespace {
                run = .space
            } else {
                run = .other
            }
            if run != currentRun, !current.isEmpty {
                tokens.append(current)
                current = ""
            }
            current.append(character)
            currentRun = run
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

private extension ReviewDiffRow {
    func replacingWordDiffRanges(_ ranges: [Range<Int>]) -> ReviewDiffRow {
        guard var line else { return self }
        line.wordDiffRanges = ranges
        return ReviewDiffRow(id: id, fileID: fileID, kind: .line(line))
    }
}
