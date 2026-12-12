import SwiftUI
import UIKit

struct GitActionsMenuButton: UIViewRepresentable {
    let git: GitWorkspaceAvailabilityViewModel
    let availability: () -> GitWriteAvailability
    let isReadOnly: Bool
    let onBranches: () -> Void
    let onOpenPullRequest: (URL) -> Void
    let onCopyPullRequestLink: (URL) -> Void
    let onChanges: () -> Void
    let onStageEdit: () -> Void
    let onCommit: () -> Void
    let onCommitAndPush: () -> Void
    let onFetch: () -> Void
    let onPull: () -> Void
    let onPush: () -> Void
    let onCreatePullRequest: (String) -> Void
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

    private var presentation: GitToolbarPresentation {
        GitToolbarPresentation(hasRepository: git.hasRepository, isLoading: git.isLoading || git.isStatusLoading,
                               info: git.gitInfo, status: git.status, statusFailed: git.statusError != nil)
    }

    final class Coordinator {
        var owner: GitActionsMenuButton
        var pendingMenu: Task<Void, Never>?

        init(owner: GitActionsMenuButton) { self.owner = owner }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "arrow.triangle.branch"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = String(localized: "Git actions")
        button.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            coordinator.pendingMenu?.cancel()
            coordinator.pendingMenu = Task { @MainActor in
                let git = coordinator.owner.git
                HapticButtonHaptics.tap(isEnabled: coordinator.owner.isHapticsEnabled)
                let refreshed = await git.refreshForMenu()
                let current = coordinator.owner
                guard !Task.isCancelled, git === current.git, git.hasRepository,
                      !git.isRetired, !current.availability().isViewingCachedData,
                      refreshed || git.isRunningGitAction else {
                    completion([])
                    return
                }
                completion(current.sections())
            }
        }])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        if context.coordinator.owner.git !== git { context.coordinator.pendingMenu?.cancel() }
        context.coordinator.owner = self
        button.isEnabled = context.environment.isEnabled && !availability().isViewingCachedData && !git.isLoading
        button.accessibilityValue = presentation.accessibilityValue
    }

    static func dismantleUIView(_ button: UIButton, coordinator: Coordinator) {
        coordinator.pendingMenu?.cancel()
        button.menu = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    private func sections() -> [UIMenuElement] {
        let access = availability()
        let writing = git.isRunningGitAction
        let canWrite = !access.writesDisabled && !writing
        let hasChanges = (git.status?.changedCount ?? 0) > 0
        var sections: [UIMenuElement] = []

        if let pr = git.pullRequest {
            let open = action(String(localized: "Pull Request #\(String(pr.number))"), "arrow.triangle.pull") {
                onOpenPullRequest(pr.url)
            }
            open.subtitle = pr.state?.title
            sections.append(UIMenu(options: .displayInline, children: [
                open,
                action(String(localized: "Copy Link"), "link", feedback: .light) { onCopyPullRequestLink(pr.url) }
            ]))
        } else if git.canCreatePullRequest {
            let branch = git.currentBranchName
            sections.append(UIMenu(options: .displayInline, children: [
                action(String(localized: "Create Pull Request"), "arrow.triangle.pull", enabled: canWrite, feedback: .medium) {
                    onCreatePullRequest(branch)
                }
            ]))
        }

        if let branch = presentation.branchSummary {
            sections.append(UIMenu(title: String(localized: "Branches"), options: .displayInline, children: [
                action(branch, "arrow.triangle.branch", enabled: !isReadOnly && canWrite && !git.isLoadingBranches, onBranches)
            ]))
        }

        let changes: UIAction
        if presentation.statusFailed {
            changes = action(String(localized: "Changes unavailable"), "exclamationmark.circle", onChanges)
        } else if let status = git.status, hasChanges {
            changes = action("+\(status.totalAdditions)  −\(status.totalDeletions)  \(status.changedCount)",
                             "doc.text.magnifyingglass", enabled: presentation.changesAreEnabled, onChanges)
        } else {
            changes = action(String(localized: "No changes"), "checkmark.circle", enabled: presentation.changesAreEnabled, onChanges)
        }
        sections.append(UIMenu(title: String(localized: "Changes"), options: .displayInline, children: [
            changes,
            action(String(localized: "Stage Changes…"), "checklist",
                   enabled: !writing && presentation.changesAreEnabled && hasChanges, onStageEdit)
        ]))
        sections.append(UIMenu(title: String(localized: "Write"), options: .displayInline, children: [
            action(String(localized: "Commit"), "checkmark.seal", enabled: canWrite && hasChanges, feedback: .medium, onCommit),
            action(String(localized: "Commit & Push"), "arrow.up.doc", enabled: canWrite && hasChanges && git.canPush,
                   feedback: .medium, onCommitAndPush),
            action(String(localized: "Push"), "arrow.up.circle", enabled: canWrite && git.canPush, feedback: .medium, onPush)
        ]))
        if !access.hidesSync {
            sections.append(UIMenu(title: String(localized: "Update"), options: .displayInline, children: [
                action(String(localized: "Fetch"), "arrow.trianglehead.2.clockwise.rotate.90",
                       enabled: !access.fetchDisabled && !writing, feedback: .medium, onFetch),
                action(String(localized: "Pull"), "arrow.down.circle", enabled: canWrite, feedback: .medium, onPull)
            ]))
        }
        return sections
    }

    private func action(_ title: String, _ symbol: String, enabled: Bool = true,
                        feedback: HapticButtonFeedbackStyle? = nil, _ perform: @escaping () -> Void) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), attributes: enabled ? [] : .disabled) { _ in
            guard !git.isRetired, !availability().isViewingCachedData else { return }
            if let feedback { HapticButtonHaptics.tap(style: feedback, isEnabled: isHapticsEnabled) }
            perform()
        }
    }
}

private extension GitPullRequest.State {
    var title: String {
        switch self {
        case .open: String(localized: "Open", comment: "A pull request's state")
        case .merged: String(localized: "Merged", comment: "A pull request's state")
        case .closed: String(localized: "Closed", comment: "A pull request's state")
        }
    }
}
