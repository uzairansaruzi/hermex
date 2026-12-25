import SwiftUI

enum CronJobModelSelection {
    static func resolve(
        modelID: String,
        providerID: String,
        in groups: [ModelCatalogGroup]
    ) -> ModelCatalogOption? {
        guard let modelID = nonEmpty(modelID) else { return nil }
        let providerID = nonEmpty(providerID)

        return groups
            .flatMap(\.allModels)
            .firstMatchingSelection(modelID: modelID, providerID: providerID)
            ?? ModelCatalogOption(id: modelID, displayName: modelID, providerID: providerID)
    }

    static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct CronJobPickerRow: View {
    let title: LocalizedStringKey
    let value: String
    var detail: String?
    var isPlaceholder = false
    let hint: LocalizedStringKey
    var errorMessage: String?
    var onRetry: () -> Void = {}
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(verbatim: value)
                            .foregroundStyle(isPlaceholder ? .appSecondary : .appPrimary)
                        if let detail {
                            Text(verbatim: detail)
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(AppFont.caption2(weight: .semibold))
                        .foregroundStyle(.appTertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue([value, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(hint)

        if let errorMessage {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: errorMessage)
                    .font(AppFont.caption())
                    .foregroundStyle(.red)

                Spacer(minLength: 0)

                Button("Try Again", action: onRetry)
                    .font(AppFont.caption(weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}

struct CronJobProfilePickerSheet: View {
    let profiles: [ProfileSummary]
    let selectedProfileName: String
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: () -> Void
    let onSelect: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            AppList(rows: .plain) {
                if trimmedSearchQuery.isEmpty {
                    serverDefaultRow
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 12))
                        .listRowSeparator(.hidden)
                }

                ForEach(listedProfiles, id: \.self) { profile in
                    profileRow(profile)
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 12))
                        .listRowSeparator(.hidden)
                }

                statusPlaceholder
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .themedPageBackground()
            .navigationTitle("Task Profile")
            .editorNavigationBar()
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search profiles"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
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
        if profiles.isEmpty, isLoading {
            ContentUnavailableView {
                ProgressView()
            } description: {
                Text("Loading profiles...")
            }
        } else if profiles.isEmpty, let errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Profiles", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("Try Again", action: onRetry)
            }
        } else if listedProfiles.isEmpty, !trimmedSearchQuery.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if profiles.isEmpty {
            ContentUnavailableView("No profiles available", systemImage: "person.crop.circle")
        }
    }

    private var serverDefaultRow: some View {
        PickerSelectionRow(
            title: String(localized: "Server default"),
            isSelected: CronJobModelSelection.nonEmpty(selectedProfileName) == nil
        ) {
            onSelect(nil)
            dismiss()
        }
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var listedProfiles: [ProfileSummary] {
        DefaultProfilePickerView.filteredProfiles(
            Self.profilesIncludingSelection(profiles, selectedProfileName: selectedProfileName),
            query: trimmedSearchQuery
        )
    }

    static func profilesIncludingSelection(
        _ profiles: [ProfileSummary],
        selectedProfileName: String
    ) -> [ProfileSummary] {
        guard let name = CronJobModelSelection.nonEmpty(selectedProfileName),
              !profiles.contains(where: { $0.normalizedName == name }) else { return profiles }

        return [
            ProfileSummary(
                name: name,
                path: nil,
                isDefault: nil,
                isActive: nil,
                model: nil,
                provider: nil,
                skillCount: nil
            )
        ] + profiles
    }

    private func profileRow(_ profile: ProfileSummary) -> some View {
        PickerSelectionRow(
            title: profile.displayName,
            details: Self.details(for: profile),
            providerID: profile.provider,
            isSelected: profile.normalizedName == CronJobModelSelection.nonEmpty(selectedProfileName)
        ) {
            onSelect(profile.normalizedName)
            dismiss()
        }
        .disabled(profile.normalizedName == nil)
    }

    static func details(for profile: ProfileSummary) -> String? {
        var details: [String] = []

        if let model = CronJobModelSelection.nonEmpty(profile.model ?? "") {
            details.append(model)
        }

        if let provider = CronJobModelSelection.nonEmpty(profile.provider ?? "") {
            details.append(provider)
        }

        guard !details.isEmpty else { return nil }
        return details.joined(separator: " - ")
    }
}
