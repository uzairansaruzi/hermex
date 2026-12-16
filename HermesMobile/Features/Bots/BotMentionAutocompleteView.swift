import SwiftUI

struct BotMentionAutocompleteView: View {
    let completions: [BotMentions.Completion]
    let avatars: [String: UIImage]
    var room: BotGroupRoom? = nil
    var roster: [BotProfile] = []
    let onSelect: (BotMentions.Completion) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 48
    @Environment(\.composerViewportIsShort) private var viewportIsShort
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if viewportIsShort && !dynamicTypeSize.isAccessibilitySize {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(completions, id: \.id) { item in
                        BotMentionRow(item: item, avatars: avatars, room: room, roster: roster,
                                      isCompact: true, onSelect: onSelect)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .id(completions.first?.id)
        } else {
            rows.frame(maxHeight: viewportIsShort ? 100 : nil)
        }
    }

    private var rows: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(completions, id: \.id) { item in
                    BotMentionRow(item: item, avatars: avatars, room: room, roster: roster, onSelect: onSelect)
                }
            }
        }
        .adaptiveGlass(.regular, fallbackMaterial: .ultraThinMaterial,
                       in: RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .composerPanelHeight(CGFloat(completions.count) * rowHeight)
    }
}

struct BotMentionRow: View {
    let item: BotMentions.Completion
    let avatars: [String: UIImage]
    var room: BotGroupRoom? = nil
    var roster: [BotProfile] = []
    var isCompact = false
    let onSelect: (BotMentions.Completion) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var avatarSize: CGFloat = 24

    var body: some View {
        Button { onSelect(item) } label: {
            if isCompact {
                HStack(spacing: 4) {
                    avatar.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        handle
                        if showsName { name }
                    }
                    .frame(maxWidth: 180, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .frame(minHeight: 40)
                .background(Color(.appFillTertiary), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 12) {
                    avatar.accessibilityHidden(true)
                    handle
                    Spacer(minLength: 8)
                    if showsName { name }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private var showsName: Bool {
        item.profile.name.caseInsensitiveCompare(item.tag) != .orderedSame
    }

    private var handle: some View {
        Text(verbatim: "@" + item.tag)
            .font(isCompact ? AppFont.subheadline(weight: .medium) : AppFont.mono(style: .subheadline, weight: .semibold))
            .foregroundStyle(.appPrimary).lineLimit(1).layoutPriority(2)
    }

    private var name: some View {
        Text(verbatim: item.profile.name)
            .font(AppFont.caption()).foregroundStyle(.appSecondary).lineLimit(1)
    }

    @ViewBuilder private var avatar: some View {
        if let room {
            if let member = room.members.first(where: { $0.id == item.id }) {
                BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: avatarSize)
            } else {
                BotRoomAvatars(room: room, roster: roster, avatars: avatars, size: avatarSize, clustered: true)
            }
        } else {
            BotAvatarView(profile: item.profile, avatar: avatars[item.id], size: avatarSize, motion: .still)
        }
    }
}
