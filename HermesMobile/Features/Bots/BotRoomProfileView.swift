import SwiftUI

@MainActor struct BotRoomProfileView: View {
    @Bindable var reader: BotRoomReader
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    var onUpdateSignIn: () -> Void = {}
    @State private var name = ""
    @State private var confirmingDisband = false
    @State private var revision = UUID()
    @FocusState private var editingName: Bool

    var body: some View {
        AppList {
            Section {
                VStack(spacing: 14) {
                    BotRoomAvatars(room: reader.room, roster: roster, avatars: avatars, size: 72)
                    if reader.showsRename {
                        TextField("Group name", text: $name)
                            .font(AppFont.title2().bold()).multilineTextAlignment(.center)
                            .padding(.vertical, 10).padding(.horizontal, 12)
                            .background(Color(.appFillTertiary), in: .rect(cornerRadius: 14))
                            .focused($editingName).submitLabel(.done)
                            .disabled(!reader.mayRename)
                            .onSubmit { commitName() }
                        if name != reader.room.name {
                            Button("Save name") { commitName() }
                                .buttonStyle(.appProminent).buttonBorderShape(.capsule)
                                .disabled(!reader.mayRename || !BotRoomRPC.validName(name))
                        }
                        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !BotRoomRPC.validName(name) {
                            Text("Enter a name of up to 200 characters.").font(AppFont.caption())
                        }
                    } else { Text(reader.room.name).font(AppFont.title2().bold()) }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            Section {
                ForEach(reader.room.members) { member in
                    if let profile = roster.first(where: { $0.id == member.profile }) {
                        NavigationLink {
                            BotProfileEditorView(server: reader.key.server, connection: reader.connection,
                                                 profile: profile, avatar: avatars[profile.id])
                        } label: { memberRow(member) }
                    } else { memberRow(member) }
                }
            }
            if reader.foreignAuthority { Text("Managed by another Hermes").font(AppFont.callout()) }
            if let message = reader.commandMessage { Text(message).font(AppFont.callout()) }
            if reader.finishingStop { Text("Finishing stop…").font(AppFont.callout()) }
            if reader.link == .stopped {
                if let error = reader.errorMessage { Text(error).font(AppFont.callout()) }
                if reader.needsSignIn {
                    Button("Update sign-in", action: onUpdateSignIn)
                } else {
                    Button("Reconnect") { revision = UUID() }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if reader.showsDisband {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Disband Group", role: .destructive) { confirmingDisband = true }
                            .disabled(!reader.mayDisband)
                        if reader.finishingStop { Text("Finishing stop…") }
                    } label: { Label("Group options", systemImage: "ellipsis") }
                }
            }
        }
        .confirmationDialog("Disband this group?", isPresented: $confirmingDisband, titleVisibility: .visible) {
            Button("Disband Group", role: .destructive) { Task { await reader.disband() } }
                .disabled(!reader.mayDisband)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The room and its history will be removed from every device. All bots in it will stop. The room cannot be restored.")
        }
        .preserveNavigationOnResize()
        .modifier(BotRoomConnectionLifecycle(reader: reader, revision: revision))
        .onChange(of: reader.room.name, initial: true) { if !editingName { name = reader.room.name } }
    }
    private func commitName() {
        guard reader.mayRename, BotRoomRPC.validName(name) else { return }
        editingName = false
        let submitted = name
        Task { await reader.rename(submitted) }
    }
    private func memberRow(_ member: BotGroupRoom.Member) -> some View {
        HStack(spacing: 12) {
            BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name).font(AppFont.body(weight: .medium))
                if let handle = member.handle, !handle.isEmpty, handle != member.name {
                    Text(verbatim: "@" + handle).font(AppFont.subheadline()).foregroundStyle(.appSecondary)
                }
            }
        }
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }
}
