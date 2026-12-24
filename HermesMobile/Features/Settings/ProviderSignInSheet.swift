import AuthenticationServices
import SwiftUI

struct ProviderSignInSheet: View {
    @State private var model: ProviderSignInModel
    @State private var attempt = 0
    @State private var browsing: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    private let onApproved: (ProviderSignInModel.Approval) -> Void

    init(model: ProviderSignInModel, onApproved: @escaping (ProviderSignInModel.Approval) -> Void) {
        _model = State(initialValue: model)
        self.onApproved = onApproved
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) { content }
                    .frame(maxWidth: .infinity)
                    .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .themedPageBackground()
            .navigationTitle(model.account.name)
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: attempt) {
            let approval = await model.run()
            browsing?.cancel()
            if let approval { onApproved(approval) }
        }
        .onDisappear { browsing?.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .starting:
            ProgressView()
                .padding(.vertical, 40)
        case .waiting(let signIn):
            HStack {
                Text(verbatim: signIn.code)
                    .font(.largeTitle.monospaced().weight(.semibold))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .speechSpellsOutCharacters()
                    .forcedLeftToRight()
                Spacer(minLength: 12)
                Button { copy(signIn) } label: {
                    Label("Copy Code", systemImage: "doc.on.doc").labelStyle(.iconOnly)
                }
            }
            .padding(20)
            .background(Color(.appFill), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            action("Copy Code and Open Page") {
                copy(signIn)
                browse(signIn.page)
            }
            Text("Waiting for sign-in. The code expires at \(signIn.expiresAt, format: .dateTime.hour().minute()).")
                .font(AppFont.subheadline())
                .foregroundStyle(.appSecondary)
                .multilineTextAlignment(.center)
        case .failed(let reason):
            Label {
                Text(verbatim: reason)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            .padding(.vertical, 12)
            action("Try Again") { attempt += 1 }
        }
    }

    private func action(_ title: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.appProminent)
        .controlSize(.large)
    }

    private func copy(_ signIn: HermesProviderSignIn) {
        UIPasteboard.general.string = signIn.code
    }

    private func browse(_ page: URL) {
        browsing?.cancel()
        browsing = Task {
            _ = try? await webAuthenticationSession.authenticate(
                using: page, callback: .customScheme(HermesConnectedAppsClient.returnScheme),
                preferredBrowserSession: .shared, additionalHeaderFields: [:])
        }
    }
}
