import SwiftUI

struct SettingsComposerPage: View {
    @AppStorage(StreamingSendBehavior.storageKey) private var streamingSendBehaviorRawValue = StreamingSendBehavior.steer.rawValue
    @AppStorage(SessionChatPreferences.dismissKeyboardKey) private var dismissKeyboardAfterSend = false
    @AppStorage(SessionChatPreferences.returnSendsKey) private var returnSends = false
    @AppStorage(ComposerSTTProviderPreference.storageKey) private var sttProviderPreferenceRawValue = ComposerSTTProviderPreference.defaultValue.rawValue
    @AppStorage(HermesReplySpeech.enabledKey) private var readRepliesAloud = false
    @AppStorage(SectionVisibilitySettings.chatFilesKey) private var showsChatFilesButton = true
    @AppStorage(SectionVisibilitySettings.chatGitKey) private var showsChatGitControls = true
    @AppStorage(SessionChatPreferences.showsPromptCacheTimerKey) private var showsPromptCacheTimer = false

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

                Toggle(isOn: $dismissKeyboardAfterSend) {
                    SettingsLabel(title: String(localized: "Dismiss keyboard after sending"), systemImage: "keyboard.chevron.compact.down")
                }

                Toggle(isOn: $returnSends) {
                    SettingsLabel(
                        title: String(localized: "Send with Return"),
                        systemImage: "return"
                    )
                }
            }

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

                Toggle(isOn: $readRepliesAloud) {
                    SettingsLabel(title: String(localized: "Read replies aloud"), systemImage: "speaker.wave.2")
                }
            } appFooter: {
                let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                Text("Speaks new replies in Hermes chats. Silent when your \(device) is on silent.")
            }

            Section {
                Toggle(isOn: $showsChatFilesButton) {
                    SettingsLabel(title: String(localized: "Files Button"), systemImage: "folder")
                }

                Toggle(isOn: $showsChatGitControls) {
                    SettingsLabel(title: String(localized: "Git Actions"), systemImage: "arrow.triangle.branch")
                }

                Toggle(isOn: $showsPromptCacheTimer) {
                    SettingsLabel(title: String(localized: "Prompt Cache Timer"), systemImage: "flame")
                }
            }
        }
        .settingsPage(String(localized: "Composer"))
    }
}

struct SettingsChatPage: View {
    @AppStorage(ChatTranscriptDisplaySettings.thinkingAndToolCardsKey) private var thinkingAndToolCards = ThinkingAndToolCards.collapsed
    @AppStorage(ChatTranscriptDisplaySettings.foldsSettledTurnsKey) private var foldsSettledTurns = true
    @AppStorage(SessionChatPreferences.completionPositionKey) private var completionPositionRawValue = SessionChatPreferences.CompletionPosition.latest.rawValue
    @AppStorage(ChatTranscriptDisplaySettings.showsAssistantTurnTimestampsKey) private var showsAssistantTurnTimestamps = ChatTranscriptDisplaySettings.defaultShowsTimestamps
    @AppStorage(ChatTranscriptDisplaySettings.showsResponseSpeedKey) private var showsResponseSpeed = false
    @AppStorage(ChatTranscriptDisplaySettings.rtlChatLayoutEnabledKey) private var rtlChatLayoutEnabled = ChatTranscriptDisplaySettings.rtlChatLayoutDefaultEnabled
    @AppStorage(ChatTranscriptDisplaySettings.hidesAttachmentPathsKey) private var hidesAttachmentPaths = true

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

                Toggle(isOn: $foldsSettledTurns) {
                    SettingsLabel(
                        title: String(localized: "Fold Finished Turns"),
                        systemImage: "rectangle.compress.vertical"
                    )
                }

                Picker(selection: $completionPositionRawValue) {
                    ForEach(SessionChatPreferences.CompletionPosition.allCases, id: \.rawValue) { position in
                        Text(position.title).tag(position.rawValue)
                    }
                } label: {
                    SettingsLabel(title: String(localized: "Position after response completes"), systemImage: "text.alignleft")
                }
            }

            Section {
                Toggle(isOn: $showsAssistantTurnTimestamps) {
                    SettingsLabel(title: String(localized: "Message Timestamps"), systemImage: "clock")
                }

                Toggle(isOn: $showsResponseSpeed) {
                    SettingsLabel(title: String(localized: "Response Speed"), systemImage: "gauge.with.dots.needle.67percent")
                }

                Toggle(isOn: $hidesAttachmentPaths) {
                    SettingsLabel(
                        title: String(localized: "Hide Attachment Paths"),
                        systemImage: "eye.slash",
                        note: String(localized: "The server still receives them.")
                    )
                }
            }

            Section {
                Toggle(isOn: $rtlChatLayoutEnabled) {
                    SettingsLabel(
                        title: String(localized: "Right-to-Left Chat Layout"),
                        systemImage: "text.alignright"
                    )
                }
            }

            ApprovalSummarySettingsSection()
        }
        .settingsPage(String(localized: "Chat"))
    }
}

struct SettingsGeneralPage: View {
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @AppStorage(AppHaptics.streamingPulseIsEnabledKey) private var isStreamingPulseEnabled = false

    var body: some View {
        AppList {
            Section {
                Toggle(isOn: $isHapticsEnabled) {
                    SettingsLabel(title: String(localized: "Haptic Feedback"), systemImage: "iphone.radiowaves.left.and.right")
                }

                if isHapticsEnabled {
                    Toggle(isOn: $isStreamingPulseEnabled) {
                        SettingsLabel(
                            title: String(localized: "Pulse While Streaming"),
                            systemImage: "waveform"
                        )
                    }
                }
            }

            AppLockSection()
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
                SettingsLabel(title: title(for: capability.method), systemImage: capability.method.systemImage)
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

    private func title(for method: AppLockCapability.Method) -> String {
        switch method {
        case .faceID: String(localized: "Require Face ID")
        case .touchID: String(localized: "Require Touch ID")
        case .passcode: String(localized: "Require Passcode")
        }
    }
}
