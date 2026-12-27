import SwiftUI

struct AcknowledgementNotice: Hashable {
    let name: String
    let url: URL

    static func loadAll(bundle: Bundle = .main) -> [AcknowledgementNotice] {
        let urls = bundle.urls(forResourcesWithExtension: "txt", subdirectory: "ThirdPartyNotices") ?? []
        return urls
            .filter { $0.lastPathComponent != "NOTICE.txt" }
            .map { AcknowledgementNotice(name: displayName(for: $0), url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var projectURL: URL? {
        switch name {
        case "Bloub": URL(staticString: "https://github.com/jeremy-prt/bloub")
        case "DM Sans": URL(staticString: "https://github.com/googlefonts/dm-fonts")
        case "Highlightr": URL(staticString: "https://github.com/raspu/Highlightr")
        case "KeychainAccess": URL(staticString: "https://github.com/kishikawakatsumi/KeychainAccess")
        case "LDSwiftEventSource": URL(staticString: "https://github.com/LaunchDarkly/swift-eventsource")
        case "Lora": URL(staticString: "https://github.com/cyrealtype/Lora-Cyrillic")
        case "Lucide icons": URL(staticString: "https://github.com/lucide-icons/lucide")
        case "Open Bot Avatar": URL(staticString: "https://github.com/DominikScholz/open-bot-avatar")
        case "Pele": URL(staticString: "https://github.com/obsidianmd/pele")
        case "Pierre": URL(staticString: "https://github.com/pierrecomputer/pierre")
        case "MarkdownUI": URL(staticString: "https://github.com/gonzalezreal/swift-markdown-ui")
        case "NetworkImage": URL(staticString: "https://github.com/gonzalezreal/NetworkImage")
        case "swift-cmark": URL(staticString: "https://github.com/swiftlang/swift-cmark")
        case "SwiftMath": URL(staticString: "https://github.com/mgriebling/SwiftMath")
        case "T3 Code": URL(staticString: "https://github.com/pingdotgg/t3code")
        default: nil
        }
    }

    private static func displayName(for url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        for suffix in ["-LICENSE", "-COPYING"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        switch name {
        case "DMSans": return "DM Sans"
        case "LucideIcons": return "Lucide icons"
        case "OpenBotAvatar": return "Open Bot Avatar"
        case "T3Code": return "T3 Code"
        default: return name
        }
    }
}

struct SettingsAcknowledgementsPage: View {
    private static let notices = AcknowledgementNotice.loadAll()

    var body: some View {
        AppList {
            ForEach(Self.notices, id: \.url) { notice in
                NavigationLink(notice.name) {
                    AcknowledgementNoticePage(notice: notice)
                }
            }
        }
        .settingsPage(String(localized: "Acknowledgements"))
    }
}

private struct AcknowledgementNoticePage: View {
    let notice: AcknowledgementNotice
    @State private var text: Result<String, any Error>?

    var body: some View {
        Group {
            switch text {
            case .failure:
                ContentUnavailableView(String(localized: "Couldn’t read this notice"), systemImage: "doc.text")
            case .success(let text):
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let projectURL = notice.projectURL {
                            Link((projectURL.host() ?? "") + projectURL.path(), destination: projectURL)
                                .font(AppFont.footnote())
                        }
                        Text(verbatim: text)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            case nil:
                Color.clear
            }
        }
        .themedPageBackground()
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: notice.url) {
            let url = notice.url
            let read = await Task.detached(priority: .userInitiated) {
                Result { try String(contentsOf: url, encoding: .utf8) }
            }.value
            guard !Task.isCancelled else { return }
            text = read
        }
    }
}
