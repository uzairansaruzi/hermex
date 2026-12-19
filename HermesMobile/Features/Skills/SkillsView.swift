import SwiftUI

struct SkillsView: View {
    let onAPIError: (Error) -> Void
    private let profile: String?

    @State private var viewModel: SkillsViewModel
    @State private var changes: HermesChangeFeed?
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var filter: SkillFilter = .all
    @State private var collapsedCategories = Set<String>()
    @State private var toast = ActionToastState()

    init(server: URL, onAPIError: @escaping (Error) -> Void) {
        self.init(client: APIClient(baseURL: server), onAPIError: onAPIError)
    }

    init(client: any SkillsDataClient, profile: String? = nil, changes connection: HermesConnection? = nil,
         onAPIError: @escaping (Error) -> Void) {
        self.onAPIError = onAPIError
        self.profile = profile
        _viewModel = State(initialValue: SkillsViewModel(client: client))
        _changes = State(initialValue: connection.map { HermesChangeFeed(connection: $0, events: ["skills.changed"]) })
    }

    var body: some View {
        content
            .onChange(of: searchText) { collapsedCategories.removeAll() }
            .onChange(of: filter) { collapsedCategories.removeAll() }
            .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
            .modifier(SkillsTitle(profile: profile.map(HermesProfileName.display)))
            .preserveNavigationOnResize(while: isSearching || !searchText.isEmpty || filter != .all || !collapsedCategories.isEmpty)
            .onAppear { UsageReports.shared.record(.skills) }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if filter != .all || viewModel.skills.contains(where: { $0.disabled != nil }) {
                        Menu {
                            Picker("Filter", selection: $filter) {
                                ForEach(SkillFilter.allCases, id: \.self) { option in
                                    let count = viewModel.skills.count { option.includes($0) }
                                    Text(verbatim: "\(option.title) · \(count.formatted())").tag(option)
                                }
                            }
                        } label: {
                            Label("Filter", systemImage: filter == .all
                                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        }
                        .accessibilityValue(filter.title)
                    }
                    Button {
                        Task { await loadSkills() }
                    } label: {
                        if viewModel.isLoading {
                            ProgressView()
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isLoading)
                }
            }
            .task {
                await loadSkills()
            }
            .followsHermesChanges(changes) { await viewModel.refresh() }
            .searchable(text: $searchText, isPresented: $isSearching,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: "Search skills")
            .overlay(alignment: .bottom) {
                ActionToastView(state: toast)
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
            }
            .onChange(of: viewModel.toggleErrorMessage) { _, message in
                guard let message else { return }
                toast.show(.failure(message))
                viewModel.clearToggleError()
            }
            .onDisappear { toast.dismiss() }
    }

    private var filteredGroups: [(category: String, skills: [SkillSummary])] {
        let groups = viewModel.filteredGroupedSkills(searchText: searchText)
        guard filter != .all else { return groups }
        return groups.compactMap { group in
            let matches = group.skills.filter { skill in
                if let name = skill.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   viewModel.togglingSkillNames.contains(name) { return true }
                return filter.includes(skill)
            }
            return matches.isEmpty ? nil : (group.category, matches)
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.skills.isEmpty {
            ProgressView("Loading skills...")
        } else if let errorMessage = viewModel.errorMessage, viewModel.skills.isEmpty {
            ContentUnavailableView {
                Label("Could Not Load Skills", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task { await loadSkills() }
                }
            }
        } else if viewModel.skills.isEmpty {
            ContentUnavailableView {
                Label("No Skills", systemImage: "hammer")
            }
        } else {
            results
        }
    }

    @ViewBuilder
    private var results: some View {
        let groups = filteredGroups
        if groups.isEmpty {
            ContentUnavailableView {
                Label("No Results", systemImage: "magnifyingglass")
            } description: {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No skills match \"\(searchText)\".")
                }
            } actions: {
                if filter != .all {
                    Button("Clear Filters") { filter = .all }
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(groups, id: \.category) { group in
                        Section {
                            if !collapsedCategories.contains(group.category) {
                                ForEach(SkillListItem.items(group)) { item in
                                    VStack(spacing: 0) {
                                        SkillRow(
                                            skill: item.skill,
                                            client: viewModel.client,
                                            togglingSkillNames: viewModel.togglingSkillNames,
                                            onToggle: { enabled in
                                                Task { await toggle(skill: item.skill, enabled: enabled) }
                                            },
                                            onAPIError: onAPIError
                                        )
                                        if !item.isLast { Divider() }
                                    }
                                }
                            }
                        } header: {
                            categoryHeader(group.category, count: group.skills.count)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await loadSkills()
            }
            .background(Color(.appCanvas))
        }
    }

    private func categoryHeader(_ category: String, count: Int) -> some View {
        let collapsed = collapsedCategories.contains(category)
        let words = category.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        let title = words.split(separator: " ").map { word in
            if word == "ai" { return "AI" }
            return word.prefix(1).localizedUppercase + word.dropFirst()
        }.joined(separator: " ")

        return Button {
            if collapsed { collapsedCategories.remove(category) } else { collapsedCategories.insert(category) }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .font(AppFont.headline())
                    .multilineTextAlignment(.leading)
                Text(count, format: .number)
                    .font(AppFont.footnote(weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.appSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(.appFillTertiary), in: Capsule())
                Spacer(minLength: 4)
                Image(systemName: collapsed ? "chevron.forward" : "chevron.down")
                    .font(AppFont.footnote(weight: .semibold))
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(Color(.appCanvas))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(collapsed ? Text("Collapsed") : Text("Expanded"))
    }

    private func loadSkills() async {
        await viewModel.load()
        if let error = viewModel.lastError {
            onAPIError(error)
        }
    }

    private func toggle(skill: SkillSummary, enabled: Bool) async {
        await viewModel.setSkill(skill, enabled: enabled)
        if let error = viewModel.lastError {
            onAPIError(error)
        }
    }
}

private struct SkillListItem: Identifiable {
    struct ID: Hashable {
        let category: String
        let name: String?
        let path: String?
        var occurrence = 0
    }

    let id: ID
    let skill: SkillSummary
    let isLast: Bool

    static func items(_ group: (category: String, skills: [SkillSummary])) -> [Self] {
        var counts = [ID: Int]()
        return group.skills.enumerated().map { index, skill in
            var id = ID(category: group.category, name: skill.name, path: skill.path)
            let occurrence = counts[id, default: 0]
            counts[id] = occurrence + 1
            id.occurrence = occurrence
            return Self(id: id, skill: skill, isLast: index == group.skills.count - 1)
        }
    }
}

private enum SkillFilter: CaseIterable {
    case all, enabled, disabled

    func includes(_ skill: SkillSummary) -> Bool {
        self == .all || skill.disabled == (self == .disabled)
    }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .enabled: String(localized: "Enabled")
        case .disabled: String(localized: "Disabled")
        }
    }
}

private struct SkillRow: View {
    let skill: SkillSummary
    let client: any SkillsDataClient
    let togglingSkillNames: Set<String>
    let onToggle: (Bool) -> Void
    let onAPIError: (Error) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let name = skill.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let canToggle = skill.disabled != nil && !name.isEmpty
        let isToggling = togglingSkillNames.contains(name)
        let isDisabled = skill.disabled == true
        let actionTitle = isDisabled ? String(localized: "Enable") : String(localized: "Disable")

        HStack(alignment: .top, spacing: 12) {
            NavigationLink {
                SkillDetailView(skill: skill, client: client, onAPIError: onAPIError)
            } label: {
                details
            }
            .buttonStyle(.plain)
            .accessibilityActions {
                if canToggle && !isToggling {
                    Button(actionTitle) { onToggle(isDisabled) }
                }
            }

            if canToggle {
                Toggle(isOn: Binding(get: { !isDisabled }, set: onToggle)) {
                    Text(displayName)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(isToggling)
            }
        }
        .padding(.vertical, 9)
        .contextMenu {
            if canToggle {
                Button {
                    onToggle(isDisabled)
                } label: {
                    Label(actionTitle, systemImage: isDisabled ? "checkmark.circle" : "pause.circle")
                }
                .disabled(isToggling)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(displayName)
                    .font(AppFont.body(weight: .semibold))
                    .foregroundStyle(skill.disabled == true ? .appSecondary : .appPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary)
                    .accessibilityHidden(true)
            }

            if let description {
                Text(description)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 2)
            }

            if let metadata {
                Text(verbatim: metadata)
                    .font(AppFont.footnote(weight: .medium))
                    .foregroundStyle(.appSecondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var displayName: String {
        let name = skill.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else {
            return String(localized: "Unnamed Skill")
        }
        return name
    }

    private var description: String? {
        let text = skill.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private var metadata: String? {
        var tags = (skill.tags ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if skill.disabled == true { tags.insert(String(localized: "Disabled"), at: 0) }
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }
}

struct SkillInstructions {
    let metadata: String?
    let body: String

    init(_ text: String) {
        guard let block = text.range(
            of: #"(?ms)\A\uFEFF?---[ \t]*\R.*?^(?:---|\.\.\.)[ \t]*(?:\R|\z)"#,
            options: .regularExpression
        ), text[block].range(of: #"(?m)^(?:name|description):"#, options: .regularExpression) != nil else {
            metadata = nil
            body = text
            return
        }
        metadata = String(text[block]).trimmingCharacters(in: .newlines)
        body = String(text[block.upperBound...])
    }
}

private struct SkillInstructionText: View {
    let source: String

    var body: some View {
        let instructions = SkillInstructions(source)
        if let metadata = instructions.metadata {
            DisclosureGroup {
                Text(verbatim: metadata)
                    .font(AppFont.mono(style: .footnote))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } label: {
                Label("Metadata", systemImage: "doc.text")
                    .font(AppFont.subheadline(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 12)
            .background(Color(.appFillTertiary), in: .rect(cornerRadius: 14))
        }
        MarkdownRenderer(content: instructions.body)
    }
}

struct SkillDetailView: View {
    let skill: SkillSummary
    let client: any SkillsDataClient
    let onAPIError: (Error) -> Void

    @State private var detail: SkillDetailResponse?
    @State private var refreshID = UUID()
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedFile: String?
    @State private var openedFile: SkillDetailResponse?
    @State private var isLoadingFile = false

    var body: some View {
        content
            .themedPageBackground()
            .navigationTitle(skill.name ?? String(localized: "Skill"))
            .preserveNavigationOnResize()
            .navigationBarTitleDisplayMode(.inline)
            .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshID = UUID()
                    } label: {
                        if isLoading {
                            ProgressView()
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .task(id: refreshID) {
                await loadDetail()
            }
            .sheet(item: $selectedFile) { fileName in
                NavigationStack {
                    SkillLinkedFileView(
                        fileName: fileName,
                        content: openedFile?.content,
                        isLoading: isLoadingFile,
                        isBinary: openedFile?.isBinary == true,
                        isTruncated: openedFile?.isTruncated == true
                    )
                }
                .adaptivePagePresentation()
                .task(id: fileName) { await loadLinkedFile(named: fileName) }
            }
            .transcriptLinks()
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && detail == nil {
            ProgressView("Loading skill...")
        } else if let errorMessage, detail == nil {
            ContentUnavailableView {
                Label("Could Not Load Skill", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    refreshID = UUID()
                }
            }
        } else if let detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let content = detail.content, !content.isEmpty {
                        SkillInstructionText(source: content)
                            .padding(.horizontal)
                    }

                    if client.skillsFeatures.hasLinkedFiles, let linkedFiles = detail.linkedFiles, !linkedFiles.isEmpty {
                        SkillLinkedFilesSection(
                            fileNames: linkedFiles,
                            onSelect: { fileName in
                                openedFile = nil
                                isLoadingFile = true
                                selectedFile = fileName
                            }
                        )
                    }
                }
                .padding(.vertical)
            }
        } else {
            ContentUnavailableView {
                Label("No Content", systemImage: "doc.text")
            }
        }
    }

    private func loadDetail() async {
        guard let name = skill.name else { isLoading = false; return }
        isLoading = true
        errorMessage = nil
        defer { if !Task.isCancelled { isLoading = false } }

        do {
            let response = try await client.skillContent(name: name, file: nil)
            guard !Task.isCancelled else { return }
            detail = response
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            onAPIError(error)
        }
    }

    private func loadLinkedFile(named fileName: String) async {
        guard let name = skill.name else { isLoadingFile = false; return }

        let loaded: SkillDetailResponse
        do {
            loaded = try await client.skillContent(name: name, file: fileName)
        } catch {
            loaded = SkillDetailResponse(name: name, content: String(localized: "Could not load file: \(error.localizedDescription)"),
                                         linkedFiles: nil)
        }
        guard !Task.isCancelled, selectedFile == fileName else { return }
        openedFile = loaded
        isLoadingFile = false
    }
}

private struct SkillsTitle: ViewModifier {
    let profile: String?

    func body(content: Content) -> some View {
        if let profile {
            if #available(iOS 26, *) {
                content.themedPageBackground().navigationTitle("Skills").navigationSubtitle(profile)
            } else {
                content.themedPageBackground().navigationTitle(Text("Skills · \(profile)"))
            }
        } else {
            content.themedPageBackground().navigationTitle("Skills")
        }
    }
}

private struct SkillLinkedFilesSection: View {
    let fileNames: [String]
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Linked Files")
                .font(AppFont.caption(weight: .semibold))
                .foregroundStyle(.appSecondary)
                .padding(.horizontal, 20)

            VStack(spacing: 0) {
                ForEach(fileNames, id: \.self) { fileName in
                    Button {
                        onSelect(fileName)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .font(AppFont.subheadline(weight: .medium))
                                .foregroundStyle(.appPrimary)
                                .frame(width: 34, height: 34)
                                .background(Color(.appFillTertiary).opacity(0.7), in: Circle())

                            Text(fileName)
                                .font(AppFont.subheadline())
                                .foregroundStyle(.appPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.forward")
                                .font(AppFont.caption(weight: .semibold))
                                .foregroundStyle(.appTertiary)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

struct SkillLinkedFileView: View {
    let fileName: String
    let content: String?
    let isLoading: Bool
    var isBinary = false
    var isTruncated = false

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading file...")
            } else if isBinary {
                ContentUnavailableView {
                    Label("No Preview", systemImage: "doc.questionmark")
                } description: {
                    Text("Preview is not available for this file type.")
                }
            } else if let content, !content.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if isTruncated {
                            Label("Preview truncated", systemImage: "scissors")
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                        }
                        if ["md", "markdown", "mdx"].contains((fileName as NSString).pathExtension.lowercased()) {
                            SkillInstructionText(source: content)
                        } else {
                            Text(verbatim: content)
                                .font(AppFont.mono(style: .footnote))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView {
                    Label("No Content", systemImage: "doc.text")
                }
            }
        }
        .themedPageBackground()
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    dismiss()
                }
            }
        }
        .transcriptLinks()
    }
}

extension String: @retroactive Identifiable {
    public var id: String { self }
}
