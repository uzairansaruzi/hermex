import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ComposerTextInputHeight {
    static let expandedMinimum: CGFloat = 30

    static let shortViewportHeight: CGFloat = 360
    static let shortViewportMinimum: CGFloat = 44

    static func expanded(measured: CGFloat, verticalSizeClass: UserInterfaceSizeClass?, isViewportShort: Bool) -> CGFloat {
        if isViewportShort { return min(max(expandedMinimum, measured), shortViewportMinimum) }
        return verticalSizeClass == .compact ? expandedMinimum : max(expandedMinimum, measured)
    }
}

extension EnvironmentValues {
    @Entry var composerViewportHeight: CGFloat = .infinity

    var composerViewportIsShort: Bool {
        composerViewportHeight < ComposerTextInputHeight.shortViewportHeight
    }
}

struct ComposerTextInputView: View {
    @Binding var text: String
    @Binding var selection: ComposerSelection
    @Binding var isFocused: Bool
    @Binding var inputHeight: CGFloat

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var minimumLineHeight: CGFloat = 24
    @Environment(\.composerViewportHeight) private var viewportHeight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SessionChatPreferences.returnSendsKey) private var returnSends = false

    @State private var renderedChips: [ComposerChipToken] = []
    @State private var editorWidth: CGFloat?

    let isDisabled: Bool
    let isCollapsed: Bool
    var isSearching = false
    let keyboardCommands: ComposerKeyboardCommands
    let verticalPadding: CGFloat
    let chipSkills: [SkillSlashSuggestion]
    let chipFilePaths: Set<String>
    var chipBots: [String: ComposerBotReference] = [:]
    var chipSessions: HermesSessionReferenceCatalog?
    let quotes: [ComposerQuote]
    let onAttach: (ComposerDropRoute) -> Void
    let onTapChip: (ComposerChipToken) -> Void
    let onTapQuote: (ComposerQuote) -> Void
    let onRemoveQuote: (UUID) -> Void
    var recallLastSentText: (() -> String?)? = nil
    var onPasteLargeText: ((String) -> Void)? = nil

    var placeholder = String(localized: "Ask anything...")
    var acceptsAttachments = true
    var documentID: UUID?
    var collapsedHorizontalPadding: CGFloat = 16
    var collapsedLineLimit = 1
    var fillsViewport = false

    private var fieldHeight: CGFloat? {
        if isCollapsed || isSearching { return 0 }
        if fillsViewport { return nil }
        let viewportIsShort = viewportHeight < ComposerTextInputHeight.shortViewportHeight
        if viewportHeight == .infinity {
            return verticalSizeClass == .compact ? 72 : max(72, inputHeight)
        }
        if viewportIsShort, dynamicTypeSize.isAccessibilitySize {
            let twoLines = minimumLineHeight * 2
            let reserve = 3 * ChatComposerMetrics.actionSize
            if viewportHeight >= twoLines + reserve {
                return max(minimumLineHeight, min(inputHeight, twoLines))
            }
        }
        return max(minimumLineHeight, ComposerTextInputHeight.expanded(
            measured: inputHeight, verticalSizeClass: verticalSizeClass, isViewportShort: viewportIsShort
        ))
    }

    var body: some View {
        ZStack(alignment: isCollapsed ? .leading : .topLeading) {
            ComposerTextView(
                text: $text,
                selection: $selection,
                layoutWidth: editorWidth,
                isFocused: $isFocused,
                isDisabled: isDisabled,
                keyboardCommands: keyboardCommands,
                returnSends: returnSends,
                chipSkills: chipSkills,
                chipFilePaths: chipFilePaths,
                chipBots: chipBots,
                chipSessions: chipSessions,
                quotes: quotes,
                renderedChips: $renderedChips,
                onTapChip: onTapChip,
                onTapQuote: onTapQuote,
                onRemoveQuote: onRemoveQuote,
                recallLastSentText: recallLastSentText,
                onHeightChange: updateMeasuredHeight,
                onAttach: onAttach,
                onPasteLargeText: onPasteLargeText,
                acceptsAttachments: acceptsAttachments,
                documentID: documentID,
                accessibilityLabel: placeholder
            )
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width in
                if width > 0 { editorWidth = width }
            }
            .frame(height: fieldHeight)
            .frame(maxHeight: fillsViewport ? .infinity : nil)
            .padding(.vertical, isCollapsed ? 0 : verticalPadding)
            .padding(.horizontal, 16)
            .opacity(isCollapsed ? 0 : 1)
            .allowsHitTesting(!isCollapsed)
            .accessibilityHidden(isCollapsed || isSearching)

            if isCollapsed && !isSearching {
                ComposerCollapsedDraft(
                    draft: text,
                    chips: renderedChips,
                    placeholder: placeholder,
                    lineLimit: collapsedLineLimit,
                    horizontalPadding: collapsedHorizontalPadding,
                    accentsGitReferences: chipSessions != nil,
                    onEdit: { if !isDisabled { isFocused = true } },
                    onTapChip: onTapChip
                )
            } else if !isSearching && text.isEmpty && quotes.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.appSecondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, verticalPadding)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: isCollapsed ? 44 : nil, alignment: isCollapsed ? .leading : .topLeading)
    }

    private func updateMeasuredHeight(_ newHeight: CGFloat) {
        if inputHeight != newHeight { inputHeight = newHeight }
    }
}

private struct ComposerCollapsedDraft: View {
    let draft: String
    let chips: [ComposerChipToken]
    let placeholder: String
    let lineLimit: Int
    let horizontalPadding: CGFloat
    var accentsGitReferences = false
    let onEdit: () -> Void
    let onTapChip: (ComposerChipToken) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAppearance) private var appearance
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        line
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .foregroundStyle(draft.isEmpty ? Color(.appTextSecondary) : Color(.appText))
            .padding(.horizontal, horizontalPadding)
            .padding(.top, lineLimit > 1 ? 7 : 0)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { point in
                            if let layout = layouts.first, let chip = chip(at: point, in: layout, proxy: proxy) {
                                onTapChip(chip)
                            } else {
                                onEdit()
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenDraft))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Edit Message"))
            .accessibilityAction { onEdit() }
            .accessibilityActions {
                ForEach(Set(tokens.filter { $0.openLabel != nil }.map(\.source)).sorted(), id: \.self) { source in
                    if let token = tokens.first(where: { $0.source == source }), let label = token.openLabel {
                        Button("Open \(label)") { onTapChip(token) }
                    }
                }
            }
    }

    private func chip(at point: CGPoint, in layout: Text.LayoutKey.AnchoredLayout, proxy: GeometryProxy) -> ComposerChipToken? {
        let origin = proxy[layout.origin]
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        for run in layout.layout.flatMap({ $0 }) where run.typographicBounds.rect.contains(local) {
            if let file = run[ComposerFileAttribute.self] {
                return tokens.first(where: { $0.filePath == file.path })
            }
            if let session = run[ComposerSessionAttribute.self] {
                return tokens.first(where: { $0.sessionReference == session.reference })
            }
        }
        return nil
    }

    private var tokens: [ComposerChipToken] {
        ComposerChipTextLine.validTokens(chips, in: draft)
    }

    private var line: Text {
        guard !draft.isEmpty else { return Text(placeholder) }
        return ComposerChipTextLine.text(draft, tokens: tokens, style: chipStyle, marksFiles: true,
                                         accentsGitReferences: accentsGitReferences)
    }

    private var spokenDraft: String {
        draft.isEmpty ? placeholder : ComposerChipTokenizer.spokenText(in: draft, tokens: tokens)
    }

    private var chipStyle: ComposerChipTextStyle {
        ComposerChipTextStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            layoutDirection: layoutDirection,
            dynamicTypeSize: dynamicTypeSize,
            displayScale: displayScale,
            appearance: appearance
        )
    }
}

private struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: ComposerSelection
    let layoutWidth: CGFloat?
    @Binding var isFocused: Bool
    let isDisabled: Bool
    let keyboardCommands: ComposerKeyboardCommands
    let returnSends: Bool
    let chipSkills: [SkillSlashSuggestion]
    let chipFilePaths: Set<String>
    let chipBots: [String: ComposerBotReference]
    let chipSessions: HermesSessionReferenceCatalog?
    let quotes: [ComposerQuote]
    @Binding var renderedChips: [ComposerChipToken]
    let onTapChip: (ComposerChipToken) -> Void
    let onTapQuote: (ComposerQuote) -> Void
    let onRemoveQuote: (UUID) -> Void
    let recallLastSentText: (() -> String?)?
    let onHeightChange: (CGFloat) -> Void
    let onAttach: (ComposerDropRoute) -> Void
    let onPasteLargeText: ((String) -> Void)?

    let acceptsAttachments: Bool
    let documentID: UUID?
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            documentID: documentID,
            selection: $selection,
            isFocused: $isFocused,
            renderedChips: $renderedChips,
            onHeightChange: onHeightChange
        )
    }

    func makeUIView(context: Context) -> ComposerChipTextView {
        let textView = ComposerChipTextView()
        textView.delegate = context.coordinator
        textView.textDropDelegate = context.coordinator
        textView.wantsDeferredFocus = { [weak coordinator = context.coordinator] in coordinator?.isFocused == true }
        textView.backgroundColor = .clear
        textView.font = .app(forTextStyle: .body, at: context.environment.dynamicTypeSize)
        context.coordinator.fontFamily = AppFontSettings.shared.family
        textView.adjustsFontForContentSizeCategory = true
        textView.isScrollEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContentType = .none
        textView.allowsEditingTextAttributes = false
        return textView
    }

    func updateUIView(_ textView: ComposerChipTextView, context: Context) {
        context.coordinator.onHeightChange = onHeightChange
        textView.layoutWidth = layoutWidth
        if context.coordinator.fontFamily != AppFontSettings.shared.family {
            context.coordinator.fontFamily = AppFontSettings.shared.family
            textView.font = .app(forTextStyle: .body, at: context.environment.dynamicTypeSize)
            textView.refreshChipsIfNeeded()
        }
        let isRTL = context.environment.layoutDirection == .rightToLeft
        textView.applyPresentationStyle(isRightToLeft: isRTL, isDisabled: isDisabled)
        textView.acceptsAttachments = acceptsAttachments
        textView.accessibilityLabel = accessibilityLabel
        let pasteTypes = acceptsAttachments
            ? [UTType.fileURL.identifier, UTType.image.identifier, UTType.text.identifier]
            : [UTType.plainText.identifier]
        if textView.pasteConfiguration?.acceptableTypeIdentifiers != pasteTypes {
            textView.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: pasteTypes)
        }
        context.coordinator.acceptsAttachments = acceptsAttachments
        context.coordinator.syncEditing(for: textView, isDisabled: isDisabled)
        textView.keyboardCommands = keyboardCommands
        textView.returnSends = returnSends
        textView.recallLastSentText = recallLastSentText
        textView.onAttach = onAttach
        textView.onPasteLargeText = onPasteLargeText
        textView.onTapChip = onTapChip
        textView.onTapQuote = onTapQuote
        textView.onRemoveQuote = onRemoveQuote
        textView.quotes = quotes
        textView.chipSkills = chipSkills
        textView.chipFilePaths = chipFilePaths
        textView.chipBots = chipBots
        textView.chipSessions = chipSessions
        context.coordinator.onAttach = onAttach
        context.coordinator.showDocument(documentID, text: $text, in: textView)
        context.coordinator.applyBoundText(text, generation: selection.publishGeneration, to: textView)
        context.coordinator.syncSelection(selection, to: textView, expecting: text)
        context.coordinator.applyingBoundValue { textView.refreshChipsIfNeeded() }
        context.coordinator.publishRenderedChips(of: textView)
        context.coordinator.syncFocus(for: textView, shouldFocus: isFocused, isDisabled: isDisabled)
        context.coordinator.reportHeight(for: textView)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
        @Binding var text: String
        @Binding var selection: ComposerSelection
        @Binding var isFocused: Bool
        @Binding var renderedChips: [ComposerChipToken]
        var onHeightChange: (CGFloat) -> Void
        var acceptsAttachments = true
        var fontFamily = AppFontFamily.sanFrancisco
        var onAttach: (ComposerDropRoute) -> Void = { _ in }
        private var documentID: UUID?
        private var heightUpdatePending = false
        private var pendingFocusTarget: Bool?
        private var pendingEditingTarget: Bool?
        private var isApplyingBoundValue = false
        private var appliedSelectionRevision = 0
        private var publishGeneration = 0

        init(
            text: Binding<String>,
            documentID: UUID?,
            selection: Binding<ComposerSelection>,
            isFocused: Binding<Bool>,
            renderedChips: Binding<[ComposerChipToken]>,
            onHeightChange: @escaping (CGFloat) -> Void
        ) {
            _text = text
            self.documentID = documentID
            _selection = selection
            _isFocused = isFocused
            _renderedChips = renderedChips
            self.onHeightChange = onHeightChange
        }

        func publishRenderedChips(of textView: ComposerChipTextView) {
            let chips = textView.renderedTokens
            guard renderedChips != chips else { return }

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView,
                      textView.renderedTokens == chips,
                      self.renderedChips != chips
                else {
                    return
                }
                self.renderedChips = chips
            }
        }

        func showDocument(_ documentID: UUID?, text: Binding<String>, in textView: ComposerChipTextView) {
            _text = text
            guard self.documentID != documentID else { return }
            self.documentID = documentID
            applyingBoundValue { textView.replaceDocument(with: text.wrappedValue) }
        }

        func applyBoundText(_ text: String, generation: Int, to textView: ComposerChipTextView) {
            let current = textView.sourceText
            guard current != text else { return }

            if let marked = textView.markedTextRange {
                guard ComposerMarkedText.isDeliberateReplacement(
                    text,
                    editorText: current,
                    marked: markedRange(of: textView, marked: marked),
                    isCurrent: generation >= publishGeneration
                ) else {
                    return
                }

                applyingBoundValue { textView.replaceDocument(with: text) }
                return
            }

            applyingBoundValue {
                if textView.isEditable,
                   !current.isEmpty,
                   !text.isEmpty,
                   let edit = ComposerTextEdit.between(current: current, target: text),
                   let range = textView.displayTextRange(forSourceRange: edit.range) {
                    textView.replace(range, withText: edit.replacement)
                }

                if textView.sourceText != text {
                    textView.replaceDocument(with: text)
                }
            }
        }

        func syncSelection(
            _ selection: ComposerSelection,
            to textView: ComposerChipTextView,
            expecting expectedText: String
        ) {
            guard textView.markedTextRange == nil, textView.sourceText == expectedText else { return }

            guard selection.revision == appliedSelectionRevision else {
                appliedSelectionRevision = selection.revision

                let clamped = ComposerChipTextView.clamp(selection.range, toLengthOf: expectedText)
                if textView.sourceSelection != clamped {
                    applyingBoundValue { textView.sourceSelection = clamped }
                }
                textView.scrollRangeToVisible(textView.selectedRange)
                return
            }

            publishSelection(of: textView)
        }

        private func publishSelection(of textView: ComposerChipTextView) {
            let range = textView.sourceSelection
            guard selection.range != range else { return }

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView,
                      textView.sourceSelection == range,
                      self.selection.range != range
                else {
                    return
                }
                self.selection.range = range
            }
        }

        private func markedRange(of textView: UITextView, marked: UITextRange) -> NSRange {
            NSRange(
                location: textView.offset(from: textView.beginningOfDocument, to: marked.start),
                length: textView.offset(from: marked.start, to: marked.end)
            )
        }

        func applyingBoundValue(_ body: () -> Void) {
            let wasApplying = isApplyingBoundValue
            isApplyingBoundValue = true
            body()
            isApplyingBoundValue = wasApplying
        }

        func syncEditing(for textView: UITextView, isDisabled: Bool) {
            let editable = !isDisabled
            guard textView.isEditable != editable || textView.isSelectable != editable else {
                pendingEditingTarget = nil
                return
            }
            guard pendingEditingTarget != editable else { return }
            pendingEditingTarget = editable
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, self.pendingEditingTarget == editable else { return }
                self.pendingEditingTarget = nil
                if !editable, textView.isFirstResponder { textView.resignFirstResponder() }
                textView.isEditable = editable
                textView.isSelectable = editable
            }
        }

        func syncFocus(for textView: ComposerChipTextView, shouldFocus: Bool, isDisabled: Bool) {
            if isDisabled, isFocused {
                Task { @MainActor [weak self] in
                    self?.isFocused = false
                }
            }

            let target = shouldFocus && !isDisabled
            if !target { textView.cancelDeferredFocus() }
            guard textView.isFirstResponder != target else {
                pendingFocusTarget = nil
                return
            }
            guard pendingFocusTarget != target else { return }

            pendingFocusTarget = target
            Task { @MainActor [weak self, weak textView] in
                await Task.yield()
                guard let self, let textView else { return }

                if target, textView.window == nil {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }

                self.pendingFocusTarget = nil

                if target {
                    guard self.isFocused, textView.isEditable, textView.window != nil else { return }
                    _ = textView.becomeFirstResponder()
                } else if !self.isFocused, textView.isFirstResponder {
                    _ = textView.resignFirstResponder()
                }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !isFocused {
                isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if let editor = textView as? ComposerChipTextView, editor.isInNavigationTransition {
                return
            }
            if isFocused {
                isFocused = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingBoundValue, let textView = textView as? ComposerChipTextView else { return }

            publishGeneration &+= 1
            text = textView.sourceText
            selection.range = textView.sourceSelection
            selection.publishGeneration = publishGeneration
            reportHeight(for: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingBoundValue, textView.markedTextRange == nil else { return }
            guard let textView = textView as? ComposerChipTextView else { return }
            textView.normalizeSelectionAroundQuoteMetadata()
            textView.restoreTypingAttributes()

            let range = textView.sourceSelection
            guard textView.sourceText == text, selection.range != range else { return }

            selection.range = range
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            (textView as? ComposerChipTextView)?.restoreTypingAttributes()
            return true
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard let editor = textView as? ComposerChipTextView, editor.canPasteAsText else { return nil }

            let pasteAsText = UIAction(title: ComposerLargePaste.bypassTitle) { [weak editor] _ in
                editor?.pasteAsText()
            }
            var actions = suggestedActions
            if let index = actions.firstIndex(where: { ($0 as? UIMenu)?.identifier == .standardEdit }),
               let standardEdit = actions[index] as? UIMenu {
                actions[index] = standardEdit.replacingChildren(standardEdit.children + [pasteAsText])
            } else {
                actions.append(pasteAsText)
            }
            return UIMenu(children: actions)
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            proposalForDrop drop: UITextDropRequest
        ) -> UITextDropProposal {
            if !acceptsAttachments {
                let hasOnlyText = drop.dropSession.items.allSatisfy {
                    $0.itemProvider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                }
                return UITextDropProposal(operation: hasOnlyText ? .copy : .cancel)
            }
            guard ComposerDropRoute(providers: drop.dropSession.items.map(\.itemProvider)) != nil else {
                return drop.suggestedProposal
            }

            let proposal = UITextDropProposal(operation: .copy)
            proposal.dropAction = .insert
            proposal.dropPerformer = .delegate
            return proposal
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            willPerformDrop drop: UITextDropRequest
        ) {
            guard acceptsAttachments,
                  let route = ComposerDropRoute(providers: drop.dropSession.items.map(\.itemProvider)) else {
                return
            }

            onAttach(route)
        }

        func reportHeight(for textView: ComposerChipTextView) {
            guard !heightUpdatePending else { return }
            heightUpdatePending = true
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self else { return }
                heightUpdatePending = false
                guard let textView, textView.window != nil, textView.editorWidth > 0 else { return }

                let fittingSize = CGSize(width: textView.editorWidth, height: .greatestFiniteMagnitude)
                let height = ceil(textView.sizeThatFits(fittingSize).height)
                onHeightChange(min(160, max(22, height)))
            }
        }
    }
}

struct ComposerDropRoute {
    let files: [NSItemProvider]
    let images: [NSItemProvider]
}

extension ComposerDropRoute {
    init?(providers: [NSItemProvider], skipsUnroutable: Bool = false) {
        guard providers.contains(where: { $0.offersFileURL || $0.offersImage || $0.offersOnlyDocument }) else {
            return nil
        }

        var files: [NSItemProvider] = []
        var images: [NSItemProvider] = []

        for provider in providers {
            if provider.offersFileURL {
                files.append(provider)
            } else if provider.offersImage {
                images.append(provider)
            } else if provider.offersOnlyDocument || provider.suggestedName != nil {
                files.append(provider)
            } else if !skipsUnroutable {
                return nil
            }
        }

        self.files = files
        self.images = images
    }
}

private extension NSItemProvider {
    var offersFileURL: Bool { hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    var offersImage: Bool { hasItemConformingToTypeIdentifier(UTType.image.identifier) }

    var offersOnlyDocument: Bool {
        let types = registeredTypeIdentifiers.compactMap { UTType($0) }
        let inlineTypes: [UTType] = [.text, .url, .rtfd, .flatRTFD, .webArchive]
        return types.contains { $0.conforms(to: .data) }
            && !types.contains { type in inlineTypes.contains { type.conforms(to: $0) } }
    }
}

enum ComposerLargePaste {
    static let threshold = 3_000
    static let bypassTitle = String(localized: "Paste as Text")

    static func converts(_ text: String) -> Bool {
        !text.utf16.dropFirst(threshold).isEmpty
    }

    static func filename(avoiding taken: Set<String>) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        var candidate = "pasted-text.txt"
        var index = 1
        while taken.contains(candidate) {
            index += 1
            candidate = "pasted-text-\(index).txt"
        }
        return candidate
    }

    static func isStagedPaste(_ attachment: PendingAttachment) -> Bool {
        attachment.path.isEmpty && attachment.draftFileName != nil && !attachment.isImage
            && attachment.name.wholeMatch(of: /pasted-text(-\d+)?\.txt/) != nil
    }
}

struct ComposerKeyboardCommands {
    struct Command {
        let title: String
        let perform: () -> Void
    }

    var send: Command?
    var alternateSend: Command?
    var escape: Command?
    var moveHighlight: ((_ step: Int) -> Void)?
    var acceptHighlight: (() -> Void)?
}
