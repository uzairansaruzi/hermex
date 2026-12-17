import PhotosUI
import SwiftUI

@MainActor struct BotProfileEditorView: View {
    @State private var editor: BotProfileEditor
    @State private var capabilitySheet: BotProfileEditor.Field?
    @State private var showsModels = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showsPhotoPicker = false
    @State private var showsExpressions = false
    @State private var showsDescribe = false
    @State private var imageError: String?
    @State private var cue: BotFaceCue?
    @Environment(\.scenePhase) private var scenePhase

    init(server: URL, connection: BotConnection, profile: BotProfile, avatar: UIImage?,
         onSaved: @escaping () -> Void = {}) {
        _editor = State(initialValue: BotProfileEditor(server: server, connection: connection,
                                                       profile: profile, avatar: avatar, onSaved: onSaved))
    }

    init(editor: BotProfileEditor) { _editor = State(initialValue: editor) }

    var body: some View {
        Group {
            switch editor.state {
            case .idle, .loading:
                Text("Loading profiles...").font(AppFont.callout()).foregroundStyle(.appSecondary)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Could Not Load Profiles", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("Try Again") { Task { await editor.load() } }
                }
            case .loaded:
                editorBody
            }
        }
        .themedPageBackground()
        .navigationTitle(editor.profile.name)
        .preserveNavigationOnResize()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editor.isSaving ? "Saving…" : "Save") { Task { await editor.save() } }
                    .fontWeight(.semibold)
                    .disabled(!editor.canSave)
            }
        }
        .task { if editor.state == .idle { await editor.load() } }
        .onDisappear { editor.close() }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                editor.suspend()
            } else if scenePhase == .active, !editor.holdsConnection,
                      editor.state == .idle || editor.state == .loading
                        || (editor.state == .loaded && editor.dirtyFields.isEmpty) {
                Task { await editor.load() }
            }
        }
        .sheet(item: $capabilitySheet) { field in capabilityPicker(field) }
        .sheet(isPresented: $showsModels) { modelPicker }
        .navigationDestination(isPresented: $showsExpressions) { BotExpressionPickerView(editor: editor) }
        .sheet(isPresented: $showsDescribe) {
            BotAvatarDescribeSheet(send: { [editor] prompt in try await editor.sendAvatarPrompt(prompt) }) { generated in
                editor.setGenerated(generated); cue = BotFaceCue(.hop)
            }
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in loadPhoto(item) }
        .alert("Could not decode this image.", isPresented: Binding(
            get: { imageError != nil }, set: { if !$0 { imageError = nil } }
        )) { Button("OK") { imageError = nil } } message: {
            if let imageError { Text(verbatim: imageError) }
        }
        .alert("Confirm this model change?", isPresented: Binding(
            get: { editor.confirmation != nil }, set: { if !$0, editor.confirmation != nil { editor.declineModelChange() } }
        )) {
            Button("Cancel", role: .cancel) { editor.declineModelChange() }
            Button("Continue") { Task { await editor.confirmModelChange() } }
        } message: {
            if let confirmation = editor.confirmation { Text(verbatim: confirmation.message) }
        }
    }

    private var editorBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                identityHeader
                if !editor.outcomes.isEmpty { saveResults }
                BotEditorHeading(title: "Identity")
                BotEditorGroup {
                    editorField("Display Name", text: Binding(get: { editor.draft.appearance.title }, set: { editor.setTitle($0); cue = BotFaceCue(.glanceDown) }))
                    Divider().padding(.leading, 16)
                    editorField("Description", text: Binding(get: { editor.draft.description }, set: { editor.setDescription($0) }))
                }

                BotEditorHeading(title: "Appearance")
                characterCard

                BotEditorHeading(title: "Instructions")
                BotEditorGroup {
                    TextEditor(text: Binding(get: { editor.draft.instructions }, set: { editor.setInstructions($0) }))
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .accessibilityLabel("Instructions")
                }

                BotEditorHeading(title: "Model")
                BotEditorGroup {
                    BotEditorLink(title: String(localized: "Default Model"), subtitle: editor.draft.model?.providerID,
                                  value: editor.draft.model?.displayName ?? "—", systemImage: "cpu") { showsModels = true }
                }

                BotEditorHeading(title: "Capabilities")
                BotEditorGroup {
                    capabilityRow(.skills, systemImage: "sparkles")
                    Divider().padding(.leading, 52)
                    capabilityRow(.toolsets, systemImage: "wrench.and.screwdriver")
                    Divider().padding(.leading, 52)
                    capabilityRow(.mcpServers, systemImage: "server.rack")
                }
                BotEditorHeading(title: "Server")
                BotEditorGroup {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack").foregroundStyle(.appSecondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(editor.connection.name)
                            Text(editor.connection.address.host ?? editor.connection.address.absoluteString)
                                .font(AppFont.caption()).foregroundStyle(.appSecondary)
                        }
                        Spacer()
                    }
                    .padding(16)
                }
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
            .padding(.bottom, 36)
        }
        .background(Color(uiColor: .appCanvas))
        .scrollDismissesKeyboard(.interactively)
        .disabled(editor.isSaving)
    }

    private var identityHeader: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let avatar = editor.avatar {
                        Image(uiImage: avatar).resizable().scaledToFit()
                    } else {
                        BotInteractiveFaceView(name: editor.profile.id, appearance: editor.draft.appearance, size: 96, cue: cue)
                    }
                }
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
                photoMenu
            }
            VStack(spacing: 4) {
                Text(editor.draft.appearance.title.isEmpty ? editor.profile.name : editor.draft.appearance.title)
                    .font(AppFont.title2(weight: .bold)).multilineTextAlignment(.center)
                Text(verbatim: "\(editor.profile.id) · \(editor.connection.name)")
                    .font(AppFont.footnote()).foregroundStyle(.appSecondary)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }

    private var photoMenu: some View {
        Menu {
            Button { showsPhotoPicker = true } label: { Label("Choose Photo", systemImage: "photo.on.rectangle") }
            if editor.avatar != nil {
                Button(role: .destructive) { editor.removeAvatar() } label: { Label("Remove Photo", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "camera.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.appPrimary)
                .frame(width: 30, height: 30)
                .background(Color(.appSurface), in: Circle())
                .overlay(Circle().stroke(Color(uiColor: .appCanvas), lineWidth: 3))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .offset(x: 10, y: 10)
        .accessibilityLabel("Change Photo")
    }

    private var characterCard: some View {
        BotEditorGroup {
            BotAvatarShapePicker(name: editor.profile.id, appearance: editor.draft.appearance) { shape in
                editor.setShape(shape); cue = BotFaceCue(.hop)
            }
            BotAvatarPalette(selection: editor.draft.appearance.color) { hex in
                editor.setColor(hex); cue = BotFaceCue(.wobble)
            }
            Divider().padding(.horizontal, 16)
            BotEditorLink(title: String(localized: "Describe It"), subtitle: nil, value: "", systemImage: "sparkles") { showsDescribe = true }
                .disabled(!editor.holdsConnection)
            Divider().padding(.leading, 52)
            BotEditorLink(title: String(localized: "Expression"), subtitle: nil,
                          value: BotAvatarExpression.resolve(editor.draft.appearance.expression).localizedName,
                          systemImage: "face.smiling") { showsExpressions = true }
            Button("Reset to default", systemImage: "arrow.counterclockwise") { editor.resetAppearance() }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .padding(.bottom, 14)
        }
    }

    private var saveResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editor.outcomes.values.contains(where: { if case .saved = $0 { return false }; return true })
                 ? String(localized: "Needs Attention") : String(localized: "Saved"))
                .font(AppFont.headline())
            ForEach(BotProfileEditor.Field.allCases.compactMap { field in editor.outcomes[field].map { (field, $0) } },
                    id: \.0) { field, outcome in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: resultIcon(outcome))
                        .foregroundStyle(resultColor(outcome)).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.title).font(AppFont.subheadline(weight: .semibold))
                        Text(resultText(outcome)).font(AppFont.caption()).foregroundStyle(.appSecondary)
                        if outcome == .conflict {
                            Button("Reload") { Task { await editor.reloadAppearance() } }.font(AppFont.caption(weight: .semibold))
                        }
                    }
                }
            }
        }
        .padding(16).background(Color(.appSurface), in: RoundedRectangle(cornerRadius: 18))
        .padding(.top, 10)
    }

    private func capabilityRow(_ field: BotProfileEditor.Field, systemImage: String) -> some View {
        let values = capabilities(field)
        return BotEditorLink(title: field.title, subtitle: values.filter(\.enabled).map(\.name).prefix(3).joined(separator: ", "),
                             value: "\(values.filter(\.enabled).count)/\(values.count)", systemImage: systemImage) {
            capabilitySheet = field
        }
    }

    private func capabilityPicker(_ field: BotProfileEditor.Field) -> some View {
        NavigationStack {
            AppList {
                ForEach(capabilities(field)) { item in
                    Toggle(isOn: Binding(get: { capability(field, id: item.id)?.enabled == true },
                                         set: { editor.setEnabled($0, field: field, id: item.id) })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                            if let detail = item.detail, !detail.isEmpty { Text(detail).font(AppFont.caption()).foregroundStyle(.appSecondary) }
                        }
                    }
                }
            }
            .themedPageBackground()
            .navigationTitle(field.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { capabilitySheet = nil } } }
        }
        .adaptiveFormPresentation()
    }

    private var modelPicker: some View {
        ModelPickerSheet(
            configuration: ModelPickerConfiguration(
                navigationTitle: "Choose Model", dismissTitle: "Done", dismissPlacement: .topBarTrailing,
                customActionTitle: "Use Custom", requiresCustomProviderID: true,
                showsCustomFavoriteStar: false, showsModelFavoriteStars: false,
                showsCurrentCustomModelGroup: true, showsSavedCustomModelGroup: false, dismissesOnCommit: true
            ),
            modelGroups: editor.modelGroups, selectedModelID: editor.draft.model?.id,
            selectedModelProviderID: editor.draft.model?.providerID,
            isSelected: { editor.draft.model?.matchesSelection(modelID: $0.id, providerID: $0.providerID) == true },
            onSelect: { editor.setModel($0); showsModels = false }
        )
    }

    private func editorField(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(AppFont.subheadline(weight: .medium)).foregroundStyle(.appSecondary)
            TextField(title, text: text, axis: .vertical).lineLimit(1...4)
        }
        .padding(16)
    }

    private func capabilities(_ field: BotProfileEditor.Field) -> [BotProfileCapability] {
        switch field {
        case .skills: return editor.draft.skills
        case .toolsets: return editor.draft.toolsets
        case .mcpServers: return editor.draft.mcpServers
        default: return []
        }
    }

    private func capability(_ field: BotProfileEditor.Field, id: String) -> BotProfileCapability? {
        capabilities(field).first { $0.id == id }
    }

    private func resultIcon(_ outcome: BotProfileEditor.Outcome) -> String {
        switch outcome { case .saved: return "checkmark.circle.fill"; case .conflict: return "arrow.clockwise.circle"; case .confirmationRequired: return "questionmark.circle"; case .failed: return "exclamationmark.circle" }
    }
    private func resultColor(_ outcome: BotProfileEditor.Outcome) -> Color {
        switch outcome { case .saved: return .green; case .confirmationRequired: return .orange; case .conflict, .failed: return .red }
    }
    private func resultText(_ outcome: BotProfileEditor.Outcome) -> String {
        switch outcome {
        case .saved: return String(localized: "Saved")
        case .failed(let message): return message
        case .conflict: return String(localized: "This bot changed in Hermes Desktop. Reload its latest appearance before saving again.")
        case .confirmationRequired: return String(localized: "Needs Attention")
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            defer { photoItem = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw BotProfileEditorImageError.unsupported }
                try editor.selectAvatar(data)
            } catch { imageError = error.localizedDescription }
        }
    }
}

struct BotEditorHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).font(AppFont.headline())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6).padding(.top, 20).padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct BotEditorGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .background(Color(.appSurface), in: .rect(cornerRadius: 18))
    }
}

struct BotEditorLink: View {
    let title: String
    let subtitle: String?
    let value: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage).foregroundStyle(.appSecondary).frame(width: 24)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        label
                        Spacer(minLength: 0)
                        detail
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        label
                        detail
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 13).padding(.horizontal, 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(AppFont.footnote()).foregroundStyle(.appSecondary).lineLimit(2)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if !value.isEmpty {
            Text(value).font(AppFont.subheadline()).foregroundStyle(.appSecondary)
        }
    }
}

struct BotAvatarPalette: View {
    let selection: String?
    let onSelect: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 6) {
            ForEach(BotAvatarColor.palette) { color in
                let selected = selection == color.hex
                Button { onSelect(color.hex) } label: {
                    Circle().fill(color.swatch).frame(width: 30, height: 30)
                        .overlay {
                            if selected { Circle().stroke(Color(.appText), lineWidth: 2).padding(-4) }
                        }
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Avatar color \(color.localizedName)"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(maxWidth: 304)
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
}
