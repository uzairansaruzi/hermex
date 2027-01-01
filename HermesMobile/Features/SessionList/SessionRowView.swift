import SwiftUI

struct SessionRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sessionProjectName) private var sessionProjectName
    @ScaledMetric(relativeTo: .caption2) private var pinnedIconSize: CGFloat = 11
    @ScaledMetric(relativeTo: .body) private var verticalPadding: CGFloat = 11

    let session: SessionSummary
    var showsMessageCount = true
    var showsWorkspace = true
    var isViewingCachedData = false
    var isCachedCopyProvisional = false
    var isUnread = false
    var hasDraft = false
    var attentionState: SessionRowAttentionState?
    var isAttentionStale = false
    var approvalPreview: SessionApprovalPreview?
    var searchExcerpt: SessionSearchExcerpt?
    var isReport = false
    var reportPreview: String?
    var labelsArchived = false
    var profileTag: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if isUnread && (isReport || effectiveAttentionState == nil) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
                    .padding(.top, unreadDotTopPadding)
                    .accessibilityHidden(true)
            }

            rowContent
        }
        .padding(.horizontal, 12)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: rowMinimumHeight, alignment: .center)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    static func displayTitle(for session: SessionSummary) -> String {
        let title = [session.title, session.hermes?.preview]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return title ?? String(localized: "Untitled Session")
    }

    static func isActiveStreaming(_ session: SessionSummary) -> Bool {
        session.isStreaming == true || session.activeStreamId?.nonEmpty != nil
    }

    static func metadataLabel(
        for session: SessionSummary,
        showsMessageCount: Bool,
        showsWorkspace: Bool,
        projectName: String? = nil
    ) -> String? {
        let workspace = workspaceLabel(for: session, showsWorkspace: showsWorkspace)
        let parts = [
            messageCountLabel(for: session, showsMessageCount: showsMessageCount),
            workspace == projectName ? nil : workspace
        ].compactMap(\.self)

        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    static func effectiveAttentionState(
        for session: SessionSummary,
        attentionState: SessionRowAttentionState?,
        isViewingCachedData: Bool
    ) -> SessionRowAttentionState? {
        if let attentionState {
            return attentionState
        }

        guard !isViewingCachedData else { return nil }

        return SessionRowAttentionState.resolve(
            session: session,
            hasPendingApproval: false,
            hasPendingClarification: false
        )
    }

    static func accessibilityStateLabels(
        for session: SessionSummary,
        isViewingCachedData: Bool,
        isCachedCopyProvisional: Bool = false,
        attentionState: SessionRowAttentionState? = nil,
        isAttentionStale: Bool = false,
        approvalPreview: SessionApprovalPreview? = nil,
        isUnread: Bool = false,
        isReport: Bool = false,
        labelsArchived: Bool = false
    ) -> [String] {
        var labels: [String] = []
        let state = effectiveAttentionState(
            for: session,
            attentionState: attentionState,
            isViewingCachedData: isViewingCachedData
        )

        if let state {
            labels.append(isAttentionStale && attentionState != nil
                ? String(localized: "Last known: \(state.accessibilityLabel)")
                : state.accessibilityLabel)
        }

        if let approvalPreview { labels.append(approvalPreview.title) }

        if isUnread && (isReport || state == nil) {
            labels.append(String(localized: "Unread"))
        }

        if session.pinned == true {
            labels.append(String(localized: "Pinned"))
        }

        if isViewingCachedData && !isCachedCopyProvisional {
            labels.append(String(localized: "Cached"))
        }

        if let sourceLabel = session.sourceDisplayLabel {
            labels.append(sourceLabel)
        }

        if session.isSessionReadOnly {
            labels.append(String(localized: "Read-only"))
        }

        if labelsArchived && session.archived == true {
            labels.append(String(localized: "Archived"))
        }

        return labels
    }

    private var displayTitle: String {
        Self.displayTitle(for: session)
    }

    private static func messageCountLabel(for session: SessionSummary, showsMessageCount: Bool) -> String? {
        guard showsMessageCount else { return nil }
        guard let count = session.messageCount, count >= 0 else { return nil }
        return String(localized: "\(count) messages")
    }

    private static func workspaceLabel(for session: SessionSummary, showsWorkspace: Bool) -> String? {
        guard showsWorkspace else { return nil }
        guard let workspace = session.workspace?.trimmingCharacters(in: .whitespacesAndNewlines),
              !workspace.isEmpty
        else {
            return nil
        }

        let lastPathComponent = (workspace as NSString).lastPathComponent
        return lastPathComponent.isEmpty ? workspace : lastPathComponent
    }

    private var metadataLabel: String? {
        Self.metadataLabel(
            for: session,
            showsMessageCount: showsMessageCount,
            showsWorkspace: showsWorkspace,
            projectName: sessionProjectName
        )
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: rowContentSpacing) {
            titleArea

            if let approvalPreview {
                Text(verbatim: approvalPreview.title)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let searchExcerpt {
                excerptText(searchExcerpt)
            }

            if let reportPreview {
                Text(verbatim: reportPreview)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsSupplementalContent {
                supplementalArea
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var titleArea: some View {
        if dynamicTypeSize.isAccessibilitySize || (titleAttentionState != nil && dynamicTypeSize >= .xxLarge) {
            VStack(alignment: .leading, spacing: 3) {
                titleAndPin

                trailingStatusSlot
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleAndPin

                if showsTrailingStatus {
                    Spacer(minLength: 8)
                }

                trailingStatusSlot
            }
        }
    }

    @ViewBuilder
    private var trailingStatusSlot: some View {
        if let titleAttentionState {
            attentionStateText(titleAttentionState)
        } else if Self.lastActivityDate(for: session) != nil {
            TimelineView(.everyMinute) { _ in
                relativeDateText(Self.relativeDateLabel(for: session, now: .now) ?? "")
            }
        }
    }

    private var showsTrailingStatus: Bool {
        titleAttentionState != nil || Self.lastActivityDate(for: session) != nil
    }

    private var titleAttentionState: SessionRowAttentionState? { isReport ? nil : effectiveAttentionState }

    private var reportAttentionState: SessionRowAttentionState? { isReport ? effectiveAttentionState : nil }

    private var effectiveAttentionState: SessionRowAttentionState? {
        Self.effectiveAttentionState(
            for: session,
            attentionState: attentionState,
            isViewingCachedData: isViewingCachedData
        )
    }

    private func attentionStateText(_ state: SessionRowAttentionState) -> some View {
        let isStale = isAttentionStale && attentionState != nil
        let tint = isStale ? Color(.appTextSecondary) : state.tint
        return Label(state.title, systemImage: isStale ? "clock" : state.symbol)
            .labelStyle(.titleAndIcon)
            .font(AppFont.caption(weight: .semibold))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(tint.opacity(0.10), in: .rect(cornerRadius: 9))
            .layoutPriority(1)
            .accessibilityHidden(true)
    }

    private var titleAndPin: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: displayTitle)
                .font(AppFont.headline(weight: .semibold))
                .foregroundStyle(.appPrimary)
                .lineLimit(titleLineLimit)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(2)

            if session.pinned == true {
                Image(systemName: "pin.fill")
                    .font(.system(size: pinnedIconSize, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
        }
    }

    private func relativeDateText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(AppFont.caption())
            .monospacedDigit()
            .foregroundStyle(.appSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
    }

    private func speakerPrefix(_ excerpt: SessionSearchExcerpt) -> String {
        guard let isFromUser = excerpt.isFromUser, isFromUser || session.hermes?.isBotChat != true else { return "" }
        let name = isFromUser ? String(localized: "You") : "Hermes"
        return name + " · "
    }

    private func excerptText(_ excerpt: SessionSearchExcerpt) -> some View {
        Text(AttributedString(speakerPrefix(excerpt)) + excerpt.highlighted)
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
            .lineLimit(excerptLineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private var supplementalArea: some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let labels = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 7))

        return HStack(alignment: isLarge ? .top : .firstTextBaseline, spacing: isLarge ? 8 : 7) {
            labels {
                if let reportAttentionState {
                    attentionStateText(reportAttentionState)
                }

                if let profileTag {
                    SessionRowBadge(title: profileTag, tint: Color(.appTextSecondary))
                        .lineLimit(1)
                }

                if !visibleStateBadges.isEmpty {
                    stateBadgesRow
                }

                if let metadataLabel {
                    metadataText(metadataLabel)
                }
            }

            Spacer(minLength: 8)

            if let sourceLabel = session.sourceDisplayLabel {
                SessionRowBadge(title: sourceLabel, tint: .accentColor)
            }
        }
    }

    private var stateBadgesRow: some View {
        HStack(spacing: 5) {
            ForEach(visibleStateBadges) { badge in
                SessionRowBadge(title: badge.title, tint: badge.tint)
            }
        }
    }

    private func metadataText(_ text: String) -> some View {
        Text(text)
            .font(AppFont.footnote())
            .foregroundStyle(.appSecondary)
            .lineLimit(metadataLineLimit)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var visibleStateBadges: [SessionRowStateBadgeKind] {
        var badges: [SessionRowStateBadgeKind] = []

        if hasDraft {
            badges.append(.draft)
        }

        if isViewingCachedData && !isCachedCopyProvisional {
            badges.append(.cached)
        }

        if session.isSessionReadOnly {
            badges.append(.readOnly)
        }

        if labelsArchived && session.archived == true {
            badges.append(.archived)
        }

        return badges
    }

    private var showsStateBadges: Bool {
        session.sourceDisplayLabel != nil || !visibleStateBadges.isEmpty
    }

    private var showsSupplementalContent: Bool {
        metadataLabel != nil || showsStateBadges || profileTag != nil || reportAttentionState != nil
    }

    private var rowContentSpacing: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 6 : 4
    }

    private var rowMinimumHeight: CGFloat {
        let base: CGFloat = showsSupplementalContent ? 54 : 46
        return searchExcerpt == nil ? base : base + 16
    }

    private var titleLineLimit: Int {
        dynamicTypeSize.isAccessibilitySize ? 3 : 2
    }

    private var metadataLineLimit: Int {
        dynamicTypeSize.isAccessibilitySize ? 3 : 1
    }

    private var excerptLineLimit: Int {
        dynamicTypeSize.isAccessibilitySize ? 3 : 1
    }

    private var unreadDotTopPadding: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 8 : 7
    }

    static func relativeDateLabel(for session: SessionSummary, now: Date) -> String? {
        guard let lastActivity = lastActivityDate(for: session) else { return nil }
        return SessionRelativeDateFormatter.shared.localizedString(for: lastActivity, relativeTo: now)
    }

    private static func lastActivityDate(for session: SessionSummary) -> Date? {
        let timestamp = session.lastMessageAt ?? session.updatedAt ?? session.createdAt
        guard let timestamp, timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    private var accessibilitySummary: String {
        var parts = [displayTitle]

        if hasDraft { parts.append(String(localized: "Draft")) }

        if let searchExcerpt {
            let line = speakerPrefix(searchExcerpt) + searchExcerpt.text
            parts.append(String(localized: "Matched: \(line)"))
        }

        if let reportPreview { parts.append(reportPreview) }

        if let profileTag {
            parts.append(String(localized: "Profile: \(profileTag)"))
        }

        parts.append(contentsOf: Self.accessibilityStateLabels(
            for: session,
            isViewingCachedData: isViewingCachedData,
            isCachedCopyProvisional: isCachedCopyProvisional,
            attentionState: attentionState,
            isAttentionStale: isAttentionStale,
            approvalPreview: approvalPreview,
            isUnread: isUnread,
            isReport: isReport,
            labelsArchived: labelsArchived
        ))

        if let metadataLabel {
            parts.append(metadataLabel)
        }

        if let relativeDate = Self.relativeDateLabel(for: session, now: Date()) {
            parts.append(relativeDate)
        }

        return parts.joined(separator: ", ")
    }
}

enum SessionRowAttentionState: String, Equatable {
    case approval
    case input
    case working

    static func resolve(
        session: SessionSummary,
        hasPendingApproval: Bool,
        hasPendingClarification: Bool
    ) -> SessionRowAttentionState? {
        if hasPendingApproval {
            return .approval
        }

        if hasPendingClarification {
            return .input
        }

        return SessionRowView.isActiveStreaming(session) ? .working : nil
    }

    var title: String {
        switch self {
        case .approval:
            return String(localized: "Approval")
        case .input:
            return String(localized: "Input")
        case .working:
            return String(localized: "Working")
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .approval:
            return String(localized: "Waiting for approval")
        case .input:
            return String(localized: "Needs input")
        case .working:
            return String(localized: "Working")
        }
    }

    var symbol: String {
        switch self {
        case .approval: "hand.raised"
        case .input: "questionmark.bubble"
        case .working: "waveform"
        }
    }

    var tint: Color {
        switch self {
        case .approval:
            return Color("AttentionApproval")
        case .input:
            return Color("AttentionInput")
        case .working:
            return Color("AttentionWorking")
        }
    }
}

enum SessionApprovalPreview: Equatable {
    enum Action: CaseIterable {
        case deleteRecursively, forcePush, uninstallPackages, changeContainers, runGeneratedScript
        case discardChanges, deleteUntrackedFiles, deleteBranch, runDownloadedScript, forceQuit

        init?(hostDescription: String) {
            guard let action = Self.allCases.first(where: { $0.hostDescriptions.contains(hostDescription) }) else { return nil }
            self = action
        }

        private var hostDescriptions: Set<String> {
            switch self {
            case .deleteRecursively: ["recursive delete", "recursive delete (long flag)"]
            case .forcePush: ["git force push (rewrites remote history)", "git force push short flag (rewrites remote history)"]
            case .uninstallPackages: ["package manager uninstall"]
            case .changeContainers: ["docker compose restart/stop/kill/down (container lifecycle)",
                                     "docker restart/stop/kill (container lifecycle)",
                                     "docker/podman rm (container destruction)", "docker compose rm (container destruction)"]
            case .runGeneratedScript: ["execute_code script execution. The script can spawn subprocesses or mutate files without passing "
                                       + "through terminal command approval; approval is one-shot for this run."]
            case .discardChanges: ["git reset --hard (destroys uncommitted changes)"]
            case .deleteUntrackedFiles: ["git clean with force (deletes untracked files)"]
            case .deleteBranch: ["git branch force delete", "git branch force delete (long flags)",
                                 "git branch force delete (long flags, force-first)"]
            case .runDownloadedScript: ["pipe remote content to shell", "execute remote script via process substitution"]
            case .forceQuit: ["force kill processes", "force kill processes (killall -KILL)", "force kill processes (killall -s KILL)"]
            }
        }

        var title: String {
            switch self {
            case .deleteRecursively: String(localized: "Delete files and subfolders")
            case .forcePush: String(localized: "Overwrite remote Git history")
            case .uninstallPackages: String(localized: "Uninstall packages")
            case .changeContainers: String(localized: "Stop, restart or remove containers")
            case .runGeneratedScript: String(localized: "Run a generated script")
            case .discardChanges: String(localized: "Discard uncommitted changes")
            case .deleteUntrackedFiles: String(localized: "Delete untracked files")
            case .deleteBranch: String(localized: "Delete a Git branch")
            case .runDownloadedScript: String(localized: "Run a downloaded script")
            case .forceQuit: String(localized: "Force quit processes")
            }
        }
    }

    case action(Action)
    case several(Int)

    init?(pending approvals: [BotJSON]) {
        let ids = Set(approvals.compactMap { $0["request_id"].text?.nonEmpty })
        guard let first = approvals.first, ids.count == approvals.count else { return nil }
        if approvals.count > 1 {
            self = .several(approvals.count)
        } else {
            guard [nil, .string("command")].contains(first.fields?["kind"]),
                  let action = first["description"].text.flatMap(Action.init(hostDescription:)) else { return nil }
            self = .action(action)
        }
    }

    var title: String {
        switch self {
        case .action(let action): action.title
        case .several(let count): String(localized: "\(count) actions to review")
        }
    }
}

private enum SessionRowStateBadgeKind: String, Identifiable {
    case draft
    case cached
    case readOnly
    case archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .draft:
            return String(localized: "Draft")
        case .cached:
            return String(localized: "Cached")
        case .readOnly:
            return String(localized: "Read-only")
        case .archived:
            return String(localized: "Archived")
        }
    }

    var tint: Color {
        switch self {
        case .draft:
            return .accentColor
        case .cached:
            return .orange
        case .readOnly, .archived:
            return .gray
        }
    }
}

private struct SessionRowBadge: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(verbatim: title)
            .font(AppFont.caption2(weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .accessibilityHidden(true)
    }
}

enum SessionRelativeDateFormatter {
    static let shared: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

enum SessionRowDisplaySettings {
    static let showMessageCountKey = "sessionRow.showMessageCount"
    static let showWorkspaceKey = "sessionRow.showWorkspace"
    static let showCronSessionsKey = "sessionRow.showCronSessions"
    static let showSubagentSessionsKey = "sessionRow.showSubagentSessions"
    static let defaultShowsSubagentSessions = false
    static let showCliSessionsKey = "sessionRow.showCliSessions"
    static let showClaudeCodeSessionsKey = "sessionRow.showClaudeCodeSessions"

    static func showCliSessionsKey(for server: URL) -> String {
        "\(showCliSessionsKey)|\(server.absoluteString)"
    }

    static func showClaudeCodeSessionsKey(for server: URL) -> String {
        "\(showClaudeCodeSessionsKey)|\(server.absoluteString)"
    }

    static func showsCliSessions(for server: URL, in defaults: UserDefaults = .standard) -> Bool {
        if let perServer = defaults.object(forKey: showCliSessionsKey(for: server)) as? Bool {
            return perServer
        }

        if let legacy = defaults.object(forKey: showCliSessionsKey) as? Bool {
            return legacy
        }

        return true
    }

    static func showsClaudeCodeSessions(
        for server: URL,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        defaults.object(forKey: showClaudeCodeSessionsKey(for: server)) as? Bool ?? true
    }
}

enum ServerPreferences {
    static func remove(for server: URL, in defaults: UserDefaults) {
        KanbanBoardPreference.save(nil, for: server, in: defaults)
        SessionNavigationPersistence.save(nil, for: server, defaults: defaults)
        defaults.removeObject(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: server))
        defaults.removeObject(forKey: SessionRowDisplaySettings.showClaudeCodeSessionsKey(for: server))
        FileTreeExpansionStore.removeAll(server: server, in: defaults)
    }
}

enum SessionSidebarDisclosureSettings {
    static let profilesAreExpandedKey = "sessionSidebar.profilesAreExpanded"
    static let projectsAreExpandedKey = "sessionSidebar.projectsAreExpanded"
    static let scheduledSessionsAreExpandedKey = "sessionSidebar.scheduledSessionsAreExpanded"
    static let defaultProfilesAreExpanded = false
    static let defaultProjectsAreExpanded = false
    static let defaultScheduledSessionsAreExpanded = false
}

enum SessionIdentitySettings {
    static let displayNameKey = "sessionIdentity.displayName"
    static let initialsKey = "sessionIdentity.initials"

    static func normalizedInitials(_ rawValue: String) -> String {
        rawValue
            .filter { $0.isLetter || $0.isNumber }
            .prefix(3)
            .map { String($0).uppercased() }
            .joined()
    }

    static func displayInitials(
        displayName: String,
        storedInitials: String,
        fallbackFullName: String
    ) -> String {
        let normalizedStoredInitials = normalizedInitials(storedInitials)
        if !normalizedStoredInitials.isEmpty {
            return normalizedStoredInitials
        }

        let displayNameInitials = initials(from: displayName)
        if !displayNameInitials.isEmpty {
            return displayNameInitials
        }

        let fallbackInitials = initials(from: fallbackFullName)
        return fallbackInitials.isEmpty ? "UZ" : fallbackInitials
    }

    private static func initials(from rawName: String) -> String {
        rawName
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            .compactMap(\.first)
            .prefix(2)
            .map { String($0).uppercased() }
            .joined()
    }
}
