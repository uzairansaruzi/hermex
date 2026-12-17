import SwiftUI

@MainActor struct BotRoomCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State var creator: BotRoomCreator
    @State private var naming = false
    @FocusState private var focused: Field?
    private enum Field { case members, name }
    let avatars: [String: UIImage]
    let onCreated: (BotGroupRoom) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if naming { nameStep }
                else { membersStep }
            }
            .themedPageBackground()
            .navigationTitle("New Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(naming && !creator.locked ? "Back" : "Cancel",
                           systemImage: naming && !creator.locked ? "chevron.backward" : "xmark") {
                        if naming && !creator.locked { naming = false; focused = nil }
                        else { dismiss() }
                    }
                }
                if !naming {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Next", action: startNaming)
                            .disabled(!creator.mayContinue)
                    }
                }
            }
            .onChange(of: creator.created) {
                if let room = creator.created { onCreated(room); dismiss() }
            }
            .onChange(of: scenePhase) { if scenePhase == .background { creator.suspend() } }
            .onDisappear { creator.suspend() }
        }
        .interactiveDismissDisabled(creator.busy)
        .preserveNavigationOnResize()
    }

    private var needsSearch: Bool {
        creator.roster.count > 6 || creator.roster.contains(where: \.hidden)
    }

    private var membersStep: some View {
        let candidates = needsSearch ? creator.remaining : creator.roster.filter(creator.seats)
        return AppList {
            if needsSearch {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.appSecondary).accessibilityHidden(true)
                        TextField("Find group members", text: $creator.query)
                            .focused($focused, equals: .members)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        if !creator.query.isEmpty {
                            Button("Clear search", systemImage: "xmark.circle.fill") { creator.query = "" }
                                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.appSecondary)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                    .frame(minHeight: 44)
                    if !creator.selected.isEmpty {
                        let column: GridItem.Size = dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 132)
                        LazyVGrid(columns: [GridItem(column, spacing: 8)], spacing: 8) {
                            ForEach(creator.selected) { bot in chip(bot) }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
            Section {
                if creator.tooFewToSeat {
                    Text("Fewer than two bots can join group chats on this Hermes.")
                        .font(AppFont.callout()).foregroundStyle(.appSecondary)
                } else if candidates.isEmpty && !creator.query.isEmpty {
                    Text("No bots found").font(AppFont.callout()).foregroundStyle(.appSecondary)
                }
                ForEach(candidates) { bot in memberRow(bot) }
            } header: {
                if !creator.tooFewToSeat {
                    HStack {
                        Text("Choose two to six bots.")
                        Spacer(minLength: 8)
                        Text(verbatim: "\(creator.selected.count.formatted()) / \(6.formatted())")
                            .monospacedDigit()
                    }
                    .font(AppFont.subheadline(weight: .medium))
                    .textCase(nil)
                }
            } appFooter: {
                if creator.leavesOutBots { Text("Some bots can’t join group chats on this Hermes, so they aren’t listed.") }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
    }

    private func memberRow(_ bot: BotProfile) -> some View {
        let selected = creator.selected.contains { $0.id == bot.id }
        return Button {
            if selected { creator.remove(bot) } else { creator.select(bot) }
        } label: {
            HStack(spacing: 12) {
                BotAvatarView(profile: bot, avatar: avatars[bot.id], size: 40, motion: .still)
                VStack(alignment: .leading, spacing: 3) {
                    Text(bot.name).font(AppFont.body(weight: .semibold)).foregroundStyle(.appPrimary)
                    if let role = bot.description, !role.isEmpty {
                        Text(verbatim: role).font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : needsSearch ? "plus.circle" : "circle")
                    .font(AppFont.title3())
                    .foregroundStyle(selected ? Color.accentColor : Color(.appTextSecondary))
            }
            .frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creator.selected.count >= 6 && !selected)
        .accessibilityLabel(selected ? Text("Remove \(bot.name)") : Text("Add \(bot.name)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func startNaming() {
        naming = true
        focused = .name
    }

    private func chip(_ bot: BotProfile) -> some View {
        Button { creator.remove(bot) } label: {
            HStack(spacing: 6) {
                BotAvatarView(profile: bot, avatar: avatars[bot.id], size: 24, motion: .still)
                Text(bot.name).font(AppFont.subheadline(weight: .medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Spacer(minLength: 0)
                Image(systemName: "xmark").font(AppFont.caption(weight: .semibold)).foregroundStyle(.appSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 4).frame(minHeight: 44)
            .background(Color(.appFillTertiary), in: .rect(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(bot.name)")
    }

    private var nameStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                BotRoomAvatars(room: creator.preview, roster: creator.roster, avatars: avatars, size: 72)
                    .padding(.top, 12)
                TextField("Group name", text: $creator.name, prompt: Text(verbatim: creator.suggestedName))
                    .font(AppFont.title2().bold()).multilineTextAlignment(.center)
                    .padding(16).background(Color(.appSurface), in: .rect(cornerRadius: 18))
                    .focused($focused, equals: .name).disabled(creator.busy || creator.locked)
                    .submitLabel(.done)
                    .onSubmit { if creator.mayCreate { Task { await creator.create() } } }
                if !creator.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !BotRoomRPC.validName(creator.name) {
                    Text("Enter a name of up to 200 characters.").font(AppFont.caption()).foregroundStyle(.appSecondary)
                }
                if let message = creator.message { Text(message).font(AppFont.callout()) }
                Button {
                    focused = nil
                    Task { await creator.create() }
                } label: {
                    Text(creator.busy ? "Creating…" : creator.locked ? "Try Again" : "Create")
                        .font(AppFont.headline())
                        .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.appProminent).controlSize(.large)
                .disabled(!creator.mayCreate)
            }
            .frame(maxWidth: 520)
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
