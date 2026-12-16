import SwiftData
import SwiftUI
import UIKit

extension View {
    func settingsPage(_ title: String) -> some View {
        listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct ServerProfileRow: View {
    let profiles: [String]
    let selection: String
    var footer: LocalizedStringKey?
    let onSelect: (String) -> Void

    var body: some View {
        Section {
            if profiles.count > 1 {
                Picker("Profile", selection: Binding(get: { selection }, set: onSelect)) {
                    ForEach(profiles, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .pickerStyle(.menu)
            } else {
                LabeledContent("Profile") { Text(verbatim: selection) }
            }
        } appFooter: {
            if let footer { Text(footer) }
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsSearchHighlight: String?
}

struct SettingsLabel: View {
    @Environment(\.settingsSearchHighlight) private var searchHighlight
    let title: String
    let systemImage: String
    var note: String?

    var body: some View {
        Label {
            if let note {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(note)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
            } else {
                Text(title)
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(searchHighlight == title ? Color(.appText) : Color(.appTextSecondary))
                .background {
                    if searchHighlight == title {
                        Circle().fill(Color(.appAccent).opacity(0.16)).frame(width: 34, height: 34)
                    }
                }
        }
        .fontWeight(searchHighlight == title ? .semibold : nil)
    }
}

struct SettingsExternalLink: View {
    let title: String
    let systemImage: String
    let destination: URL
    var accessibilityLabel: String?

    var body: some View {
        Link(destination: destination) {
            LabeledContent {
                Image(systemName: "arrow.up.forward")
                    .font(AppFont.footnote(weight: .semibold))
                    .foregroundStyle(.appTertiary)
            } label: {
                SettingsLabel(title: title, systemImage: systemImage)
            }
        }
        .foregroundStyle(.appPrimary)
        .accessibilityLabel(accessibilityLabel ?? title)
    }
}

struct ServerAvatarBadge: View {
    let initials: String
    let colorHex: String
    var size: CGFloat = 32

    var body: some View {
        Text(initials)
            .font(AppFont.subheadline(weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .padding(4)
            .foregroundStyle(HeaderLogoColor.prefersDarkForeground(for: colorHex) ? Color.black : Color.white)
            .frame(width: size, height: size)
            .background(HeaderLogoColor.color(for: colorHex), in: Circle())
            .overlay(Circle().strokeBorder(Color(.appText).opacity(0.12), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct SettingsStatusPill: View {
    let label: String
    var tint: Color = Color(.appTextSecondary)

    var body: some View {
        Text(label)
            .font(AppFont.caption(weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(tint.opacity(0.12)))
    }
}

struct SettingsTextFieldRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    @Binding var text: String
    let placeholder: String
    var autocapitalization: TextInputAutocapitalization = .words
    var isSecure = false
    @FocusState private var focused: Bool

    var body: some View {
        let stacked = dynamicTypeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))

        layout {
            Text(title)
                .font(AppFont.callout())
                .accessibilityHidden(true)
                .layoutPriority(1)

            HStack(spacing: 0) {
                Group {
                    if isSecure {
                        SecureField(title, text: $text, prompt: Text(placeholder))
                    } else {
                        TextField(title, text: $text, prompt: Text(placeholder))
                    }
                }
                .focused($focused)
                .font(AppFont.callout())
                .textInputAutocapitalization(autocapitalization)
                .autocorrectionDisabled()
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .frame(maxWidth: .infinity, minHeight: 44)

                if focused && !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.appSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Clear")
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct HeaderLogoColorSettings: View {
    @Binding var selectedHex: String
    let customColor: Binding<Color>

    private var selectedColorName: String {
        HeaderLogoColor.displayName(for: selectedHex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("Header Logo Color")
                    .foregroundStyle(.appPrimary)

                Spacer(minLength: 12)

                Text(selectedColorName)
                    .font(AppFont.caption(weight: .medium))
                    .foregroundStyle(.appSecondary)
            }
            .font(AppFont.subheadline())

            HermesHeaderLogo(selectedColor: HeaderLogoColor.color(for: selectedHex))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.appCanvas), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(.appSeparator), lineWidth: 1))
                .accessibilityHidden(true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach(HeaderLogoColor.presets) { preset in
                    HeaderLogoColorPresetButton(
                        preset: preset,
                        isSelected: HeaderLogoColor.normalizedHex(selectedHex) == preset.hex
                    ) {
                        selectedHex = preset.hex
                    }
                }
            }

            ColorPicker("Custom", selection: customColor, supportsOpacity: false)
                .font(AppFont.subheadline())
        }
    }
}

private struct HeaderLogoColorPresetButton: View {
    let preset: HeaderLogoColorPreset
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(preset.color)
                    .overlay(Circle().stroke(Color(.appText).opacity(0.18), lineWidth: 1))

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(AppFont.caption(weight: .bold))
                        .foregroundStyle(HeaderLogoColor.prefersDarkForeground(for: preset.hex) ? Color.black : Color.white)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 34, height: 34)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(preset.name) header logo color"))
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityHint("Updates the Sessions header logo color.")
    }
}

struct MainPageSettingsSection: View {
    let includesWebuiEntries: Bool

    @AppStorage(SectionVisibilitySettings.tasksKey) private var showsTasks = true
    @AppStorage(SectionVisibilitySettings.kanbanKey) private var showsKanban = true
    @AppStorage(SectionVisibilitySettings.skillsKey) private var showsSkills = true
    @AppStorage(SectionVisibilitySettings.memoryKey) private var showsMemory = true
    @AppStorage(SectionVisibilitySettings.insightsKey) private var showsInsights = true
    @AppStorage(SectionVisibilitySettings.activeProfileKey) private var showsActiveProfile = true
    @AppStorage(SectionVisibilitySettings.projectsKey) private var showsProjects = true
    @AppStorage(BotModeGate.isEnabledKey) private var isBotModeEnabled = false

    var body: some View {
        Section {
            Toggle(isOn: $showsTasks) {
                SettingsLabel(title: String(localized: "Tasks"), systemImage: "calendar.badge.clock")
            }

            Toggle(isOn: $showsKanban) {
                SettingsLabel(title: String(localized: "Kanban"), systemImage: "rectangle.split.3x1")
            }

            Toggle(isOn: $showsSkills) {
                SettingsLabel(title: String(localized: "Skills"), systemImage: "hammer")
            }

            Toggle(isOn: $showsMemory) {
                SettingsLabel(title: String(localized: "Memory"), systemImage: "brain")
            }

            Toggle(isOn: $showsInsights) {
                SettingsLabel(title: String(localized: "Usage"), systemImage: "chart.bar")
            }

            if includesWebuiEntries {
                Toggle(isOn: $showsActiveProfile) {
                    SettingsLabel(title: String(localized: "Active Profile"), systemImage: "person.crop.circle")
                }
            }

            Toggle(isOn: $showsProjects) {
                SettingsLabel(title: String(localized: "Projects"), systemImage: "folder.badge.gearshape")
            }

            if includesWebuiEntries {
                Toggle(isOn: $isBotModeEnabled) {
                    SettingsLabel(
                        title: String(localized: "Bot Mode (beta)"),
                        systemImage: "cpu"
                    )
                }
            }
        } header: {
            Text("Main Page")
        }
    }
}

struct HermesCliSessionsToggle: View {
    @AppStorage private var showsCliSessions: Bool

    init(server: URL) {
        _showsCliSessions = AppStorage(wrappedValue: true, SessionRowDisplaySettings.showCliSessionsKey(for: server))
    }

    var body: some View {
        Toggle(isOn: $showsCliSessions) {
            SettingsLabel(title: String(localized: "CLI and Messaging Sessions"), systemImage: "terminal")
        }
    }
}

struct CronSessionsToggle: View {
    @AppStorage(SessionRowDisplaySettings.showCronSessionsKey) private var showsCronSessions = true

    var body: some View {
        Toggle(isOn: $showsCronSessions) {
            SettingsLabel(title: String(localized: "Cron Sessions"), systemImage: "clock.arrow.2.circlepath")
        }
    }
}

struct SessionRowDisplayToggles: View {
    @AppStorage(SessionRowDisplaySettings.showMessageCountKey) private var showsSessionMessageCount = true
    @AppStorage(SessionRowDisplaySettings.showWorkspaceKey) private var showsSessionWorkspace = true

    var body: some View {
        Toggle(isOn: $showsSessionMessageCount) {
            SettingsLabel(title: String(localized: "Message Count"), systemImage: "number")
        }

        Toggle(isOn: $showsSessionWorkspace) {
            SettingsLabel(title: String(localized: "Workspace"), systemImage: "folder")
        }
    }
}

struct OfflineDataSection: View {
    let server: URL

    @Environment(\.modelContext) private var modelContext
    @State private var isConfirming = false
    @State private var isClearing = false
    @State private var statusMessage: String?

    var body: some View {
        Section {
            Button(role: .destructive) {
                isConfirming = true
            } label: {
                if isClearing {
                    ProgressView()
                } else {
                    Text("Clear Offline Cache")
                }
            }
            .disabled(isClearing)
            .alert("Clear this server's cache?", isPresented: $isConfirming) {
                Button("Cancel", role: .cancel) {}
                Button("Clear Cache", role: .destructive) {
                    Task { await clearTapped() }
                }
            } message: {
                Text("This server's cached sessions and messages will be deleted. Other servers and online server data are not affected.")
            }
        } header: {
            Text("Offline Data")
        } appFooter: {
            if let statusMessage {
                Text(statusMessage)
            }
        }
    }

    private func clearTapped() async {
        guard !isClearing else { return }
        isClearing = true
        do {
            try await Self.clear(server: server, in: modelContext)
            statusMessage = String(localized: "This server's offline cache was cleared.")
        } catch {
            statusMessage = String(localized: "Could not clear offline cache.")
        }
        isClearing = false
    }

    @MainActor
    static func clear(
        server: URL,
        in context: ModelContext,
        history: BotHistoryCache = .shared,
        roster: BotRosterCache = .shared
    ) async throws {
        try CacheStore.clearCache(for: server, in: context)
        try await history.remove(server: server)
        await roster.remove(server: server)
    }
}
