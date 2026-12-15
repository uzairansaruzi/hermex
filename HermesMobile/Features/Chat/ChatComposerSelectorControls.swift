import SwiftUI
import UIKit

struct ComposerWorkspaceSelectorButton: View {
    let title: String
    let isDisabled: Bool
    let color: Color
    let controlFont: Font
    let chevronFont: Font
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ComposerInlineControlLabel(
                title: title,
                systemImage: "folder",
                color: color,
                controlFont: controlFont,
                chevronFont: chevronFont
            )
        }
        .buttonStyle(.chatTactile(.compactControl))
        .disabled(isDisabled)
        .accessibilityLabel("Choose workspace path")
        .accessibilityValue(title)
    }
}

struct ComposerProfileSelectorMenu: View {
    let profileOptions: [ProfileSummary]
    let selectedProfileName: String?
    let selectedProfileTitle: String
    let isStatic: Bool
    let isDisabled: Bool
    let color: Color
    let controlFont: Font
    let chevronFont: Font
    let onSelectProfile: (ProfileSummary) -> Void

    var body: some View {
        if isStatic {
            ComposerInlineControlLabel(
                title: selectedProfileTitle,
                systemImage: "person.crop.circle",
                showsChevron: false,
                color: color,
                controlFont: controlFont,
                chevronFont: chevronFont
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Profile: \(selectedProfileTitle)"))
        } else {
            profileMenu
        }
    }

    private var profileMenu: some View {
        ChatUIKitMenuButton {
            ComposerInlineControlLabel(
                title: selectedProfileTitle,
                systemImage: "person.crop.circle",
                color: color,
                controlFont: controlFont,
                chevronFont: chevronFont
            )
        } menu: {
            makeMenu()
        }
        .tint(color)
        .disabled(isDisabled)
        .accessibilityLabel("Choose profile")
        .accessibilityValue(selectedProfileTitle)
    }

    func makeMenu() -> UIMenu {
        guard !profileOptions.isEmpty else {
            return UIMenu(children: [
                UIAction(
                    title: String(localized: "No profiles available"),
                    attributes: .disabled
                ) { _ in }
            ])
        }

        return UIMenu(children: [
            UIMenu(
                title: String(localized: "Profile"),
                options: [.displayInline],
                children: profileOptions.map { profile in
                    UIAction(
                        title: profile.displayName,
                        state: profile.name == selectedProfileName ? .on : .off
                    ) { _ in
                        Task { @MainActor in
                            onSelectProfile(profile)
                        }
                    }
                }
            )
        ])
    }
}

enum ComposerModelLabelPresentation { case icon, resting, expanded }

struct ComposerModelLabelButton<Shortcuts: View>: View {
    let presentation: ComposerModelLabelPresentation
    let selection: ComposerModelEffortSelection
    let isDisabled: Bool
    let color: Color
    let controlFont: Font
    let chevronFont: Font
    var promptCache: PromptCacheClock? = nil
    let onTap: () -> Void
    @ViewBuilder let shortcuts: () -> Shortcuts

    var body: some View {
        PromptCacheTimeline(clock: promptCache) { cache in
            button(cache: cache)
        }
    }

    private var hasProviderGlyph: Bool {
        ProviderGlyphKind.resolve(providerID: selection.modelProviderID) != nil
    }

    @ViewBuilder
    private var providerIcon: some View {
        if hasProviderGlyph {
            ProviderGlyph(providerID: selection.modelProviderID)
                .frame(width: 15, height: 15)
        } else {
            Image(systemName: "cpu")
                .font(controlFont)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private var modelLabel: some View {
        HStack(spacing: 5) {
            if hasProviderGlyph { providerIcon }
            Text(verbatim: presentation == .expanded ? selection.title : selection.modelLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(controlFont)
                .layoutPriority(1)
        }
    }

    private func button(cache: PromptCacheState?) -> some View {
        Menu(content: shortcuts) {
            HStack(spacing: 5) {
                if presentation == .icon {
                    providerIcon
                } else {
                    ViewThatFits(in: .horizontal) {
                        modelLabel.fixedSize()
                        Text(verbatim: selection.modelLabel)
                            .font(controlFont)
                            .fixedSize()
                        providerIcon
                    }
                }

                if let cache {
                    PromptCacheTimerLabel(state: cache)
                        .font(controlFont)
                        .fixedSize()
                }

                Image(systemName: "chevron.down")
                    .font(chevronFont)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .frame(minWidth: 44, minHeight: ComposerInlineControlLabel.minimumHeight)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .contentShape(Rectangle())
            .transaction { transaction in
                transaction.animation = nil
            }
        } primaryAction: {
            onTap()
        }
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .buttonStyle(.chatTactile(.compactControl))
        .disabled(isDisabled)
        .accessibilityLabel(Text(verbatim: selection.accessibilityTitle))
        .accessibilityValue(Text(verbatim: [ModelDisplayNames.datePin(for: selection.model.id), cache?.accessibilityValue]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint(Text("Model settings"))
    }
}

struct ComposerModelShortcuts: View {
    let groups: [ModelCatalogGroup]
    let favorites: [ModelCatalogOption]
    let recents: [ModelCatalogOption]
    let keyboardIsVisible: Bool
    let onSelect: (ModelCatalogOption) -> Void

    var body: some View {
        let pinned = favorites.prefix(keyboardIsVisible ? 2 : 4)
        let recent = recents.prefix(keyboardIsVisible ? 3 - pinned.count : 3)
        if !pinned.isEmpty {
            Section("Favorites") {
                ForEach(pinned, id: \.favoriteKey, content: button)
            }
        }
        if !recent.isEmpty {
            Section("Recent") {
                ForEach(recent, id: \.favoriteKey, content: button)
            }
        }
    }

    private func button(_ model: ModelCatalogOption) -> some View {
        Button {
            onSelect(model)
        } label: {
            Text(verbatim: ModelDisplayNames.displayLabel(for: model.id, displayName: model.displayName))
            if let detail = groups.selectionDetail(for: model) {
                Text(verbatim: detail)
            }
            let providerID = model.providerID ?? model.id.modelIDProviderPrefix
            if let kind = ProviderGlyphKind.resolve(providerID: providerID),
               let image = ProviderGlyphImageStore.image(for: kind) {
                Image(uiImage: image.withRenderingMode(kind.usesOriginalColors ? .alwaysOriginal : .alwaysTemplate))
            } else {
                Image(systemName: "cpu")
            }
        }
    }
}

extension Array where Element == ModelCatalogGroup {
    func selectionDetail(for model: ModelCatalogOption) -> String? {
        let provider = providerName(for: model)
        guard let pin = ModelDisplayNames.datePin(for: model.id) else { return provider }
        return [provider, pin].compactMap { $0 }.joined(separator: " · ")
    }

    func providerName(for model: ModelCatalogOption) -> String? {
        guard let provider = model.providerID ?? model.id.modelIDProviderPrefix else {
            return first { $0.allModels.contains(model) }?.name
        }
        return first { $0.providerID == provider }?.name ?? provider
    }
}

struct ComposerApprovals: Equatable {
    let isYoloOn: Bool
    let offersModes: Bool
    let mode: String?
    let mayTurnOffYolo: Bool
    let isChanging: Bool
    let errorMessage: String?

    var value: String? {
        if mode == HermesApprovalMode.off.rawValue { return Self.title(for: .off) }
        if isYoloOn { return "YOLO" }
        guard let mode else { return nil }
        return HermesApprovalMode(rawValue: mode).map(Self.title(for:)) ?? mode.capitalized
    }

    var isYoloLocked: Bool { isYoloOn && !mayTurnOffYolo }

    var canTurnOffYolo: Bool { isYoloOn && mayTurnOffYolo }

    static func title(for mode: HermesApprovalMode) -> String {
        switch mode {
        case .smart: return String(localized: "Smart")
        case .manual: return String(localized: "Manual")
        case .off: return String(localized: "Off")
        }
    }
}

struct ComposerModelEffortSelection: Equatable, Sendable {
    let model: ModelCatalogOption
    let effort: String?
    let supportedEfforts: [String]?
    let supportsEffort: Bool?
    var sentEffort: String? = nil

    var modelProviderID: String? {
        model.providerID ?? model.id.modelIDProviderPrefix
    }

    var showsEffortControl: Bool {
        ReasoningEffortOption.showsEffortControl(
            supportsReasoningEffort: supportsEffort,
            supportedEfforts: supportedEfforts
        )
    }

    var effortOptions: [ReasoningEffortOption] {
        ReasoningEffortOption.options(forSupportedEfforts: supportedEfforts)
    }

    var staticEffort: ReasoningEffortOption? {
        ReasoningEffortOption.singleOption(forSupportedEfforts: supportedEfforts)
    }

    var committedEffort: String? {
        guard showsEffortControl else { return nil }
        return staticEffort?.id ?? normalizedEffort(effort)
    }

    var effortTitle: String? {
        guard showsEffortControl else { return nil }
        guard let effort = committedEffort else { return String(localized: "Reasoning") }
        let title = ReasoningEffortOption.title(for: effort)
        guard let lowered = loweredEffort else { return title }
        return String(localized: "\(title) · sent as \(ReasoningEffortOption.title(for: lowered))")
    }

    var modelLabel: String {
        ModelDisplayNames.displayLabel(for: model.id, displayName: model.displayName)
    }

    var title: String {
        guard committedEffort != nil, let effortTitle else { return modelLabel }
        return "\(modelLabel) · \(effortTitle)"
    }

    var accessibilityTitle: String {
        guard let effort = committedEffort, let lowered = loweredEffort else { return title }
        let picked = ReasoningEffortOption.title(for: effort), sent = ReasoningEffortOption.title(for: lowered)
        return String(localized: "\(modelLabel), \(picked) effort, sent as \(sent)")
    }

    func replacingEffort(with level: String) -> Self {
        Self(model: model, effort: level, supportedEfforts: supportedEfforts, supportsEffort: supportsEffort)
    }

    private var loweredEffort: String? {
        guard let effort = committedEffort, let sent = normalizedEffort(sentEffort), sent != effort else { return nil }
        return sent
    }

    private func normalizedEffort(_ effort: String?) -> String? {
        guard let effort else { return nil }
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : normalized
    }
}

struct ComposerInlineControlLabel: View {
    static let minimumHeight: CGFloat = 44
    static let horizontalPadding: CGFloat = 6

    let title: String
    let systemImage: String
    var showsChevron = true
    let color: Color
    let controlFont: Font
    let chevronFont: Font

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(controlFont)

            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(controlFont)

            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(chevronFont)
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, Self.horizontalPadding)
        .frame(minHeight: Self.minimumHeight)
        .contentShape(Rectangle())
    }
}

struct ReasoningEffortOption: Identifiable, CaseIterable {
    let id: String
    let title: String

    static let allCases: [ReasoningEffortOption] = [
        ReasoningEffortOption(id: "none", title: String(localized: "None")),
        ReasoningEffortOption(id: "minimal", title: String(localized: "Minimal")),
        ReasoningEffortOption(id: "low", title: String(localized: "Low")),
        ReasoningEffortOption(id: "medium", title: String(localized: "Medium")),
        ReasoningEffortOption(id: "high", title: String(localized: "High")),
        ReasoningEffortOption(id: "xhigh", title: String(localized: "XHigh"))
    ]

    private static let titled = allCases + [
        ReasoningEffortOption(id: "max", title: String(localized: "Max")),
        ReasoningEffortOption(id: "ultra", title: String(localized: "Ultra"))
    ]

    static func title(for effort: String) -> String {
        titled.first(where: { $0.id == effort })?.title
            ?? effort.capitalized
    }

    static func shortTitle(for effort: String) -> String {
        switch effort {
        case "minimal": String(localized: "Min")
        case "medium": String(localized: "Med")
        default: title(for: effort)
        }
    }

    static func options(forSupportedEfforts supportedEfforts: [String]?) -> [ReasoningEffortOption] {
        guard let supportedEfforts, !supportedEfforts.isEmpty else { return allCases }

        var seen = Set<String>()
        return supportedEfforts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .map { id in ReasoningEffortOption(id: id, title: title(for: id)) }
    }

    static func singleOption(forSupportedEfforts supportedEfforts: [String]?) -> ReasoningEffortOption? {
        let options = options(forSupportedEfforts: supportedEfforts)
        return options.count == 1 ? options[0] : nil
    }

    static func showsEffortControl(
        supportsReasoningEffort: Bool?,
        supportedEfforts: [String]?
    ) -> Bool {
        if let supportsReasoningEffort { return supportsReasoningEffort }
        if let supportedEfforts { return !supportedEfforts.isEmpty }
        return true
    }
}
