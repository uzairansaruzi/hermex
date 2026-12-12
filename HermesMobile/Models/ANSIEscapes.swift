import Foundation

enum ANSIEscapeFilter: Equatable, Sendable {
    case text, escape, controlSequence
    case controlString(acceptsBell: Bool, escaped: Bool)

    mutating func consume(_ input: String) -> String {
        if case .text = self, !input.unicodeScalars.contains("\u{1B}") { return input }
        var output = String.UnicodeScalarView()
        for scalar in input.unicodeScalars {
            switch self {
            case .text:
                if scalar == "\u{1B}" { self = .escape }
                else { output.append(scalar) }
            case .escape:
                switch scalar {
                case "[": self = .controlSequence
                case "]": self = .controlString(acceptsBell: true, escaped: false)
                case "P", "X", "^", "_": self = .controlString(acceptsBell: false, escaped: false)
                default: self = .text
                }
            case .controlSequence:
                if (0x40...0x7E).contains(scalar.value) { self = .text }
            case let .controlString(acceptsBell, escaped):
                if scalar == "\u{9C}" || (escaped && scalar == "\\") || (acceptsBell && scalar == "\u{07}") {
                    self = .text
                } else {
                    self = .controlString(acceptsBell: acceptsBell, escaped: scalar == "\u{1B}")
                }
            }
        }
        return String(output)
    }
}

extension String {
    func strippingANSIEscapes() -> String {
        var filter = ANSIEscapeFilter.text
        return filter.consume(self)
    }

    func firstLineSummary(limit: Int = 120) -> String? {
        let stripped = strippingANSIEscapes()
        guard let line = stripped
            .split(whereSeparator: \.isNewline)
            .lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty })
        else { return nil }

        guard line.count > limit else { return line }
        return line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…"
    }
}
