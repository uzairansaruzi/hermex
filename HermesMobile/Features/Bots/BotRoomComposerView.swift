import SwiftUI

struct BotRoomComposerView: View {
    @Bindable var reader: BotRoomReader
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let chipBots: [String: ComposerBotReference]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.composerViewportIsShort) private var viewportIsShort
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HeaderLogoColor.storageKey) private var themeHex = HeaderLogoColor.defaultHex
    @AppStorage(PrimaryActionTintSettings.isEnabledKey) private var tintsPrimaryActions = false
    @AppStorage(AppAppearanceSettings.accentHexKey) private var accentHex: String?
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @State private var editorID = UUID()
    @State private var selection = ComposerSelection()
    @State private var focused = false
    @State private var expandsDraft = false
    @State private var memberPicker = MemberPicker.automatic
    private enum MemberPicker { case automatic, browsing, dismissed }
    @State private var inputHeight: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 16

    var body: some View {
        let options = completions
        let canExpand = focused && reader.mayEditDraft && !reader.draft.isEmpty && options.isEmpty
        let expanded = expandsDraft && canExpand
        VStack(spacing: viewportIsShort ? 4 : 8) {
            if !options.isEmpty {
                suggestions(options)
            }
            VStack(spacing: 0) {
                if let reply = reader.reply {
                    BotRoomReplyChip(reply: reply, canCancel: reader.mayEditDraft, onCancel: cancelReply)
                        .padding(4)
                }
                HStack(alignment: .bottom, spacing: 2) {
                    if !expanded { mentionButton(isOpen: !options.isEmpty) }
                    ComposerTextInputView(
                        text: $reader.draft, selection: $selection, isFocused: $focused,
                        inputHeight: $inputHeight,
                        isDisabled: !reader.mayEditDraft, isCollapsed: !focused,
                        keyboardCommands: ComposerKeyboardCommands(send: reader.maySend
                            ? .init(title: String(localized: "Send Message"), perform: send) : nil),
                        verticalPadding: 10, chipSkills: [], chipFilePaths: [], chipBots: chipBots, quotes: [],
                        onPasteFileProviders: { _ in }, onPasteFileURLs: { _ in },
                        onPasteImageProviders: { _ in }, onPasteImages: { _ in },
                        onTapChip: { _ in }, onTapQuote: { _ in }, onRemoveQuote: { _ in },
                        placeholder: String(localized: "Message \(reader.room.name)"), acceptsAttachments: false,
                        collapsedHorizontalPadding: expanded ? 10 : 4, fillsViewport: expanded
                    )
                    .lineLimit(1)
                    if !expanded {
                        if canExpand && inputHeight > (viewportIsShort ? 44 : 72) {
                            expansionButton(isExpanded: expanded)
                        }
                        actionButton
                    }
                }
                if expanded {
                    HStack(spacing: 4) {
                        mentionButton(isOpen: false)
                        Spacer(minLength: 0)
                        expansionButton(isExpanded: expanded)
                        actionButton
                    }
                }
            }
            .padding(ChatComposerMetrics.pillInset)
            .modifier(ChatComposerSurfaceStyle(isExpanded: focused || reader.reply != nil, fillsViewport: expanded))
        }
        .padding(.horizontal, 12).padding(.bottom, viewportIsShort ? 4 : 8)
        .onAppear {
            if let saved = reader.showEditor(editorID) {
                selection = selection.moved(to: saved.selection)
                focused = saved.focused
                expandsDraft = saved.expanded
            }
            reader.remember(editorPosition, editor: editorID)
        }
        .onDisappear { reader.hideEditor(editorID) }
        .onChange(of: editorPosition) { _, position in reader.remember(position, editor: editorID) }
        .onChange(of: focused) {
            if !focused {
                expandsDraft = false
                memberPicker = .automatic
            }
        }
        .onChange(of: reader.draft) {
            memberPicker = .automatic
            if reader.draft.isEmpty { expandsDraft = false }
        }
        .onChange(of: reader.composerFocusRequest) {
            selection = selection.moved(to: NSRange(location: (reader.draft as NSString).length, length: 0))
            focused = true
        }
    }

    private func expansionButton(isExpanded: Bool) -> some View {
        Button {
            withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) {
                expandsDraft.toggle()
                if expandsDraft { focused = true }
                selection = selection.moved(to: selection.range)
            }
        } label: {
            Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.appSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.chatTactile(.compactControl))
        .accessibilityLabel(isExpanded ? Text("Collapse draft") : Text("Expand draft"))
    }

    private var editorPosition: ComposerEditorPosition {
        ComposerEditorPosition(draft: reader.draft, selection: selection.range, focused: focused, expanded: expandsDraft, search: nil)
    }

    private func mentionButton(isOpen: Bool) -> some View {
        Button {
            if isOpen {
                memberPicker = .dismissed
            } else {
                let caret = focused ? selection.range : NSRange(location: reader.draft.utf16.count, length: 0)
                selection = selection.moved(to: caret)
                memberPicker = .browsing
                focused = true
            }
        } label: {
            Image(systemName: isOpen ? "xmark" : "at")
                .font(.system(size: min(iconSize + 4, 26), weight: .medium))
                .foregroundStyle(.appSecondary)
                .frame(width: ChatComposerMetrics.actionSize, height: ChatComposerMetrics.actionSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(isOpen ? Text("Close") : Text("Choose a bot"))
        .buttonStyle(.chatTactile(.icon))
        .disabled(!reader.mayEditDraft)
    }

    private var completions: [BotMentions.Completion] {
        guard focused, reader.mayEditDraft, memberPicker != .dismissed else { return [] }
        if memberPicker == .browsing { return BotRoomMentions.completions(room: reader.room, query: "") }
        guard let trigger = BotMentionTrigger.detect(in: reader.draft, selection: selection.range, inRoom: true) else { return [] }
        return BotRoomMentions.completions(room: reader.room, query: trigger.query)
    }

    private func suggestions(_ options: [BotMentions.Completion]) -> some View {
        BotMentionAutocompleteView(completions: options, avatars: avatars, room: reader.room, roster: roster) { item in
            guard reader.mayEditDraft, completions.contains(where: { $0.id == item.id && $0.tag == item.tag }) else { return }
            let result = BotRoomMentions.inserting(item.tag, into: reader.draft, selection: selection.range)
            memberPicker = .automatic
            reader.draft = result.draft
            selection = selection.moved(to: result.selection)
            ChatHaptics.autocompleteAccepted(isEnabled: isHapticsEnabled)
        }
        .layoutPriority(-1)
    }

    private func cancelReply() {
        let before = reader.draft
        let range = selection.range
        reader.cancelReply()
        guard let removed = ComposerTextEdit.between(current: before, target: reader.draft)?.range else { return }
        func shifted(_ offset: Int) -> Int {
            offset <= removed.location ? offset : max(removed.location, offset - removed.length)
        }
        let start = shifted(range.location)
        selection = selection.moved(to: NSRange(location: start, length: shifted(range.upperBound) - start))
    }

    private var actionButton: some View {
        let stop = reader.showsStop
        let enabled = stop ? reader.mayStop : reader.maySend
        let appearance = ChatComposerActionAppearance(isStop: stop, isDisabled: !enabled,
            colorScheme: colorScheme, tintsPrimaryActions: tintsPrimaryActions,
            tint: PrimaryActionTintSettings.colors(accentHex: accentHex, serverHex: themeHex))
        return Button {
            if stop { Task { await reader.stop() } } else { send() }
        } label: {
            Group {
                if reader.finishingStop {
                    ViewThatFits(in: .horizontal) {
                        Text("Stopping…").font(AppFont.caption(weight: .medium)).padding(.horizontal, 8)
                        Image(systemName: "stop.fill").frame(width: ChatComposerMetrics.actionSize)
                    }
                    .frame(maxWidth: 94)
                } else {
                    Image(systemName: stop ? "stop.fill" : "arrow.up")
                        .font(.system(size: min(iconSize, 24), weight: .semibold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .frame(width: ChatComposerMetrics.actionSize)
                }
            }
            .frame(minHeight: ChatComposerMetrics.actionSize)
            .background(appearance.background).foregroundStyle(appearance.foreground).clipShape(Capsule())
        }
        .buttonStyle(.chatTactile(.icon)).disabled(!enabled)
        .accessibilityLabel(reader.finishingStop ? Text("Stopping…") : stop ? Text("Stop every bot in this room") : Text("Send"))
    }

    private func send() { Task { await reader.send() } }
}

private struct BotRoomReplyChip: View {
    let reply: BotRoomReader.Reply
    let canCancel: Bool
    let onCancel: () -> Void
    @Environment(\.composerViewportIsShort) private var viewportIsShort
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var glyphSize: CGFloat = 12

    private var showQuote: Bool { !viewportIsShort || !dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Replying to \(reply.name)").font(AppFont.footnote(weight: .semibold))
                if showQuote {
                    Text(verbatim: reply.quote).font(AppFont.footnote()).foregroundStyle(Color(.appText).opacity(0.75))
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityValue(showQuote ? "" : reply.quote)
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.system(size: glyphSize, weight: .semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.appSecondary).disabled(!canCancel)
            .accessibilityLabel(Text("Cancel reply"))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12).padding(.vertical, viewportIsShort ? 0 : 4)
        .background(Color(.appAccent).opacity(0.09), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }
}

enum BotRoomMentions {
    static func inserting(_ tag: String, into draft: String, selection: NSRange) -> (draft: String, selection: NSRange) {
        if let trigger = BotMentionTrigger.detect(in: draft, selection: selection, inRoom: true) {
            return trigger.applying(tag: tag, to: draft)
        }
        let caret = Range(selection, in: draft)?.upperBound ?? draft.endIndex
        let prefix = draft[..<caret]
        let separator = prefix.isEmpty || prefix.last?.isWhitespace == true ? "" : " "
        let range = NSRange(location: caret.utf16Offset(in: draft), length: 0)
        return ComposerSlashTrigger(range: range, text: "", startsDraft: false).applying(separator + "@" + tag + " ", to: draft)
    }

    static func chipReferences(room: BotGroupRoom, roster: [BotProfile], avatars: [String: UIImage]) -> [String: ComposerBotReference] {
        var references: [String: ComposerBotReference] = [:]
        var seen: Set<String> = ["all", "everyone"]
        for member in room.members {
            guard let handle = member.handle?.lowercased(), !handle.isEmpty else { continue }
            guard seen.insert(handle).inserted else { references[handle] = nil; continue }
            guard let profile = roster.first(where: { $0.id == member.profile }) else { continue }
            references[handle] = ComposerBotReference(profile: profile, avatar: avatars[profile.id], showsRoomHandle: true)
        }
        return references
    }

    static func completions(room: BotGroupRoom, query: String) -> [BotMentions.Completion] {
        let members = room.members.compactMap { member -> BotMentions.Completion? in
            guard let handle = member.handle, !handle.isEmpty,
                  let profile = BotProfile(.object(["name": .string(member.id), "display_name": .string(member.name)])) else { return nil }
            return BotMentions.Completion(profile: profile, tag: handle)
        }
        let everyone = ["all", "everyone"].compactMap { tag -> BotMentions.Completion? in
            guard let profile = BotProfile(.object(["name": .string("room-mention:" + tag),
                "display_name": .string(String(localized: "Everyone"))])) else { return nil }
            return BotMentions.Completion(profile: profile, tag: tag)
        }
        return Array((members + everyone).filter {
            query.isEmpty || $0.tag.localizedStandardContains(query) || $0.profile.name.localizedStandardContains(query)
        }.prefix(8))
    }
}

struct BotRoomActionCard: View {
    let reader: BotRoomReader
    let action: BotRoomAction
    @State private var confirmingDiscard: BotRoomAction?
    var body: some View {
        if let approval = action.approval {
            BotPendingRequestCard(request: .approval(approval), identity: identity,
                isEnabled: reader.mayAct(action), canStop: reader.mayStop,
                isAnswering: reader.busy && reader.inactiveActions.contains(action.id), resolution: nil,
                onApprove: { choice in Task { await reader.act(action, choice: choice) } },
                onAnswer: { _ in }, onSkip: {}, onCredential: { _ in },
                onStop: { Task { await reader.stop() } }, onConnection: { _ in },
                summary: reader.summaryPresentation(for: action))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(identity).font(AppFont.footnote(weight: .semibold)).foregroundStyle(.appSecondary)
                if action.isRetry {
                    Button("Retry") { Task { await reader.act(action) } }.disabled(!reader.mayAct(action))
                } else if action.isDiscard {
                    Text("Hermes restarted while this bot was replying, so its reply is lost.")
                        .font(AppFont.callout())
                    Button("Discard", role: .destructive) { confirmingDiscard = action }
                        .disabled(!reader.mayAct(action))
                        .confirmationDialog("Discard this reply?", isPresented: Binding(
                            get: { confirmingDiscard != nil }, set: { if !$0 { confirmingDiscard = nil } }),
                            titleVisibility: .visible, presenting: confirmingDiscard) { confirmed in
                            Button("Discard", role: .destructive) { Task { await reader.act(confirmed) } }
                            Button("Cancel", role: .cancel) {}
                        }
                } else {
                    Label("Needs attention. Answer the request in Hermes Desktop on this same connection.", systemImage: "desktopcomputer")
                        .font(AppFont.callout())
                }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .padding(16).frame(maxWidth: 560, alignment: .leading)
            .pendingRequestCardSurface(cornerRadius: BotPendingRequestCard.cornerRadius)
        }
    }
    private var identity: String {
        let member = reader.room.members.first { $0.id == action.id.member }
        return [member?.name, reader.room.name, reader.connection.name].compactMap { $0 }.joined(separator: " · ")
    }
}

enum BotComposerPill: Equatable {
    case request(String)
    case notice(String)
    case error(String)
    case reconnect
    case updateSignIn
    case retrySend

    var errorText: String? { if case .error(let text) = self { return text }; return nil }

    static func room(link: BotRoomReader.Link, blocked: Bool, hasActions: Bool,
                     mayRetry: Bool, needsSignIn: Bool = false, errorText: String?) -> BotComposerPill? {
        if let errorText { return .error(errorText) }
        if needsSignIn { return .updateSignIn }
        if link == .stopped { return .reconnect }
        if mayRetry { return .retrySend }
        if link == .live && blocked {
            return hasActions ? .request(String(localized: "Waiting for your answer"))
                : .notice(String(localized: "Waiting on Hermes Desktop"))
        }
        return nil
    }
}

struct BotComposerPillView: View {
    let pill: BotComposerPill
    var onReconnect: () -> Void = {}
    let onUpdateSignIn: () -> Void
    var onShowRequest: () -> Void = {}
    var onDismissError: () -> Void = {}
    var onRetrySend: () -> Void = {}

    var body: some View {
        Group {
            switch pill {
            case .request(let text):
                Button(action: onShowRequest) {
                    Label {
                        Text(text).font(AppFont.footnote(weight: .semibold))
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color("AttentionApproval"))
                    }
                }
            case .notice(let text):
                Label(text, systemImage: "desktopcomputer")
            case .error(let text):
                Button(action: onDismissError) { Label(text, systemImage: "exclamationmark.triangle") }
                    .accessibilityHint(Text("Dismisses this message"))
            case .reconnect:
                Button(action: onReconnect) { Label("Reconnect", systemImage: "arrow.clockwise") }
            case .updateSignIn:
                Button(action: onUpdateSignIn) { Label("Update sign-in", systemImage: "key") }
            case .retrySend:
                Button(action: onRetrySend) { Label("Retry send", systemImage: "arrow.up") }
            }
        }
        .buttonStyle(.plain)
        .font(AppFont.footnote())
        .lineLimit(3)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.appPrimary)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.appMaterial(.regularMaterial), in: Capsule())
        .overlay(Capsule().stroke(.primary.opacity(0.10), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
        .padding(.horizontal, 24)
        .accessibilityIdentifier("bot-chat-status")
    }
}
