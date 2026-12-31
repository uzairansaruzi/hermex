import Foundation

struct ApprovalDiffLine: Equatable, Identifiable {
    enum Kind: Equatable { case added, removed, context, heading, gap }

    let id: Int
    let kind: Kind
    let number: Int?
    let text: String
}

struct ApprovalDiff: Equatable {
    private static let hostGapRow = " ⋯"
    private static let surroundingLines = 3
    private static let maximumComparisons = 4_000_000
    private static let maximumLineLength = 1_000
    private static let largestLineNumber = 100_000_000

    private(set) var lines: [ApprovalDiffLine] = []

    init(_ content: ApprovalReview.FileChange.Content) {
        switch content {
        case .patch(let text, let isPartial, let isNumbered): appendPatch(text, isPartial: isPartial, isNumbered: isNumbered)
        case .replacement(nil, "", _): append(.added, "")
        case .replacement(let old, let new, let isWholeFile): appendReplacement(old: old ?? "", new: new, isWholeFile: isWholeFile)
        }
    }

    private mutating func append(_ kind: ApprovalDiffLine.Kind, _ text: String, number: Int? = nil) {
        var rest = Substring(text.hasSuffix("\r") ? String(text.dropLast()) : text)
        var number = number
        repeat {
            lines.append(ApprovalDiffLine(id: lines.count, kind: kind, number: number, text: String(rest.prefix(Self.maximumLineLength))))
            rest = rest.dropFirst(Self.maximumLineLength)
            number = nil
        } while !rest.isEmpty
    }

    private mutating func appendPatch(_ text: String, isPartial: Bool, isNumbered: Bool) {
        var next: (old: Int, new: Int)?
        var isPreamble = true
        var foundGap = false
        var rows = Self.split(text)
        if rows.last == "" { rows.removeLast() }
        for row in rows {
            if isPartial, row == Self.hostGapRow {
                append(.gap, "")
                foundGap = true
                next = nil
                continue
            }
            if row.hasPrefix("@@") {
                isPreamble = false
                let range = Self.range(row)
                if !isNumbered, range != nil { continue }
                next = range.map { ($0.old, $0.new) }
                append(.heading, range.flatMap { $0.count > 0 ? Self.heading(start: $0.new, count: $0.count) : nil } ?? row)
                continue
            }
            if isPreamble, row.hasPrefix("--- ") || row.hasPrefix("+++ ") {
                append(.heading, row)
                continue
            }
            switch row.first {
            case "+":
                append(.added, String(row.dropFirst()), number: next?.new)
                next?.new += 1
            case "-":
                append(.removed, String(row.dropFirst()), number: next?.old)
                next?.old += 1
            case " ", nil:
                append(.context, String(row.dropFirst()), number: next?.new)
                next?.old += 1
                next?.new += 1
            default:
                isPreamble = isPreamble && !row.hasPrefix("***")
                append(.heading, row)
            }
        }
        if isPartial, !foundGap { append(.gap, "") }
    }

    private mutating func appendReplacement(old: String, new: String, isWholeFile: Bool) {
        var before = Self.split(old), after = Self.split(new)
        if before.last == "", after.last == "" {
            before.removeLast()
            after.removeLast()
        } else if old.isEmpty {
            before = []
            if after.last == "" { after.removeLast() }
        } else if new.isEmpty {
            after = []
            if before.last == "" { before.removeLast() }
        }
        let steps = Self.steps(from: before, to: after)
        let changed = steps.indices.filter { steps[$0].kind != .context }
        guard !changed.isEmpty else { return }
        guard isWholeFile else {
            steps.forEach { append($0.kind, $0.text) }
            return
        }
        var hunks: [ClosedRange<Int>] = []
        for index in changed {
            let range = max(0, index - Self.surroundingLines)...min(steps.count - 1, index + Self.surroundingLines)
            if let last = hunks.last, range.lowerBound <= last.upperBound + 1 {
                hunks[hunks.count - 1] = last.lowerBound...range.upperBound
            } else {
                hunks.append(range)
            }
        }
        for hunk in hunks {
            let numbers = steps[hunk].filter { $0.kind != .removed }.map(\.number)
            append(.heading, Self.heading(start: numbers.first ?? steps[hunk.lowerBound].number, count: numbers.count))
            steps[hunk].forEach { append($0.kind, $0.text, number: $0.number) }
        }
    }

    private struct Step {
        let kind: ApprovalDiffLine.Kind
        let number: Int
        let text: String
    }

    private static func steps(from old: [String], to new: [String]) -> [Step] {
        func same(_ left: String, _ right: String) -> Bool { left.utf8.elementsEqual(right.utf8) }
        let shortest = min(old.count, new.count)
        var leading = 0, trailing = 0
        while leading < shortest, same(old[leading], new[leading]) { leading += 1 }
        while trailing < shortest - leading, same(old[old.count - 1 - trailing], new[new.count - 1 - trailing]) { trailing += 1 }
        let removable = leading..<(old.count - trailing), insertable = leading..<(new.count - trailing)
        var removed = Set(removable), inserted = Set(insertable)
        if removable.count * insertable.count <= maximumComparisons {
            removed = []
            inserted = []
            for change in Array(new[insertable]).difference(from: Array(old[removable]), by: same) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset + leading)
                case .insert(let offset, _, _): inserted.insert(offset + leading)
                }
            }
        }
        var steps: [Step] = []
        var oldIndex = 0, newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if removed.contains(oldIndex) {
                steps.append(Step(kind: .removed, number: oldIndex + 1, text: old[oldIndex]))
                oldIndex += 1
            } else if inserted.contains(newIndex) {
                steps.append(Step(kind: .added, number: newIndex + 1, text: new[newIndex]))
                newIndex += 1
            } else {
                steps.append(Step(kind: .context, number: newIndex + 1, text: new[newIndex]))
                oldIndex += 1
                newIndex += 1
            }
        }
        return steps
    }

    private static func split(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
    }

    private static func range(_ header: String) -> (old: Int, new: Int, count: Int)? {
        guard let match = header.firstMatch(of: /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,(\d+))? @@/),
              let old = Int(match.1), let new = Int(match.2), let count = match.3.map({ Int($0) }) ?? 1,
              max(old, new, count) < largestLineNumber else { return nil }
        return (old, new, count)
    }

    private static func heading(start: Int, count: Int) -> String {
        count > 1
            ? String(localized: "Lines \(String(start))-\(String(start + count - 1))")
            : String(localized: "Line \(String(start))")
    }
}
