import Foundation

enum ANSIEscapeFilter: Sendable {
    case text, escape, controlSequence, command, commandEscape

    mutating func consume(_ input: String) -> String {
        if self == .text, !input.unicodeScalars.contains("\u{1B}") { return input }
        var output = String.UnicodeScalarView()
        for scalar in input.unicodeScalars {
            switch self {
            case .text:
                if scalar == "\u{1B}" { self = .escape }
                else { output.append(scalar) }
            case .escape:
                switch scalar {
                case "[": self = .controlSequence
                case "]": self = .command
                default: self = .text
                }
            case .controlSequence:
                if (0x40...0x7E).contains(scalar.value) { self = .text }
            case .command, .commandEscape:
                if scalar == "\u{07}" || self == .commandEscape && scalar == "\\" {
                    self = .text
                } else {
                    self = scalar == "\u{1B}" ? .commandEscape : .command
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
