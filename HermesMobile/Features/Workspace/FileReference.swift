import Foundation

struct FileReference: Hashable, Identifiable {
    let path: String
    let line: Int?
    let column: Int?

    var id: String { label }

    var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    var label: String {
        guard let line else { return name }
        guard let column else { return "\(name):\(line)" }
        return "\(name):\(line):\(column)"
    }

    static func resolvedLocalFile(
        _ raw: String, workspaceRoot: String
    ) -> (absolute: String, display: String, isInWorkspace: Bool)? {
        let path: String
        if let url = URL(string: raw), url.scheme != nil {
            guard let resolved = localLinkPath(url, workspaceRoot: workspaceRoot) else { return nil }
            path = resolved
        } else {
            path = raw
        }
        guard let end = path.unicodeScalars.last, !end.properties.isWhitespace, !(0x1C...0x1F).contains(end.value),
              !path.hasSuffix("/"), !path.hasPrefix("//"), !path.contains("://"),
              !path.contains("\\"), !path.contains("\0"),
              let last = path.split(separator: "/").last, last != ".", last != "..",
              let root = pathComponents(ofAbsolutePath: workspaceRoot),
              let parts = absolutePath(for: path, rootComponents: root),
              let name = parts.last, !parts.elementsEqual(root, by: { $0.hasSameBytes(as: $1) }) else { return nil }
        let isInWorkspace = !root.isEmpty && parts.starts(with: root, by: { $0.hasSameBytes(as: $1) })
        let display = isInWorkspace ? parts.dropFirst(root.count).joined(separator: "/") : name
        return ("/" + parts.joined(separator: "/"), display, isInWorkspace)
    }

    static func isLocalFileHost(_ host: String?) -> Bool {
        host?.nonEmpty.map { $0.lowercased() == "localhost" } ?? true
    }

    static func localLinkPath(_ url: URL, workspaceRoot: String) -> String? {
        guard url.isFileURL ? isLocalFileHost(url.host) : url.host?.isEmpty != false,
              !url.hasDirectoryPath, !url.path().isEmpty else { return nil }
        return parse(url.absoluteString, workspaceRoot: workspaceRoot)?.path
            ?? absoluteMediaPath(url.absoluteString, workspaceRoot: workspaceRoot, resolvesBarePaths: true)
    }

    static func absoluteMediaPath(_ destination: String, workspaceRoot: String?, resolvesBarePaths: Bool = false) -> String? {
        var normalized = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("<"), normalized.hasSuffix(">"), normalized.count >= 2 {
            normalized = String(normalized.dropFirst().dropLast())
        }
        guard !normalized.hasPrefix("//") else { return nil }
        let bare = resolvesBarePaths && !normalized.contains(":") && !normalized.hasPrefix("#")
        guard let target = fileTarget(of: normalized) ?? (bare ? fileTarget(of: "./" + normalized) : nil) else { return nil }

        let rootComponents = pathComponents(ofAbsolutePath: workspaceRoot ?? "") ?? []
        guard target.path.hasPrefix("/") || !rootComponents.isEmpty else { return nil }
        guard let components = absolutePath(for: target.path, rootComponents: rootComponents),
              !components.isEmpty
        else { return nil }

        return "/" + components.joined(separator: "/")
    }

    static func parse(_ destination: String, workspaceRoot: String?) -> FileReference? {
        guard let rootComponents = pathComponents(ofAbsolutePath: workspaceRoot ?? ""),
              !rootComponents.isEmpty else { return nil }

        var normalized = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("<"), normalized.hasSuffix(">"), normalized.count >= 2 {
            normalized = String(normalized.dropFirst().dropLast())
        }
        guard !normalized.hasPrefix("//"),
              let target = fileTarget(of: normalized) ?? relativeDocument(normalized) else { return nil }

        let position = splitPosition(path: target.path, fragment: target.fragment)
        guard let absolute = absolutePath(for: position.path, rootComponents: rootComponents),
              absolute.count > rootComponents.count,
              absolute.starts(with: rootComponents, by: { $0.hasSameBytes(as: $1) }) else { return nil }

        return FileReference(
            path: absolute.dropFirst(rootComponents.count).joined(separator: "/"),
            line: position.line,
            column: position.column
        )
    }

    private struct Target {
        let path: String
        let fragment: String
    }

    private static func relativeDocument(_ destination: String) -> Target? {
        guard !destination.hasPrefix("#"), !destination.hasPrefix("?"),
              let target = fileTarget(of: "./" + destination) else { return nil }
        let path = target.path.dropFirst(2)
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count > 1, let first = components.first, !first.contains("."),
              let name = components.last, name.contains("."), !name.hasPrefix("."),
              !path.contains(":"), !path.contains("\\"), !path.contains("\0"),
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return target
    }

    private static func fileTarget(of destination: String) -> Target? {
        if destination.lowercased().hasPrefix("sandbox:/") {
            return fileTarget(of: String(destination.dropFirst("sandbox:".count)))
        }
        if destination.lowercased().hasPrefix("file:") {
            guard let url = URL(string: destination), url.scheme?.lowercased() == "file",
                  isLocalFileHost(url.host) else { return nil }
            let path = url.path(percentEncoded: false)
            guard path.hasPrefix("/") else { return nil }
            return Target(path: path, fragment: url.fragment(percentEncoded: false) ?? "")
        }

        let acceptedPrefixes = ["/", "./", "../", "~/"]
        guard acceptedPrefixes.contains(where: destination.hasPrefix) else { return nil }

        var path = destination
        var fragment = ""
        if let hashIndex = path.firstIndex(of: "#") {
            fragment = String(path[path.index(after: hashIndex)...])
            path = String(path[..<hashIndex])
        }
        if let queryIndex = path.firstIndex(of: "?") {
            path = String(path[..<queryIndex])
        }
        return Target(
            path: path.removingPercentEncoding ?? path,
            fragment: fragment.removingPercentEncoding ?? fragment
        )
    }

    private struct Position {
        let path: String
        let line: Int?
        let column: Int?
    }

    private static func splitPosition(path: String, fragment: String) -> Position {
        if let match = path.firstMatch(of: /:(\d+)(?::(\d+))?$/) {
            return Position(
                path: String(path[..<match.range.lowerBound]),
                line: positiveInt(match.1),
                column: match.2.flatMap(positiveInt)
            )
        }
        if let match = fragment.firstMatch(of: /^L(\d+)(?:C(\d+))?$/.ignoresCase()) {
            return Position(path: path, line: positiveInt(match.1), column: match.2.flatMap(positiveInt))
        }
        return Position(path: path, line: nil, column: nil)
    }

    private static func positiveInt(_ digits: Substring) -> Int? {
        guard let value = Int(digits), value > 0 else { return nil }
        return value
    }

    private static func absolutePath(for path: String, rootComponents: [String]) -> [String]? {
        if path.hasPrefix("/") {
            return pathComponents(ofAbsolutePath: path)
        }
        if path.hasPrefix("~/") {
            guard rootComponents.count >= 2, ["Users", "home"].contains(rootComponents[0]) else { return nil }
            return normalize(Array(rootComponents.prefix(2)) + path.dropFirst(2).split(separator: "/").map(String.init))
        }
        return normalize(rootComponents + path.split(separator: "/").map(String.init))
    }

    private static func pathComponents(ofAbsolutePath path: String) -> [String]? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        return normalize(trimmed.split(separator: "/").map(String.init))
    }

    private static func normalize(_ components: [String]) -> [String]? {
        var result: [String] = []
        for component in components {
            switch component {
            case "", ".":
                continue
            case "..":
                guard result.popLast() != nil else { return nil }
            default:
                result.append(component)
            }
        }
        return result
    }
}

enum HermesGitReference: String, CaseIterable {
    case unstaged = "@diff"
    case staged = "@staged"

    static func matching(_ query: String) -> [HermesGitReference] {
        let typed = "@" + query.lowercased()
        return allCases.filter { $0.rawValue.hasPrefix(typed) }
    }
}

enum HermesReferenceSyntax {
    private static let boundary = #"(?<![\p{L}\p{N}_/])"#
    private static let git = #"@(?:diff|staged)(?![\p{L}\p{N}_])"#
    private static let directive = boundary + "(?:" + git + "|@[a-zA-Z][a-zA-Z0-9_-]*:)"
    private static let gitExpression = try! NSRegularExpression(pattern: boundary + git)

    static func gitRanges(in text: String) -> [NSRange] {
        guard text.contains("@") else { return [] }
        return gitExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
    }

    static func expands(in text: String) -> Bool {
        text.range(of: directive, options: .regularExpression) != nil
    }

    static func inertPath(for path: String) -> String? {
        [path, "./" + path].first { !expands(in: "@" + $0) }
    }
}

struct WorkspaceFileMention: Equatable {
    let path: String

    init?(path: String) {
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.hasPrefix("@"),
              !path.contains(":"), !path.contains("\\"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".."
              }),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !HermesReferenceSyntax.expands(in: "@" + path),
              ComposerChipTokenizer.fileReferenceCandidates(in: "@\(path) ") == [path] else { return nil }
        self.path = path
    }

    func appending(to draft: String) -> String {
        let separator = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
        return draft + separator + "@\(path) "
    }
}

enum BinaryFilePreview: Equatable {
    case quickLook
    case unavailable

    init?(path: String) {
        let pathExtension = URL(fileURLWithPath: path).pathExtension.lowercased()
        if Self.quickLookExtensions.contains(pathExtension) {
            self = .quickLook
        } else if Self.unavailableExtensions.contains(pathExtension) {
            self = .unavailable
        } else {
            return nil
        }
    }

    private static let quickLookExtensions: Set<String> = [
        "aiff", "avi", "doc", "docx", "flac", "key", "m4a", "mov", "mp3", "mp4", "numbers",
        "pages", "pdf", "ppt", "pptx", "rtf", "svg", "usdz", "wav", "xls", "xlsx"
    ]

    private static let unavailableExtensions: Set<String> = [
        "7z", "a", "bin", "bz2", "class", "db", "dmg", "dylib", "exe", "gz",
        "jar", "o", "pkg", "pyc", "rar", "sqlite", "tar", "tgz", "xz", "zip"
    ]
}
