import Foundation

struct ChatOutputs {
    struct Item: Identifiable, Equatable {
        let reference: TranscriptMediaReference
        let displayPath: String
        let anchorID: String?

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

    @concurrent
    static func build(
        messages: [TranscriptMessage],
        toolGroups: [ToolCallGroup],
        workspaceRoot: String,
        streamingAssistantID: String? = nil
    ) async throws -> Self {
        var outputs = Self()
        var seen = Set<String>()
        let tools = ToolCallGroupAnchorLookup(groups: toolGroups)

        func append(_ path: String, anchorID: String?) {
            guard let file = FileReference.resolvedLocalFile(path, workspaceRoot: workspaceRoot),
                  seen.insert(file.absolute).inserted else { return }
            let item = Item(reference: .init(rawReference: file.absolute), displayPath: file.display, anchorID: anchorID)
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
                    if let path = outputPath(for: call) { append(path, anchorID: anchorID) }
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

    private static func outputPath(for tool: ToolCall) -> String? {
        guard tool.name == "image_generate" || tool.name == "create_file"
                || ToolCallSummaryFormatter.kind(forToolNamed: tool.name) == .write,
              ToolCallSummaryFormatter.completedSuccessfully(tool),
              !ToolCallDiff.resultReportsNoChange(for: tool) else { return nil }
        let result = tool.preview.flatMap(ToolCallDisplayFormatter.parsedJSONValue(from:))
        if tool.name == "image_generate" {
            if let path = tool.imagePath { return path }
            guard case let .object(fields)? = result else { return nil }
            if case let .string(path)? = fields["image"] { return path }
            if case let .object(meta)? = fields["meta"], case let .string(path)? = meta["image"] { return path }
            return nil
        }
        if case let .object(fields)? = result, case let .string(path)? = fields["resolved_path"] { return path }
        guard case let .string(path)? = tool.args?["path"] else { return nil }
        return path
    }
}
