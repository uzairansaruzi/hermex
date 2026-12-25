import SwiftUI
import UserNotifications

struct SettingsNotificationsPage: View {
    let server: URL
    var offersPluginUpdate = false

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ResponseCompletionNotifications.isEnabledKey) private var isResponseCompletionNotificationsEnabled = false
    @AppStorage(AgentRunLiveActivityPrivacy.showsResponseExcerptsKey) private var showsLiveActivityResponseExcerpts = false
    @State private var notificationPermissionStatus: UNAuthorizationStatus?

    var body: some View {
        HermexPushSettingsPage(server: server, offersPluginUpdate: offersPluginUpdate) {
            Section {
                Toggle(isOn: responseCompletionNotificationBinding) {
                    SettingsLabel(
                        title: String(localized: "Response Complete Alerts"),
                        systemImage: "bell"
                    )
                }

                Toggle(isOn: $showsLiveActivityResponseExcerpts) {
                    SettingsLabel(
                        title: String(localized: "Live Activity Excerpts"),
                        systemImage: "lock"
                    )
                }
            } header: {
                Text("On this iPhone · All servers")
            } appFooter: {
                if notificationPermissionStatus == .denied {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("iOS notifications disabled.")
                        if let settingsURL = URL(string: UIApplication.openNotificationSettingsURLString) {
                            Link("Open Settings", destination: settingsURL)
                        }
                    }
                }
            }
            .id(SettingsTarget.alerts)
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await refreshNotificationPermissionStatus() }
        }
    }

    private var responseCompletionNotificationBinding: Binding<Bool> {
        Binding(
            get: { isResponseCompletionNotificationsEnabled },
            set: { isEnabled in
                if isEnabled {
                    Task {
                        await enableResponseCompletionNotifications()
                    }
                } else {
                    isResponseCompletionNotificationsEnabled = false
                    Task {
                        await refreshNotificationPermissionStatus()
                    }
                }
            }
        )
    }

    private func refreshNotificationPermissionStatus() async {
        let status = await UserNotificationResponseCompletionScheduler().authorizationStatus()
        notificationPermissionStatus = status

        if !status.allowsResponseCompletionNotifications {
            isResponseCompletionNotificationsEnabled = false
        }
    }

    private func enableResponseCompletionNotifications() async {
        notificationPermissionStatus = await ResponseCompletionNotificationService.enable()
    }
}
