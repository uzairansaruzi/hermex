import Foundation

struct ComposerQuote: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let preview: String

    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
        self.preview = Self.preview(of: text[...])
    }

    static func preview(of text: Substring) -> String {
        let start = text.drop(while: \.isWhitespace)
        let markers = start.prefix(6).prefix { $0 == "#" }
        let rest = start.dropFirst(markers.count)
        let isHeading = !markers.isEmpty && (rest.first == " " || rest.first == "\t")
        let excerpt = isHeading ? rest.prefix { !$0.isNewline } : start
        let collapsed = excerpt
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.isEmpty { return String(markers) }
        guard collapsed.count > 72 else { return collapsed }
        return String(collapsed.prefix(71)) + "…"
    }
}

struct ComposerDraftContent: Equatable, Sendable {
    var text: String
    var quotes: [ComposerQuote]

    static let empty = ComposerDraftContent(text: "", quotes: [])

    var isEmpty: Bool {
        text.isEmpty && quotes.isEmpty
    }
}

enum ComposerQuoteMessageFormatter {
    static func message(text: String, quotes: [ComposerQuote]) -> String {
        let quotedPassages = quotes.map { quote in
            quote.text
                .components(separatedBy: "\n")
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
        }

        return (quotedPassages + (text.isEmpty ? [] : [text]))
            .joined(separator: "\n\n")
    }
}
