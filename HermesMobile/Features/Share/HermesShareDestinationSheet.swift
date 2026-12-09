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
    let sessions: [SessionSummary]
    let inbox: BotInbox?
    let pick: (HermesShareDestination) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var opensInbox = false
    @State private var handsOffToBots = false
    @State private var sessionLimit = 5

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        HermesSharePreview(share: share)
                        if let skipped = ActionToast(sharedSkips: share.skipped) {
                            Label(skipped.message, systemImage: skipped.systemImage)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        Button { pick(.newSession) } label: {
                            HermesShareDestinationRow(title: Text("New Session")) {
                                Image(systemName: "square.and.pencil").foregroundStyle(.background)
                                    .frame(width: 32, height: 32).background(Color.accentColor, in: Circle())
                            }
                        }
                    }
                }
                if !matchingSessions.isEmpty {
                    Section("Sessions") {
                        ForEach(shownSessions) { session in
                            Button { pick(.session(session)) } label: {
                                HermesShareDestinationRow(
                                    title: Text(verbatim: MessageAttachment.hermesTitle(session.title)
                                        ?? String(localized: "Untitled Session"))
                                ) {
                                    Image(systemName: "bubble.left").foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                                }
                            }
                        }
                        if shownSessions.count < matchingSessions.count {
                            Button("Show more") { sessionLimit += 10 }.foregroundStyle(.secondary)
                        }
                    }
                }
                if let inbox, !matchingBots(inbox).isEmpty {
                    Section("Bots") {
                        ForEach(matchingBots(inbox)) { bot in
                            Button { closeOwnInbox(); pick(.botChat(bot.id)) } label: {
                                HermesShareDestinationRow(title: Text(verbatim: bot.name)) {
                                    BotAvatarView(profile: bot, avatar: inbox.avatars[bot.id], size: 32)
                                }
                            }
                        }
                    }
                }
                if let inbox, !matchingRooms(inbox).isEmpty {
                    Section("Groups") {
                        ForEach(matchingRooms(inbox), id: \.id) { room in
                            if let key = inbox.roomKey(room) {
                                Button { handOff(.room(key)) } label: {
                                    HermesShareDestinationRow(title: Text(verbatim: room.name),
                                                              detail: roomsTakeShare ? nil : Text("Text only")) {
                                        Image(systemName: "person.2").foregroundStyle(.secondary)
                                            .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                                    }
                                }
                                .disabled(!roomsTakeShare)
                            }
                        }
                    }
                }
            }
            .tint(.primary)
            .searchable(text: $query)
            .navigationTitle("Share To")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            guard let inbox, inbox.link == .idle else { return }
            opensInbox = true
            await inbox.open()
        }
        .onDisappear { if !handsOffToBots { closeOwnInbox() } }
    }

    private var roomsTakeShare: Bool { share.attachments.isEmpty }

    private var matchingSessions: [SessionSummary] {
        sessions.filter { matches(MessageAttachment.hermesTitle($0.title)) }
    }

    private var shownSessions: ArraySlice<SessionSummary> {
        query.isEmpty ? matchingSessions.prefix(sessionLimit) : matchingSessions[...]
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
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title?.localizedStandardContains(query) == true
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
            icon()
            VStack(alignment: .leading, spacing: 2) {
                title.foregroundStyle(.primary).lineLimit(1)
                if let detail { detail.font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct HermesSharePreview: View {
    let share: SharedImport
    @State private var thumbnails: [UIImage] = []

    var body: some View {
        HStack(spacing: 10) {
            ForEach(thumbnails.indices, id: \.self) { index in
                Image(uiImage: thumbnails[index]).resizable().scaledToFill()
                    .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 8))
            }
            if let text = Self.firstLine(share.draft) {
                Text(verbatim: text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityHidden(true)
        .task(id: share) {
            let images = share.attachments.prefix(3).map(\.data)
            let made = await Task.detached(priority: .userInitiated) {
                images.compactMap { UIImage(data: $0)?.preparingThumbnail(of: CGSize(width: 120, height: 120)) }
            }.value
            if !Task.isCancelled { thumbnails = made }
        }
    }

    private static func firstLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }
}
