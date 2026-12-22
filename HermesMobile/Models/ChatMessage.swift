import Foundation

struct ChatMessage: Decodable, Equatable, Identifiable {
    var id: String {
        messageId ?? "\(role ?? "unknown")-\(timestamp ?? 0)-\(content ?? "")"
    }

    let role: String?
    let content: String?
    let timestamp: Double?
    let messageId: String?
    let name: String?
    let toolCallId: String?
    let toolUseId: String?
    let toolCalls: [JSONValue]?
    let contentParts: [JSONValue]?
    let reasoning: String?
    let attachments: [MessageAttachment]?
    let attachmentSource: String?
    let displayKind: String?
    let displayMetadata: [String: JSONValue]?
    var turnTps: Double?
    let turnDuration: Double?
    let rowID: Int?
    let isCompacted: Bool

    init(
        role: String?,
        content: String?,
        timestamp: Double?,
        messageId: String?,
        name: String? = nil,
        toolCallId: String? = nil,
        toolUseId: String? = nil,
        toolCalls: [JSONValue]? = nil,
        contentParts: [JSONValue]? = nil,
        reasoning: String? = nil,
        attachments: [MessageAttachment]? = nil,
        attachmentSource: String? = nil,
        displayKind: String? = nil,
        displayMetadata: [String: JSONValue]? = nil,
        turnTps: Double? = nil,
        turnDuration: Double? = nil,
        rowID: Int? = nil,
        isCompacted: Bool = false
    ) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.messageId = messageId
        self.name = name
        self.toolCallId = toolCallId
        self.toolUseId = toolUseId
        self.toolCalls = toolCalls
        self.contentParts = contentParts
        self.reasoning = reasoning
        self.attachments = attachments
        self.attachmentSource = attachmentSource
        self.displayKind = displayKind
        self.displayMetadata = displayMetadata
        self.turnTps = turnTps
        self.turnDuration = turnDuration
        self.rowID = rowID
        self.isCompacted = isCompacted
    }

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case timestamp
        case messageId
        case name
        case toolCallId
        case toolUseId
        case toolCalls
        case reasoning
        case attachments
        case displayKind
        case displayMetadata
        case turnTps = "_turnTps"
        case turnDuration = "_turnDuration"
        case displayKindSnake = "display_kind"
        case source = "_source"
        case underscoredTimestamp = "_ts"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let wireRole = container.decodeLossyStringIfPresent(forKey: .role)
        let source = try? container.decode(String.self, forKey: .source)
        if wireRole == "user", source == "delegation_wakeup" || source == "process_wakeup" {
            role = Self.backgroundWakeupRole
        } else {
            role = wireRole
        }
        let decodedContent = Self.decodeContentTolerantly(from: container)
        content = decodedContent.text
        timestamp = container.decodeLossyDoubleIfPresent(forKey: .underscoredTimestamp)
            ?? container.decodeLossyDoubleIfPresent(forKey: .timestamp)
        messageId = container.decodeLossyStringIfPresent(forKey: .messageId)
        name = container.decodeLossyStringIfPresent(forKey: .name)
        toolCallId = container.decodeLossyStringIfPresent(forKey: .toolCallId)
        toolUseId = container.decodeLossyStringIfPresent(forKey: .toolUseId)
        toolCalls = try? container.decodeIfPresent([JSONValue].self, forKey: .toolCalls)
        contentParts = decodedContent.parts
        reasoning = container.decodeLossyStringIfPresent(forKey: .reasoning)
        let decodedAttachments = Self.decodeAttachmentsTolerantly(from: container)
        attachments = Self.attachments(decodedAttachments, enrichedByMarkerIn: content)
        attachmentSource = nil
        displayKind = container.decodeLossyStringIfPresent(forKey: .displayKind)
            ?? container.decodeLossyStringIfPresent(forKey: .displayKindSnake)
        displayMetadata = try? container.decodeIfPresent([String: JSONValue].self, forKey: .displayMetadata)
        turnTps = container.decodeLossyDoubleIfPresent(forKey: .turnTps)
        turnDuration = container.decodeLossyDoubleIfPresent(forKey: .turnDuration)
        rowID = nil
        isCompacted = false
    }

    static let backgroundWakeupRole = "background_wakeup"
    static let steerDisplayKind = "steer"

    private static let steerMarkerOpen = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]"
    private static let steerMarkerClose = "[/OUT-OF-BAND USER MESSAGE]"

    var isSteerMessage: Bool {
        displayKind == Self.steerDisplayKind
            || (role == "user" && Self.isSteerWrappedContent(content))
    }

    var steerText: String {
        Self.strippedSteerText(from: content) ?? content ?? ""
    }

    static func strippedSteerText(from content: String?) -> String? {
        guard let content else { return nil }
        let lines = content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
        guard lines.count >= 2,
              lines[0].trimmingCharacters(in: .whitespaces) == Self.steerMarkerOpen,
              lines[lines.count - 1].trimmingCharacters(in: .whitespaces) == Self.steerMarkerClose
        else {
            return nil
        }
        return lines[1..<(lines.count - 1)]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSteerWrappedContent(_ content: String?) -> Bool {
        strippedSteerText(from: content) != nil
    }

    private static func attachments(
        _ decodedAttachments: [MessageAttachment]?,
        enrichedByMarkerIn content: String?
    ) -> [MessageAttachment]? {
        let inferredAttachments = MessageAttachment.inferredFromAttachedFilesMarker(in: content)

        guard let decodedAttachments, !decodedAttachments.isEmpty else {
            return inferredAttachments
        }

        guard let inferredAttachments, !inferredAttachments.isEmpty else {
            return decodedAttachments
        }

        var availableInferred = Array(inferredAttachments.enumerated())
        return decodedAttachments.enumerated().map { index, attachment in
            guard nonEmptyString(attachment.path) == nil,
                  let inferred = matchingInferredAttachment(
                    for: attachment,
                    at: index,
                    from: &availableInferred
                  )
            else {
                return attachment
            }

            return MessageAttachment(
                name: nonEmptyString(attachment.name) ?? inferred.name,
                path: nonEmptyString(inferred.path),
                mime: attachment.mime ?? inferred.mime,
                size: attachment.size ?? inferred.size,
                isImage: attachment.isImage ?? inferred.isImage
            )
        }
    }

    private static func matchingInferredAttachment(
        for attachment: MessageAttachment,
        at index: Int,
        from availableInferred: inout [(offset: Int, element: MessageAttachment)]
    ) -> MessageAttachment? {
        if let key = attachment.identityKey,
           let matchedIndex = availableInferred.firstIndex(where: { $0.element.identityKey == key }) {
            return availableInferred.remove(at: matchedIndex).element
        }

        guard let matchedIndex = availableInferred.firstIndex(where: { $0.offset == index }) else {
            return nil
        }

        return availableInferred.remove(at: matchedIndex).element
    }

    private static func nonEmptyString(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    private static func decodeContentTolerantly(
        from container: KeyedDecodingContainer<CodingKeys>
    ) -> (text: String?, parts: [JSONValue]?) {
        if let content = container.decodeLossyStringIfPresent(forKey: .content) {
            return (content, nil)
        }

        guard let value = try? container.decodeIfPresent(JSONValue.self, forKey: .content) else {
            return (nil, nil)
        }

        if case .array(let parts) = value {
            return (textContent(from: parts), parts)
        }

        return (value.compactJSONString, nil)
    }

    private static func textContent(from parts: [JSONValue]) -> String? {
        let text = parts.compactMap { part -> String? in
            if case .string(let value) = part {
                return value
            }

            guard case .object(let object) = part,
                  object["type"]?.stringValue == "text"
            else {
                return nil
            }

            return object["text"]?.stringValue
        }
        .joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)

        return text.isEmpty ? nil : text
    }

    private static func decodeAttachmentsTolerantly(
        from container: KeyedDecodingContainer<CodingKeys>
    ) -> [MessageAttachment]? {
        if let direct = try? container.decodeIfPresent([MessageAttachment].self, forKey: .attachments) {
            return direct
        }

        guard let jsonValues = try? container.decodeIfPresent([JSONValue].self, forKey: .attachments) else {
            return nil
        }

        let itemDecoder = JSONDecoder()
        itemDecoder.keyDecodingStrategy = .convertFromSnakeCase

        return jsonValues.compactMap { value in
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? itemDecoder.decode(MessageAttachment.self, from: data)
        }
    }
}

enum TranscriptTurnClassifier {
    static func anchorID(for message: ChatMessage, at index: Int, messageOffset: Int? = nil) -> String {
        if let messageID = nonEmpty(message.messageId) {
            return messageID
        }

        return "raw:\(max(0, messageOffset ?? 0) + index)"
    }

    static func isTurnBoundary(_ message: ChatMessage) -> Bool {
        if message.role == ChatMessage.backgroundWakeupRole { return true }
        if message.role == "delegation_completion" {
            return message.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        guard !message.isSteerMessage else { return false }
        return hasVisibleUserContent(message)
    }

    static func isToolResultOnlyMessage(_ message: ChatMessage) -> Bool {
        message.role == "user" && !hasVisibleUserContent(message)
    }

    static let initialTurnKey = "turn:start"

    static func userTurnKey(absoluteIndex: Int) -> String {
        "turn:user:\(absoluteIndex)"
    }

    static func latestTurnKey(in messages: [ChatMessage], messageOffset: Int? = nil) -> String {
        guard let index = messages.lastIndex(where: isTurnBoundary) else { return initialTurnKey }
        return userTurnKey(absoluteIndex: max(0, messageOffset ?? 0) + index)
    }

    static func assistantTurnKeysByAnchorID(_ messages: [ChatMessage], messageOffset: Int? = nil) -> [String: String] {
        var keysByMessageID: [String: String] = [:]
        var currentTurnKey = initialTurnKey

        for (messageIndex, message) in messages.enumerated() {
            if isTurnBoundary(message) {
                currentTurnKey = userTurnKey(absoluteIndex: max(0, messageOffset ?? 0) + messageIndex)
            }

            if message.role == "assistant" {
                keysByMessageID[anchorID(for: message, at: messageIndex, messageOffset: messageOffset)] = currentTurnKey
            }
        }

        return keysByMessageID
    }

    static func assistantAnchorID(
        forRawIndex rawIndex: Int,
        in messages: [ChatMessage],
        messageOffset: Int? = nil
    ) -> String? {
        guard messages.indices.contains(rawIndex) else { return nil }

        if messages[rawIndex].role == "assistant" {
            return anchorID(for: messages[rawIndex], at: rawIndex, messageOffset: messageOffset)
        }

        let lowerBound = previousUserBoundaryIndex(before: rawIndex, in: messages).map { $0 + 1 } ?? messages.startIndex
        if rawIndex > lowerBound {
            for index in stride(from: rawIndex - 1, through: lowerBound, by: -1) where messages[index].role == "assistant" {
                return anchorID(for: messages[index], at: index, messageOffset: messageOffset)
            }
        }

        let upperBound = nextUserBoundaryIndex(after: rawIndex, in: messages) ?? messages.endIndex
        if messages.index(after: rawIndex) < upperBound {
            for index in messages.index(after: rawIndex)..<upperBound where messages[index].role == "assistant" {
                return anchorID(for: messages[index], at: index, messageOffset: messageOffset)
            }
        }

        return nil
    }

    static func currentTurnAssistantAnchorIDs(in messages: [ChatMessage], messageOffset: Int? = nil) -> [String] {
        let latestUserIndex = messages.lastIndex { isTurnBoundary($0) }
        let startIndex = latestUserIndex.map { messages.index(after: $0) } ?? messages.startIndex
        guard startIndex < messages.endIndex else { return [] }

        return messages[startIndex...].enumerated().compactMap { offset, message in
            guard message.role == "assistant" else { return nil }
            return anchorID(for: message, at: startIndex + offset, messageOffset: messageOffset)
        }
    }

    private static func previousUserBoundaryIndex(before rawIndex: Int, in messages: [ChatMessage]) -> Int? {
        guard rawIndex > messages.startIndex else { return nil }

        for index in stride(from: rawIndex - 1, through: messages.startIndex, by: -1) where isTurnBoundary(messages[index]) {
            return index
        }

        return nil
    }

    private static func nextUserBoundaryIndex(after rawIndex: Int, in messages: [ChatMessage]) -> Int? {
        let nextIndex = messages.index(after: rawIndex)
        guard nextIndex < messages.endIndex else { return nil }

        return messages[nextIndex...].firstIndex { isTurnBoundary($0) }
    }

    private static func hasVisibleUserContent(_ message: ChatMessage) -> Bool {
        guard message.role == "user" else { return false }

        if message.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return true
        }

        return message.attachments?.isEmpty == false
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

extension KeyedDecodingContainer {
    func decodeLossyStringIfPresent(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return "\(value)"
        }

        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return "\(value)"
        }

        if let value = try? decodeIfPresent(Bool.self, forKey: key) {
            return value ? "true" : "false"
        }

        return nil
    }

    func decodeLossyDoubleIfPresent(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value
        }

        guard let stringValue = try? decodeIfPresent(String.self, forKey: key) else {
            return nil
        }

        return Double(stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func decodeLossyIntIfPresent(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Double.self, forKey: key),
           value.isFinite {
            return Int(exactly: value.rounded(.towardZero))
        }

        guard let stringValue = try? decodeIfPresent(String.self, forKey: key) else {
            return nil
        }

        let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed) {
            return value
        }

        guard let value = Double(trimmed),
              value.isFinite
        else {
            return nil
        }

        return Int(exactly: value.rounded(.towardZero))
    }

    func decodeLossyBoolIfPresent(forKey key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) {
            return value
        }

        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            switch value {
            case 0:
                return false
            case 1:
                return true
            default:
                return nil
            }
        }

        guard let stringValue = try? decodeIfPresent(String.self, forKey: key) else {
            return nil
        }

        switch stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes":
            return true
        case "false", "0", "no":
            return false
        default:
            return nil
        }
    }
}

private extension JSONValue {
    var stringValue: String? {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            return value.formatted()
        case .bool(let value):
            return value ? "true" : "false"
        case .object, .array, .null:
            return nil
        }
    }

    var compactJSONString: String? {
        guard let data = try? JSONEncoder().encode(self) else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }
}

extension ChatMessage {
    private static let errorSurfaceLayers: Set = ["provider", "endpoint", "streaming", "auth", "billing", "gateway", "runtime", "disk"]

    var failedTurnErrorText: String? {
        guard displayKind == "failed_turn", let metadata = displayMetadata,
              case let .object(surface) = metadata["error_surface"],
              let layer = Self.nonBlankString(surface["layer"]), Self.errorSurfaceLayers.contains(layer) else { return nil }
        let error = Self.nonBlankString(metadata["error"])
        guard let reason = Self.nonBlankString(surface["message"]) ?? error else { return nil }
        guard let error, error != reason else { return reason }
        return reason + "\n" + error
    }

    var assistantDisplayText: String {
        guard let reason = failedTurnErrorText else { return content ?? "" }
        guard let content, !content.isEmpty else { return reason }
        return reason + "\n\n" + content
    }

    private static func nonBlankString(_ value: JSONValue?) -> String? {
        guard case let .string(raw) = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
