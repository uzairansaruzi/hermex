import Observation
import SwiftUI

@MainActor
@Observable
final class CustomEndpointModel {
    private struct Target: Equatable {
        let address: String
        let key: String
    }

    let endpoint: HermesCustomEndpoint?
    var name: String
    var address: String
    var key = ""
    var model: String
    var makesDefault: Bool
    private(set) var isTesting = false

    private let client: HermesProvidersClient
    private var suggestedModel: String?
    private var tested: (target: Target, check: HermesCustomEndpointCheck)?

    init(endpoint: HermesCustomEndpoint?, makesDefault: Bool, client: HermesProvidersClient) {
        self.endpoint = endpoint
        self.client = client
        self.makesDefault = endpoint?.isDefault ?? makesDefault
        name = endpoint?.name ?? ""
        address = endpoint?.address ?? ""
        model = endpoint?.model ?? ""
    }

    private var target: Target { Target(address: Self.trimmed(address), key: Self.trimmed(key)) }

    var check: HermesCustomEndpointCheck? { tested?.target == target ? tested?.check : nil }

    var models: [String] {
        if let check { return check.models }
        return target.address == endpoint?.address ? endpoint?.models ?? [] : []
    }

    var canTest: Bool { !isTesting && !target.address.isEmpty && (endpoint?.hasKey != true || !target.key.isEmpty) }

    var draft: HermesCustomEndpointDraft? {
        let name = Self.trimmed(name), model = Self.trimmed(model), target = target
        guard !name.isEmpty, !model.isEmpty, !target.address.isEmpty else { return nil }
        return HermesCustomEndpointDraft(id: endpoint?.id, name: name, address: target.address, model: model,
                                         models: check.flatMap { $0.models.isEmpty ? nil : $0.models } ?? endpoint?.models ?? [],
                                         modelDetails: check?.details ?? .null, key: target.key.isEmpty ? nil : target.key,
                                         discoversModels: endpoint?.discoversModels ?? true, makesDefault: makesDefault)
    }

    func test() async {
        let asked = target
        isTesting = true
        defer { isTesting = false }
        let answer: HermesCustomEndpointCheck
        do {
            answer = try await client.check(address: asked.address, model: model == suggestedModel ? "" : Self.trimmed(model),
                                            key: asked.key.isEmpty ? nil : asked.key, apiMode: endpoint?.apiMode)
        } catch {
            answer = HermesCustomEndpointCheck(models: [], details: .null, resolvedAddress: nil, problem: error.localizedDescription)
        }
        guard !Task.isCancelled, target == asked else { return }
        if let resolved = answer.resolvedAddress, !answer.models.isEmpty { address = resolved }
        tested = (target, answer)
        if Self.trimmed(model).isEmpty || (model == suggestedModel && !answer.models.contains(model)), let first = answer.models.first {
            model = first
            suggestedModel = first
        }
    }

    private static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct CustomEndpointForm: View {
    @State private var form: CustomEndpointModel
    @State private var testing: Task<Void, Never>?
    @State private var isWriting = false
    @State private var isConfirmingRemove = false
    @State private var failure: String?

    private let providers: HermesProvidersModel
    private let profile: String
    private let onCancel: (() -> Void)?
    private let onDone: () -> Void

    init(endpoint: HermesCustomEndpoint? = nil, providers: HermesProvidersModel, profile: String,
         onCancel: (() -> Void)? = nil, onDone: @escaping () -> Void) {
        _form = State(initialValue: CustomEndpointModel(endpoint: endpoint, makesDefault: providers.listing?.connected.isEmpty == true,
                                                        client: providers.client))
        self.providers = providers
        self.profile = profile
        self.onCancel = onCancel
        self.onDone = onDone
    }

    var body: some View {
        AppForm {
            Section {
                field("Name") { TextField("Name", text: $form.name, prompt: Text(verbatim: "Studio Mac")) }
                field("URL") {
                    TextField("URL", text: $form.address, prompt: Text(verbatim: "http://studio:1234/v1"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                field("API Key") {
                    SecureField("API Key", text: $form.key, prompt: form.endpoint?.hasKey == true ? Text("New value") : Text("Optional"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section {
                HStack {
                    Button("Test Connection") { testing = Task { await form.test() } }
                        .disabled(!form.canTest)
                    Spacer()
                    if form.isTesting {
                        ProgressView()
                    } else if let check = form.check, check.problem == nil {
                        Text("Models (\(check.models.count))").foregroundStyle(.appSecondary)
                    }
                }
                if let problem = form.check?.problem {
                    Label {
                        Text(verbatim: problem)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }

            Section {
                field("Model") {
                    HStack {
                        TextField("Model", text: $form.model, prompt: Text(verbatim: "qwen3-coder"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !form.models.isEmpty {
                            Menu {
                                Picker("Model", selection: $form.model) {
                                    ForEach(form.models, id: \.self) { Text(verbatim: $0).tag($0) }
                                }
                            } label: {
                                Label("Choose Model", systemImage: "chevron.up.chevron.down").labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                if form.endpoint?.isDefault != true {
                    Toggle("Use as Default", isOn: $form.makesDefault)
                }
            }

            if form.endpoint?.canRemove == true {
                Section {
                    Button("Remove Endpoint", role: .destructive) { isConfirmingRemove = true }
                }
            }
        }
        .disabled(isWriting)
        .interactiveDismissDisabled(isWriting)
        .themedPageBackground()
        .navigationTitle(form.endpoint?.name ?? String(localized: "Custom Endpoint"))
        .editorNavigationBar()
        .navigationBarBackButtonHidden(isWriting)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel).disabled(isWriting)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let draft = form.draft { write { try await providers.save(draft, profile: profile) } }
                }
                .disabled(form.draft == nil || form.isTesting || isWriting)
            }
        }
        .alert(Text("Remove \(form.endpoint?.name ?? "")?"), isPresented: $isConfirmingRemove, presenting: form.endpoint) { endpoint in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { write { try await providers.remove(endpoint, profile: profile) } }
        } message: { _ in
            Text("Chats on Profile “\(profile)” that use it stop working.")
        }
        .alert("Couldn't Update Endpoint", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(verbatim: failure ?? "")
        }
        .onDisappear {
            testing?.cancel()
            form.key = ""
        }
    }

    private func field(_ title: LocalizedStringKey, @ViewBuilder _ input: () -> some View) -> some View {
        LabeledContent(title) { input().multilineTextAlignment(.trailing) }
    }

    private func write(_ operation: @escaping @MainActor () async throws -> Void) {
        isWriting = true
        Task {
            do {
                try await operation()
                form.key = ""
                onDone()
            } catch {
                failure = error.localizedDescription
            }
            isWriting = false
        }
    }
}
