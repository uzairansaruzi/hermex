import SwiftUI

struct SessionActionConfirmations: ViewModifier {
    @Bindable var viewModel: SessionListViewModel
    let showFailure: (String) -> Void
    @Binding var sessionPendingDeletion: SessionSummary?
    @Binding var projectPendingDeletion: ProjectSummary?

    let deleteSession: (SessionSummary) -> Void
    let deleteProject: (ProjectSummary) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: viewModel.actionErrorMessage) { _, message in
                guard let message else { return }
                showFailure(message)
                viewModel.clearActionError()
            }
            .modifier(SessionDeletionConfirmation(session: $sessionPendingDeletion, delete: deleteSession))
            .alert(
                "Delete Project?",
                isPresented: Binding(
                    get: { projectPendingDeletion != nil },
                    set: { if !$0 { projectPendingDeletion = nil } }
                ),
                presenting: projectPendingDeletion
            ) { project in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { deleteProject(project) }
            } message: { project in
                let consequence = project.hermes != nil
                    ? String(localized: "Sessions stay; only the project is removed.")
                    : String(localized: "Sessions in this project will be moved to No project. The sessions themselves will not be deleted.")
                Text(verbatim: project.filterTitle + "\n\n" + consequence)
            }
    }
}

struct SessionDeletionConfirmation: ViewModifier {
    @Binding var session: SessionSummary?
    let delete: (SessionSummary) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Delete Session?",
            isPresented: Binding(get: { session != nil }, set: { if !$0 { session = nil } }),
            presenting: session
        ) { target in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete(target) }
        } message: { target in
            let consequence = target.hermes != nil
                ? String(localized: "This deletes the session and its messages from the Hermes host. It can't be undone.")
                : String(localized: "This removes the session from the Hermes server. Use this only on a session you no longer need.")
            Text(verbatim: SessionRowView.displayTitle(for: target) + "\n\n" + consequence)
        }
    }
}
