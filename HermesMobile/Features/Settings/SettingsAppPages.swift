import SwiftUI

struct SettingsComposerPage: View {
    @AppStorage(StreamingSendBehavior.storageKey) private var streamingSendBehaviorRawValue = StreamingSendBehavior.steer.rawValue
    @AppStorage(ComposerSTTProviderPreference.storageKey) private var sttProviderPreferenceRawValue = ComposerSTTProviderPreference.defaultValue.rawValue

    var body: some View {
        AppList {
            Section {
                Picker(selection: $streamingSendBehaviorRawValue) {
                    ForEach(StreamingSendBehavior.allCases) { behavior in
                        Text(behavior.settingsDescription).tag(behavior.rawValue)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Send While Responding"),
                        systemImage: "arrow.up.message",
                        note: String(localized: "Long-press Send to choose for one message.")
                    )
                }

                SettingsToggle(SessionChatPreferences.dismissKeyboardKey, default: false,
                               "Dismiss keyboard after sending", systemImage: "keyboard.chevron.compact.down")
                SettingsToggle(SessionChatPreferences.returnSendsKey, default: false, "Send with Return", systemImage: "return")
            }
            .id(SettingsTarget.sending)

            Section {
                Picker(selection: $sttProviderPreferenceRawValue) {
                    ForEach(ComposerSTTProviderPreference.allCases) { preference in
                        Text(preference.title).tag(preference.rawValue)
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Dictation Provider"),
                        systemImage: "mic"
                    )
                }

                SettingsToggle(HermesReplySpeech.enabledKey, default: false, "Read replies aloud", systemImage: "speaker.wave.2")
            }
            .id(SettingsTarget.dictation)

            Section {
                SettingsToggle(SectionVisibilitySettings.chatFilesKey, default: true, "Files Button", systemImage: "folder")
                SettingsToggle(SectionVisibilitySettings.chatGitKey, default: true, "Git Actions", systemImage: "arrow.triangle.branch")
                SettingsToggle(SessionChatPreferences.showsPromptCacheTimerKey, default: false, "Prompt Cache Timer", systemImage: "flame")
            }
            .id(SettingsTarget.controls)
        }
        .settingsPage(String(localized: "Composer"))
    }
}

struct SettingsChatPage: View {
    @AppStorage(ChatTranscriptDisplaySettings.thinkingAndToolCardsKey) private var thinkingAndToolCards = ThinkingAndToolCards.collapsed
    @AppStorage(SessionChatPreferences.completionPositionKey) private var completionPosition = SessionChatPreferences.CompletionPosition.latest

    var body: some View {
        AppList {
            Section {
                Picker(selection: $thinkingAndToolCards) {
                    ForEach(ThinkingAndToolCards.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    SettingsLabel(title: String(localized: "Thinking & Tools"), systemImage: "brain.head.profile")
                }

                SettingsToggle(ChatTranscriptDisplaySettings.foldsSettledTurnsKey, default: true,
                               "Fold Finished Turns", systemImage: "rectangle.compress.vertical")

                Picker(selection: $completionPosition) {
                    ForEach(SessionChatPreferences.CompletionPosition.allCases, id: \.self) { position in
                        Text(position.title).tag(position)
                    }
                } label: {
                    SettingsLabel(title: String(localized: "Position after response completes"), systemImage: "text.alignleft")
                }
            }
            .id(SettingsTarget.thinking)

            Section {
                SettingsToggle(ChatTranscriptDisplaySettings.showsAssistantTurnTimestampsKey, default: ChatTranscriptDisplaySettings.defaultShowsTimestamps,
                               "Message Timestamps", systemImage: "clock")
                SettingsToggle(ChatTranscriptDisplaySettings.showsResponseSpeedKey, default: false,
                               "Response Speed", systemImage: "gauge.with.dots.needle.67percent")
                SettingsToggle(ChatTranscriptDisplaySettings.hidesAttachmentPathsKey, default: true,
                               "Hide Attachment Paths", systemImage: "eye.slash", note: "The server still receives them.")
            }
            .id(SettingsTarget.messages)

            Section {
                SettingsToggle(ChatTranscriptDisplaySettings.rtlChatLayoutEnabledKey, default: ChatTranscriptDisplaySettings.rtlChatLayoutDefaultEnabled,
                               "Right-to-Left Chat Layout", systemImage: "text.alignright")
            }
            .id(SettingsTarget.readingDirection)

            ApprovalSummarySettingsSection()
                .id(SettingsTarget.approvals)
        }
        .settingsPage(String(localized: "Chat"))
    }
}

struct SettingsGeneralPage: View {
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

    var body: some View {
        AppList {
            Section {
                Toggle(isOn: $isHapticsEnabled) {
                    SettingsLabel(title: String(localized: "Haptic Feedback"), systemImage: "iphone.radiowaves.left.and.right")
                }

                if isHapticsEnabled {
                    SettingsToggle(AppHaptics.streamingPulseIsEnabledKey, default: false, "Pulse While Streaming", systemImage: "waveform")
                }
            }
            .id(SettingsTarget.haptics)

            AppLockSection()
                .id(SettingsTarget.privacy)
        }
        .settingsPage(String(localized: "General"))
    }
}

private struct AppLockSection: View {
    @Environment(\.scenePhase) private var scenePhase
    private let lock = AppLock.shared

    var body: some View {
        let capability = lock.capability

        Section {
            Toggle(isOn: Binding(get: { lock.isEnabled }, set: { isOn in Task { await lock.setEnabled(isOn) } })) {
                SettingsLabel(title: String(localized: capability.method.settingsTitle), systemImage: capability.method.systemImage)
            }
            .disabled(lock.isAuthenticating || (!capability.hasPasscode && !lock.isEnabled))
            .onAppear { lock.refreshCapability() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { lock.refreshCapability() }
            }
        } header: {
            Text("Privacy")
        } appFooter: {
            Text(capability.hasPasscode
                ? String(localized: "Notifications, Live Activities and sharing still show content.")
                : String(localized: "Set a passcode in iOS Settings to use this."))
        }
    }
}

extension AppLockCapability.Method {
    var settingsTitle: LocalizedStringResource {
        switch self {
        case .faceID: "Require Face ID"
        case .touchID: "Require Touch ID"
        case .passcode: "Require Passcode"
        }
    }
}
