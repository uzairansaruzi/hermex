import SwiftData
import SwiftUI

@MainActor struct BotsInboxView: View {
    @Environment(\.homeUsesSplit) private var homeUsesSplit
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var minimumTileWidth: CGFloat = 104
    @AppStorage(HeaderLogoColor.storageKey) private var headerLogoColorHex = HeaderLogoColor.defaultHex
    let server: URL
    private let home: HermesHome?
    @Binding private var pendingDestination: BotDestination?
    @State private var inbox: BotInbox
    @State private var showingSearch = false
    @State private var searchedProfile: BotDestination?
    @State private var showingSetup = false
    @State private var updatingSignIn = false
    @State private var revision = UUID()
    @State private var listOwner = UUID()
    @State private var openedRevision: UUID?
    @State private var editSelection: BotProfileEditSelection?
    @State private var creation: BotCreationIntent?
    @State private var isBrowsingAgents = false
    @State private var addedAgent: BotDestination?
    @State private var roomCreator: BotRoomCreator?
    @State private var createdRoom: BotRoomKey?
    @State private var deleting: BotProfile?
    @State private var renamingRoom: BotGroupRoom?
    @State private var roomName = ""
    @State private var disbanding: BotGroupRoom?
    @State private var filing: BotProfile?
    @State private var newSectionName = ""
    @State private var showingSectionOrder = false
    @State private var showingChatOrder = false
    @State private var searchedRoom: BotRoomKey?
    @State private var searchedSequence: Int?
    @State private var hasSettled = false
    @State private var screenTarget: BotScreenTarget?
    @State private var hostLacksScreen = false
    @AppStorage private var isScreenEnabled: Bool
    @State private var heldScreens: [String] = []

    init(
        server: URL,
        pendingDestination: Binding<BotDestination?> = .constant(nil)
    ) {
        self.init(server: server, pendingDestination: pendingDestination, home: nil, inbox: BotInbox(server: server))
    }

    init(server: URL, pendingDestination: Binding<BotDestination?>, home: HermesHome?, inbox: BotInbox) {
        self.server = server
        self.home = home
        _pendingDestination = pendingDestination
        _inbox = State(initialValue: inbox)
        _isScreenEnabled = AppStorage(wrappedValue: false, BotScreenSettings.key(for: server))
    }

    init(server: URL, inbox: BotInbox) {
        self.server = server
        home = nil
        _pendingDestination = .constant(nil)
        _inbox = State(initialValue: inbox)
        _isScreenEnabled = AppStorage(wrappedValue: false, BotScreenSettings.key(for: server))
    }

    var body: some View {
        let toasted = navigationSurface
            .focusedSceneValue(\.hermexSceneActions, sceneActions)
            .fullScreenCover(item: $screenTarget) { target in
                ScreenView(profile: target.profile.id, title: target.profile.name, server: server, connection: target.connection,
                           takesOverWhenLive: target.takesOver) {
                    hostLacksScreen = true
                }
            }
            .onChange(of: isScreenEnabled) { if !isScreenEnabled { screenTarget = nil } }
            .onChange(of: ScreenHoldStore.shared.revision, initial: true) {
                heldScreens = ScreenHoldStore.shared.holds(server: server).keys.sorted()
            }
            .overlay(alignment: .bottom) {
                if let toast = inbox.roomExpiryToast {
                    Text(toast).font(AppFont.callout()).padding()
                        .background(.appMaterial(.regularMaterial), in: RoundedRectangle(cornerRadius: 16))
                        .padding().accessibilityAddTraits(.updatesFrequently)
                }
            }
            .task(id: inbox.roomExpiryToast) {
                guard let toast = inbox.roomExpiryToast else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if inbox.roomExpiryToast == toast { inbox.roomExpiryToast = nil }
            }
        attachPresentations(to: toasted)
    }

    private var usesSplit: Bool { home != nil && homeUsesSplit }

    private var isCovered: Bool {
        !usesSplit && (inbox.selection.profile != nil || inbox.selection.room != nil || editSelection != nil)
    }

    @ViewBuilder private var navigationSurface: some View {
        if usesSplit {
            SessionSplitView(rootRevision: inbox.selection.pick.hashValue, offersHideSidebar: home?.isSidebar == true,
                             search: inbox.selection.profile == nil ? nil : inbox.selection.visibleContinuity.find,
                             onCompactBack: {
                if home?.isSidebar == false { inbox.selection = BotInboxSelection() }
            }) {
                list
            } detail: {
                regularWidthDetail
                    .modifier(HermesHomeDetailBar(home: home, search: HermesHomeSearch(label: "Search bots and messages",
                                                                                         isDisabled: inbox.connection == nil,
                                                                                         open: { showingSearch = true }),
                                                  filter: { filterMenu }, newChat: { newChatMenu }))
            }
        } else {
            compactList
        }
    }

    @ViewBuilder private var regularWidthDetail: some View {
        if let profile = inbox.selection.profile, let connection = inbox.connection { chat(profile, connection) }
        else if let key = inbox.selection.room, let reader = inbox.roomReader(for: key) {
            roomDetail(reader)
        } else {
            HomeStartLayout { isShort in
                if inbox.connection == nil {
                    HermexChatMark().frame(maxHeight: isShort ? 84 : 160)
                    HomeStartButton(title: "Connect", systemImage: "link") { showingSetup = true }
                } else if let chat = inbox.suggestedChat {
                    Button { open(chat) } label: {
                        BotInboxChatLabel(chat: chat, inbox: inbox, disclosure: true)
                            .padding(2)
                            .background(Color(.appSurface), in: .rect(cornerRadius: 18))
                            .contentShape(.rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    if inbox.link == .live {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { creationButtons }.fixedSize(horizontal: true, vertical: false)
                            VStack(spacing: 10) { creationButtons }
                        }
                        .buttonStyle(ChatDecisionButtonStyle(emphasis: .secondary))
                    }
                } else if let message = inbox.errorMessage ?? inbox.routeAdvice {
                    recovery(message)
                } else if inbox.link == .live {
                    emptyInbox
                } else {
                    HermexChatMark().frame(maxHeight: isShort ? 84 : 160)
                }
            }
        }
    }

    private func roomDetail(_ reader: BotRoomReader) -> some View {
        BotRoomView(reader: reader, roster: inbox.profiles, avatars: inbox.avatars) {
            guard inbox.selectedRoomReader === reader else { return }
            inbox.noteRejectedSignIn(reader.connection)
            inbox.selection.room = nil
            updateSignIn()
        }
        .id(ObjectIdentifier(reader))
        .onAppear { UsageReports.shared.record(.bots) }
        .onChange(of: inbox.selection.roomDraft, initial: true) { inbox.adoptRoomDraft(in: reader) }
    }

    private var compactList: some View {
        list
            .navigationDestination(item: $inbox.selection.profile) { profile in
                if let connection = inbox.connection { chat(profile, connection) }
            }
            .navigationDestination(item: $inbox.selection.room) { key in
                if let reader = inbox.roomReader(for: key) { roomDetail(reader) }
            }
            .navigationDestination(item: $editSelection) { selection in
                editProfile(selection)
            }
    }

    private var list: some View {
        AppList(rows: .plain) {
            homeHeader
            if let connection = inbox.connection {
                ForEach(heldScreens, id: \.self) { profile in
                    heldScreenRow(profile, connection)
                }
            }
            if inbox.connection != nil {
                let pinned = inbox.pinned
                let sections = inbox.sections
                let isEmpty = pinned.isEmpty && sections.isEmpty
                if let message = inbox.errorMessage ?? inbox.routeAdvice {
                    recovery(message)
                } else if inbox.isLoadingRoster && isEmpty {
                    ForEach(0..<4, id: \.self) { index in
                        BotInboxSkeletonRow()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("Loading bots"))
                            .accessibilityHidden(index > 0)
                    }
                } else if isEmpty && inbox.link == .live {
                    emptyInbox
                }
                if let notice = inbox.notice {
                    Label(notice, systemImage: "info.circle")
                        .font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                }
                if !pinned.isEmpty { pinnedGrid(pinned) }
                chatSections(sections)
                if home == nil && inbox.hiddenCount > 0 && !(isEmpty && inbox.link == .live) {
                    Button(inbox.showsHidden ? "Hide hidden" : "Show hidden (\(inbox.hiddenCount))") {
                        inbox.showsHidden.toggle()
                    }
                    .font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.appCanvas))
        .overlay {
            if inbox.connection == nil {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 0) {
                            homeHeader
                            BotConnectionWelcomeView(isCovered: showingSetup) { showingSetup = true }
                        }
                        .frame(minHeight: geometry.size.height)
                    }
                    .background(Color(uiColor: .appCanvas))
                }
            }
        }
        .modifier(chrome)
    }

    private func recovery(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(message).font(AppFont.subheadline())
            } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color("AttentionApproval"))
            }
            Group {
                if inbox.needsSignIn {
                    Button("Update sign-in", systemImage: "key", action: updateSignIn)
                } else if inbox.needsAddress {
                    if let home {
                        Button("Add Server", systemImage: "plus", action: home.avatar.addServer)
                    } else {
                        Button("Hermes connection", systemImage: "gearshape") { showingSetup = true }
                    }
                } else {
                    Button("Reconnect", systemImage: "arrow.clockwise") { revision = UUID() }
                }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.appFillTertiary), in: .rect(cornerRadius: 18))
    }

    private var emptyInbox: some View {
        VStack(spacing: 16) {
            if inbox.hiddenCount > 0, !inbox.showsHidden {
                Button("Show hidden (\(inbox.hiddenCount))", systemImage: "eye") { inbox.showsHidden = true }
            } else {
                BotAvatarMarkView(name: "Hermes", appearance: BotProfileAppearance(look: [:], fallbackTitle: "Hermes"), size: 72)
                Button("Add a bot", systemImage: "plus") { creation = .new }
                Button("Browse Agents", systemImage: "square.grid.2x2") { isBrowsingAgents = true }
            }
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }

    private func pinnedGrid(_ pinned: [BotInbox.ChatRow]) -> some View {
        let accessibility = dynamicTypeSize.isAccessibilitySize
        let column: GridItem.Size = accessibility ? .flexible() : .adaptive(minimum: min(150, max(100, minimumTileWidth)))
        return LazyVGrid(columns: [GridItem(column, spacing: 8, alignment: .top)], spacing: 8) {
            ForEach(pinned) { chat in
                Menu {
                    switch chat {
                    case .bot(let profile): organizeMenu(profile)
                    case .room(let room): roomOrganizeMenu(room)
                    }
                } label: {
                    BotInboxChatLabel(chat: chat, inbox: inbox, pinned: true, selected: usesSplit && selectedChatID == chat.id)
                } primaryAction: { open(chat) }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: accessibility ? .infinity : CGFloat(min(3, pinned.count)) * 132)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pinned")
        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
    }

    @ViewBuilder private var homeHeader: some View {
        if let home {
            SessionsHeader(logoColor: HeaderLogoColor.color(for: headerLogoColorHex), avatar: home.avatar,
                           searchLabel: "Search bots and messages", isSearchDisabled: inbox.connection == nil,
                           connection: inbox.homeConnection, reconnectNow: inbox.reconnectNow, compact: true,
                           openSearch: { showingSearch = true })
                .sessionsTopChromeListRow()
        }
    }

    private var chrome: some ViewModifier {
        BotsInboxChrome(home: home, isCovered: isCovered, isOffline: inbox.connection == nil, search: { showingSearch = true },
                        openSetup: { showingSetup = true }, filter: { filterMenu }, newChat: { newChatMenu })
    }

    @ViewBuilder private var creationButtons: some View {
        Button("New Bot", systemImage: "plus.bubble") { creation = .new }
        Button("Browse Agents", systemImage: "square.grid.2x2") { isBrowsingAgents = true }
        Button("New Group Chat", systemImage: "person.2") {
            guard let connection = inbox.connection else { return }
            roomCreator = BotRoomCreator(server: server, connection: connection, roster: inbox.profiles,
                seatable: inbox.roomCapabilities.seatableProfiles,
                onReconciled: { inbox.reconcileRooms($0, connectionID: connection.id) })
        }
        .disabled(!inbox.roomCapabilities.enabled || !inbox.roomCapabilities.methods.contains("groups.create"))
    }

    private var newChatMenu: some View {
        Menu {
            creationButtons
            if home == nil {
                Divider()
                sortControls
                if inbox.reorderableSectionNames.count >= 2 {
                    Button("Reorder Sections…", systemImage: "arrow.up.arrow.down") { showingSectionOrder = true }
                }
            }
        } label: { Label("New Chat", systemImage: home == nil ? "plus" : "square.and.pencil") }
        .disabled(inbox.link != .live)
    }

    private var filterMenu: some View {
        Menu {
            Toggle(isOn: $inbox.showsHidden) {
                Label("Show hidden (\(inbox.hiddenCount))", systemImage: "eye")
            }
            .disabled(inbox.hiddenCount == 0 && !inbox.showsHidden)
            Button("Reorder Sections…", systemImage: "arrow.up.arrow.down") { showingSectionOrder = true }
                .disabled(inbox.reorderableSectionNames.count < 2)
            sortControls
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease")
        }
        .disabled(inbox.connection == nil)
    }

    @ViewBuilder private var sortControls: some View {
        Picker(selection: Binding(get: { inbox.chatOrder.sort }, set: { inbox.setChatSort($0) })) {
            Text("Activity").tag(BotChatOrder.Sort.activity)
            Text("Manual").tag(BotChatOrder.Sort.manual)
        } label: {
            Label("Sort By", systemImage: "arrow.up.arrow.down.circle")
        }
        .pickerStyle(.menu)
        Button("Reorder Chats…", systemImage: "line.3.horizontal") { showingChatOrder = true }
            .disabled(inbox.chatOrder.sort != .manual)
    }

    private func openPendingDestination() {
        guard let destination = pendingDestination, destination.server == server else { return }
        inbox.selection = BotInboxSelection()
        guard BotDeepLinkRouter.inboxCanAnswer(
            link: inbox.link, hasConnection: inbox.connection != nil, hasSettled: hasSettled
        ) else { return }
        pendingDestination = nil
        inbox.selection.open(destination, connection: inbox.connection, profiles: inbox.profiles)
        if destination.opensScreen, let profile = inbox.selection.profile { openScreen(profile) }
    }

    private func openAddedAgent() {
        guard !isBrowsingAgents, let destination = addedAgent,
              inbox.profiles.contains(where: { $0.id == destination.profile }) else { return }
        addedAgent = nil
        inbox.selection.open(destination, connection: inbox.connection, profiles: inbox.profiles)
    }

    private func openSearchSelection() {
        defer { searchedProfile = nil; searchedRoom = nil; searchedSequence = nil }
        if let key = searchedRoom, key.connectionID == inbox.connection?.id,
           inbox.rooms.contains(where: { $0.id == key.roomID }) {
            inbox.selection.room = key
            inbox.roomReader(for: key)?.initialSequence = searchedSequence
            return
        }
        guard let searched = searchedProfile, inbox.connection?.id == searched.connectionID else { return }
        inbox.selection.open(searched, connection: inbox.connection, profiles: inbox.profiles, returnsToSessions: false)
    }

    @ViewBuilder private func chatSections(_ sections: [BotInbox.ChatSection]) -> some View {
        let headed = sections.contains { $0.name != nil }
        ForEach(sections) { section in
            if headed {
                Section {
                    chatRows(section.chats)
                } header: {
                    Group {
                        if let name = section.name { Text(verbatim: name) } else { Text("Other chats") }
                    }
                    .font(AppFont.title3(weight: .bold)).foregroundStyle(.appPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2).textCase(nil)
                    .accessibilityAddTraits(.isHeader)
                }
            } else {
                chatRows(section.chats)
            }
        }
    }

    private func chatRows(_ chats: [BotInbox.ChatRow]) -> some View {
        ForEach(chats) { chat in
            switch chat {
            case .bot(let profile):
                row(profile)
            case .room(let room):
                if let key = inbox.roomKey(room) { roomRow(room, key: key) }
            }
        }
    }

    private func row(_ profile: BotProfile) -> some View {
        Button { inbox.selection.profile = profile } label: {
            BotInboxChatLabel(chat: .bot(profile), inbox: inbox, selected: usesSplit && inbox.selection.visibleProfile?.id == profile.id)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .contextMenu { organizeMenu(profile) }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                Task { await inbox.setPinned(!profile.pinned, profile) }
            } label: {
                Label(profile.pinned ? "Unpin" : "Pin", systemImage: profile.pinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
            .disabled(!inbox.mayEdit(profile))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                Task { await inbox.setHidden(!profile.hidden, profile) }
            } label: {
                Label(profile.hidden ? "Unhide" : "Hide", systemImage: profile.hidden ? "eye" : "eye.slash")
            }
            .tint(.gray)
            .disabled(!inbox.mayEdit(profile))
            if inbox.mayDelete(profile) {
                Button(role: .destructive) { deleting = profile } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func updateSignIn() {
        updatingSignIn = true; showingSetup = true
    }

    @ViewBuilder private func chat(_ profile: BotProfile, _ connection: BotConnection) -> some View {
        if let chat = inbox.selection.chat(server: server, connection: connection) {
            botChat(chat, profile, connection, continuity: inbox.selection.chatContinuity)
                .modifier(TeammateVisitsModifier(inbox: inbox, depth: 0) { visit in
                    AnyView(botChat(visit.chat(server: server, connection: connection), visit.profile, connection,
                                    continuity: visit.continuity))
                })
        }
    }

    private func botChat(_ chat: HermesSessionChat, _ profile: BotProfile, _ connection: BotConnection,
                         continuity: ChatContinuity) -> some View {
        ChatView(hermesSession: chat, onReturnToSessionSearch: {
            if usesSplit || home == nil { inbox.selection.profile = nil }
            home?.tab.wrappedValue = .sessions
        }, continuity: continuity)
        .modifier(HermesUpdateSignInModifier { inbox.noteRejectedSignIn(connection); inbox.selection.profile = nil; updateSignIn() })
        .id(ChatIdentity(profile: profile.id, connection: connection.id, continuity: ObjectIdentifier(continuity)))
        .onAppear { inbox.markSeen(profile); UsageReports.shared.record(.bots) }
        .onDisappear { inbox.noteReturn(from: profile) }
        .modifier(BotScreenOpenerModifier(isOffered: canOpenScreen) { takingOver in openScreen(profile, takingOver: takingOver) })
        .modifier(TeammateChatOpenerModifier { teammate in
            guard inbox.connection?.id == connection.id, inbox.selection.visibleContinuity === continuity else { return }
            inbox.selection.open(teammate: inbox.profiles.first { $0.id == teammate.id } ?? teammate)
        })
    }

    @ViewBuilder private func editProfile(_ selection: BotProfileEditSelection) -> some View {
        if let connection = inbox.connection, connection.id == selection.connectionID,
           let profile = inbox.profiles.first(where: { $0.id == selection.profileID }) {
            BotProfileEditorView(server: server, connection: connection, profile: profile,
                                 avatar: inbox.avatars[profile.id]) { revision = UUID() }
                .id(connection.id.uuidString + profile.id)
        } else {
            ContentUnavailableView("Could Not Load Profiles", systemImage: "person.crop.circle.badge.questionmark")
        }
    }

    private func roomRow(_ room: BotGroupRoom, key: BotRoomKey) -> some View {
        let pinned = inbox.isRoomPinned(room)
        let hidden = inbox.isRoomHidden(room)
        return Button { openRoom(room) } label: {
            BotInboxChatLabel(chat: .room(room), inbox: inbox, selected: usesSplit && inbox.selection.room == key)
        }
        .id(key).buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .contextMenu { roomOrganizeMenu(room) }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button { inbox.setRoomPinned(!pinned, room) } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { inbox.setRoomHidden(!hidden, room) } label: {
                Label(hidden ? "Unhide" : "Hide", systemImage: hidden ? "eye" : "eye.slash")
            }
            .tint(.gray)
            if inbox.mayDisbandRoom(room) {
                Divider()
        Button(role: .destructive) { disbanding = room } label: {
                    Label("Disband", systemImage: "trash")
                }
            }
        }
    }

    private func openRoom(_ room: BotGroupRoom) {
        guard let key = inbox.roomKey(room) else { return }
        inbox.selection.room = key
    }

    private var sceneActions: HermexSceneActions? {
        guard home != nil else { return nil }
        return HermexSceneActions(
            canCreateNewChat: inbox.link == .live,
            createNewChat: { if inbox.link == .live { creation = .new } },
            searchSessions: { if inbox.connection != nil { showingSearch = true } },
            openChat: { position in
                if let chat = ChatShortcutNavigation.chat(atPosition: position, in: keyboardShortcutChats) { open(chat) }
            },
            openAdjacentChat: { offset in
                if let chat = ChatShortcutNavigation.adjacentChat(offset: offset, from: selectedChatID, in: keyboardShortcutChats) {
                    open(chat)
                }
            },
            openScreen: inbox.selection.visibleProfile.flatMap { profile in
                canOpenScreen ? { openScreen(profile) } : nil
            }
        )
    }

    private func heldScreenRow(_ profile: String, _ connection: BotConnection) -> some View {
        let bot = inbox.profiles.first { $0.id == profile }
        return HStack {
            Button {
                if let bot { openScreen(bot) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bot?.name ?? profile).font(AppFont.headline())
                    Text("You hold its screen").font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button("Hand Back") {
                Task { await ScreenHolds.handBack(profile: profile, server: server, connection: connection) }
            }
            .buttonStyle(.bordered)
        }
    }

    private var canOpenScreen: Bool {
        isScreenEnabled && !hostLacksScreen
    }

    private func openScreen(_ profile: BotProfile, takingOver: Bool = false) {
        guard canOpenScreen, let connection = inbox.connection else { return }
        screenTarget = BotScreenTarget(profile: profile, connection: connection, takesOver: takingOver)
    }

    private var keyboardShortcutChats: [BotInbox.ChatRow] {
        guard inbox.connection != nil else { return [] }
        return inbox.pinned + inbox.sections.flatMap(\.chats)
    }

    private var selectedChatID: String? {
        if let profile = inbox.selection.visibleProfile { return BotInbox.ChatRow.bot(profile).id }
        guard let key = inbox.selection.room, let room = inbox.rooms.first(where: { $0.id == key.roomID }) else { return nil }
        return BotInbox.ChatRow.room(room).id
    }

    private func open(_ chat: BotInbox.ChatRow) {
        switch chat {
        case .bot(let profile): inbox.selection.profile = profile
        case .room(let room): openRoom(room)
        }
    }

    @ViewBuilder private func roomOrganizeMenu(_ room: BotGroupRoom) -> some View {
        Button {
            roomName = room.name; renamingRoom = room
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        .disabled(!inbox.mayRenameRoom(room))
        Button {
            inbox.setRoomPinned(!inbox.isRoomPinned(room), room)
        } label: {
            Label(inbox.isRoomPinned(room) ? "Unpin" : "Pin", systemImage: inbox.isRoomPinned(room) ? "pin.slash" : "pin")
        }
        Button {
            inbox.setRoomHidden(!inbox.isRoomHidden(room), room)
        } label: {
            Label(inbox.isRoomHidden(room) ? "Unhide" : "Hide group", systemImage: inbox.isRoomHidden(room) ? "eye" : "eye.slash")
        }
        Divider()
        Button(role: .destructive) { disbanding = room } label: {
            Label("Disband", systemImage: "trash")
        }
        .disabled(!inbox.mayDisbandRoom(room))
    }

    @ViewBuilder private func organizeMenu(_ profile: BotProfile) -> some View {
        if canOpenScreen {
            Button { openScreen(profile) } label: {
                Label("Screen", systemImage: "display")
            }
        }
        Group {
            Button {
                guard let connection = inbox.connection else { return }
                editSelection = BotProfileEditSelection(connectionID: connection.id, profileID: profile.id)
            } label: {
                Label("Edit", systemImage: "slider.horizontal.3")
            }
            Button {
                Task { await inbox.setPinned(!profile.pinned, profile) }
            } label: {
                Label(profile.pinned ? "Unpin" : "Pin", systemImage: profile.pinned ? "pin.slash" : "pin")
            }
            Button {
                Task { await inbox.setHidden(!profile.hidden, profile) }
            } label: {
                Label(profile.hidden ? "Unhide" : "Hide bot", systemImage: profile.hidden ? "eye" : "eye.slash")
            }
            sectionMenu(profile)
            Divider()
            Button { creation = .duplicate(profile) } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            if inbox.mayDelete(profile) {
                Button(role: .destructive) { deleting = profile } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .disabled(!inbox.mayEdit(profile))
    }

    private func sectionMenu(_ profile: BotProfile) -> some View {
        Menu {
            ForEach(inbox.sectionNames) { section in
                Button { Task { await inbox.moveToSection(profile, section) } } label: { Text(verbatim: section.name) }
                    .disabled(section.id == profile.sectionID && profile.sectionName != nil)
            }
            Divider()
            Button("New Section…", systemImage: "folder.badge.plus") { newSectionName = ""; filing = profile }
            if profile.sectionID != nil {
                Button("Remove from Section", systemImage: "folder.badge.minus") {
                    Task { await inbox.removeFromSection(profile) }
                }
            }
        } label: {
            Label("Move to Section", systemImage: "folder")
        }
    }
}


extension BotsInboxView {
    private func attachPresentations(to content: some View) -> some View {
        content
            .sheet(isPresented: Binding(isPresenting: $roomCreator), onDismiss: {
                if let key = createdRoom, key.connectionID == inbox.connection?.id { inbox.selection.room = key }
                createdRoom = nil
            }) {
                if let creator = roomCreator {
                    BotRoomCreateView(creator: creator, avatars: inbox.avatars) { room in
                        guard inbox.connection?.id == creator.connection.id else { return }
                        inbox.updateRoom(room, connectionID: creator.connection.id)
                        createdRoom = inbox.roomKey(room)
                    }
                }
            }
            .sheet(item: $creation) { intent in
                if let connection = inbox.connection {
                    BotCreateView(creator: BotCreator(server: server, connection: connection, roster: inbox.profiles,
                                                      source: intent.source, onCreated: { _ in revision = UUID() }))
                }
            }
            .sheet(isPresented: $isBrowsingAgents, onDismiss: openAddedAgent) {
                if let connection = inbox.connection {
                    AgentMarketView(server: server, connection: connection) { revision = UUID() } onOpen: { profile in
                        guard inbox.connection?.id == connection.id else { return }
                        addedAgent = BotDestination(server: server, connectionID: connection.id, profile: profile)
                        if !inbox.profiles.contains(where: { $0.id == profile }) { revision = UUID() }
                    }
                    .preserveNavigationOnResize()
                }
            }
            .confirmationDialog(Text("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(isPresenting: $deleting), titleVisibility: .visible, presenting: deleting) { profile in
                Button("Delete Bot", role: .destructive) { Task { await inbox.delete(profile) } }
                Button("Hide Instead") { Task { await inbox.setHidden(true, profile) } }
                Button("Cancel", role: .cancel) {}
            } message: { profile in
                Text("Deletes this bot’s Profile on \(inbox.connection?.name ?? "Hermes"): its instructions, settings, skills, saved keys and chat history. Drafts on this phone are removed too. This cannot be undone. Hiding keeps everything and only removes it from the list.")
            }
            .alert("Rename group", isPresented: Binding(isPresenting: $renamingRoom), presenting: renamingRoom) { room in
                TextField("Group name", text: $roomName)
                Button("Save") {
                    let name = roomName
                    Task { await inbox.renameRoom(room, to: name) }
                }
            .disabled(!BotRoomRPC.validName(roomName) || roomName == room.name)
                Button("Cancel", role: .cancel) {}
            }
            .alert("New Section", isPresented: Binding(isPresenting: $filing), presenting: filing) { profile in
                TextField("Section name", text: $newSectionName)
                Button("Move") {
                    let name = newSectionName
                    Task { await inbox.moveToNewSection(profile, name: name) }
                }
                .disabled(newSectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Disband this group?", isPresented: Binding(isPresenting: $disbanding), titleVisibility: .visible, presenting: disbanding) { room in
                Button("Disband Group", role: .destructive) { Task { await inbox.disbandRoom(room) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The room and its history will be removed from every device. All bots in it will stop. The room cannot be restored.")
            }
            .sheet(isPresented: $showingSearch, onDismiss: openSearchSelection) {
                BotSearchView(inbox: inbox, onSelectRoom: { room, sequence in
                    searchedRoom = inbox.roomKey(room); searchedSequence = sequence
                }) { profile, match in
                    guard let connection = inbox.connection else { return }
                    searchedProfile = BotDestination(server: server, connectionID: connection.id, profile: profile.id,
                                                     searchMatch: match)
                }
                .preserveNavigationOnResize()
            }
            .onChange(of: inbox.connection?.id) {
                showingSearch = false
                searchedProfile = nil
                searchedRoom = nil; searchedSequence = nil
                inbox.selection.room = nil; inbox.selection.conversation = nil
                editSelection = nil
                creation = nil
                isBrowsingAgents = false; addedAgent = nil
                roomCreator?.suspend(); roomCreator = nil; createdRoom = nil
                deleting = nil
                renamingRoom = nil; disbanding = nil; filing = nil
                showingSectionOrder = false; showingChatOrder = false
                screenTarget = nil; hostLacksScreen = false
            }
            .sheet(isPresented: $showingSectionOrder) {
                BotSectionOrderView(inbox: inbox).preserveNavigationOnResize()
            }
            .sheet(isPresented: $showingChatOrder) {
                BotChatOrderView(inbox: inbox).preserveNavigationOnResize()
            }
            .sheet(isPresented: $showingSetup, onDismiss: { updatingSignIn = false; revision = UUID() }) {
                NavigationStack {
                    BotConnectionView(server: server, focusesPassword: updatingSignIn) { inbox.signInSaved() }
                }
                .preserveNavigationOnResize()
            }
            .sheet(item: Binding(get: { usesSplit ? editSelection : nil },
                                 set: { editSelection = $0 })) { selection in
                NavigationStack {
                    editProfile(selection)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { editSelection = nil }
                            }
                        }
                }
            }
            .task(id: revision) {
                guard !Task.isCancelled else { return }
                inbox.offlineCache = modelContext
                if openedRevision != nil, openedRevision != revision { inbox.listReaders.cancelOpening() }
                openedRevision = revision
                let opening = inbox.listReaders.enter(listOwner) { [inbox] in await inbox.open() }
                await opening.value
                guard !Task.isCancelled, !opening.isCancelled else { return }
                hasSettled = true; openPendingDestination()
                if let connection = inbox.connection { await ScreenHolds.reconcile(server: server, connection: connection) }
            }
            .onChange(of: inbox.link) { openPendingDestination() }
            .onChange(of: pendingDestination) { openPendingDestination() }
            .onChange(of: inbox.profiles) { openAddedAgent() }
            .onChange(of: inbox.selection.pick) { addedAgent = nil }
            .refreshable { await inbox.open() }
            .onChange(of: scenePhase) {
                switch scenePhase {
                case .background:
                    inbox.listReaders.cancelOpening()
                    inbox.close()
                case .active where inbox.link == .idle: revision = UUID()
                default: break
                }
            }
            .onDisappear { inbox.listReaders.leave(listOwner) { inbox.close() } }
            .onChange(of: NetworkPathMonitor.shared.changeCount) { inbox.networkPathDidChange() }
    }
}

private struct BotsInboxChrome<Filter: View, NewChat: View>: ViewModifier {
    let home: HermesHome?
    let isCovered: Bool
    let isOffline: Bool
    let search: () -> Void
    let openSetup: () -> Void
    @ViewBuilder let filter: Filter
    @ViewBuilder let newChat: NewChat

    init(home: HermesHome?, isCovered: Bool, isOffline: Bool, search: @escaping () -> Void, openSetup: @escaping () -> Void,
         @ViewBuilder filter: () -> Filter, @ViewBuilder newChat: () -> NewChat) {
        self.home = home; self.isCovered = isCovered; self.isOffline = isOffline; self.search = search; self.openSetup = openSetup
        self.filter = filter(); self.newChat = newChat()
    }

    func body(content: Content) -> some View {
        if let home {
            content.modifier(HermesHomeChrome(home: home, isListCovered: isCovered,
                                               search: HermesHomeSearch(label: "Search bots and messages",
                                                                               isDisabled: isOffline, open: search),
                                               filter: { filter }, newChat: { newChat }))
        } else {
            content
                .themedPageBackground()
                .navigationTitle("Bots")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Search bots and messages", systemImage: "magnifyingglass", action: search)
                            .disabled(isOffline)
                    }
                    ToolbarItem(placement: .topBarTrailing) { newChat }
                    if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Bot connection", systemImage: "gearshape", action: openSetup)
                    }
                }
        }
    }
}

private struct BotSectionOrderView: View {
    @Environment(\.dismiss) private var dismiss
    let inbox: BotInbox

    var body: some View {
        let sections = inbox.reorderableSectionNames
        NavigationStack {
            AppList {
                Section {
                    ForEach(sections) { section in
                        Text(verbatim: section.name).lineLimit(1)
                    }
                    .onMove { from, to in
                        var ids = sections.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        inbox.placeReorderableSections(ids)
                    }
                }
                Section {
                    Button("Reset to A–Z") { inbox.resetSectionOrder() }
                        .disabled(inbox.sectionOrder.isEmpty)
                }
            }
            .environment(\.editMode, .constant(.active))
            .themedPageBackground()
            .navigationTitle("Reorder Sections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct BotChatOrderView: View {
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28
    let inbox: BotInbox

    var body: some View {
        let pinned = inbox.pinned
        let sections = inbox.sections
        let headed = !pinned.isEmpty || sections.contains { $0.name != nil }
        NavigationStack {
            AppList {
                if !pinned.isEmpty {
                    Section("Pinned") { rows(pinned, in: BotInbox.pinnedGroup) }
                }
                ForEach(sections) { section in
                    if headed {
                        Section {
                            rows(section.chats, in: section.id)
                        } header: {
                            if let name = section.name { Text(verbatim: name) } else { Text("Other chats") }
                        }
                    } else {
                        Section { rows(section.chats, in: section.id) }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .themedPageBackground()
            .navigationTitle("Reorder Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onChange(of: inbox.chatOrder.sort) { if inbox.chatOrder.sort != .manual { dismiss() } }
    }

    private func rows(_ chats: [BotInbox.ChatRow], in group: String) -> some View {
        ForEach(chats) { chat in
            Label {
                Text(verbatim: chat.name).lineLimit(1)
            } icon: {
                BotInboxAvatar(chat: chat, inbox: inbox, size: avatarSize)
            }
        }
        .onMove { from, to in
            var ids = chats.map(\.id)
            ids.move(fromOffsets: from, toOffset: to)
            inbox.placeChats(ids, in: group)
        }
    }
}

private enum BotCreationIntent: Identifiable {
    case new, duplicate(BotProfile)
    var id: String { source?.id ?? "" }
    var source: BotProfile? { if case .duplicate(let profile) = self { return profile }; return nil }
}

private struct BotScreenTarget: Identifiable {
    let profile: BotProfile
    let connection: BotConnection
    let takesOver: Bool
    var id: String { connection.id.uuidString + "|" + profile.id }
}

private struct BotProfileEditSelection: Identifiable, Hashable {
    let connectionID: UUID
    let profileID: String
    var id: String { connectionID.uuidString + "|" + profileID }
}

private struct BotInboxAvatar: View {
    let chat: BotInbox.ChatRow
    let inbox: BotInbox
    let size: CGFloat

    var body: some View {
        switch chat {
        case .bot(let profile):
            BotAvatarView(profile: profile, avatar: inbox.avatars[profile.id], size: size)
        case .room(let room):
            BotRoomAvatars(room: room, roster: inbox.profiles, avatars: inbox.avatars, size: size, clustered: true)
        }
    }
}

struct BotInboxChatLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let chat: BotInbox.ChatRow
    let inbox: BotInbox
    var pinned = false
    var selected = false
    var disclosure = false

    private var profile: BotProfile? {
        if case .bot(let profile) = chat { return profile }
        return nil
    }

    private var hidden: Bool {
        switch chat {
        case .bot(let profile): profile.hidden
        case .room(let room): inbox.isRoomHidden(room)
        }
    }

    private var status: BotLiveStatus? { profile.flatMap { inbox.liveStatuses[$0.id] } }
    private var isStatusStale: Bool { profile.map { inbox.staleStatusBots.contains($0.id) } == true }
    private var waiting: Bool { status == .waiting && !isStatusStale }
    private var unread: Bool { profile.map { inbox.isUnread($0) } ?? false }
    private var accessibility: Bool { dynamicTypeSize.isAccessibilitySize }
    private var draftStatus: String? {
        guard case .room(let room) = chat else { return nil }
        return inbox.draftStatus(for: room)
    }

    var body: some View {
        Group {
            if pinned && !accessibility {
                VStack(spacing: 0) {
                    BotInboxAvatar(chat: chat, inbox: inbox, size: 104)
                    HStack(spacing: 6) {
                        title.lineLimit(1)
                        if let indicator = pinnedIndicator {
                            Circle().fill(indicator.color).frame(width: 9, height: 9)
                                .accessibilityLabel(indicator.label)
                        }
                    }
                    if let draftStatus { draftLabel(draftStatus) }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 10) {
                    BotInboxAvatar(chat: chat, inbox: inbox, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        heading
                        if let draftStatus {
                            let preview = chat.preview
                            let detail = accessibility ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))
                            detail {
                                draftLabel(draftStatus)
                                if let preview {
                                    if !accessibility {
                                        Text(verbatim: "·").foregroundStyle(.appSecondary).accessibilityHidden(true)
                                    }
                                    previewLabel(preview)
                                }
                            }
                        } else if let preview = chat.preview {
                            previewLabel(preview)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if unread {
                        Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                            .accessibilityLabel("Unread")
                    }
                    if disclosure {
                        Image(systemName: "chevron.forward")
                            .font(AppFont.footnote(weight: .semibold))
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
            }
        }
        .background {
            if selected || waiting {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(selected ? Color(.appAccent).opacity(0.13) : Color("AttentionApproval").opacity(0.09))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func previewLabel(_ text: String) -> some View {
        Text(text)
            .font(AppFont.body())
            .foregroundStyle(.appSecondary)
            .lineLimit(accessibility ? 3 : 1)
    }

    private func draftLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .font(AppFont.footnote(weight: .semibold))
            .foregroundStyle(.tint)
            .lineLimit(accessibility ? nil : 2)
            .layoutPriority(1)
    }

    private var pinnedIndicator: (color: Color, label: String)? {
        if let status {
            let stale = isStatusStale
            let (color, word) = switch status {
            case .waiting: (Color("AttentionApproval"), String(localized: "Waiting for you"))
            case .working: (Color("AttentionWorking"), String(localized: "Working"))
            }
            return stale ? (Color(.secondaryLabel), String(localized: "Last known: \(word)")) : (color, word)
        }
        return unread ? (Color.accentColor, String(localized: "Unread")) : nil
    }

    @ViewBuilder private var heading: some View {
        if accessibility {
            title
            role
            activity
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    title
                    role
                    Spacer(minLength: 0)
                    activity
                }
                VStack(alignment: .leading, spacing: 3) {
                    title
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        role
                        activity
                    }
                }
            }
        }
    }

    private var title: some View {
        HStack(spacing: 5) {
            Text(chat.name)
                .font(pinned && !accessibility ? AppFont.body() : AppFont.title3(weight: .medium))
                .foregroundStyle(hidden ? .appSecondary : .appPrimary)
                .lineLimit(accessibility ? nil : 2)
            if pinned && accessibility {
                Image(systemName: "pin.fill").font(AppFont.caption()).foregroundStyle(.appSecondary)
                    .accessibilityLabel("Pinned")
            }
            if hidden {
                Image(systemName: "eye.slash").font(AppFont.caption()).foregroundStyle(.appSecondary)
                    .accessibilityLabel("Hidden")
            }
        }
    }

    @ViewBuilder private var role: some View {
        if let description = profile?.description, description.count <= 24, profile?.preview?.isEmpty == false {
            Text(description).font(AppFont.caption(weight: .medium)).foregroundStyle(.appSecondary)
                .lineLimit(accessibility ? nil : 1)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color(.appFillTertiary), in: .rect(cornerRadius: 6))
        }
    }

    @ViewBuilder private var activity: some View {
        if let status {
            statusLabel(status).layoutPriority(1)
        } else if let date = chat.activity {
            Text(BotInboxDateLabel.text(for: date)).font(AppFont.subheadline()).foregroundStyle(.appSecondary)
        }
    }

    private func statusLabel(_ status: BotLiveStatus) -> some View {
        let font = pinned && !accessibility ? AppFont.caption(weight: .semibold) : AppFont.footnote(weight: .semibold)
        return BotLiveStatusLabel(status: status, font: font, isStale: isStatusStale)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct BotLiveStatusLabel: View {
    let status: BotLiveStatus
    let font: Font
    let isStale: Bool
    var body: some View {
        let (word, tint) = switch status {
        case .working: (String(localized: "Working"), Color("AttentionWorking"))
        case .waiting: (String(localized: "Waiting for you"), Color("AttentionApproval"))
        }
        Text(word).font(font)
            .foregroundStyle(isStale ? AnyShapeStyle(.appSecondary) : AnyShapeStyle(tint))
            .accessibilityLabel(isStale ? String(localized: "Last known: \(word)") : word)
    }
}

private struct BotInboxSkeletonRow: View {
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(Color(.appFillTertiary)).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "Chief of Staff").font(AppFont.headline())
                    Spacer(minLength: 8)
                    Text(verbatim: "Saturday").font(AppFont.subheadline())
                }
                Text(verbatim: "Reading the latest conversation").font(AppFont.subheadline()).lineLimit(1)
            }
            .redacted(reason: .placeholder)
        }
    }
}

enum BotInboxDateLabel {
    static func text(for date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(style.hour().minute())
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= weekAgo, date < now {
            return date.formatted(style.weekday(.wide))
        }
        return date.formatted(style.month(.abbreviated).day())
    }
}

private struct ChatIdentity: Hashable {
    let profile: String
    let connection: UUID
    let continuity: ObjectIdentifier
}

private struct TeammateVisitsModifier: ViewModifier {
    let inbox: BotInbox
    let depth: Int
    let chat: (TeammateVisit) -> AnyView

    private var visit: Binding<TeammateVisit?> {
        Binding {
            inbox.selection.teammates.indices.contains(depth) ? inbox.selection.teammates[depth] : nil
        } set: { visit in
            if visit == nil { inbox.selection.returnFromTeammates(to: depth) }
        }
    }

    func body(content: Content) -> some View {
        content.navigationDestination(item: visit) { visit in
            chat(visit)
                .modifier(TeammateVisitsModifier(inbox: inbox, depth: depth + 1, chat: chat))
                .preserveNavigationOnResize()
        }
    }
}
