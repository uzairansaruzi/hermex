import UIKit
import UniformTypeIdentifiers

final class ComposerChipTextView: UITextView, UIGestureRecognizerDelegate {
    private var pendingTransitionFocus: UUID?
    private var previousViewportSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != previousViewportSize, !bounds.isEmpty, markedTextRange == nil else { return }
        previousViewportSize = bounds.size
        guard isFirstResponder, !isTracking, !isDecelerating,
              let selection = selectedTextRange, selection.isEmpty else { return }
        let caret = caretRect(for: selection.start)
        if !bounds.contains(caret), !caret.isNull, !caret.isInfinite {
            scrollRectToVisible(caret, animated: false)
        }
    }

    var layoutWidth: CGFloat?
    var editorWidth: CGFloat { layoutWidth ?? bounds.width }
    var wantsDeferredFocus: () -> Bool = { true }

    override func becomeFirstResponder() -> Bool {
        let owner = owningViewController
        if !wantsDeferredFocus(), let presented = owner?.presentedViewController, !presented.isBeingDismissed {
            cancelDeferredFocus()
            return false
        }
        guard let coordinator = owner?.transitionCoordinator else {
            cancelDeferredFocus()
            return super.becomeFirstResponder()
        }
        if pendingTransitionFocus == nil {
            let request = UUID()
            pendingTransitionFocus = request
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard let self, pendingTransitionFocus == request else { return }
                pendingTransitionFocus = nil
                guard !context.isCancelled, window != nil, wantsDeferredFocus() else { return }
                _ = becomeFirstResponder()
            }
        }
        return false
    }

    func cancelDeferredFocus() {
        pendingTransitionFocus = nil
    }

    @objc func resignForDictation() {
        if markedTextRange != nil { unmarkText() }
        _ = resignFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        cancelDeferredFocus()
        return super.resignFirstResponder()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelDeferredFocus() }
    }

    var isInNavigationTransition: Bool {
        owningViewController?.navigationController?.transitionCoordinator != nil
    }

    var acceptsAttachments = true
    var keyboardCommands = ComposerKeyboardCommands()
    var returnSends = false {
        didSet {
            guard returnSends != oldValue else { return }
            returnKeyType = returnSends ? .send : .default
            if isFirstResponder { reloadInputViews() }
        }
    }
    var recallLastSentText: (() -> String?)?
    var onAttach: (ComposerDropRoute) -> Void = { _ in }
    var onPasteLargeText: ((String) -> Void)?
    var pasteboard = UIPasteboard.general
    var onTapChip: (ComposerChipToken) -> Void = { _ in }
    var onTapQuote: (ComposerQuote) -> Void = { _ in }
    var onRemoveQuote: (UUID) -> Void = { _ in }

    var quotes: [ComposerQuote] = []

    var chipSkills: [SkillSlashSuggestion] = [] {
        didSet {
            guard chipSkills != oldValue else { return }
            rebuildChipCatalog()
        }
    }

    var chipFilePaths: Set<String> = [] {
        didSet {
            guard chipFilePaths != oldValue else { return }
            rebuildChipCatalog()
        }
    }

    var chipBots: [String: ComposerBotReference] = [:] {
        didSet {
            guard chipBots != oldValue else { return }
            rebuildChipCatalog()
        }
    }

    var chipSessions: HermesSessionReferenceCatalog? {
        didSet {
            guard chipSessions != oldValue else { return }
            rebuildChipCatalog()
        }
    }

    private var chipCatalog = ComposerChipCatalog.empty
    private(set) var renderedTokens: [ComposerChipToken] = []
    private(set) var renderedQuotes: [ComposerQuote] = []
    private var renderedStyle: ChipRenderStyle?
    private var renderedWidth: CGFloat = 0
    private var isUndoClearPending = false
    private lazy var chipTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleChipTap))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        return recognizer
    }()

    private struct ChipRenderStyle: Equatable {
        let fontName: String
        let fontPointSize: CGFloat
        let userInterfaceStyle: UIUserInterfaceStyle
        let appearance: AppAppearance
        let accessibilityContrast: UIAccessibilityContrast
        let displayScale: CGFloat
        let isRightToLeft: Bool
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)

        addGestureRecognizer(chipTapRecognizer)

        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, AppAppearanceTrait.self, UITraitAccessibilityContrast.self, UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]
        ) { (view: ComposerChipTextView, _) in
            DispatchQueue.main.async { view.refreshChipsIfNeeded() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    var sourceText: String {
        attributedText.composerSourceText
    }

    var sourceSelection: NSRange {
        get { attributedText.composerSourceRange(forDisplayRange: selectedRange) }
        set {
            let displayRange = attributedText.composerDisplayRange(forSourceRange: newValue)
            guard selectedRange != displayRange else { return }
            selectedRange = displayRange
        }
    }

    func applyPresentationStyle(isRightToLeft: Bool, isDisabled: Bool) {
        let semanticAttribute: UISemanticContentAttribute = isRightToLeft ? .forceRightToLeft : .unspecified
        if semanticContentAttribute != semanticAttribute {
            semanticContentAttribute = semanticAttribute
        }

        let alignment: NSTextAlignment = isRightToLeft ? .right : .natural
        if textAlignment != alignment {
            textAlignment = alignment
        }

        let color: UIColor = isDisabled ? .appTextSecondary : .appText
        if textColor != color {
            textColor = color
        }
    }

    func normalizeSelectionAroundQuoteMetadata() {
        let draftSelection = sourceSelection
        sourceSelection = draftSelection
    }

    func displayTextRange(forSourceRange range: NSRange) -> UITextRange? {
        textRange(from: attributedText.composerDisplayRange(forSourceRange: range))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === chipTapRecognizer else { return true }
        guard !renderedTokens.isEmpty || !renderedQuotes.isEmpty else { return false }
        guard let chip = tappableChip(at: touch.location(in: self)) else { return false }
        switch chip {
        case .reference(let token): gestureRecognizer.cancelsTouchesInView = token.openLabel != nil
        case .quote: gestureRecognizer.cancelsTouchesInView = true
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        !chipTapRecognizer.cancelsTouchesInView
            && (gestureRecognizer === chipTapRecognizer || otherGestureRecognizer === chipTapRecognizer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === chipTapRecognizer && gestureRecognizer.cancelsTouchesInView
            && otherGestureRecognizer is UITapGestureRecognizer
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var actions = super.accessibilityCustomActions ?? []
            for quote in renderedQuotes {
                let name = String(localized: "Preview \(quote.preview)")
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self, id = quote.id] _ in
                    guard let self, let current = renderedQuotes.first(where: { $0.id == id }) else { return false }
                    onTapQuote(current)
                    return true
                })
            }
            var seen = Set<String>()
            for token in renderedTokens {
                guard let label = token.openLabel, seen.insert(token.source).inserted else { continue }
                let name = String(localized: "Open \(label)")
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self, source = token.source] _ in
                    guard let self, let current = renderedTokens.first(where: { $0.source == source && $0.openLabel != nil }) else { return false }
                    onTapChip(current)
                    return true
                })
            }
            return actions.isEmpty ? nil : actions
        }
        set { super.accessibilityCustomActions = newValue }
    }

    private func rebuildChipCatalog() {
        chipCatalog = ComposerChipCatalog(skills: chipSkills, filePaths: chipFilePaths, bots: chipBots, sessions: chipSessions)
    }

    @objc private func handleChipTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let chip = tappableChip(at: recognizer.location(in: self))
        else {
            return
        }
        switch chip {
        case let .reference(token):
            onTapChip(token)
        case let .quote(quote):
            onTapQuote(quote)
        }
    }

    private enum TappableChip {
        case reference(ComposerChipToken)
        case quote(ComposerQuote)
    }

    private func tappableChip(at point: CGPoint) -> TappableChip? {
        guard let position = closestPosition(to: point) else { return nil }
        let caret = offset(from: beginningOfDocument, to: position)

        for index in [caret - 1, caret] where index >= 0 && index < textStorage.length {
            guard let attachment = textStorage.attribute(
                .attachment,
                at: index,
                effectiveRange: nil
            ) as? NSTextAttachment,
                let range = textRange(from: NSRange(location: index, length: 1)),
                firstRect(for: range).contains(point)
            else {
                continue
            }
            if let chip = attachment as? ComposerChipAttachment {
                return .reference(chip.token)
            }
            if let quote = attachment as? ComposerQuoteAttachment {
                return .quote(quote.quote)
            }
        }

        return nil
    }

    private var hasGitAccent = false

    private func accentGitReferences() {
        let ranges = chipSessions == nil ? [] : HermesReferenceSyntax.gitRanges(in: textStorage.string)
        guard hasGitAccent || !ranges.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        layout.removeRenderingAttribute(.foregroundColor, for: layout.documentRange)
        for range in ranges {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let token = NSTextRange(location: start, end: end) else { continue }
            layout.addRenderingAttribute(.foregroundColor, value: UIColor.appLink, for: token)
        }
        hasGitAccent = !ranges.isEmpty
    }

    func refreshChipsIfNeeded() {
        guard markedTextRange == nil else { return }
        defer { accentGitReferences() }

        let source = sourceText
        let tokens = ComposerChipTokenizer.tokens(
            in: source,
            catalog: chipCatalog,
            preservingTrailing: renderedTokens,
            completesSessions: !isFirstResponder
        )
        if tokens != renderedTokens || quotes != renderedQuotes || currentStyle != renderedStyle {
            render(source: source, tokens: tokens, quotes: quotes, sourceSelection: sourceSelection)
        } else if renderedWidth != editorWidth, editorWidth > 0 {
            renderedWidth = editorWidth
            if !tokens.isEmpty || !quotes.isEmpty { fitChipsToEditor() }
        }
    }

    func replaceDocument(with source: String, isComplete: Bool = false) {
        let tokens = ComposerChipTokenizer.tokens(
            in: source,
            catalog: chipCatalog,
            preservingTrailing: renderedTokens,
            isComplete: isComplete
        )
        render(
            source: source,
            tokens: tokens,
            quotes: quotes,
            sourceSelection: NSRange(location: (source as NSString).length, length: 0)
        )
    }

    func restoreTypingAttributes() {
        guard markedTextRange == nil else { return }

        let attributes = baseAttributes
        guard (typingAttributes[.attachment] != nil)
            || (typingAttributes[.font] as? UIFont) != (attributes[.font] as? UIFont)
        else {
            return
        }
        typingAttributes = attributes
    }

    private var currentStyle: ChipRenderStyle {
        ChipRenderStyle(
            fontName: (font ?? fallbackFont).fontName,
            fontPointSize: (font ?? fallbackFont).pointSize,
            userInterfaceStyle: traitCollection.userInterfaceStyle,
            appearance: traitCollection[AppAppearanceTrait.self],
            accessibilityContrast: traitCollection.accessibilityContrast,
            displayScale: traitCollection.displayScale,
            isRightToLeft: isRightToLeft
        )
    }

    private var fallbackFont: UIFont {
        .app(forTextStyle: .body, compatibleWith: traitCollection)
    }

    private var isRightToLeft: Bool {
        UIView.userInterfaceLayoutDirection(for: semanticContentAttribute) == .rightToLeft
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: font ?? fallbackFont,
            .foregroundColor: textColor ?? .label
        ]
    }

    private func render(
        source: String,
        tokens: [ComposerChipToken],
        quotes: [ComposerQuote],
        sourceSelection: NSRange
    ) {
        let font = self.font ?? fallbackFont
        let textColor = self.textColor ?? .label
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let metrics = ComposerChipMetrics(editorFont: font)
        let text = source as NSString

        let document = NSMutableAttributedString()
        func append(_ attachment: NSTextAttachment) {
            let chip = NSMutableAttributedString(attachment: attachment)
            chip.addAttributes(attributes, range: NSRange(location: 0, length: chip.length))
            document.append(chip)
        }

        for quote in quotes {
            append(quoteAttachment(for: quote, metrics: metrics))
            document.append(NSAttributedString(
                string: " ",
                attributes: attributes.merging([.composerQuoteSpacer: true]) { _, new in new }
            ))
        }
        var cursor = 0
        for token in tokens {
            if token.range.location > cursor {
                document.append(
                    NSAttributedString(
                        string: text.substring(with: NSRange(location: cursor, length: token.range.location - cursor)),
                        attributes: attributes
                    )
                )
            }
            append(chipAttachment(for: token, metrics: metrics))
            cursor = token.range.upperBound
        }
        if cursor < text.length {
            document.append(
                NSAttributedString(
                    string: text.substring(from: cursor),
                    attributes: attributes
                )
            )
        }

        attributedText = document
        self.font = font
        self.textColor = textColor
        renderedTokens = tokens
        renderedQuotes = quotes
        renderedStyle = currentStyle
        renderedWidth = editorWidth
        self.sourceSelection = Self.clamp(sourceSelection, toLengthOf: source)
        restoreTypingAttributes()
        discardUndoHistory()
    }

    private func discardUndoHistory() {
        guard let undoManager else { return }
        guard undoManager.groupingLevel > 0 else {
            undoManager.removeAllActions()
            return
        }
        guard !isUndoClearPending else { return }
        isUndoClearPending = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(undoGroupDidClose),
            name: .NSUndoManagerDidCloseUndoGroup,
            object: undoManager
        )
    }

    @objc private func undoGroupDidClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .NSUndoManagerDidCloseUndoGroup, object: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isUndoClearPending = false
            discardUndoHistory()
        }
    }

    private var chipMaximumWidth: CGFloat {
        let available = editorWidth - textContainerInset.left - textContainerInset.right - 2 * textContainer.lineFragmentPadding
        guard available > 0 else { return 260 }
        return max(1, floor(available - (font ?? fallbackFont).pointSize * 0.5))
    }

    private func fitChipsToEditor() {
        let document = textStorage
        let metrics = ComposerChipMetrics(editorFont: font ?? fallbackFont)
        document.beginEditing()
        defer { document.endEditing() }
        document.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.length)) { item, range, _ in
            guard let original = item as? NSTextAttachment else { return }
            let updated: NSTextAttachment
            switch original {
            case let chip as ComposerChipAttachment:
                updated = chipAttachment(for: chip.token, metrics: metrics)
            case let quote as ComposerQuoteAttachment:
                updated = quoteAttachment(for: quote.quote, metrics: metrics)
            default:
                return
            }
            guard updated.bounds.size != original.bounds.size else { return }
            document.addAttribute(.attachment, value: updated, range: range)
        }
    }

    private func chipAttachment(for token: ComposerChipToken, metrics: ComposerChipMetrics) -> ComposerChipAttachment {
        let limit = chipMaximumWidth
        let image = ComposerChipRenderer.image(
            label: token.label,
            icon: token.icon,
            metrics: metrics,
            traits: traitCollection,
            isRightToLeft: isRightToLeft,
            maximumWidth: metrics.inlineWidth(of: token.label) > limit ? limit : nil,
            isDimmed: token.isUnavailable
        )
        return ComposerChipAttachment(token: token, image: image, baselineOffset: metrics.baselineOffset)
    }

    private func quoteAttachment(for quote: ComposerQuote, metrics: ComposerChipMetrics) -> ComposerQuoteAttachment {
        let limit = min(chipMaximumWidth, max(180, min(260, editorWidth * 0.72)))
        let image = ComposerChipRenderer.image(
            label: quote.preview,
            icon: .symbol("quote.opening"),
            metrics: metrics,
            traits: traitCollection,
            isRightToLeft: isRightToLeft,
            maximumWidth: metrics.inlineWidth(of: quote.preview) > limit ? limit : nil,
            usesAccentIcon: true
        )
        return ComposerQuoteAttachment(quote: quote, image: image, baselineOffset: metrics.baselineOffset)
    }

    static func clamp(_ range: NSRange, toLengthOf text: String) -> NSRange {
        let length = (text as NSString).length
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }

    override func deleteBackward() {
        if selectedRange.length == 0,
           sourceSelection.location == 0,
           let quote = renderedQuotes.last {
            onRemoveQuote(quote.id)
            return
        }

        guard selectedRange.length == 0, selectedRange.location > 0 else {
            super.deleteBackward()
            return
        }

        let previous = selectedRange.location - 1
        guard textStorage.attribute(.attachment, at: previous, effectiveRange: nil) is ComposerChipAttachment,
              let range = textRange(from: NSRange(location: previous, length: 1))
        else {
            super.deleteBackward()
            return
        }

        replace(range, withText: "")
    }

    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else {
            super.copy(sender)
            return
        }
        pasteboard.string = attributedText.composerSourceText(in: selectedRange)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, selectedRange.length > 0, let range = textRange(from: selectedRange) else {
            super.cut(sender)
            return
        }
        pasteboard.string = attributedText.composerSourceText(in: selectedRange)
        replace(range, withText: "")
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if acceptsKeyboardCommands {
            var highlightKeys: [(input: String, action: Selector)] = []
            if keyboardCommands.moveHighlight != nil {
                highlightKeys += [(UIKeyCommand.inputUpArrow, #selector(highlightPreviousFromKeyboard)),
                                  (UIKeyCommand.inputDownArrow, #selector(highlightNextFromKeyboard))]
            }
            if keyboardCommands.acceptHighlight != nil {
                highlightKeys.append(("\r", #selector(acceptHighlightFromKeyboard)))
            }
            for key in highlightKeys {
                let command = UIKeyCommand(input: key.input, modifierFlags: [], action: key.action)
                command.wantsPriorityOverSystemBehavior = true
                commands.append(command)
            }
        }
        if let send = keyboardCommands.send {
            commands.append(UIKeyCommand(
                title: send.title, action: #selector(sendFromKeyboard), input: "\r", modifierFlags: .command
            ))
        }
        if returnSends, acceptsKeyboardCommands {
            if keyboardCommands.acceptHighlight == nil {
                let send = UIKeyCommand(
                    title: keyboardCommands.send?.title ?? String(localized: "Send Message"),
                    action: #selector(returnFromKeyboard), input: "\r", modifierFlags: []
                )
                send.wantsPriorityOverSystemBehavior = true
                commands.append(send)
            }
            let newlines = [
                UIKeyCommand(
                    title: String(localized: "New Line"), action: #selector(newlineFromKeyboard),
                    input: "\r", modifierFlags: .shift
                ),
                UIKeyCommand(input: "\r", modifierFlags: .alternate, action: #selector(newlineFromKeyboard)),
            ]
            for newline in newlines {
                newline.wantsPriorityOverSystemBehavior = true
                commands.append(newline)
            }
        }
        if let alternateSend = keyboardCommands.alternateSend {
            commands.append(UIKeyCommand(
                title: alternateSend.title, action: #selector(alternateSendFromKeyboard), input: "\r",
                modifierFlags: [.command, .shift]
            ))
        }
        if let escape = keyboardCommands.escape {
            let command = UIKeyCommand(
                title: escape.title, action: #selector(escapeFromKeyboard), input: UIKeyCommand.inputEscape,
                modifierFlags: []
            )
            command.wantsPriorityOverSystemBehavior = true
            commands.append(command)
        }
        if onPasteLargeText != nil {
            commands.append(UIKeyCommand(
                title: ComposerLargePaste.bypassTitle, action: #selector(pasteAsText), input: "v",
                modifierFlags: [.command, .shift]
            ))
        }
        guard recallLastSentText != nil, keyboardCommands.moveHighlight == nil else { return commands }
        let recallCommand = UIKeyCommand(
            title: ComposerRecall.commandTitle,
            action: #selector(recallLastSentTextFromKeyboard),
            input: UIKeyCommand.inputUpArrow,
            modifierFlags: []
        )
        recallCommand.wantsPriorityOverSystemBehavior = true
        return commands + [recallCommand]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(sendFromKeyboard) {
            return acceptsKeyboardCommands && keyboardCommands.send != nil
        }

        if action == #selector(returnFromKeyboard) || action == #selector(newlineFromKeyboard) {
            return acceptsKeyboardCommands && returnSends
        }

        if action == #selector(highlightPreviousFromKeyboard) || action == #selector(highlightNextFromKeyboard) {
            return acceptsKeyboardCommands && keyboardCommands.moveHighlight != nil
        }

        if action == #selector(acceptHighlightFromKeyboard) {
            return acceptsKeyboardCommands && keyboardCommands.acceptHighlight != nil
        }

        if action == #selector(alternateSendFromKeyboard) {
            return acceptsKeyboardCommands && keyboardCommands.alternateSend != nil
        }

        if action == #selector(escapeFromKeyboard) {
            return acceptsKeyboardCommands && keyboardCommands.escape != nil
        }

        if action == #selector(recallLastSentTextFromKeyboard) {
            return recallableText != nil
        }

        if action == #selector(pasteAsText) {
            return canPasteAsText
        }

        if action == #selector(paste(_:)), !acceptsAttachments {
            return isEditable && pasteboard.hasStrings
        }

        if action == #selector(paste(_:)), pasteboard.hasStrings || pasteboardRoute != nil {
            return true
        }

        return super.canPerformAction(action, withSender: sender)
    }

    private var acceptsKeyboardCommands: Bool {
        isEditable && markedTextRange == nil
    }

    @objc private func sendFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.send?.perform()
    }

    @objc private func returnFromKeyboard() {
        guard acceptsKeyboardCommands, returnSends else { return }
        keyboardCommands.send?.perform()
    }

    @objc private func highlightPreviousFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.moveHighlight?(-1)
    }

    @objc private func highlightNextFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.moveHighlight?(1)
    }

    @objc private func acceptHighlightFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.acceptHighlight?()
    }

    @objc private func newlineFromKeyboard() {
        guard acceptsKeyboardCommands, returnSends else { return }
        super.insertText("\n")
    }

    override func insertText(_ text: String) {
        guard text == "\n", returnSends, acceptsKeyboardCommands else { return super.insertText(text) }
        keyboardCommands.send?.perform()
    }

    @objc private func alternateSendFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.alternateSend?.perform()
    }

    @objc private func escapeFromKeyboard() {
        guard acceptsKeyboardCommands else { return }
        keyboardCommands.escape?.perform()
    }

    private var recallableText: String? {
        guard acceptsKeyboardCommands, quotes.isEmpty, textStorage.length == 0,
              let text = recallLastSentText?(), !text.isEmpty
        else {
            return nil
        }
        return text
    }

    @objc private func recallLastSentTextFromKeyboard() {
        guard let text = recallableText else { return }

        replaceDocument(with: text, isComplete: true)
        delegate?.textViewDidChange?(self)

        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { textView in
            let draft = NSRange(location: 0, length: (textView.sourceText as NSString).length)
            guard let range = textView.displayTextRange(forSourceRange: draft) else { return }
            textView.replace(range, withText: "")
        }
        undoManager.endUndoGrouping()
    }

    override func paste(_ sender: Any?) {
        guard acceptsAttachments else {
            guard isEditable, let text = pasteboard.string else { return }
            super.insertText(text)
            return
        }
        if let route = pasteboardRoute {
            onAttach(route)
            return
        }

        if let onPasteLargeText, isEditable, markedTextRange == nil,
           let text = pasteboard.string, ComposerLargePaste.converts(text) {
            onPasteLargeText(text)
            return
        }

        super.paste(sender)
    }

    var canPasteAsText: Bool {
        onPasteLargeText != nil && acceptsKeyboardCommands && pasteboard.hasStrings
    }

    @objc func pasteAsText() {
        guard canPasteAsText, let text = pasteboard.string else { return }
        super.insertText(text)
    }

    private var pasteboardRoute: ComposerDropRoute? {
        ComposerDropRoute(providers: pasteboard.itemProviders, skipsUnroutable: true)
    }
}

extension UIView {
    var owningViewController: UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
