import Foundation

enum HermesCompatibility {
    static let minimumVersion = "0.21.3"
    static let testedVersion = "1.0.0"
    static let titlePreviewVersion = "0.21.6"
    static let titlePreviewLimit = 1_000

    static func supportsTitlePreview(_ version: String?) -> Bool {
        guard let reported = release(version), let minimum = release(titlePreviewVersion) else { return false }
        return !reported.lexicographicallyPrecedes(minimum)
    }

    static func boundedTitlePreview(_ text: String) -> String? {
        var units = 0
        let end = text.firstIndex { character in
            units += character.utf16.count
            return units > titlePreviewLimit
        } ?? text.endIndex
        return end == text.startIndex ? nil : String(text[..<end])
    }

    static func isSupported(_ version: String?) -> Bool {
        guard let reported = release(version), let minimum = release(minimumVersion) else { return true }
        return !reported.lexicographicallyPrecedes(minimum)
    }

    static func isTooOld(_ version: String?, for requirement: String) -> Bool {
        guard let host = release(version), requirement.hasPrefix(">=") else { return false }
        let needed = requirement.dropFirst(2).prefix { $0 != "," }.split(separator: ".").map { Int($0) }
        guard !needed.isEmpty, !needed.contains(nil) else { return false }
        return host.lexicographicallyPrecedes(needed.compactMap { $0 } + Array(repeating: 0, count: max(0, 3 - needed.count)))
    }

    static func release(_ version: String?) -> [Int]? {
        guard let version else { return nil }
        let numbers = version.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }.split(separator: ".").compactMap { Int($0) }
        return numbers.count >= 3 ? Array(numbers.prefix(3)) : nil
    }
}
