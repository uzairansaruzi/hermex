import SwiftUI

enum HermesShareDestination {
    case newSession
    case session(SessionSummary)
    case botChat(String)
    case room(BotRoomKey)
}

struct HermesShareBots {
    let inbox: BotInbox
    let openBotChat: (String) -> Void
    let openRoom: (BotRoomKey, String) -> Void
}

struct HermesShareChoice: Identifiable {
    let share: SharedImportReservation
    let newChat: HermesSessionChat

    var id: String { share.id }
}

struct HermesShareDestinationSheet: View {
    let share: SharedImport
    let serverName: String
    let newChatProfile: String
    let sessions: [SessionSummary]
    let inbox: BotInbox?
    let pick: (HermesShareDestination) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var opensInbox = false
    @State private var handsOffToBots = false
    @State private var sessionLimit = 5
    @AppStorage(SessionRowDisplaySettings.showWorkspaceKey) private var showsWorkspace = true

    var body: some View {
        let matches = SessionListViewModel.localMatches(sessions, matching: search)
        let bots = inbox.map(matchingBots) ?? []
        let rooms = inbox.map(matchingRooms) ?? []
        NavigationStack {
            AppList {
                if search.isEmpty {
                    Section {
                        HermesSharePreview(share: share)
                        if let skipped = ActionToast(sharedSkips: share.skipped) {
                            Label(skipped.message, systemImage: skipped.systemImage)
                                .font(AppFont.footnote())
                                .foregroundStyle(.appSecondary)
                        }
                        newChat
                    }
                } else if matches.isEmpty && bots.isEmpty && rooms.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
                if !matches.isEmpty {
                    sessionsSection(matches)
                }
                if let inbox, !bots.isEmpty {
                    Section("Bots") {
                        ForEach(bots) { bot in
                            Button { closeOwnInbox(); pick(.botChat(bot.id)) } label: {
                                HermesShareDestinationRow(title: Text(verbatim: bot.name)) {
                                    BotAvatarView(profile: bot, avatar: inbox.avatars[bot.id], size: 36)
                                }
                            }
                        }
                    }
                }
                if let inbox, !rooms.isEmpty {
                    Section("Groups") {
                        ForEach(rooms, id: \.id) { room in
                            if let key = inbox.roomKey(room) {
                                Button { handOff(.room(key)) } label: {
                                    HermesShareDestinationRow(title: Text(verbatim: room.name),
                                                              detail: roomsTakeShare ? nil : Text("Text only")) {
                                        BotRoomAvatars(room: room, roster: inbox.profiles, avatars: inbox.avatars,
                                                       size: 36, clustered: true)
                                    }
                                }
                                .disabled(!roomsTakeShare)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Share To")
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            }
        }
        .adaptiveFormPresentation()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            guard let inbox, inbox.link == .idle else { return }
            opensInbox = true
            await inbox.open()
        }
        .onDisappear { if !handsOffToBots { closeOwnInbox() } }
    }

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var roomsTakeShare: Bool { share.attachments.isEmpty }

    private var newChat: some View {
        Button { pick(.newSession) } label: {
            let profile = HermesProfileName.display(newChatProfile)
            HermesShareDestinationRow(title: Text("New Chat"), detail: Text(verbatim: "\(serverName) · \(profile)")) {
                Image(systemName: "square.and.pencil")
                    .font(AppFont.body(weight: .semibold))
                    .foregroundStyle(Color(.appCanvas))
                    .frame(width: 36, height: 36)
                    .background(Color(.appText), in: Circle())
            }
        }
    }

    private func sessionsSection(_ matches: [SessionSummary]) -> some View {
        let shown = search.isEmpty ? matches.prefix(sessionLimit) : matches[...]
        return Section("Sessions") {
            ForEach(shown) { session in
                Button { pick(.session(session)) } label: {
                    let title = MessageAttachment.hermesTitle(session.title) ?? SessionRowView.displayTitle(for: session)
                    let subtitle = ChatToolbarSubtitleResolver.subtitle(
                        workspacePath: showsWorkspace ? session.workspace : nil,
                        profileTitle: session.profile.map(HermesProfileName.display)
                    )
                    HermesShareDestinationRow(title: Text(verbatim: title), detail: subtitle.map(Text.init(verbatim:))) {
                        Image(systemName: session.pinned == true ? "pin.fill" : "bubble.left")
                            .font(AppFont.callout(weight: .medium))
                            .foregroundStyle(.appSecondary)
                            .frame(width: 36, height: 36)
                            .background(Color(.appFillTertiary), in: Circle())
                    }
                }
            }
            if shown.count < matches.count {
                Button("Show more") { sessionLimit += 10 }
                    .font(AppFont.callout(weight: .medium))
                    .frame(minHeight: 44)
            }
        }
    }

    private func matchingBots(_ inbox: BotInbox) -> [BotProfile] {
        inbox.profiles.filter { !$0.hidden && matches($0.name) }
    }

    private func matchingRooms(_ inbox: BotInbox) -> [BotGroupRoom] {
        guard inbox.roomCapabilities.enabled, inbox.roomCapabilities.methods.contains("groups.send") else { return [] }
        return inbox.rooms.filter {
            !$0.disbanded && !$0.isForeign(to: inbox.roomCapabilities.authority) && matches($0.name)
        }
    }

    private func matches(_ title: String?) -> Bool {
        search.isEmpty || title?.localizedStandardContains(search) == true
    }

    private func closeOwnInbox() {
        guard opensInbox else { return }
        opensInbox = false
        inbox?.close()
    }

    private func handOff(_ destination: HermesShareDestination) {
        handsOffToBots = true
        pick(destination)
    }
}

extension HermesShareDestinationSheet {
    static func sessions(from sessions: [SessionSummary]) -> [SessionSummary] {
        sessions
            .filter { session in
                guard let hermes = session.hermes, !hermes.isBotChat, session.archived != true,
                      session.sessionId?.isEmpty == false else { return false }
                return !session.isCronSession && !session.isSessionReadOnly
            }
            .sorted { ($0.lastMessageAt ?? $0.updatedAt ?? $0.createdAt ?? 0) > ($1.lastMessageAt ?? $1.updatedAt ?? $1.createdAt ?? 0) }
    }

    static func roomText(_ share: SharedImport) -> String {
        HermesShareDraft.composerDraft(from: share.draft).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct HermesShareDestinationRow<Icon: View>: View {
    let title: Text
    var detail: Text? = nil
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 12) {
            icon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title.font(AppFont.callout(weight: .semibold)).foregroundStyle(.appPrimary).lineLimit(2)
                if let detail {
                    detail.font(AppFont.footnote()).foregroundStyle(.appSecondary).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct HermesSharePreview: View {
    let share: SharedImport
    @State private var showsAll = false

    var body: some View {
        let files = share.attachments
        VStack(alignment: .leading, spacing: 10) {
            if let text = Self.firstLine(share.draft) {
                Text(verbatim: text)
                    .font(AppFont.callout())
                    .foregroundStyle(.appPrimary)
                    .lineLimit(3)
            }
            ForEach(files.indices.prefix(showsAll ? files.count : 2), id: \.self) { index in
                ShareFilePreview(file: files[index])
            }
            if files.count > 2 {
                Button {
                    showsAll.toggle()
                } label: {
                    if showsAll { Text("Show less") } else { Text("\(files.count - 2) more attachments") }
                }
                .buttonStyle(.borderless)
                .font(AppFont.footnote(weight: .semibold))
                .frame(minHeight: 44)
            }
        }
        .padding(.vertical, 4)
    }

    private static func firstLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }
}

private struct ShareFilePreview: View {
    let file: SharedAttachmentImport
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Image(systemName: "doc.text")
                        .font(AppFont.body(weight: .medium))
                        .foregroundStyle(.appPrimary)
                }
            }
            .frame(width: 38, height: 44)
            .background(Color(.appFillTertiary))
            .clipShape(.rect(cornerRadius: 10))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.filename)
                    .font(AppFont.callout(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .task {
            guard thumbnail == nil,
                  let data = await ImagePreviewDownsampler.previewDataAsync(from: file.data, maxPixelSize: 144),
                  !Task.isCancelled else { return }
            thumbnail = UIImage(data: data)
        }
    }
}
