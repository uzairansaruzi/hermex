import Foundation

struct HermesMCPServer: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case connected, failing, needsSignIn, awaitingReconnect, connecting, notStarted, disabled, notChecked
        case other(String)
    }

    enum TestResult: Equatable, Sendable {
        case passed(tools: Int)
        case failed(String?)

        init(_ reply: BotJSON) {
            if reply["ok"].flag == true {
                self = .passed(tools: reply["tools"].list?.count ?? 0)
            } else {
                self = .failed(reply["error"].text.flatMap { $0.isEmpty ? nil : $0 })
            }
        }
    }

    let name: String
    let status: Status
    let tools: Int?
    let transport: String?

    var id: String { name }

    init?(_ row: BotJSON) {
        guard let name = row["name"].text, !name.isEmpty else { return nil }
        self.name = name
        status = Status(row)
        let count = row["tools"].integer
        tools = count == 0 && status != .connected ? nil : count
        transport = row["transport"].text
    }
}

private extension HermesMCPServer.Status {
    init(_ row: BotJSON) {
        let word = row["status"].text ?? ""
        switch word {
        case "connected": self = .connected
        case "disabled": self = .disabled
        case _ where row["needs_auth"].flag == true: self = .needsSignIn
        case "failed": self = .failing
        case "connecting": self = .connecting
        case "lazy": self = .notStarted
        case "configured", "": self = .notChecked
        default: self = .other(word)
        }
    }
}
