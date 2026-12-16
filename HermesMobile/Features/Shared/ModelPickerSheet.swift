import SwiftUI

@MainActor @Observable
final class ModelPickerDraft: Identifiable {
    enum Scope: Hashable {
        case all, favorites, recent, custom

        var title: LocalizedStringKey {
            switch self {
            case .all: "All"
            case .favorites: "Favorites"
            case .recent: "Recent"
            case .custom: "Custom"
            }
        }
    }

    enum Field {
        case search, model, provider
    }

    @ObservationIgnored var editing: Field?
    var didRefresh = false
    var didSelect = false
    var scope = Scope.all
    var searchText = ""
    var customModelID = ""
    var customProviderID = ""
}

struct ModelPickerSheet: View {
    let configuration: ModelPickerConfiguration
    @State var draft = ModelPickerDraft()
    var effortTitle: String?
    var onShowSettings: (() -> Void)?
    let modelGroups: [ModelCatalogGroup]
    let selectedModelID: String?
    let selectedModelProviderID: String?
    var favoriteModelKeys: [ModelFavoriteKey] = []
    var recentModelKeys: [ModelFavoriteKey] = []
    let isSelected: (ModelCatalogOption) -> Bool
    var loadStatus: ModelPickerLoadStatus = .loaded
    var inFlightKey: ModelFavoriteKey?
    var isCommittingCustom = false
    var isSelectionDisabled = false
    var errorMessage: String?
    var clearAction: ModelPickerClearAction?
    let onSelect: (ModelCatalogOption) -> Void
    var onCommitCustom: ((ModelCatalogOption) -> Void)?
    var onToggleFavorite: (ModelCatalogOption) -> Void = { _ in }
    var onDeleteSavedCustom: (ModelCatalogOption) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.defaultMinListRowHeight) private var systemMinRowHeight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(ModelPickerRateLimitVisibility.key) private var hidesRateLimited = false
    @State private var currentGroupID: String?
    @State private var sectionExpansion = ComposerModelPickerSectionExpansionState()
    @State private var overflowExpansion = ModelPickerOverflowExpansionState()
    @State private var compactHeight = false
    @FocusState private var focusedField: ModelPickerDraft.Field?

    private let currentCustomGroupID = "current-custom-model"
    private let savedCustomGroupID = "saved-custom-models"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if draft.scope != .custom {
                    searchField
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
                if !compactHeight || focusedField != .search || draft.scope != .all {
                    scopePicker
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
                modelList
                    .id(draft.scope)
            }
            .onGeometryChange(for: Bool.self) { $0.size.height < 350 } action: { compactHeight = $0 }
            .themedPageBackground()
            .navigationTitle(configuration.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if anyModelRateLimited {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            hidesRateLimited.toggle()
                        } label: {
                            Image(systemName: hidesRateLimited ? "eye.slash" : "eye")
                        }
                        .accessibilityLabel(Text(hidesRateLimited ? "Show rate limited models" : "Hide rate limited models"))
                    }
                }
                if let effortTitle {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            if let onShowSettings { onShowSettings() } else { dismiss() }
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) {
                                    Image(systemName: "slider.horizontal.3")
                                    Text(verbatim: effortTitle)
                                }
                                .fixedSize()
                                Image(systemName: "slider.horizontal.3")
                            }
                        }
                        .accessibilityLabel("Model settings")
                        .accessibilityValue(Text(verbatim: effortTitle))
                    }
                }
                ToolbarItem(placement: configuration.dismissPlacement) {
                    Button { dismiss() } label: {
                        if configuration.showsCloseIcon {
                            Label(configuration.dismissTitle, systemImage: "xmark")
                                .labelStyle(.iconOnly)
                        } else {
                            Text(configuration.dismissTitle)
                        }
                    }
                }
            }
            .onAppear {
                initializeCustomProviderIfNeeded()
                expandPrimaryProviderSections()
            }
            .task {
                guard let editing = draft.editing else { return }
                await Task.yield()
                guard !Task.isCancelled, focusedField == nil, draft.editing == editing else { return }
                focusedField = editing
            }
            .onChange(of: focusedField) {
                if let focusedField { draft.editing = focusedField }
            }
            .onChange(of: modelGroups) {
                initializeCustomProviderIfNeeded()
                expandPrimaryProviderSections()
            }
            .onChange(of: draft.scope) { endEditing() }
            .onChange(of: scopes) { _, options in
                if !options.contains(draft.scope) { draft.scope = .all }
            }
            .onChange(of: trimmedSearchQuery, initial: true) { _, query in
                sectionExpansion.updateSearchText(query)
            }
        }
        .adaptiveFormPresentation()
        .transaction { transaction in
            if reduceMotion { transaction.animation = nil }
        }
    }

    private func endEditing() {
        draft.editing = nil
        focusedField = nil
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
            TextField(draft.scope == .all ? configuration.searchPrompt : "Search models", text: $draft.searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focusedField, equals: .search)
                .onSubmit(endEditing)
            if !draft.searchText.isEmpty {
                Button {
                    draft.searchText = ""
                    focusedField = .search
                } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.appSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .font(AppFont.body())
        .padding(.leading, 14)
        .padding(.trailing, draft.searchText.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .background(Color(.appFillTertiary), in: Capsule())
    }

    private var scopePicker: some View {
        let picker = Picker("Filter", selection: $draft.scope) {
            ForEach(scopes, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        return ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                picker.pickerStyle(.segmented)
            }
            picker.pickerStyle(.menu)
        }
    }

    private var modelList: some View {
        AppList(rows: .plain) {
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(AppFont.caption())
                    .foregroundStyle(.red)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            }

            if draft.scope == .custom {
                customModelEntry
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                ForEach(customModelGroups) { group in
                    Section {
                        ForEach(group.models, id: \.favoriteKey) { option in
                            modelOptionRow(option, groupID: group.id)
                                .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                        }
                    } header: {
                        Text(verbatim: group.name)
                    }
                }
            } else if let options = flatOptions {
                ForEach(options, id: \.favoriteKey) { option in
                    modelOptionRow(option)
                        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                }
                if options.isEmpty, !trimmedSearchQuery.isEmpty {
                    noMatches
                }
            } else {
                if let clearAction, trimmedSearchQuery.isEmpty {
                    clearSelectionRow(clearAction)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 12))
                }
                let groups = filteredModelGroups
                ForEach(groups) { group in
                    modelGroupDisclosure(group)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 12))
                }
                statusPlaceholder(groups: groups)
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { draft.editing = nil }
        }
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
    }

    private func rowContentMinHeight(verticalInsets: CGFloat) -> CGFloat {
        max(0, systemMinRowHeight - verticalInsets)
    }

    @ViewBuilder
    private func statusPlaceholder(groups: [ModelCatalogGroup]) -> some View {
        if modelGroups.isEmpty, loadStatus == .loading {
            Label("Loading models...", systemImage: "hourglass")
                .font(AppFont.callout())
                .foregroundStyle(.appSecondary)
                .frame(minHeight: 44)
        } else if modelGroups.isEmpty, case .failed(let message) = loadStatus {
            ContentUnavailableView {
                Label("Could Not Load Models", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            }
        } else if groups.isEmpty, !trimmedSearchQuery.isEmpty {
            noMatches
        } else if groups.isEmpty, clearAction == nil {
            ContentUnavailableView("No catalog models", systemImage: "cpu")
        }
    }

    private var noMatches: some View {
        let query = trimmedSearchQuery
        let canFillCustom = draft.customModelID.isEmpty || draft.customModelID == query
        return VStack(alignment: .leading, spacing: 10) {
            Text("No Matching Models")
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appSecondary)
                .accessibilityAddTraits(.isHeader)
            if draft.scope != .all || canFillCustom {
                Button {
                    if draft.scope == .all {
                        draft.customModelID = query
                        draft.scope = .custom
                    } else {
                        draft.scope = .all
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: draft.scope == .all ? "plus" : "magnifyingglass")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(draft.scope == .all ? "Custom Model" : "All models")
                                .font(AppFont.callout(weight: .semibold))
                                .foregroundStyle(.appPrimary)
                            Text(verbatim: query)
                                .font(AppFont.footnote())
                                .foregroundStyle(.appSecondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward")
                            .font(AppFont.footnote(weight: .medium))
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(.appFillTertiary), in: .rect(cornerRadius: 16))
                    .contentShape(.rect(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func clearSelectionRow(_ clearAction: ModelPickerClearAction) -> some View {
        Button {
            clearAction.action()
            if configuration.dismissesOnCommit {
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Text(clearAction.title)
                    .font(AppFont.body())
                    .lineLimit(2)

                Spacer(minLength: 0)

                if clearAction.isSelected {
                    Image(systemName: "checkmark")
                        .font(AppFont.body(weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSelectionDisabled)
        .pickerSelectionPill(isSelected: clearAction.isSelected)
        .accessibilityAddTraits(clearAction.isSelected ? .isSelected : [])
    }

    private var customModelEntry: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Exact model ID")
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
            TextField("", text: $draft.customModelID)
                .accessibilityLabel("Exact model ID")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .model)
                .submitLabel(.next)
                .onSubmit { focusedField = .provider }
                .modifier(CustomModelFieldStyle())

            Text("Provider ID")
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
            HStack(spacing: 10) {
                if ProviderGlyphKind.resolve(providerID: draft.customProviderID) != nil {
                    ProviderGlyph(providerID: draft.customProviderID)
                        .frame(width: 23, height: 23)
                }
                TextField("", text: $draft.customProviderID)
                    .accessibilityLabel("Provider ID")
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .provider)
                    .submitLabel(.done)
                    .onSubmit(endEditing)

                if !providerChoices.isEmpty {
                    Divider().frame(height: 24)
                    Menu {
                        ForEach(providerChoices) { provider in
                            Button(provider.name) {
                                draft.customProviderID = provider.id
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(AppFont.footnote(weight: .semibold))
                            .foregroundStyle(.appSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Choose provider ID")
                }
            }
            .modifier(CustomModelFieldStyle())

            HStack(spacing: 12) {
                Button {
                    guard let customOption else { return }
                    commitCustom(customOption)
                } label: {
                    Text(isCommittingCustom ? "Saving…" : configuration.customActionTitle)
                        .font(AppFont.body(weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                if configuration.showsCustomFavoriteStar {
                    favoriteStar(
                        isFavorite: isCustomOptionFavorite,
                        removeLabel: Text("Remove custom model from favorites"),
                        addLabel: Text("Add custom model to favorites")
                    ) {
                        guard let customOption else { return }
                        onToggleFavorite(customOption)
                    }
                    .frame(width: 50, height: 50)
                    .background(Color(.appFillTertiary), in: .circle)
                }
            }
            .disabled(customOption == nil || isSelectionDisabled)
            .padding(.top, 4)
        }
    }

    private func favoriteStar(
        isFavorite: Bool,
        removeLabel: Text,
        addLabel: Text,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(AppFont.body())
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isFavorite ? Color.orange : Color(.appTextSecondary))
        .accessibilityLabel(isFavorite ? removeLabel : addLabel)
    }

    private func modelGroupDisclosure(_ group: ModelCatalogGroup) -> some View {
        let displayedModels = displayedModels(in: group)
        let totalModelCount = group.extraModels.isEmpty ? group.models.count : group.allModels.count
        let showsOverflowToggle = shouldShowOverflowToggle(for: group)
        let lastModel = displayedModels.last

        return DisclosureGroup(
            isExpanded: Binding(
                get: { sectionExpansion.isExpanded(groupID: group.id) },
                set: { isExpanded in
                    sectionExpansion.setExpanded(isExpanded, groupID: group.id)
                }
            )
        ) {
            ForEach(displayedModels, id: \.favoriteKey) { option in
                let endsGroup = option == lastModel && !showsOverflowToggle
                modelOptionRow(option, groupID: group.id)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: endsGroup ? 5 : 1, trailing: 12))
                    .listRowSeparator(.hidden)
            }

            if showsOverflowToggle {
                groupDivider
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 1, trailing: 12))

                overflowToggle(for: group)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 5, trailing: 12))
                    .listRowSeparator(.hidden)
            }
        } label: {
            HStack(spacing: 10) {
                ModelProviderMark(providerID: group.providerID, size: 30)
                Text(verbatim: group.name)
                    .font(AppFont.callout(weight: .semibold))
                    .foregroundStyle(.appPrimary)
                    .lineLimit(2)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Text(verbatim: displayedModels.count < totalModelCount
                    ? "\(displayedModels.count) / \(totalModelCount)" : "\(totalModelCount)")
                    .font(AppFont.footnote(weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.appSecondary)
                    .accessibilityLabel(Text("Showing \(displayedModels.count) of \(totalModelCount) models"))
            }
            .padding(.vertical, 3)
            .frame(minHeight: rowContentMinHeight(verticalInsets: 10))
            .contentShape(Rectangle())
        }
        .tint(Color(.appTextSecondary))
    }

    private func displayedModels(in group: ModelCatalogGroup) -> [ModelCatalogOption] {
        var options = overflowExpansion.displayedModels(in: group)
        if trimmedSearchQuery.isEmpty, group.id == currentGroupID,
           let index = options.firstIndex(where: isSelected), index > 0 {
            let active = options.remove(at: index)
            options.insert(active, at: 0)
        }
        return options
    }

    private var groupDivider: some View {
        VStack(spacing: 0) {
            Divider()
                .padding(.leading, 10)
        }
        .listRowSeparator(.hidden)
    }

    private func shouldShowOverflowToggle(for group: ModelCatalogGroup) -> Bool {
        trimmedSearchQuery.isEmpty && !group.extraModels.isEmpty
    }

    private func overflowToggle(for group: ModelCatalogGroup) -> some View {
        let isExpanded = overflowExpansion.isExpanded(groupID: group.id)

        return Button {
            overflowExpansion.setExpanded(!isExpanded, groupID: group.id)
        } label: {
            HStack(spacing: 8) {
                Text(
                    isExpanded
                        ? String(localized: "Show fewer models")
                        : String(localized: "Show all models")
                )
                    .font(AppFont.footnote(weight: .semibold))

                Spacer(minLength: 0)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(AppFont.caption(weight: .semibold))
                    .accessibilityHidden(true)
            }
            .padding(.leading, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func modelOptionRow(_ option: ModelCatalogOption, groupID: String? = nil) -> some View {
        let allowsDelete = groupID == savedCustomGroupID
        let showsProvider = groupID == nil || allowsDelete || groupID == currentCustomGroupID
        let row = modelOptionRowContent(option, showsProvider: showsProvider)

        if configuration.showsModelFavoriteStars || allowsDelete {
            row.contextMenu {
                if configuration.showsModelFavoriteStars {
                    Button {
                        onToggleFavorite(option)
                    } label: {
                        Label(
                            isFavorite(option) ? "Remove from Favorites" : "Add to Favorites",
                            systemImage: isFavorite(option) ? "star.slash" : "star"
                        )
                    }
                }

                if allowsDelete {
                    Button(role: .destructive) {
                        onDeleteSavedCustom(option)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        } else {
            row
        }
    }

    private func modelOptionRowContent(_ option: ModelCatalogOption, showsProvider: Bool) -> some View {
        let selected = isSelected(option)
        let inFlight = Self.isInFlight(option, inFlightKey: inFlightKey)
        let displayLabel = Self.rowLabel(for: option)
        let showsID = displayLabel.caseInsensitiveCompare(option.id) != .orderedSame
        let provider = modelGroups.providerName(for: option)
        let subtitle = [showsProvider ? provider : nil, showsID ? option.id : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let detail = [provider, showsID ? option.id : nil].compactMap { $0 }.joined(separator: ", ")

        return HStack(spacing: 2) {
            Button {
                commit(option)
            } label: {
                HStack(spacing: 12) {
                    if showsProvider {
                        ModelProviderMark(providerID: option.providerID ?? option.id.modelIDProviderPrefix, size: 32)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: displayLabel)
                            .font(AppFont.callout(weight: selected ? .semibold : .regular))
                            .lineLimit(2)
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 0)

                    if inFlight {
                        Image(systemName: "hourglass")
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                    } else if selected {
                        Image(systemName: "checkmark")
                            .font(AppFont.body(weight: .semibold))
                            .foregroundStyle(Color(.appAccent))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSelectionDisabled)
            .accessibilityLabel(Text(verbatim: displayLabel))
            .accessibilityValue(inFlight ? Text("Saving…") : Text(verbatim: detail))
            .accessibilityAddTraits(selected ? .isSelected : [])

            if configuration.showsModelFavoriteStars {
                favoriteStar(
                    isFavorite: isFavorite(option),
                    removeLabel: Text("Remove \(displayLabel) from favorites"),
                    addLabel: Text("Add \(displayLabel) to favorites")
                ) {
                    onToggleFavorite(option)
                }
                .accessibilityValue(Text(verbatim: detail))
            }
        }
        .foregroundStyle(.appPrimary)
        .padding(.leading, 12)
        .padding(.trailing, configuration.showsModelFavoriteStars ? 2 : 12)
        .background(selected ? Color(.appAccent).opacity(0.13) : .clear, in: .rect(cornerRadius: 14))
    }

    private func commit(_ option: ModelCatalogOption) {
        onSelect(option)
        if configuration.dismissesOnCommit {
            dismiss()
        }
    }

    private func commitCustom(_ option: ModelCatalogOption) {
        (onCommitCustom ?? onSelect)(option)
        if configuration.dismissesOnCommit {
            dismiss()
        }
    }

    static func isInFlight(_ option: ModelCatalogOption, inFlightKey: ModelFavoriteKey?) -> Bool {
        guard let inFlightKey else { return false }
        return option.favoriteKey == inFlightKey
    }

    private func isFavorite(_ option: ModelCatalogOption) -> Bool {
        favoriteModelKeys.contains(option.favoriteKey)
    }

    private var isCustomOptionFavorite: Bool {
        customOption.map(isFavorite) ?? false
    }

    private var trimmedSearchQuery: String {
        draft.scope == .custom ? "" : draft.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var scopes: [ModelPickerDraft.Scope] {
        var options = [ModelPickerDraft.Scope.all]
        if configuration.showsModelFavoriteStars && !favoriteModelKeys.isEmpty { options.append(.favorites) }
        if !recentModelKeys.isEmpty { options.append(.recent) }
        options.append(.custom)
        return options
    }

    private var flatOptions: [ModelCatalogOption]? {
        let options: [ModelCatalogOption]
        switch draft.scope {
        case .all, .custom:
            return nil
        case .favorites:
            options = ModelFavoritesStore.visibleFavoriteOptions(in: modelGroups, favoriteKeys: favoriteModelKeys)
        case .recent:
            options = ModelRecentsStore.visibleRecentOptions(in: modelGroups, recentKeys: recentModelKeys, favoriteKeys: [])
        }
        let kept = hidesRateLimited ? options.filter { !$0.rateLimited || isSelected($0) } : options
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return kept }
        return kept.filter { Self.matches($0, query: query, provider: modelGroups.providerName(for: $0)) }
    }

    private var visibleGroups: [ModelCatalogGroup] {
        hidesRateLimited ? modelGroups.hidingRateLimitedModels(keeping: isSelected) : modelGroups
    }

    private var anyModelRateLimited: Bool {
        modelGroups.lazy.flatMap(\.allModels).contains(where: \.rateLimited)
    }

    private var filteredModelGroups: [ModelCatalogGroup] {
        var groups = customModelGroups + Self.filteredGroups(visibleGroups, query: trimmedSearchQuery)
        if trimmedSearchQuery.isEmpty, let currentGroupID,
           let index = groups.firstIndex(where: { $0.id == currentGroupID }), index > 0 {
            let active = groups.remove(at: index)
            groups.insert(active, at: 0)
        }
        return groups
    }

    static func filteredGroups(_ groups: [ModelCatalogGroup], query: String) -> [ModelCatalogGroup] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groups }

        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return groups.compactMap { group in
            let remaining = terms.filter { !group.name.localizedStandardContains($0) }
            let filteredModels = group.allModels.filter { option in
                remaining.allSatisfy { matchesTerm(option, term: $0) }
            }

            guard !filteredModels.isEmpty else { return nil }

            return ModelCatalogGroup(
                id: group.id,
                name: group.name,
                providerID: group.providerID,
                models: filteredModels
            )
        }
    }

    private var customModelGroups: [ModelCatalogGroup] {
        var groups: [ModelCatalogGroup] = []
        let storedCustomOptions = storedCustomOptions

        if configuration.showsCurrentCustomModelGroup,
           let selectedCustomOption,
           !storedCustomOptions.contains(where: { $0.favoriteKey == selectedCustomOption.favoriteKey }) {
            groups.append(
                ModelCatalogGroup(
                    id: currentCustomGroupID,
                    name: String(localized: "Current Custom"),
                    providerID: nil,
                    models: [selectedCustomOption]
                )
            )
        }

        if !storedCustomOptions.isEmpty {
            groups.append(
                ModelCatalogGroup(
                    id: savedCustomGroupID,
                    name: String(localized: "Saved Custom"),
                    providerID: nil,
                    models: storedCustomOptions
                )
            )
        }

        return groups
    }

    private var storedCustomOptions: [ModelCatalogOption] {
        guard configuration.showsSavedCustomModelGroup else { return [] }
        let keys = favoriteModelKeys + recentModelKeys
        guard !keys.isEmpty else { return [] }

        var seen = Set(modelGroups.lazy.flatMap(\.allModels).map(\.favoriteKey))
        let query = trimmedSearchQuery
        return keys.compactMap { key in
            guard seen.insert(key).inserted else { return nil }
            let option = key.fallbackOption
            guard query.isEmpty || Self.matches(option, query: query, provider: modelGroups.providerName(for: option)) else {
                return nil
            }
            return option
        }
    }

    private var customOption: ModelCatalogOption? {
        Self.customOption(
            modelID: draft.customModelID,
            providerID: draft.customProviderID,
            configuration: configuration
        )
    }

    static func customOption(
        modelID: String,
        providerID: String,
        configuration: ModelPickerConfiguration
    ) -> ModelCatalogOption? {
        let trimmedModelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProviderID = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedModelID.isEmpty else { return nil }
        guard !trimmedProviderID.isEmpty || !configuration.requiresCustomProviderID else { return nil }

        return ModelCatalogOption(
            id: trimmedModelID,
            displayName: trimmedModelID,
            providerID: trimmedProviderID.isEmpty ? nil : trimmedProviderID
        )
    }

    private var selectedCustomOption: ModelCatalogOption? {
        guard let option = selectedModelOption else { return nil }
        let isRendered = Self.isRenderedByCurrentPicker(
            option: option,
            modelGroups: modelGroups,
            searchQuery: trimmedSearchQuery,
            overflowExpansion: overflowExpansion
        )
        guard !isRendered else { return nil }

        let query = trimmedSearchQuery
        guard query.isEmpty || Self.matches(option, query: query, provider: modelGroups.providerName(for: option)) else { return nil }
        return option
    }

    static func isRenderedByCurrentPicker(
        option: ModelCatalogOption,
        modelGroups: [ModelCatalogGroup],
        searchQuery: String,
        overflowExpansion: ModelPickerOverflowExpansionState = .init()
    ) -> Bool {
        let renderedOptions: [ModelCatalogOption]
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            renderedOptions = modelGroups.flatMap { overflowExpansion.displayedModels(in: $0) }
        } else {
            renderedOptions = modelGroups.flatMap(\.allModels)
        }
        return renderedOptions.firstMatchingSelection(
            modelID: option.id,
            providerID: option.providerID
        ) != nil
    }

    private var providerChoices: [ModelProviderChoice] {
        var seen = Set<String>()
        var result: [ModelProviderChoice] = []

        for group in modelGroups {
            guard let providerID = group.providerID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !providerID.isEmpty,
                  seen.insert(providerID.lowercased()).inserted else { continue }
            result.append(ModelProviderChoice(id: providerID, name: group.name))
        }

        if let selectedModelProviderID = selectedModelProviderID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selectedModelProviderID.isEmpty,
           seen.insert(selectedModelProviderID.lowercased()).inserted {
            result.insert(
                ModelProviderChoice(id: selectedModelProviderID, name: selectedModelProviderID),
                at: 0
            )
        }

        return result
    }

    private func initializeCustomProviderIfNeeded() {
        guard configuration.requiresCustomProviderID else { return }
        guard draft.customProviderID.isEmpty, focusedField != .provider, draft.customModelID.isEmpty else { return }
        draft.customProviderID = selectedModelProviderID ?? providerChoices.first?.id ?? ""
    }

    private func expandPrimaryProviderSections() {
        sectionExpansion.setExpanded(true, groupID: currentCustomGroupID)
        sectionExpansion.setExpanded(true, groupID: savedCustomGroupID)
        currentGroupID = modelGroups.first { $0.allModels.contains(where: isSelected) }?.id
        for group in modelGroups {
            let isPrimary = ProviderGlyphKind.resolve(providerID: group.providerID)?.isPrimaryCatalog == true
            if isPrimary || group.id == currentGroupID || modelGroups.count == 1 {
                sectionExpansion.setExpanded(true, groupID: group.id)
            }
        }
    }

    private var selectedModelOption: ModelCatalogOption? {
        guard let selectedModelID, !selectedModelID.isEmpty else { return nil }
        return modelGroups.flatMap(\.allModels).firstMatchingSelection(
            modelID: selectedModelID,
            providerID: selectedModelProviderID
        ) ?? ModelCatalogOption(
            id: selectedModelID,
            displayName: selectedModelID,
            providerID: selectedModelProviderID
        )
    }

    static func matches(_ option: ModelCatalogOption, query: String, provider: String? = nil) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            let term = String(word)
            return provider?.localizedStandardContains(term) == true || matchesTerm(option, term: term)
        }
    }

    static func rowLabel(for option: ModelCatalogOption) -> String {
        let label = ModelDisplayNames.displayLabel(for: option.id, displayName: option.displayName)
        return option.rateLimited ? label + String(localized: " — rate limited") : label
    }

    private static func matchesTerm(_ option: ModelCatalogOption, term query: String) -> Bool {
        option.displayName.localizedStandardContains(query)
            || option.id.localizedStandardContains(query)
            || (option.providerID?.localizedStandardContains(query) ?? false)
            || ModelDisplayNames
                .displayLabel(for: option.id, displayName: option.displayName)
                .localizedStandardContains(query)
    }
}

struct ModelProviderMark: View {
    let providerID: String?
    let size: CGFloat

    var body: some View {
        Group {
            if ProviderGlyphKind.resolve(providerID: providerID) != nil {
                ProviderGlyph(providerID: providerID)
                    .frame(width: size * 0.58, height: size * 0.58)
            } else {
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.5, weight: .medium))
            }
        }
        .foregroundStyle(.appPrimary)
        .frame(width: size, height: size)
        .background(Color(.appText).opacity(0.08), in: .rect(cornerRadius: size * 0.3))
        .accessibilityHidden(true)
    }
}

private struct ModelProviderChoice: Identifiable, Hashable {
    let id: String
    let name: String
}

private struct CustomModelFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(AppFont.body())
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
            .background(Color(.appSurface), in: .rect(cornerRadius: PickerRowMetrics.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: PickerRowMetrics.cornerRadius)
                    .stroke(Color(.appSeparator), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

enum PickerRowMetrics {
    static let minHeight: CGFloat = 48
    static let cornerRadius: CGFloat = 12
}

extension View {
    func pickerSelectionPill(isSelected: Bool) -> some View {
        foregroundStyle(isSelected ? Color(.appCanvas) : Color(.appText))
            .padding(.horizontal, 12)
            .background(
                isSelected ? Color(.appText) : Color.clear,
                in: RoundedRectangle(cornerRadius: PickerRowMetrics.cornerRadius, style: .continuous)
            )
    }
}
