import Foundation

struct SlashCommand: Identifiable, Equatable, Sendable {
    let name: String
    let description: String
    var argHint: String?
    let action: SlashCommandAction
    var subArgs = SlashCommandSubArgs.none

    var id: String { name }
}

enum SlashCommandAction: Sendable {
    case clear
    case stop
    case new
    case help
    case sessions
    case resume
    case model
    case workspace
    case reasoning
    case title
    case personality
    case skills
    case compress
    case retry
    case undo
    case branch
    case queue
    case steer
    case interrupt
    case status
    case btw
    case background
    case goal
    case yolo
    case rollback
}

enum SlashCommandSubArgs: Equatable, Sendable {
    case none
    case models
    case personalities
    case reasoningLevels
    case workspaces
    case skills
    case goalActions
}

extension SlashCommandSubArgs {
    var allowsSpaces: Bool {
        switch self {
        case .workspaces, .personalities, .skills:
            return true
        case .models, .reasoningLevels, .goalActions, .none:
            return false
        }
    }
}
