import Foundation

struct ChatOutputs {
    struct Item: Identifiable, Equatable {
        let reference: TranscriptMediaReference
        let displayPath: String
        let anchorID: String?
        let toolRenderID: String?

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
    }

    private(set) var images: [Item] = []
    private(set) var files: [Item] = []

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
        liveTools: LiveTools? = nil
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
        let tools = ToolCallGroupAnchorLookup(groups: groups)

        func append(_ path: String, anchorID: String?, toolRenderID: String? = nil) {
            guard let file = FileReference.resolvedLocalFile(path, workspaceRoot: workspaceRoot),
                  seen.insert(file.absolute).inserted else { return }
            let item = Item(reference: .init(rawReference: file.absolute), displayPath: file.display,
                            anchorID: anchorID, toolRenderID: toolRenderID)
            if item.reference.isRasterImageCandidate {
                outputs.images.append(item)
            } else {
                outputs.files.append(item)
            }
        }

        func appendTools(at anchorID: String?) throws {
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
                isStreaming: anchorID == streamingAssistantID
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

        try appendTools(at: nil)
        for row in messages.reversed() {
            try Task.checkCancellation()
            if row.message.role == "assistant", let text = row.message.content {
                try appendReply(text, anchorID: row.anchorID)
            }
            try appendTools(at: row.anchorID)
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
        let result = tool.preview.flatMap(ToolCallDisplayFormatter.parsedJSONValue(from:))
        if tool.name == "image_generate" {
            if let path = tool.imagePath { return [path] }
            guard case let .object(fields)? = result else { return [] }
            if case let .string(path)? = fields["image"] { return [path] }
            if case let .object(meta)? = fields["meta"], case let .string(path)? = meta["image"] { return [path] }
            return []
        }
        if case let .object(fields)? = result, case let .string(path)? = fields["resolved_path"], !path.isEmpty {
            return [path]
        }
        return ToolCallSummaryFormatter.rawChangedPaths(args: tool.args ?? [:])
    }
}
