import SwiftUI

struct ProjectColorOption: Identifiable, Equatable {
    let name: String
    let hex: String

    var id: String { hex }

    var color: Color {
        Color(hexString: hex) ?? .accentColor
    }
}

enum ProjectCreationPalette {
    static let approvedColors: [ProjectColorOption] = [
        ProjectColorOption(name: String(localized: "Sky"), hex: "#7cb9ff"),
        ProjectColorOption(name: String(localized: "Gold"), hex: "#f5c542"),
        ProjectColorOption(name: String(localized: "Red"), hex: "#e94560"),
        ProjectColorOption(name: String(localized: "Green"), hex: "#50c878"),
        ProjectColorOption(name: String(localized: "Violet"), hex: "#c084fc"),
        ProjectColorOption(name: String(localized: "Orange"), hex: "#fb923c"),
        ProjectColorOption(name: String(localized: "Cyan"), hex: "#67e8f9"),
        ProjectColorOption(name: String(localized: "Pink"), hex: "#f472b6")
    ]

    static func defaultColor(existingProjectCount: Int) -> ProjectColorOption {
        approvedColors[existingProjectCount % approvedColors.count]
    }
}

struct ProjectFolderField {
    var initialPath: String
    var complete: (String) async -> HermesFolderCompletion.Suggestions
}

extension ProjectSummary {
    var filterTitle: String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return String(localized: "Untitled Project") }
        return name
    }

    var filterColor: Color {
        if let color = Color(hexString: color) { return color }
        let seed = (projectId ?? filterTitle).unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        switch seed % 5 {
        case 0: return .green
        case 1: return .blue
        case 2: return .red
        case 3: return .orange
        default: return .purple
        }
    }
}

struct ProjectFilterSheet: View {
    let projects: [ProjectSummary]
    let selectedID: String?
    let select: (String?) -> Void
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = text.isEmpty ? projects : projects.filter { project in
            project.filterTitle.localizedStandardContains(text) ||
            project.hermes?.folder?.localizedStandardContains(text) == true
        }
        NavigationStack {
            AppList {
                if text.isEmpty {
                    Button {
                        choose(nil)
                    } label: {
                        HStack {
                            Label("All", systemImage: "tray.full")
                            Spacer()
                            if selectedID == nil { Image(systemName: "checkmark") }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Show all projects")
                    .accessibilityAddTraits(selectedID == nil ? .isSelected : [])
                }
                ForEach(matches) { project in
                    if let id = project.projectId {
                        Button { choose(id) } label: {
                            row(project, isSelected: id == selectedID)
                        }
                        .accessibilityAddTraits(id == selectedID ? .isSelected : [])
                    }
                }
            }
            .buttonStyle(.plain)
            .overlay {
                if matches.isEmpty && !text.isEmpty { ContentUnavailableView.search(text: text) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search projects")
            .searchFocused($isSearchFocused)
            .task { isSearchFocused = true }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .adaptiveFormPresentation()
    }

    private func row(_ project: ProjectSummary, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .foregroundStyle(project.filterColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: project.filterTitle)
                    .font(AppFont.body(weight: .medium))
                if let path = project.hermes?.folder, path != project.filterTitle {
                    Text(verbatim: path)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .truncationMode(.middle)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let count = project.hermes?.sessionCount {
                Text(count, format: .number)
                    .font(AppFont.subheadline()).monospacedDigit()
                    .foregroundStyle(.appSecondary)
                    .accessibilityLabel(Text("\(count) sessions"))
            }
            if isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
        .frame(minHeight: 44)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func choose(_ id: String?) {
        select(id)
        dismiss()
    }
}

struct ProjectCreationSheet: View {
    let isSaving: Bool
    let folder: ProjectFolderField?
    let errorMessage: String?
    let onCancel: () -> Void
    let onSave: (String, String, String?) -> Void

    private let initialColor: ProjectColorOption

    init(
        existingProjectCount: Int,
        isSaving: Bool,
        folder: ProjectFolderField? = nil,
        errorMessage: String? = nil,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String, String?) -> Void
    ) {
        self.isSaving = isSaving
        self.folder = folder
        self.errorMessage = errorMessage
        self.onCancel = onCancel
        self.onSave = onSave
        initialColor = ProjectCreationPalette.defaultColor(existingProjectCount: existingProjectCount)
    }

    var body: some View {
        ProjectFormSheet(
            title: String(localized: "New Project"),
            initialName: "",
            initialColorHex: initialColor.hex,
            folder: folder,
            errorMessage: errorMessage,
            isSaving: isSaving,
            onCancel: onCancel
        ) { name, color, folder in
            onSave(name, color ?? initialColor.hex, folder)
        }
    }
}

struct ProjectRenameSheet: View {
    let project: ProjectSummary
    let isSaving: Bool
    var errorMessage: String?
    let onCancel: () -> Void
    let onSave: (String, String?) -> Void

    var body: some View {
        ProjectFormSheet(
            title: String(localized: "Rename Project"),
            initialName: project.name ?? "",
            initialColorHex: project.color,
            folder: nil,
            errorMessage: errorMessage,
            isSaving: isSaving,
            onCancel: onCancel
        ) { name, color, _ in
            onSave(name, color)
        }
    }
}

private struct ProjectFormSheet: View {
    private static let folderSuggestionLimit = 8

    let title: String
    let folder: ProjectFolderField?
    let errorMessage: String?
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: (String, String?, String?) -> Void

    @State private var projectName: String
    @State private var selectedColorHex: String?
    @State private var folderPath: String
    @State private var folderSuggestions: [String] = []
    @State private var folderNeedsMoreTyping = false
    @FocusState private var nameIsFocused: Bool

    init(
        title: String,
        initialName: String,
        initialColorHex: String?,
        folder: ProjectFolderField?,
        errorMessage: String?,
        isSaving: Bool,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String?, String?) -> Void
    ) {
        self.title = title
        self.folder = folder
        self.errorMessage = errorMessage
        self.isSaving = isSaving
        self.onCancel = onCancel
        self.onSave = onSave
        _projectName = State(initialValue: initialName)
        _selectedColorHex = State(initialValue: initialColorHex)
        _folderPath = State(initialValue: folder?.initialPath ?? "")
    }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    TextField("Project name", text: $projectName)
                        .textInputAutocapitalization(.words)
                        .focused($nameIsFocused)
                        .disabled(isSaving)
                }

                if let folder {
                    folderSection(folder)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(AppFont.footnote())
                            .foregroundStyle(.red)
                    }
                }

                Section("Color") {
                    LazyVGrid(columns: colorColumns, alignment: .leading, spacing: 16) {
                        ForEach(ProjectCreationPalette.approvedColors) { option in
                            colorButton(for: option)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .themedPageBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .disabled(isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(trimmedProjectName, selectedColorHex, folder == nil ? nil : trimmedFolderPath)
                    } label: {
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(trimmedProjectName.isEmpty || (folder != nil && trimmedFolderPath.isEmpty) || isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onAppear {
                nameIsFocused = true
            }
        }
        .adaptiveFormPresentation()
    }

    private var trimmedProjectName: String {
        projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedFolderPath: String {
        folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func folderSection(_ folder: ProjectFolderField) -> some View {
        Section {
            TextField(text: $folderPath, prompt: Text(verbatim: "~/Projects/app")) {
                Text("Folder")
            }
            .font(.body.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(isSaving)

            ForEach(folderSuggestions, id: \.self) { suggestion in
                Button {
                    folderPath = suggestion
                } label: {
                    Label {
                        Text(verbatim: suggestion.split(separator: "/").last.map(String.init) ?? suggestion)
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .lineLimit(1)
                }
                .disabled(isSaving)
                .accessibilityLabel(Text(verbatim: suggestion))
            }

            if folderNeedsMoreTyping {
                Text("Type more of the folder name.")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
        } header: {
            Text("Folder")
        }
        .task(id: folderPath) {
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            let suggestions = await folder.complete(trimmedFolderPath)
            guard !Task.isCancelled else { return }
            folderSuggestions = Array(suggestions.folders.filter { $0 != trimmedFolderPath }.prefix(Self.folderSuggestionLimit))
            folderNeedsMoreTyping = suggestions.needsMoreTyping
        }
    }

    private var colorColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 44), spacing: 16)]
    }

    private func colorButton(for option: ProjectColorOption) -> some View {
        let isSelected = selectedColorHex?.caseInsensitiveCompare(option.hex) == .orderedSame

        return Button {
            selectedColorHex = option.hex
        } label: {
            ZStack {
                Circle()
                    .fill(option.color)
                    .frame(width: 40, height: 40)
                    .overlay {
                        Circle()
                            .strokeBorder(Color(.appSeparator).opacity(0.3), lineWidth: 0.5)
                    }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(AppFont.body(weight: .bold))
                        .foregroundStyle(checkmarkColor(for: option.hex))
                }
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .accessibilityLabel(option.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func checkmarkColor(for hex: String) -> Color {
        HeaderLogoColor.prefersDarkForeground(for: hex) ? .black : .white
    }
}
