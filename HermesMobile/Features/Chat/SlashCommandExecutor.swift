import Foundation
import SwiftData

enum SlashCommandExecutionResult: Equatable {
    case executed(message: String?)
    case openedSession(SessionSummary)
    case openedHermesSession(HermesSessionChat)
    case replacedHermesSession(HermesSessionChat)
    case openedHermesSessionList(HermesSessionListEntry)
    case prefill(String)
    case sendAsMessage
    case unsupported(friendlyMessage: String)
    case needsSubArg
    case notDelivered
}

enum SlashCommandExecutor {
    static func parse(_ text: String) -> ParsedSlashQuery? {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else { return nil }
        return ParsedSlashQuery(query: text)
    }

    @MainActor
    static func execute(
        text: String,
        viewModel: ChatViewModel,
        modelContext: ModelContext? = nil
    ) async -> SlashCommandExecutionResult {
        guard let parsed = parse(text) else { return .sendAsMessage }
        let name = parsed.commandName
        guard !name.isEmpty else { return .needsSubArg }

        if let command = parsed.command {
            return await viewModel.executeSlashCommand(command, args: parsed.argQuery, modelContext: modelContext)
        }
        if let message = unsupportedMessage(for: name) {
            return .unsupported(friendlyMessage: message)
        }
        return await viewModel.executeSkillShortcutCommand(name: name, args: parsed.argQuery) ?? .sendAsMessage
    }

    static let unavailableMessage = String(localized: "This command is not available in the mobile app.")

    static func unsupportedMessage(for commandName: String) -> String? {
        switch commandName.lowercased() {
        case "terminal":
            return String(localized: "Terminal is not available in the mobile app.")
        case "theme":
            return String(localized: "Theme switching is not available from mobile slash commands.")
        case "voice":
            return String(localized: "Voice commands are not available in the mobile app.")
        case "yolo":
            return String(localized: "YOLO mode is not available in the mobile app.")
        case "skill":
            return String(localized: "Use `/skills [query]` to search skills.")
        default:
            return nil
        }
    }
}
