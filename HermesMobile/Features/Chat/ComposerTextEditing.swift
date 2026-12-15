import UIKit

struct ComposerSelection: Equatable {
    var range = NSRange(location: 0, length: 0)
    var revision = 0
    var publishGeneration = 0

    func moved(to range: NSRange) -> ComposerSelection {
        ComposerSelection(range: range, revision: revision &+ 1, publishGeneration: publishGeneration)
    }
}

struct ComposerEditorPosition: Equatable {
    let draft: String
    let selection: NSRange
    let focused: Bool
    let expanded: Bool
    let search: ComposerToolSearch?
}

enum ComposerTool {
    case commands, skills, files
}

struct ComposerToolSearch: Equatable {
    let tool: ComposerTool
    let draft: String
    let selection: NSRange
    var text = ""

    var query: String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix: Character = tool == .files ? "@" : "/"
        return value.first == prefix ? String(value.dropFirst()) : value
    }

    var parentFolder: String? {
        guard tool == .files else { return nil }
        let path = query
        guard let last = path.lastIndex(of: "/") else { return nil }
        guard let parent = path[..<last].lastIndex(of: "/") else { return "" }
        return String(path[...parent])
    }

    func inserting(_ token: String, into draft: String) -> (draft: String, selection: NSRange)? {
        guard self.draft == draft else { return nil }
        let target = tool == .commands ? NSRange(location: 0, length: 0) : selection
        guard let range = Range(target, in: draft) else { return nil }
        let prefix = draft[..<range.lowerBound]
        let needsSpace = prefix.last.map { !$0.isWhitespace } ?? false
        let edit = ComposerTextEdit(range: target, replacement: (needsSpace ? " " : "") + token)
        return edit.applyingCompletion(to: draft)
    }
}

enum ComposerMarkedText {
    static func isDeliberateReplacement(
        _ boundText: String,
        editorText: String,
        marked: NSRange,
        isCurrent: Bool
    ) -> Bool {
        guard boundText != editorText else { return false }
        guard !boundText.isEmpty else { return isCurrent }

        let editor = editorText as NSString
        guard marked.location >= 0, marked.length >= 0, marked.upperBound <= editor.length else {
            return true
        }

        return boundText != editor.replacingCharacters(in: marked, with: "")
    }
}

struct ComposerTextEdit: Equatable {
    let range: NSRange
    let replacement: String

    func applyingCompletion(to draft: String) -> (draft: String, selection: NSRange) {
        let draft = draft as NSString
        let location = min(max(0, range.location), draft.length)
        let range = NSRange(location: location, length: min(max(0, range.length), draft.length - location))

        var inserted = replacement
        var caretOffset = 0
        if inserted.hasSuffix(" "),
           range.upperBound < draft.length,
           let next = Unicode.Scalar(UInt32(draft.character(at: range.upperBound))),
           CharacterSet.whitespaces.contains(next) {
            inserted.removeLast()
            caretOffset = 1
        }

        let caret = range.location + (inserted as NSString).length + caretOffset
        return (
            draft.replacingCharacters(in: range, with: inserted),
            NSRange(location: caret, length: 0)
        )
    }

    static func between(current: String, target: String) -> ComposerTextEdit? {
        guard current != target else { return nil }

        let current = current as NSString
        let target = target as NSString
        let shortest = min(current.length, target.length)

        var prefix = 0
        while prefix < shortest, current.character(at: prefix) == target.character(at: prefix) {
            prefix += 1
        }

        var suffix = 0
        while suffix < shortest - prefix,
              current.character(at: current.length - 1 - suffix) == target.character(at: target.length - 1 - suffix) {
            suffix += 1
        }

        if prefix > 0, isTrailingSurrogate(at: prefix, in: current) || isTrailingSurrogate(at: prefix, in: target) {
            prefix -= 1
        }
        if suffix > 0, isTrailingSurrogate(at: current.length - suffix, in: current) {
            suffix -= 1
        }

        return ComposerTextEdit(
            range: NSRange(location: prefix, length: current.length - prefix - suffix),
            replacement: target.substring(with: NSRange(location: prefix, length: target.length - prefix - suffix))
        )
    }

    private static func isTrailingSurrogate(at index: Int, in text: NSString) -> Bool {
        guard index >= 0, index < text.length else { return false }
        return UTF16.isTrailSurrogate(text.character(at: index))
    }
}

extension UITextView {
    func textRange(from range: NSRange) -> UITextRange? {
        guard range.location >= 0, range.length >= 0, range.upperBound <= (text as NSString).length else {
            return nil
        }
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length)
        else {
            return nil
        }
        return textRange(from: start, to: end)
    }
}
