import SwiftUI

struct BotRoomComposerView: View {
    @Bindable var reader: BotRoomReader
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HeaderLogoColor.storageKey) private var themeHex = HeaderLogoColor.defaultHex
    @AppStorage(PrimaryActionTintSettings.isEnabledKey) private var tintsPrimaryActions = false
    @AppStorage(AppAppearanceSettings.accentHexKey) private var accentHex: String?
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @State private var selection = ComposerSelection()
    @State private var focused = false
    @State private var inputHeight: CGFloat = 22
    @State private var measuredHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 16

    var body: some View {
        AdaptiveGlassContainer(spacing: 6) {
            VStack(spacing: 8) {
                if focused, reader.mayEditDraft,
                   let trigger = BotMentionTrigger.detect(in: reader.draft, selection: selection.range) {
                    let completions = BotRoomMentions.completions(room: reader.room, query: trigger.query)
                    if !completions.isEmpty {
                        BotMentionAutocompleteView(completions: completions, avatars: avatars, room: reader.room, roster: roster) { item in
                            let result = trigger.applying(tag: item.tag, to: reader.draft)
                            reader.draft = result.draft
                            selection = selection.moved(to: result.selection)
                            ChatHaptics.autocompleteAccepted(isEnabled: isHapticsEnabled)
                        }
                        .layoutPriority(-1)
                    }
                }
                if let reply = reader.reply {
                    BotRoomReplyChip(reply: reply, canCancel: reader.mayEditDraft) { reader.cancelReply() }
                }
                HStack(spacing: 4) {
                    ComposerTextInputView(
                        text: $reader.draft, selection: $selection, isFocused: $focused,
                        inputHeight: $inputHeight, measuredHeight: $measuredHeight,
                        isDisabled: !reader.mayEditDraft, isCollapsed: !focused,
                        keyboardCommands: ComposerKeyboardCommands(send: reader.maySend
                            ? .init(title: String(localized: "Send Message"), perform: send) : nil),
                        verticalPadding: 12, chipSkills: [], chipFilePaths: [], quotes: [],
                        onPasteFileProviders: { _ in }, onPasteFileURLs: { _ in },
                        onPasteImageProviders: { _ in }, onPasteImages: { _ in },
                        onTapChip: { _ in }, onTapQuote: { _ in }, onRemoveQuote: { _ in },
                        placeholder: String(localized: "Message \(reader.room.name)"), acceptsAttachments: false
                    )
                    actionButton
                }
                .padding(ChatComposerMetrics.pillInset)
                .modifier(ChatComposerSurfaceStyle(isExpanded: focused))
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
        .onChange(of: reader.replyRequest) {
            selection = selection.moved(to: NSRange(location: (reader.draft as NSString).length, length: 0))
            focused = true
        }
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
                if reader.awaitingStop || reader.status.stopping > 0 {
                    Text("Stopping…").font(AppFont.caption()).padding(.horizontal, 8)
                } else {
                    Image(systemName: stop ? "stop.fill" : "arrow.up")
                        .font(.system(size: iconSize, weight: .semibold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .frame(width: ChatComposerMetrics.actionSize)
                }
            }
            .frame(minHeight: ChatComposerMetrics.actionSize)
            .background(appearance.background).foregroundStyle(appearance.foreground).clipShape(Capsule())
        }
        .buttonStyle(.chatTactile(.icon)).disabled(!enabled)
        .accessibilityLabel(stop ? Text("Stop every bot in this room") : Text("Send"))
    }

    private func send() { Task { await reader.send() } }
}

private struct BotRoomReplyChip: View {
    let reply: BotRoomReader.Reply
    let canCancel: Bool
    let onCancel: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var glyphSize: CGFloat = 12

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Replying to \(reply.name)").font(AppFont.footnote(weight: .semibold))
                Text(reply.quote).font(AppFont.footnote()).foregroundStyle(.appSecondary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.system(size: glyphSize, weight: .semibold))
                    .frame(width: 28, height: 28).chatMinimumHitTarget(in: Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.appSecondary).disabled(!canCancel)
            .accessibilityLabel(Text("Cancel reply"))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 8)
        .chatTimelineAccessorySurface(fallbackMaterial: .regularMaterial, cornerRadius: 14)
        .accessibilityElement(children: .contain)
    }
}

enum BotRoomMentions {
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
                Text(identity).font(AppFont.caption()).foregroundStyle(.appSecondary)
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
                Button(action: onShowRequest) { Label(text, systemImage: "arrow.down.circle") }
            case .notice(let text):
                Label(text, systemImage: "exclamationmark.circle")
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
