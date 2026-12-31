import Foundation

struct ApprovalReview: Equatable {
    struct FileChange: Equatable {
        enum Content: Equatable {
            case patch(String, isPartial: Bool, isNumbered: Bool)
            case replacement(old: String?, new: String, isWholeFile: Bool)
        }

        let paths: [String]
        let content: Content

        var isPartial: Bool {
            if case .patch(_, isPartial: true, _) = content { return true }
            return false
        }

        var isExcerpt: Bool {
            if case .replacement(_, _, isWholeFile: false) = content { return true }
            return false
        }

        var name: String {
            guard paths.count == 1 else { return String(localized: "Files") }
            return paths[0].split(separator: "/").last.map(String.init) ?? paths[0]
        }

        var location: String? {
            guard paths.count == 1 else { return paths.joined(separator: "\n") }
            return paths[0] == name ? nil : paths[0]
        }
    }

    struct Effect: Equatable {
        enum Action: String { case send, draft, delete }

        private static let unreadRecipientMarkers: Set<String> = ["some recipients", "thread recipients", "draft recipients"]

        let action: Action
        let account: String?
        let recipients: [String]
        let isReversible: Bool?
        let unreadable: [String]

        var hasUnreadRecipients: Bool { !Self.unreadRecipientMarkers.isDisjoint(with: unreadable) }
        var hasDetails: Bool { !recipients.isEmpty || !unreadable.isEmpty }
    }

    struct Machine: Equatable {
        enum Place: Equatable {
            case hermesHost, personalDevice, ssh
            case backend(String)
        }

        enum Files: Equatable {
            case unlimited, unknown
            case listed([String])
        }

        enum Network: String { case on, off, unrestricted, unknown }

        struct Isolation: Equatable {
            let files: Files
            let reachesHostFiles: Bool
            let network: Network
        }

        let place: Place
        let isUnavailable: Bool
        let isolation: Isolation?
    }

    let reason: String?
    let change: FileChange?
    let effect: Effect?
    let machine: Machine?

    init?(_ json: BotJSON) {
        reason = json["why"].text?.nonEmpty
        change = FileChange(hostDiff: json["file_diff"]) ?? FileChange(proposal: json["edit"])
        effect = Effect(json["effect"])
        machine = Machine(runsOn: json["runs_on"], boundary: json["boundary"])
        if reason == nil, change == nil, effect == nil, machine == nil { return nil }
    }
}

extension ApprovalReview.FileChange {
    init?(hostDiff json: BotJSON) {
        guard let path = json["path"].text?.nonEmpty, let diff = json["diff"].text, diff.nonEmpty != nil else { return nil }
        let patchedFiles = diff.matches(of: /(?m)^ \*\*\*\s*(?:Update|Add|Delete|Move)\s+File:/).count
        self.init(paths: patchedFiles > 1 ? path.components(separatedBy: ", ") : [path],
                  content: .patch(diff, isPartial: json["partial"].flag != false, isNumbered: patchedFiles == 0))
    }

    init?(proposal json: BotJSON) {
        guard let path = json["path"].text?.nonEmpty, let new = json["new_text"].text else { return nil }
        let old = json["old_text"].text
        guard old != nil || json.fields?["old_text"] == .null else { return nil }
        guard let patched = json["paths"].reviewTexts else { return nil }
        guard patched.isEmpty else {
            self.init(paths: patched, content: .patch(new, isPartial: false, isNumbered: false))
            return
        }
        let isExcerpt = old != nil && json["arguments"]["old_string"].text == old
        self.init(paths: [path], content: .replacement(old: old, new: new, isWholeFile: !isExcerpt))
    }
}

extension ApprovalReview.Effect {
    init?(_ json: BotJSON) {
        guard let action = json["action"].text.flatMap(Action.init(rawValue:)),
              let recipients = json["recipients"].reviewTexts, let unreadable = json["unreadable"].reviewTexts else { return nil }
        self.init(action: action, account: json["account"].text?.nonEmpty,
                  recipients: recipients, isReversible: json["reversible"].flag, unreadable: unreadable)
    }
}

extension ApprovalReview.Machine {
    private static let backendNames = [
        "docker": "Docker", "modal": "Modal", "managed_modal": "Modal", "daytona": "Daytona", "vercel_sandbox": "Vercel Sandbox"
    ]

    init?(runsOn: BotJSON, boundary: BotJSON) {
        switch runsOn.text?.nonEmpty {
        case "local": place = .hermesHost
        case "device": place = .personalDevice
        case "ssh": place = .ssh
        case let name?: place = .backend(Self.backendNames[name] ?? name)
        case nil:
            guard boundary["host"].text == "device" else { return nil }
            place = .personalDevice
        }
        isUnavailable = boundary["availability"].text == "unavailable"
        guard boundary.fields != nil else {
            isolation = nil
            return
        }
        let mounts = boundary["mounts"]
        let files: Files
        switch mounts["scope"].text {
        case "listed": files = mounts["paths"] == .null ? .unknown : mounts["paths"].reviewTexts.map(Files.listed) ?? .unknown
        case "host", "device": files = .unlimited
        default: files = .unknown
        }
        isolation = Isolation(files: files, reachesHostFiles: mounts["host_access"].flag == true,
                              network: boundary["network"]["policy"].text.flatMap(Network.init(rawValue:)) ?? .unknown)
    }
}

private extension BotJSON {
    var reviewTexts: [String]? {
        if self == .null { return [] }
        guard let list else { return nil }
        let texts = list.compactMap { $0.text?.nonEmpty }
        return texts.count == list.count ? texts : nil
    }
}
