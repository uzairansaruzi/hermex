import Foundation
import SwiftUI

enum ComposerChipKind: Equatable {
    case skill
    case file
    case bot(ComposerBotReference)
    case session(HermesSessionReference, HermesSessionReferenceCatalog.Entry)
}

enum ComposerChipIcon: Equatable {
    case symbol(String)
    case asset(String)
    case bot(ComposerBotReference)

    var cacheKey: NSObject {
        switch self {
        case let .symbol(name):
            return "symbol:\(name)" as NSString
        case let .asset(name):
            return "asset:\(name)" as NSString
        case let .bot(reference):
            let look = BotProfileAppearance(profile: reference.profile)
            return ["kind": "bot", "profile": reference.profile.id,
                    "shape": look.shape ?? "", "color": look.color ?? "", "custom": look.custom,
                    "expression": look.expression ?? "", "generated": look.generated.map { String(describing: $0) } ?? "", "image": (reference.avatar as NSObject?) ?? NSNull()] as NSDictionary
        }
    }
}

struct ComposerBotReference: Equatable {
    let profile: BotProfile
    let avatar: UIImage?
    var showsRoomHandle = false
}

struct ComposerChipToken: Equatable {
    let range: NSRange
    let source: String
    let label: String
    let kind: ComposerChipKind

    private static let skillSymbol = "hammer"

    var icon: ComposerChipIcon {
        switch kind {
        case .skill:
            return .symbol(Self.skillSymbol)
        case .file:
            return .asset(FileIcon.resolve(label).assetName)
        case let .bot(reference):
            return .bot(reference)
        case .session:
            return .symbol("text.bubble")
        }
    }

    var filePath: String? {
        guard kind == .file else { return nil }
        return String(source.dropFirst())
    }

    var sessionReference: HermesSessionReference? {
        guard case .session(let reference, let entry) = kind, entry.isAvailable else { return nil }
        return reference
    }

    var openLabel: String? {
        sessionReference == nil ? filePath : spokenLabel
    }

    var spokenLabel: String {
        guard case .session(_, let entry) = kind else { return label }
        return entry.spokenLabel
    }

    var isUnavailable: Bool {
        guard case .session(_, let entry) = kind else { return false }
        return !entry.isAvailable
    }
}

struct ComposerChipCatalog: Equatable {
    private let labelsBySlug: [String: String]
    private let filePaths: Set<String>
    let bots: [String: ComposerBotReference]
    var sessions: HermesSessionReferenceCatalog?

    static let empty = ComposerChipCatalog(labelsBySlug: [:], filePaths: [], bots: [:])
}

extension ComposerChipCatalog {
    init(skills: [SkillSlashSuggestion], filePaths: Set<String> = [], bots: [String: ComposerBotReference] = [:],
         sessions: HermesSessionReferenceCatalog? = nil) {
        self.bots = bots
        self.sessions = sessions
        var labels: [String: String] = [:]
        for skill in skills {
            let slug = skill.slashName.lowercased()
            guard !slug.isEmpty, !SlashCommandCatalog.builtinNames.contains(slug) else { continue }
            labels[slug] = skill.name
        }
        labelsBySlug = labels
        self.filePaths = filePaths
    }

    var isEmpty: Bool { labelsBySlug.isEmpty && filePaths.isEmpty && bots.isEmpty && sessions == nil }

    func label(forSlug slug: String) -> String? {
        labelsBySlug[slug.lowercased()]
    }

    func containsFile(path: String) -> Bool {
        filePaths.contains(path)
    }

    func withFilePaths(_ paths: Set<String>) -> ComposerChipCatalog {
        ComposerChipCatalog(labelsBySlug: labelsBySlug, filePaths: paths, bots: bots, sessions: sessions)
    }

    func withSessions(_ sessions: HermesSessionReferenceCatalog?) -> ComposerChipCatalog {
        ComposerChipCatalog(labelsBySlug: labelsBySlug, filePaths: filePaths, bots: bots, sessions: sessions)
    }
}

enum ComposerChipTokenizer {
    private static let slash: UInt16 = 0x2F
    private static let at: UInt16 = 0x40

    static func tokens(
        in draft: String,
        catalog: ComposerChipCatalog,
        preservingTrailing previous: [ComposerChipToken] = [],
        isComplete: Bool = false,
        completesSessions: Bool = false
    ) -> [ComposerChipToken] {
        guard !catalog.isEmpty else { return [] }

        let text = draft as NSString
        var tokens: [ComposerChipToken] = []
        var index = 0

        while let range = nextReference(in: text, from: index) {
            let source = text.substring(with: range)
            let marker = text.character(at: range.location)
            let end = range.upperBound
            index = end

            let body = String(source.dropFirst())
            let kind: ComposerChipKind
            let label: String
            if marker == slash {
                guard let skillLabel = catalog.label(forSlug: body) else { continue }
                kind = .skill
                label = skillLabel
            } else if !catalog.bots.isEmpty, let member = catalog.bots[body.lowercased()], member.showsRoomHandle {
                kind = .bot(member)
                label = source
            } else {
                guard catalog.containsFile(path: body) else { continue }
                kind = .file
                label = String(body.split(separator: "/").last ?? Substring(body))
            }

            let isClosed = end < text.length && text.character(at: end).isWhitespaceOrNewline
            let isPreservedTail = end == text.length
                && (isComplete || previous.contains { $0.range == range && $0.source == source })
            guard isClosed || isPreservedTail else { continue }

            tokens.append(ComposerChipToken(range: range, source: source, label: label, kind: kind))
        }

        if let sessions = catalog.sessions {
            for match in HermesSessionReference.proseMatches(in: draft) {
                guard let entry = sessions.entry(for: match.reference) else { continue }
                let source = text.substring(with: match.range)
                guard match.range.upperBound < text.length || isComplete || completesSessions
                        || previous.contains(where: { $0.range == match.range && $0.source == source }) else { continue }
                tokens.removeAll { NSIntersectionRange($0.range, match.range).length > 0 }
                tokens.append(ComposerChipToken(range: match.range, source: source, label: entry.label,
                                                kind: .session(match.reference, entry)))
            }
            tokens.sort { $0.range.location < $1.range.location }
        }

        if catalog.bots.values.contains(where: { !$0.showsRoomHandle }) {
            for mention in BotMentions.proseMentions(in: draft) {
                guard let bot = catalog.bots[mention.form], !bot.showsRoomHandle else { continue }
                let range = mention.range
                let source = text.substring(with: range)
                let end = range.upperBound
                let isClosed = end < text.length && text.character(at: end).isWhitespaceOrNewline
                let isPreservedTail = end == text.length
                    && (isComplete || previous.contains { $0.range == range && $0.source == source })
                guard isClosed || isPreservedTail,
                      !tokens.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { continue }
                tokens.append(ComposerChipToken(range: range, source: source, label: bot.profile.name, kind: .bot(bot)))
            }
            tokens.sort { $0.range.location < $1.range.location }
        }
        return tokens
    }

    static func spokenText(in draft: String, tokens: [ComposerChipToken]) -> String {
        guard !tokens.isEmpty else { return draft }

        let text = draft as NSString
        let spoken = NSMutableString()
        var cursor = 0

        for token in tokens where token.range.location >= cursor {
            if token.range.location > cursor {
                spoken.append(
                    text.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
                )
            }
            spoken.append(token.spokenLabel)
            cursor = token.range.upperBound
        }

        if cursor < text.length {
            spoken.append(text.substring(from: cursor))
        }

        return spoken as String
    }

    static func fileReferenceCandidates(in text: String, isComplete: Bool = false) -> [String] {
        let text = text as NSString
        var candidates: [String] = []
        var seen: Set<String> = []
        var index = 0

        while let range = nextReference(in: text, from: index) {
            index = range.upperBound
            guard text.character(at: range.location) == at, index < text.length || isComplete else { continue }
            let path = text.substring(with: NSRange(location: range.location + 1, length: range.length - 1))
            if seen.insert(path).inserted { candidates.append(path) }
        }

        return candidates
    }

    static func isHostReference(_ body: String) -> Bool {
        body.hasPrefix("session:") || ["diff", "staged"].contains(body.trimmingCharacters(in: .punctuationCharacters))
    }

    static func mayContainReference(_ draft: String) -> Bool {
        nextReference(in: draft as NSString, from: 0) != nil
    }

    private static func nextReference(in text: NSString, from start: Int) -> NSRange? {
        var index = start
        while index < text.length {
            let marker = text.character(at: index)
            if marker == slash || marker == at, index == 0 || text.character(at: index - 1).isWhitespaceOrNewline {
                var end = index + 1
                while end < text.length, isBodyUnit(text.character(at: end), after: marker) { end += 1 }
                if end > index + 1 { return NSRange(location: index, length: end - index) }
            }
            index += 1
        }
        return nil
    }

    private static func isBodyUnit(_ unit: UInt16, after marker: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(UInt32(unit)) else { return false }
        guard marker == slash else {
            return !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        return CharacterSet.alphanumerics.contains(scalar)
            || scalar == "-"
            || scalar == "_"
    }
}

extension UInt16 {
    var isWhitespaceOrNewline: Bool {
        guard let scalar = Unicode.Scalar(UInt32(self)) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

extension EnvironmentValues {
    @Entry var composerChipCatalog = ComposerChipCatalog.empty
}
