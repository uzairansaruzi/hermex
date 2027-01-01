import Foundation

@MainActor
@Observable
final class ChatOutputNavigation {
    var page: ChatOutputs.Page?
    var selection: ChatOutputs.Item?
}

struct ChatOutputs {
    struct Page {
        let id: ObjectIdentifier
        let rows: [TranscriptMessage]
        let toolGroups: [ToolCallGroup]
    }

    struct Item: Identifiable, Equatable {
        let reference: TranscriptMediaReference
        let displayPath: String
        let mention: WorkspaceFileMention?
        let anchorID: String?
        let toolRenderID: String?
        let pageID: ObjectIdentifier?

        var id: String { reference.id }
        var name: String { reference.displayName }
        var folder: String? {
            guard let slash = displayPath.lastIndex(of: "/") else { return nil }
            return String(displayPath[..<slash])
        }

        var kind: LocalizedStringResource {
            switch reference.mediaKind {
            case .image: "Image"
            case .audio: "Audio"
            case .video: "Video"
            case .unsupported: reference.isHTMLReportCandidate ? "Report" : "File"
            }
        }

        func destination(
            in rows: [TranscriptMessage], showsCards: Bool, headings: [String: TranscriptTurnSpeaker],
            terminalReplies: Set<String>, folds: TranscriptTurnFolds, expanded: Set<String>, bottom: String
        ) -> (renderID: String, row: String?, expand: String?)? {
            var row = rows.first { $0.anchorID == anchorID }
            guard row != nil || anchorID == nil else { return nil }
            let tool = showsCards ? toolRenderID : nil
            if toolRenderID != nil, !showsCards {
                let limit = row?.loadedIndex ?? Int.max
                row = rows.last { candidate in
                    guard candidate.loadedIndex < limit || (candidate.loadedIndex == limit && candidate.message.role == "assistant")
                    else { return false }
                    return headings[candidate.renderID] != nil || terminalReplies.contains(candidate.renderID)
                } ?? rows.first { headings[$0.renderID] != nil }
            }
            let turn = row.flatMap { folds.turnHidingOutput(at: $0.renderID, tool: tool != nil, expanded: expanded) }
            return (tool ?? row?.renderID ?? bottom, row?.renderID, turn)
        }
    }

    private(set) var images: [Item] = []
    private(set) var files: [Item] = []

    var offersMention: Bool { (images + files).contains { $0.mention != nil } }

    func item(at path: String) -> Item? {
        images.first { $0.id == path } ?? files.first { $0.id == path }
    }

    struct LiveTools {
        let anchorID: String?
        let calls: [ToolCall]
        let segments: [LiveActivitySegment]
    }

    @concurrent
    static func build(
        messages: [TranscriptMessage],
        toolGroups: [ToolCallGroup],
        workspaceRoot: String,
        streamingAssistantID: String? = nil,
        liveTools: LiveTools? = nil,
        page: Page? = nil
    ) async throws -> Self {
        try Task.checkCancellation()
        var outputs = Self()
        var seen = Set<String>()
        var groups = toolGroups
        if let liveTools, !liveTools.calls.isEmpty {
            let anchor = liveTools.anchorID.flatMap { id in messages.contains { $0.anchorID == id } ? id : nil }
            for segment in liveTools.segments where segment.kind == .tools {
                groups.append(ToolCallGroup(id: segment.id, anchorMessageID: anchor,
                                            toolCalls: Array(liveTools.calls[segment.range])))
            }
        }
        var pageID: ObjectIdentifier?

        func append(_ path: String, anchorID: String?, toolRenderID: String? = nil) {
            guard let file = FileReference.resolvedLocalFile(path, workspaceRoot: workspaceRoot),
                  seen.insert(file.absolute).inserted else { return }
            let item = Item(reference: .init(rawReference: file.absolute), displayPath: file.display,
                            mention: file.isInWorkspace ? WorkspaceFileMention(path: file.display) : nil,
                            anchorID: anchorID, toolRenderID: toolRenderID, pageID: pageID)
            if item.reference.isRasterImageCandidate {
                outputs.images.append(item)
            } else {
                outputs.files.append(item)
            }
        }

        func appendTools(at anchorID: String?, in tools: ToolCallGroupAnchorLookup) throws {
            for group in tools.groups(anchorMessageID: anchorID).reversed() {
                for call in group.toolCalls.reversed() {
                    try Task.checkCancellation()
                    for path in outputPaths(for: call) {
                        try Task.checkCancellation()
                        append(path, anchorID: anchorID, toolRenderID: group.transcriptRenderID(for: call))
                    }
                }
            }
        }

        func appendReply(_ text: String, anchorID: String) throws {
            let segments = TranscriptMediaSegmentCache.segments(
                in: text, workspaceRoot: workspaceRoot, resolvesBarePaths: true,
                isStreaming: pageID == nil && anchorID == streamingAssistantID
            )
            for segment in segments {
                try Task.checkCancellation()
                switch segment {
                case .media(let reference):
                    if case .localPath(let path) = reference.source { append(path, anchorID: anchorID) }
                case .text(let text):
                    guard text.contains("["), let markdown = try? AttributedString(markdown: text) else { continue }
                    for run in markdown.runs {
                        if let link = run.link, let file = FileReference.localLinkPath(link, workspaceRoot: workspaceRoot) {
                            append(file, anchorID: anchorID)
                        }
                    }
                }
            }
        }

        func appendRows(_ rows: [TranscriptMessage], groups: [ToolCallGroup]) throws {
            let tools = ToolCallGroupAnchorLookup(groups: groups)
            try appendTools(at: nil, in: tools)
            for row in rows.reversed() {
                try Task.checkCancellation()
                if row.message.role == "assistant", let text = row.message.content {
                    try appendReply(text, anchorID: row.anchorID)
                }
                try appendTools(at: row.anchorID, in: tools)
            }
        }

        try appendRows(messages, groups: groups)
        if let page {
            pageID = page.id
            try appendRows(page.rows, groups: page.toolGroups)
        }
        return outputs
    }

    static func isOutputCandidate(_ tool: ToolCall) -> Bool {
        tool.isCompleted && (tool.name == "image_generate" || tool.name == "create_file"
            || ToolCallSummaryFormatter.kind(forToolNamed: tool.name) == .write)
    }

    private static func outputPaths(for tool: ToolCall) -> [String] {
        guard isOutputCandidate(tool), ToolCallSummaryFormatter.completedSuccessfully(tool),
              !ToolCallDiff.resultReportsNoChange(for: tool) else { return [] }
        if tool.name == "image_generate" {
            guard let image = ToolCallImage.reference(for: tool, status: .success),
                  case let .localPath(path) = image.source else { return [] }
            return [path]
        }
        let paths = ToolCallSummaryFormatter.rawChangedPaths(args: tool.args ?? [:])
        if Set(paths).count <= 1, let preview = tool.preview,
           case let .object(fields)? = ToolCallDisplayFormatter.parsedJSONValue(from: preview),
           case let .string(path)? = fields["resolved_path"], !path.isEmpty {
            return [path]
        }
        return paths
    }
}
