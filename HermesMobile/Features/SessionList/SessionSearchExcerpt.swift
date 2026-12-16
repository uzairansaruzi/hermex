import Foundation

extension HermesSessionSearchResult {
    var isFromUser: Bool? { role == "user" ? true : role == "assistant" ? false : nil }
}

struct SessionSearchExcerpt: Hashable {
    private struct AttachedPrompt: Hashable {
        let text: String
        let paths: Set<String>
    }

    let text: String
    var query: String
    let isFromUser: Bool?
    private var marked: AttributedString?
    private var attachedPrompt: AttachedPrompt?

    init(text: String, query: String, isFromUser: Bool? = nil) {
        self.isFromUser = isFromUser
        self.text = Self.displayText(text)
        self.query = query
        marked = nil
    }

    init(hermesSnippet snippet: String, query: String, isFromUser: Bool? = nil) {
        self.isFromUser = isFromUser
        var text = ""
        var marked = AttributedString()
        var isMatch = false
        var hasMarks = false
        var rest = Self.displayText(snippet)[...]
        while !rest.isEmpty {
            let open = rest.range(of: ">>>")
            let close = rest.range(of: "<<<")
            let mark = [open, close].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
            let piece = String(rest[..<(mark?.lowerBound ?? rest.endIndex)])
            text += piece
            var run = AttributedString(piece)
            if isMatch { run.inlinePresentationIntent = .stronglyEmphasized }
            marked += run
            guard let mark else { break }
            isMatch = mark == open
            hasMarks = true
            rest = rest[mark.upperBound...]
        }
        self.text = text
        self.query = query
        self.marked = hasMarks ? marked : nil
        if isFromUser != false, snippet.contains("\n\n") {
            let original = snippet.replacingOccurrences(of: ">>>", with: "").replacingOccurrences(of: "<<<", with: "")
            let shown = MessageAttachment.hermesReferences(in: original)
            let paths = Set(shown.attachments.compactMap(\.path))
            if !paths.isEmpty {
                attachedPrompt = AttachedPrompt(text: Self.displayText(shown.text), paths: paths)
            }
        }
    }

    private static func displayText(_ raw: String) -> String {
        var text = raw
        for escape in ["\\r\\n", "\\n", "\\r", "\\t"] {
            text = text.replacingOccurrences(of: escape, with: " ")
        }

        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var searchTerm: String {
        let term = query.trimmingCharacters(in: CharacterSet(charactersIn: "\"*"))
        if !term.isEmpty, text.localizedStandardContains(term) { return term }
        if let marked, let match = marked.runs.first(where: { $0.inlinePresentationIntent == .stronglyEmphasized }) {
            return String(marked[match.range].characters)
        }
        return query
    }

    func matches(_ message: ChatMessage) -> Bool {
        guard isFromUser == nil || (message.role == "user") == isFromUser, let content = message.content else { return false }
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "…."))
        let clipped = text.trimmingCharacters(in: edges)
        if !clipped.isEmpty {
            let sources = [message.attachmentSource] + (message.attachments ?? []).map(\.path)
            if sources.contains(where: { $0.map(Self.displayText)?.contains(clipped) == true }) { return true }
        }
        if let attachedPrompt {
            guard let attachments = message.attachments, attachedPrompt.paths.isSubset(of: attachments.compactMap(\.path)) else { return false }
        }
        let passage = (attachedPrompt?.text ?? text).trimmingCharacters(in: edges)
        guard !passage.isEmpty else { return false }
        return content.localizedStandardContains(passage) || Self.displayText(content).localizedStandardContains(passage)
    }

    func preview(hidingAttachmentPaths: Bool) -> Self? {
        guard hidingAttachmentPaths, isFromUser != false else { return self }
        guard let shown = textWithoutAttachmentPaths else { return nil }
        guard shown != text else { return self }
        var preview = Self(text: shown, query: query, isFromUser: isFromUser)
        if let marked, text.hasPrefix(shown) {
            let end = marked.characters.index(marked.startIndex, offsetBy: shown.count)
            preview.marked = AttributedString(marked[..<end])
        }
        return preview
    }

    private var textWithoutAttachmentPaths: String? {
        let text = attachedPrompt?.text ?? self.text
        let clippedEnd = text.hasSuffix("...") || text.hasSuffix("…")
        let prompt: String
        if clippedEnd, let marker = text.firstRange(of: /\[Attached files:|@file:/) {
            prompt = String(text[..<marker.lowerBound])
        } else {
            prompt = MessageAttachment.contentWithoutAttachedFilesMarker(in: text)
        }
        guard let shown = MessageAttachment.hermesTitle(prompt) else { return nil }
        if shown.hasPrefix("...") || shown.hasPrefix("…"), shown.contains("/") || shown.contains("\\") {
            let fractionOrDate = #/(?:^|\s)\d+(?:/\d+){1,2}(?=[.,;!?…]*(?:\s|$))/#
            let fragment = shown.trimmingCharacters(in: CharacterSet(charactersIn: "…."))
                .replacing(#/https?://\S+/#.ignoresCase(), with: "")
                .replacing(fractionOrDate, with: " ")
            if clippedEnd, fragment.contains(#/\S[/\\]|[/\\]\S/#) { return nil }
            if let separator = fragment.firstIndex(where: { $0 == "/" || $0 == "\\" }),
               !shown.contains(" ") || fragment[separator...].contains(#/[\]`'"](?!\w)/#) {
                return nil
            }
        }
        return shown
    }

    var highlighted: AttributedString {
        if let marked { return marked }
        guard !query.isEmpty else { return AttributedString(text) }

        var result = AttributedString()
        var cursor = text.startIndex

        while cursor < text.endIndex,
              let match = text.range(of: query, options: .caseInsensitive, range: cursor..<text.endIndex),
              !match.isEmpty {
            if match.lowerBound > cursor {
                result += AttributedString(String(text[cursor..<match.lowerBound]))
            }

            var hit = AttributedString(String(text[match]))
            hit.inlinePresentationIntent = .stronglyEmphasized
            result += hit

            cursor = match.upperBound
        }

        if cursor < text.endIndex {
            result += AttributedString(String(text[cursor...]))
        }

        return result
    }
}
