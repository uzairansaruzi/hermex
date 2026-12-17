import SwiftUI

@MainActor struct BotCreateView: View {
    @State private var creator: BotCreator
    @State private var showsModels = false
    @State private var showsExpressions = false
    @State private var showsDescribe = false
    @State private var cue: BotFaceCue?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(creator: BotCreator) { _creator = State(initialValue: creator) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    BotInteractiveFaceView(name: creator.name, appearance: creator.draft.appearance, size: 104, cue: cue)
                        .padding(.top, 12).padding(.bottom, 16)
                    if creator.hasStarted { results }
                    BotEditorGroup {
                        TextField("Name your bot", text: Binding(get: { creator.draft.title }, set: { creator.setTitle($0); cue = BotFaceCue(.glanceDown) }))
                            .font(AppFont.title3(weight: .semibold)).multilineTextAlignment(.center)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .disabled(creator.hasStarted)
                            .padding(16)
                    }
                    if let problem = creator.nameProblem {
                        Text(problem).font(AppFont.caption()).foregroundStyle(.red).padding(.top, 8).padding(.horizontal, 12)
                    } else if !creator.name.isEmpty, !creator.hasStarted {
                        Text(verbatim: creator.name).font(AppFont.caption()).foregroundStyle(.appTertiary).padding(.top, 8)
                    }
                    if let source = creator.source {
                        Text("Copies \(source.name)’s instructions, settings and skills. Its chat stays with the original.")
                            .font(AppFont.caption()).foregroundStyle(.appSecondary).multilineTextAlignment(.center)
                            .padding(.top, 10).padding(.horizontal, 12)
                    }

                    BotEditorHeading(title: "Appearance")
                    lookCard.disabled(creator.hasStarted)

                    BotEditorHeading(title: "Setup")
                    BotEditorGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Role").font(AppFont.subheadline(weight: .medium)).foregroundStyle(.appSecondary)
                            TextField("What this bot is for (optional)", text: Binding(get: { creator.draft.role }, set: { creator.setRole($0) }), axis: .vertical)
                                .lineLimit(1...3)
                        }
                        .padding(16)
                        Divider().padding(.leading, 16)
                        BotEditorLink(title: String(localized: "Model"), subtitle: creator.draft.model?.providerID,
                                      value: creator.draft.model?.displayName ?? String(localized: "Host default"),
                                      systemImage: "cpu") { showsModels = true }
                        Divider().padding(.leading, 16)
                        Toggle(isOn: Binding(get: { creator.draft.sharesCredentials }, set: { creator.setSharesCredentials($0) })) {
                            Text("Use this Hermes’s API keys")
                        }
                        .padding(16)
                    }
                    .disabled(creator.hasStarted)
                    if !creator.draft.sharesCredentials {
                        Text("The bot starts with no API keys. Add them in Hermes Desktop before it can answer.")
                            .font(AppFont.footnote()).foregroundStyle(.appSecondary).padding(.horizontal, 12).padding(.top, 7)
                    }

                    if !creator.isDuplicate { startingPoint.disabled(creator.hasStarted) }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(uiColor: .appCanvas))
            .scrollDismissesKeyboard(.interactively)
            .disabled(creator.phase == .creating)
            .safeAreaInset(edge: .bottom) {
                Button {
                    if creator.phase == .created { dismiss() } else { Task { await creator.create() } }
                } label: {
                    Group {
                        if creator.phase == .creating { Text("Creating…") }
                        else if creator.phase == .created { Text("Done") }
                        else { Text(creator.hasStarted ? "Try Again" : creator.isDuplicate ? "Duplicate" : "Create") }
                    }
                    .font(AppFont.headline()).frame(maxWidth: 580, minHeight: 32)
                }
                .buttonStyle(.appProminent).buttonBorderShape(.capsule)
                .disabled(!creator.canCreate && creator.phase != .created)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.appMaterial(.bar))
            }
            .themedPageBackground()
            .navigationTitle(creator.isDuplicate ? "Duplicate Bot" : "New Bot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .disabled(creator.phase == .creating)
                }
            }
            .navigationDestination(isPresented: $showsExpressions) { expressionPicker }
            .sheet(isPresented: $showsDescribe) {
                BotAvatarDescribeSheet(send: { [creator] prompt in try await creator.sendAvatarPrompt(prompt) }) { generated in
                    creator.setGenerated(generated); cue = BotFaceCue(.hop)
                }
            }
        }
        .interactiveDismissDisabled(creator.phase == .creating)
        .preserveNavigationOnResize()
        .sheet(isPresented: $showsModels) { modelPicker }
        .task { await creator.load() }
        .onDisappear { creator.close() }
        .onChange(of: scenePhase) { if scenePhase == .background { creator.close() } }
        .onChange(of: creator.phase) { if creator.phase == .created, !creator.needsAttention { dismiss() } }
    }

    @ViewBuilder private var startingPoint: some View {
        BotEditorHeading(title: "Instructions")
        BotEditorGroup {
            TextEditor(text: Binding(get: { creator.draft.instructions }, set: { creator.setInstructions($0) }))
                .frame(minHeight: 130)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if creator.draft.instructions.isEmpty {
                        Text("How this bot should work (optional)")
                            .foregroundStyle(.appTertiary)
                            .padding(.top, 8).padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Instructions")
                .padding(12)
        }

        BotEditorHeading(title: "Skills")
        BotEditorGroup {
            Toggle(isOn: Binding(get: { creator.draft.skipsBundledSkills }, set: { creator.setSkipsBundledSkills($0) })) {
                Text("Start without bundled skills")
            }
            .padding(16)
        }
    }

    private var lookCard: some View {
        BotEditorGroup {
            BotAvatarShapePicker(name: creator.name, appearance: creator.draft.appearance) { shape in
                creator.setShape(shape); cue = BotFaceCue(.hop)
            }
            BotAvatarPalette(selection: creator.draft.appearance.color) { hex in
                creator.setColor(hex); cue = BotFaceCue(.wobble)
            }
            Divider().padding(.horizontal, 16)
            BotEditorLink(title: String(localized: "Describe It"), subtitle: nil, value: "", systemImage: "sparkles") { showsDescribe = true }
                .disabled(!creator.holdsConnection)
            Divider().padding(.leading, 52)
            BotEditorLink(title: String(localized: "Expression"), subtitle: nil,
                          value: BotAvatarExpression.resolve(creator.draft.appearance.expression).localizedName,
                          systemImage: "face.smiling") { showsExpressions = true }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(creator.phase == .created ? (creator.needsAttention ? "Created, with a note" : "Created") : "Needs Attention").font(AppFont.headline())
            ForEach(BotCreator.Step.allCases.compactMap { step in creator.outcomes[step].map { (step, $0) } },
                    id: \.0) { step, outcome in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: icon(outcome)).foregroundStyle(color(outcome)).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.title).font(AppFont.subheadline(weight: .semibold))
                        Text(text(outcome)).font(AppFont.caption()).foregroundStyle(.appSecondary)
                    }
                }
            }
            if let note = creator.note { Text(note).font(AppFont.caption()).foregroundStyle(.appSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(Color(.appSurface), in: RoundedRectangle(cornerRadius: 18))
        .padding(.bottom, 16)
    }

    private var expressionPicker: some View {
        AppList {
            ForEach(BotAvatarExpression.allCases) { expression in
                Button { creator.setExpression(expression); showsExpressions = false } label: {
                    HStack(spacing: 14) {
                        BotAvatarMarkView(name: creator.name, appearance: appearance(expression: expression), size: 40)
                        Text(expression.localizedName).foregroundStyle(.appPrimary)
                        Spacer()
                        if BotAvatarExpression.resolve(creator.draft.appearance.expression) == expression {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .themedPageBackground()
        .navigationTitle("Expression").navigationBarTitleDisplayMode(.inline)
    }

    private var modelPicker: some View {
        ModelPickerSheet(
            configuration: ModelPickerConfiguration(
                navigationTitle: "Choose Model", dismissTitle: "Done", dismissPlacement: .topBarTrailing,
                customActionTitle: "Use Custom", requiresCustomProviderID: true,
                showsCustomFavoriteStar: false, showsModelFavoriteStars: false,
                showsCurrentCustomModelGroup: true, showsSavedCustomModelGroup: false, dismissesOnCommit: true
            ),
            modelGroups: creator.modelGroups, selectedModelID: creator.draft.model?.id,
            selectedModelProviderID: creator.draft.model?.providerID,
            isSelected: { creator.draft.model?.matchesSelection(modelID: $0.id, providerID: $0.providerID) == true },
            onSelect: { creator.setModel($0); showsModels = false }
        )
    }

    private func appearance(expression: BotAvatarExpression) -> BotProfileAppearance {
        var appearance = creator.draft.appearance
        appearance.expression = expression.rawValue
        return appearance
    }

    private func icon(_ outcome: BotCreator.Outcome) -> String {
        switch outcome { case .done: return "checkmark.circle.fill"; case .uncertain: return "questionmark.circle"; case .failed: return "exclamationmark.circle" }
    }
    private func color(_ outcome: BotCreator.Outcome) -> Color {
        switch outcome { case .done: return .green; case .uncertain: return .orange; case .failed: return .red }
    }
    private func text(_ outcome: BotCreator.Outcome) -> String {
        switch outcome {
        case .done: return String(localized: "Done")
        case .failed(let message): return message
        case .uncertain: return String(localized: "Outcome Uncertain")
        }
    }
}
