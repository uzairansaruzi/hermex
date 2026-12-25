import Foundation

enum TranscriptLinkPreviewExtractor {
    static func firstWebURL(in text: String) -> URL? {
        for line in MarkdownCodeScanner.lines(in: text) where !line.isFenced && !shouldSkipLine(line.text) {
            var start = line.text.startIndex
            for code in MarkdownCodeScanner.inlineCodeRanges(in: line.text) + [line.text.endIndex..<line.text.endIndex] {
                if let url = firstWebURL(inSearchableSegment: String(line.text[start..<code.lowerBound])) {
                    return url
                }
                start = code.upperBound
            }
        }

        return nil
    }

    private static func firstWebURL(inSearchableSegment segment: String) -> URL? {
        guard let linkDetector else { return nil }

        let range = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        let matches = linkDetector.matches(in: segment, options: [], range: range)

        for match in matches {
            guard let url = match.url,
                  isWebURL(url)
            else {
                continue
            }

            return url
        }

        return nil
    }

    private static func shouldSkipLine(_ line: String) -> Bool {
        guard line.range(of: #"https?://"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            return false
        }

        if isIndentedCodeLine(line) {
            return true
        }

        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if isLikelyJSONLine(trimmed) {
            return true
        }

        return matchesAnyCodeOrLogPattern(trimmed)
    }

    private static func isIndentedCodeLine(_ line: String) -> Bool {
        line.hasPrefix("\t") || line.hasPrefix("    ")
    }

    private static func isLikelyJSONLine(_ trimmedLine: String) -> Bool {
        if trimmedLine.hasPrefix("{") || trimmedLine.hasPrefix("}") {
            return true
        }

        if trimmedLine.hasPrefix("[") && trimmedLine.contains("\"") {
            return true
        }

        return matches(#"^"[^"]+"\s*:\s*"#, in: trimmedLine)
    }

    private static func matchesAnyCodeOrLogPattern(_ trimmedLine: String) -> Bool {
        let patterns = [
            #"^(\$|%)\s+.*https?://"#,
            #"^(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|FATAL|NOTICE)\b.*https?://"#,
            #"^\d{4}-\d{2}-\d{2}[T\s].*https?://"#,
            #"^(\d{2}:\d{2}:\d{2}|\[\d{2}:\d{2}:\d{2}\]).*https?://"#,
            #"^(at\s+\S+|#\d+\s+|Thread\s+\d+|Caused by:|Traceback\b|File\s+"[^"]+",\s+line\s+\d+).*https?://"#,
            #"^(let|var|const|final|static|private|public|return)\b.*https?://"#,
            #"^[A-Za-z_][A-Za-z0-9_.<>]*\s+[A-Za-z_][A-Za-z0-9_]*\s*=\s*.*https?://"#,
            #"^(curl|wget|git|ssh|scp)\b.*https?://"#
        ]

        return patterns.contains { pattern in
            matches(pattern, in: trimmedLine)
        }
    }

    private static func matches(_ pattern: String, in value: String) -> Bool {
        value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return false
        }

        return url.host?.isEmpty == false
    }

    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )
}

enum TranscriptLinkPreviewEligibility {
    static func previewURL(for message: ChatMessage, isStreaming: Bool) -> URL? {
        guard !isStreaming,
              message.role == "user" || message.role == "assistant",
              let content = message.content
        else {
            return nil
        }

        let key = content as NSString
        if let cached = storage.object(forKey: key) {
            return cached.url
        }

        let url = TranscriptLinkPreviewExtractor.firstWebURL(in: content)
        storage.setObject(Box(url), forKey: key)
        return url
    }

    static func removeAll() {
        storage.removeAllObjects()
    }

    static func hasCachedScan(for content: String) -> Bool {
        storage.object(forKey: content as NSString) != nil
    }

    private final class Box {
        let url: URL?
        init(_ url: URL?) { self.url = url }
    }

    private static let storage: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 240
        return cache
    }()
}
