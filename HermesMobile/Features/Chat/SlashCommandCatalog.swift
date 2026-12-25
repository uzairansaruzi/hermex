import Foundation

struct SlashCommandScope: Equatable, Sendable {
    var builtins: [SlashCommand]
    var hostCommands: Set<String> = []
    var isHermes = false

    static let webui = SlashCommandScope(builtins: SlashCommandCatalog.allCommands)

    func command(named name: String) -> SlashCommand? {
        builtins.first { $0.name.lowercased() == name.lowercased() }
    }

    func completesOnHost(_ name: String) -> Bool {
        hostCommands.contains(name.lowercased())
    }
}

enum SlashCommandCatalog {
    static let allCommands: [SlashCommand] = [
        SlashCommand(
            name: "help",
            description: String(localized: "Show available slash commands"),
            action: .help
        ),
        SlashCommand(
            name: "clear",
            description: String(localized: "Clear this conversation on the server"),
            action: .clear
        ),
        SlashCommand(
            name: "model",
            description: String(localized: "Switch the active model"),
            argHint: String(localized: "model_name"),
            action: .model,
            subArgs: .models
        ),
        SlashCommand(
            name: "workspace",
            description: String(localized: "Switch the active workspace"),
            argHint: String(localized: "path"),
            action: .workspace,
            subArgs: .workspaces
        ),
        SlashCommand(
            name: "reasoning",
            description: String(localized: "Set reasoning effort level"),
            argHint: String(localized: "level"),
            action: .reasoning,
            subArgs: .reasoningLevels
        ),
        SlashCommand(
            name: "new",
            description: String(localized: "Start a new session"),
            action: .new
        ),
        SlashCommand(
            name: "stop",
            description: String(localized: "Stop the current response"),
            action: .stop
        ),
        SlashCommand(
            name: "title",
            description: String(localized: "Rename the current session"),
            argHint: String(localized: "name"),
            action: .title
        ),
        SlashCommand(
            name: "personality",
            description: String(localized: "Set the session personality"),
            argHint: String(localized: "name"),
            action: .personality,
            subArgs: .personalities
        ),
        SlashCommand(
            name: "skills",
            description: String(localized: "Search available skills"),
            argHint: String(localized: "query"),
            action: .skills,
            subArgs: .skills
        ),
        SlashCommand(
            name: "compress",
            description: String(localized: "Compress session context"),
            argHint: String(localized: "focus topic"),
            action: .compress
        ),
        SlashCommand(
            name: "compact",
            description: String(localized: "Alias for \("/compress")"),
            argHint: String(localized: "focus topic"),
            action: .compress
        ),
        SlashCommand(
            name: "retry",
            description: String(localized: "Retry the last turn"),
            action: .retry
        ),
        SlashCommand(
            name: "undo",
            description: String(localized: "Undo the last exchange"),
            action: .undo
        ),
        SlashCommand(
            name: "branch",
            description: String(localized: "Fork the conversation"),
            argHint: String(localized: "name"),
            action: .branch
        ),
        SlashCommand(
            name: "fork",
            description: String(localized: "Alias for \("/branch")"),
            argHint: String(localized: "name"),
            action: .branch
        ),
        SlashCommand(
            name: "queue",
            description: String(localized: "Queue a message for the next turn"),
            argHint: String(localized: "message"),
            action: .queue
        ),
        SlashCommand(
            name: "steer",
            description: String(localized: "Steer the active response"),
            argHint: String(localized: "message"),
            action: .steer
        ),
        SlashCommand(
            name: "interrupt",
            description: String(localized: "Stop the response and send a new message"),
            argHint: String(localized: "message"),
            action: .interrupt
        ),
        SlashCommand(
            name: "status",
            description: String(localized: "Show session status"),
            action: .status
        ),
        SlashCommand(
            name: "goal",
            description: String(localized: "Set or inspect a persistent goal"),
            argHint: "[status|pause|resume|clear|text]",
            action: .goal,
            subArgs: .goalActions
        ),
        SlashCommand(
            name: "btw",
            description: String(localized: "Ask a side question"),
            argHint: String(localized: "question"),
            action: .btw
        ),
        SlashCommand(
            name: "background",
            description: String(localized: "Run a parallel task"),
            argHint: String(localized: "prompt"),
            action: .background
        ),
        SlashCommand(
            name: "bg",
            description: String(localized: "Alias for \("/background")"),
            argHint: String(localized: "prompt"),
            action: .background
        )
    ]

    static func matching(_ query: String, in commands: [SlashCommand] = allCommands) -> [SlashCommand] {
        SlashCommandRanker.rank(commands, matching: query) { command in
            SlashRankableFields(name: command.name, description: command.description)
        }
    }

    static let builtinNames: Set<String> = Set(allCommands.map { $0.name.lowercased() })

    static func command(named name: String) -> SlashCommand? {
        allCommands.first { $0.name.lowercased() == name.lowercased() }
    }

    static let hermesCommands: [SlashCommand] = ["new", "stop", "model", "workspace", "reasoning", "personality", "title",
                                                 "goal", "btw", "background", "bg", "interrupt", "retry", "undo",
                                                 "compress", "compact", "branch", "fork"].compactMap(command(named:)) + [
        SlashCommand(
            name: "clear",
            description: String(localized: "Start a new chat with the same model and folder"),
            action: .clear
        ),
        SlashCommand(
            name: "sessions",
            description: String(localized: "Show this Profile’s sessions"),
            action: .sessions
        ),
        SlashCommand(
            name: "resume",
            description: String(localized: "Open a session by its ID or title"),
            argHint: String(localized: "name"),
            action: .resume
        ),
        SlashCommand(
            name: "yolo",
            description: String(localized: "Skip approvals in this chat, or ask again"),
            action: .yolo
        ),
        SlashCommand(
            name: "rollback",
            description: String(localized: "List, compare or restore the agent’s file checkpoints"),
            argHint: "[diff N | N [file]]",
            action: .rollback
        )
    ]

    static func hermesCommand(named name: String) -> SlashCommand? {
        hermesCommands.first { $0.name.lowercased() == name.lowercased() }
    }

    static let reasoningLevels = ["show", "hide", "none", "minimal", "low", "medium", "high", "xhigh"]
    static let goalActions = ["status", "pause", "resume", "clear"]
}
