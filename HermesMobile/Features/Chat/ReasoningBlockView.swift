import SwiftUI
import UIKit

struct ReasoningBlockView: View {
    let text: String
    let groupID: String
    let liveStreamID: String?
    var startedAt: Date?

    @AppStorage(ChatTranscriptDisplaySettings.thinkingAndToolCardsKey) private var thinkingAndToolCards = ThinkingAndToolCards.collapsed
    private var expansion = TranscriptDisclosure()

    init(text: String, groupID: String, liveStreamID: String? = nil, startedAt: Date? = nil) {
        self.groupID = groupID
        self.startedAt = startedAt
        self.text = text
        self.liveStreamID = liveStreamID
    }

    private var isExpanded: Bool {
        ChatTranscriptDisplaySettings.isCardExpanded(
            userToggled: expansion[.thought(groupID)],
            startsExpanded: thinkingAndToolCards.startsExpanded
        )
    }

    var body: some View {
        let _ = RenderProbe.hit(.reasoningBlock)
        if let displayText = ReasoningBlockContent.displayText(from: text) {
            let isLive = liveStreamID != nil
            let detail = isLive
                ? ReasoningSummaryFormatter.latestThought(in: displayText)
                : ReasoningSummaryFormatter.summary(for: displayText)

            TranscriptLogRowView(
                summary: isLive ? String(localized: "Thinking") : String(localized: "Thought"),
                detail: detail,
                isActive: isLive,
                startedAt: startedAt,
                disclosureKey: .thought(groupID),
                isExpanded: isExpanded,
                accessibilityLabel: isLive
                    ? String(localized: "Thinking, \(detail)")
                    : String(localized: "Thought, \(detail)"),
                copyText: { displayText },
                toggleExpansion: { expansion[.thought(groupID)] = !isExpanded }
            ) {
                Image("LucideBrain")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(isLive ? Color(.appAccent) : Color(.appTextSecondary))
                    .frame(width: 17, height: 17)
            } accessory: {
                EmptyView()
            } expandedBody: {
                reasoningText(displayText)
            }
        }
    }

    @ViewBuilder
    private func reasoningText(_ displayText: String) -> some View {
        if let liveStreamID {
            StreamingReasoningTextView(text: displayText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(liveStreamID)
        } else {
            Text(displayText)
                .font(AppFont.footnote())
                .foregroundStyle(.appPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum ReasoningBlockContent {
    static func displayText(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct StreamingReasoningChunk: Identifiable, Equatable {
    let id: Int
    let text: String
}

struct StreamingReasoningTextState: Equatable {
    static let targetChunkCharacterCount = 1_000
    static let maximumActiveTailCharacterCount = 1_500

    private(set) var stableChunks: [StreamingReasoningChunk] = []
    private(set) var activeTail = ""
    private(set) var sourceText = ""
    private var nextChunkID = 0

    init(text: String = "") {
        reset(with: text)
    }

    var reconstructedText: String {
        stableChunks.map(\.text).joined() + activeTail
    }

    mutating func update(with text: String) {
        guard text != sourceText else { return }

        guard text.utf8.starts(with: sourceText.utf8) else {
            reset(with: text)
            return
        }

        let appendedBytes = text.utf8.dropFirst(sourceText.utf8.count)
        activeTail.append(String(decoding: appendedBytes, as: UTF8.self))
        sourceText = text
        sealStableChunks()
    }

    mutating func reset(with text: String) {
        stableChunks = []
        activeTail = text
        sourceText = text
        nextChunkID = 0
        sealStableChunks()
    }

    private mutating func sealStableChunks() {
        while activeTail.count > Self.maximumActiveTailCharacterCount {
            let boundary = stableChunkBoundary(in: activeTail)
            let chunkText = String(activeTail[..<boundary])
            stableChunks.append(
                StreamingReasoningChunk(id: nextChunkID, text: chunkText)
            )
            nextChunkID += 1
            activeTail.removeSubrange(..<boundary)
        }
    }

    private func stableChunkBoundary(in text: String) -> String.Index {
        let target = text.index(
            text.startIndex,
            offsetBy: Self.targetChunkCharacterCount,
            limitedBy: text.endIndex
        ) ?? text.endIndex
        let searchStart = text.index(
            text.startIndex,
            offsetBy: Self.targetChunkCharacterCount / 2,
            limitedBy: text.endIndex
        ) ?? text.endIndex
        let searchEnd = text.index(
            text.startIndex,
            offsetBy: Self.maximumActiveTailCharacterCount,
            limitedBy: text.endIndex
        ) ?? text.endIndex

        var candidates: [String.Index] = []
        var searchCursor = searchStart
        while searchCursor < searchEnd,
              let range = text.range(
                  of: "\n\n",
                  range: searchCursor..<searchEnd
              ) {
            candidates.append(range.upperBound)
            searchCursor = range.upperBound
        }

        return candidates.min { lhs, rhs in
            abs(text.distance(from: target, to: lhs))
                < abs(text.distance(from: target, to: rhs))
        } ?? target
    }
}

enum StreamingReasoningTextStorageUpdate: Equatable {
    case unchanged
    case append(String)
    case replace(String)

    static func make(renderedText: String, newText: String) -> Self {
        guard renderedText != newText else { return .unchanged }
        guard newText.utf8.starts(with: renderedText.utf8) else {
            return .replace(newText)
        }

        let appendedBytes = newText.utf8.dropFirst(renderedText.utf8.count)
        return .append(String(decoding: appendedBytes, as: UTF8.self))
    }
}

class LiveReasoningTextView: UITextView {
    private var followsTail = true
    private var previousOffsetY: CGFloat = 0

    private var tailOffset: CGFloat {
        max(0, contentSize.height + adjustedContentInset.bottom - bounds.height)
    }

    override var contentOffset: CGPoint {
        didSet {
            if !followsTail, isScrollEnabled, contentOffset.y > oldValue.y, contentOffset.y >= tailOffset - 0.5 {
                followsTail = true
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        defer { previousOffsetY = contentOffset.y }
        guard isScrollEnabled else {
            followsTail = true
            return
        }

        let isAtTail = contentOffset.y >= tailOffset - 0.5
        if isAtTail {
            followsTail = true
        } else if isDragging, !isDecelerating, contentOffset.y < previousOffsetY {
            followsTail = false
        }
        guard followsTail, !isTracking, !isDragging, !isDecelerating else { return }
        if abs(contentOffset.y - tailOffset) > 0.5 {
            contentOffset = CGPoint(x: contentOffset.x, y: tailOffset)
        }
    }
}

private struct StreamingReasoningTextView: UIViewRepresentable {
    let text: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = LiveReasoningTextView()
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.showsVerticalScrollIndicator = true
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.isAccessibilityElement = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let font = UIFont.app(forTextStyle: .footnote, at: context.environment.dynamicTypeSize)
        let textColor = UIColor.appText
        let layoutDirection = context.environment.layoutDirection

        context.coordinator.update(
            textView,
            to: text,
            font: font,
            textColor: textColor
        )
        textView.textAlignment = layoutDirection == .rightToLeft ? .right : .left
        textView.accessibilityLabel = text
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let size = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        let layout = TranscriptLogRowBodyWindowLayout.resolve(
            contentHeight: ceil(size.height),
            cap: TranscriptLogRowMetrics.bodyWindowHeight
        )
        if uiView.isScrollEnabled != layout.scrolls {
            uiView.isScrollEnabled = layout.scrolls
        }
        return CGSize(width: width, height: layout.frameHeight)
    }

    @MainActor
    final class Coordinator: NSObject {
        private static let chunkIDAttribute = NSAttributedString.Key(
            "HermexStreamingReasoningChunkID"
        )

        private var state = StreamingReasoningTextState()
        private var renderedText = ""
        private var stableChunkIDs: [Int] = []
        private var stableUTF16Length = 0
        private var font: UIFont?
        private var textColor: UIColor?

        func update(
            _ textView: UITextView,
            to text: String,
            font: UIFont,
            textColor: UIColor
        ) {
            state.update(with: text)
            let storageUpdate = StreamingReasoningTextStorageUpdate.make(
                renderedText: renderedText,
                newText: state.sourceText
            )

            switch storageUpdate {
            case .unchanged:
                break
            case .append(let suffix):
                textView.textStorage.append(
                    NSAttributedString(
                        string: suffix,
                        attributes: [.font: font, .foregroundColor: textColor]
                    )
                )
            case .replace(let replacement):
                textView.attributedText = NSAttributedString(
                    string: replacement,
                    attributes: [.font: font, .foregroundColor: textColor]
                )
                stableChunkIDs = []
                stableUTF16Length = 0
            }

            renderedText = state.sourceText
            markNewStableChunks(in: textView.textStorage, from: state)
            updateAppearance(
                in: textView,
                font: font,
                textColor: textColor
            )

            if storageUpdate != .unchanged {
                textView.invalidateIntrinsicContentSize()
            }
        }

        private func markNewStableChunks(
            in textStorage: NSTextStorage,
            from state: StreamingReasoningTextState
        ) {
            let retainedIDs = state.stableChunks.prefix(stableChunkIDs.count).map(\.id)
            guard Array(retainedIDs) == stableChunkIDs else {
                stableChunkIDs = []
                stableUTF16Length = 0
                textStorage.removeAttribute(
                    Self.chunkIDAttribute,
                    range: NSRange(location: 0, length: textStorage.length)
                )
                markNewStableChunks(in: textStorage, from: state)
                return
            }

            for chunk in state.stableChunks.dropFirst(stableChunkIDs.count) {
                let length = chunk.text.utf16.count
                textStorage.addAttribute(
                    Self.chunkIDAttribute,
                    value: chunk.id,
                    range: NSRange(location: stableUTF16Length, length: length)
                )
                stableChunkIDs.append(chunk.id)
                stableUTF16Length += length
            }
        }

        private func updateAppearance(
            in textView: UITextView,
            font: UIFont,
            textColor: UIColor
        ) {
            guard self.font != font || self.textColor != textColor else { return }

            self.font = font
            self.textColor = textColor
            let fullRange = NSRange(location: 0, length: textView.textStorage.length)
            textView.textStorage.addAttributes(
                [.font: font, .foregroundColor: textColor],
                range: fullRange
            )
            textView.typingAttributes[.font] = font
            textView.typingAttributes[.foregroundColor] = textColor
        }
    }
}
