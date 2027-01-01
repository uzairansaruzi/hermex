import SwiftUI
import UIKit

enum ScheduledFilter: Hashable, CaseIterable {
    case all, delivered, unread

    func title(unreadCount: Int) -> String {
        switch self {
        case .all: return String(localized: "All")
        case .delivered: return String(localized: "Delivered")
        case .unread: return unreadCount == 0 ? String(localized: "Unread") : String(localized: "Unread \(unreadCount)")
        }
    }
}

struct ScheduledReportsSection: View {
    let viewModel: SessionListViewModel
    let filter: ScheduledFilter
    let searchText: String
    let actions: SessionListRowActions

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reports = viewModel.reports.reports.filter {
            (filter != .unread || viewModel.isUnread($0)) && $0.matches(query)
        }
        ForEach(reports) { report in
            ScheduledReportRow(viewModel: viewModel, report: report, actions: actions)
        }
        ForEach(viewModel.reports.failedProfiles, id: \.self) { profile in
            failure(profile)
        }
        if reports.isEmpty && viewModel.reports.failedProfiles.isEmpty {
            if !viewModel.reports.hasRead {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .sessionsScreenListRow()
            } else if !query.isEmpty {
                empty(String(localized: "No matching sessions"))
            } else {
                empty(filter == .unread ? String(localized: "No unread reports") : String(localized: "No delivered reports"))
            }
        }
    }

    private func empty(_ title: String) -> some View {
        SessionListStatusRow(title: title, description: nil, systemImage: "tray")
            .padding(.horizontal, 24)
            .sessionsScreenListRow()
    }

    private func failure(_ profile: String) -> some View {
        HStack(spacing: 8) {
            Label("Couldn't load \(profile) reports", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Retry", action: actions.retryLoad)
                .buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44)
        }
        .font(AppFont.subheadline())
        .padding(.horizontal, 20)
        .sessionsScreenListRow()
    }
}

private struct ScheduledReportRow: View {
    let viewModel: SessionListViewModel
    let report: HermesReport
    let actions: SessionListRowActions

    var body: some View {
        let session = viewModel.session(for: report)
        let isUnread = viewModel.isUnread(report)
        Button { actions.open(session) } label: {
            SessionRowView(
                session: session, showsMessageCount: false, showsWorkspace: false, isUnread: isUnread,
                attentionState: viewModel.attentionState(for: session) ?? (report.isRunning ? .working : nil),
                isAttentionStale: viewModel.isAttentionStale(for: session),
                isReport: true, reportPreview: report.preview, profileTag: report.id.profile
            )
        }
        .buttonStyle(.plain)
        .background(alignment: .bottom) {
            VStack(spacing: 0) { Divider() }.opacity(0.52).padding(.horizontal, 12)
        }
        .contextMenu {
            Button {
                actions.markReport(session, !isUnread)
            } label: {
                Label(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge")
            }
            .disabled(!viewModel.canToggleUnread(session))
            if let pinned = session.pinned {
                Button {
                    actions.togglePinned(session)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: "pin")
                }
                .disabled(viewModel.isViewingCachedData || viewModel.isMutating(session))
            }
            Button {
                UIPasteboard.general.string = SessionRowView.displayTitle(for: session)
                AppHaptics.play(.light)
            } label: {
                Label("Copy Full Title", systemImage: "doc.on.doc")
            }
        }
        .sessionsScreenListRow(insets: EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
    }
}
