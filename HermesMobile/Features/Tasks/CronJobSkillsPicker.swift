import SwiftUI

struct CronJobSkillsPickerSheet: View {
    let skills: [SkillSummary]
    let selection: [String]
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: () -> Void
    let onToggle: (String) -> Void
    let onClear: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var customSkillName = ""

    var body: some View {
        NavigationStack {
            AppList(rows: .plain) {
                if trimmedSearchQuery.isEmpty {
                    clearRow
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 12))
                        .listRowSeparator(.hidden)
                }

                ForEach(listedSkills, id: \.id) { skill in
                    skillRow(skill)
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 12))
                        .listRowSeparator(.hidden)
                }

                customSkillEntry
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12))
                    .listRowSeparator(.hidden)

                statusPlaceholder
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .themedPageBackground()
            .navigationTitle("Task Skills")
            .editorNavigationBar()
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search skills"
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .adaptiveFormPresentation()
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
            }
        }
    }

    @ViewBuilder
    private var statusPlaceholder: some View {
        if skills.isEmpty, isLoading {
            ContentUnavailableView {
                ProgressView()
            } description: {
                Text("Loading skills...")
            }
        } else if skills.isEmpty, let errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Skills", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("Try Again", action: onRetry)
            }
        } else if listedSkills.isEmpty, !trimmedSearchQuery.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if skills.isEmpty {
            ContentUnavailableView("No skills available", systemImage: "wand.and.stars")
        }
    }

    private var clearRow: some View {
        PickerSelectionRow(title: String(localized: "None"), isSelected: selection.isEmpty, action: onClear)
    }

    private var customSkillEntry: some View {
        let names = Self.newSkillNames(in: customSkillName, selection: selection)
        let isArmed = !names.isEmpty

        return VStack(spacing: 6) {
            TextField("Skill name", text: $customSkillName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(AppFont.body())
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
                .background(
                    Color(.appFillTertiary),
                    in: RoundedRectangle(cornerRadius: PickerRowMetrics.cornerRadius, style: .continuous)
                )

            Button {
                names.forEach(onToggle)
                customSkillName = ""
            } label: {
                HStack {
                    Label("Add skill", systemImage: "plus")
                        .font(AppFont.body(weight: .semibold))

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isArmed ? Color(.appCanvas) : Color(.appTextTertiary))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
            .background(
                isArmed ? Color(.appText) : Color.clear,
                in: RoundedRectangle(cornerRadius: PickerRowMetrics.cornerRadius, style: .continuous)
            )
            .disabled(!isArmed)
        }
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var listedSkills: [SkillSummary] {
        Self.filteredSkills(
            Self.skillsIncludingSelection(skills, selection: selection),
            query: trimmedSearchQuery
        )
    }

    static func skillsIncludingSelection(
        _ skills: [SkillSummary],
        selection: [String]
    ) -> [SkillSummary] {
        let known = Set(skills.compactMap(\.name))
        let missing = selection.filter { !known.contains($0) }
        guard !missing.isEmpty else { return skills }

        return missing.map { SkillSummary(name: $0, category: nil, description: nil, path: nil) } + skills
    }

    static func newSkillNames(in text: String, selection: [String]) -> [String] {
        text.split(separator: ",").reduce(into: []) { names, part in
            let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !selection.contains(name), !names.contains(name) else { return }
            names.append(name)
        }
    }

    static func filteredSkills(_ skills: [SkillSummary], query: String) -> [SkillSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return skills }

        return skills.filter { skill in
            (skill.name?.localizedCaseInsensitiveContains(query) ?? false)
                || (skill.category?.localizedCaseInsensitiveContains(query) ?? false)
                || (skill.description?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private func skillRow(_ skill: SkillSummary) -> some View {
        let name = skill.name ?? ""
        return PickerSelectionRow(
            title: name,
            details: Self.details(for: skill),
            detailsLineLimit: 3,
            isSelected: selection.contains(name)
        ) {
            onToggle(name)
        }
        .disabled(name.isEmpty)
    }

    static func details(for skill: SkillSummary) -> String? {
        CronJobModelSelection.nonEmpty(skill.description ?? "")
            ?? CronJobModelSelection.nonEmpty(skill.category ?? "")
    }
}
