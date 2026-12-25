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
    final class Coordinator {
        private var renderedText = ""
        private var font: UIFont?
        private var textColor: UIColor?

        func update(
            _ textView: UITextView,
            to text: String,
            font: UIFont,
            textColor: UIColor
        ) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            if text != renderedText {
                if text.utf8.starts(with: renderedText.utf8) {
                    let suffix = String(decoding: text.utf8.dropFirst(renderedText.utf8.count), as: UTF8.self)
                    textView.textStorage.append(NSAttributedString(string: suffix, attributes: attributes))
                } else {
                    textView.attributedText = NSAttributedString(string: text, attributes: attributes)
                }
                renderedText = text
                textView.invalidateIntrinsicContentSize()
            }

            guard self.font != font || self.textColor != textColor else { return }

            self.font = font
            self.textColor = textColor
            textView.textStorage.addAttributes(
                attributes,
                range: NSRange(location: 0, length: textView.textStorage.length)
            )
            textView.typingAttributes.merge(attributes) { $1 }
        }
    }
}
