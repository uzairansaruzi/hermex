import AppIntents
import SwiftUI
import WidgetKit

struct NewChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewChatControl") {
            NewChatControlButton(url: HermesDeepLink.newChatURL, title: "New Chat", systemImage: "square.and.pencil")
        }
        .displayName("New Chat")
        .description("Opens a new chat.")
    }
}

struct NewChatVoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewChatVoiceControl") {
            NewChatControlButton(url: HermesDeepLink.newChatVoiceURL, title: "New Chat with Voice", systemImage: "mic")
        }
        .displayName("New Chat with Voice")
        .description("Opens a new chat with the mic on.")
    }
}

private struct NewChatControlButton: ControlWidgetTemplate {
    let url: URL?
    let title: LocalizedStringResource
    let systemImage: String

    var body: some ControlWidgetTemplate {
        ControlWidgetButton(action: openIntent) {
            Label(String(localized: title), systemImage: systemImage)
        }
    }

    private var openIntent: OpenURLIntent {
        let intent = OpenURLIntent()
        if let url = HermesDeepLink.fromControl(url) { intent.url = url }
        return intent
    }
}
