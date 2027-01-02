import SwiftUI

struct AgentMarketView: View {
    @State private var model: AgentMarketModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let server: URL
    private let connection: BotConnection
    private let onAdded: () -> Void
    private let onOpen: (String) -> Void

    init(server: URL, connection: BotConnection, onAdded: @escaping () -> Void, onOpen: @escaping (String) -> Void) {
        self.server = server
        self.connection = connection
        self.onAdded = onAdded
        self.onOpen = onOpen
        _model = State(initialValue: AgentMarketModel(client: HermesAgentsClient(
            http: HermesConnections.shared.connection(for: connection, server: server))))
    }

    var body: some View {
        NavigationStack {
            content
                .themedPageBackground()
                .navigationTitle("Agents")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
                .navigationDestination(for: String.self) { id in
                    if let agent = model.agent(id) {
                        AgentPage(agent: agent, model: model, server: server, connection: connection, onAdded: onAdded) {
                            onOpen($0)
                            dismiss()
                        }
                    }
                }
        }
        .interactiveDismissDisabled(model.activity != nil)
        .task { await model.load() }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .hostTooOld:
            ContentUnavailableView("Update Hermes to Browse Agents", systemImage: "arrow.down.circle")
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Load Agents", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
        case .loaded:
            gallery
        }
    }

    private var gallery: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                AppFilterStrip(options: [nil] + model.categories, selection: model.category,
                               title: { $0.map(Self.title) ?? String(localized: "All") }, pick: { model.category = $0 })
                    .scrollClipDisabled()
                ForEach(model.removed) { RemovedAgentNotice(agent: $0) }
                if model.shown.isEmpty {
                    ContentUnavailableView("No Matches", systemImage: "square.grid.2x2")
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(model.shown) { agent in
                        NavigationLink(value: agent.id) {
                            AgentTile(agent: agent, isAdded: model.copy(of: agent) != nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search agents"))
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await model.load() }
    }

    private var columns: [GridItem] {
        [dynamicTypeSize.isAccessibilitySize ? GridItem(.flexible(), alignment: .top)
            : GridItem(.adaptive(minimum: 150), spacing: 14, alignment: .top)]
    }

    private static func title(of category: String) -> String {
        switch category {
        case "coaching": String(localized: "Coaching")
        case "engineering": String(localized: "Engineering")
        case "everyday": String(localized: "Everyday")
        case "learning": String(localized: "Learning")
        case "operations": String(localized: "Operations")
        case "product": String(localized: "Product")
        case "research": String(localized: "Research")
        case "work": String(localized: "Work")
        default: category.capitalized
        }
    }
}

private struct AgentTile: View {
    let agent: HermesAgent
    let isAdded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PluginCatalogImage(url: agent.image, fallback: agent.title, size: nil, cornerRadius: 16, aspectRatio: 4 / 3)
                .padding(.bottom, 2)
            Text(verbatim: agent.title).font(AppFont.subheadline(weight: .semibold)).lineLimit(2)
            Text(verbatim: agent.summary).font(AppFont.footnote()).foregroundStyle(.appSecondary).lineLimit(2)
            if isAdded {
                Text("Added").font(AppFont.footnote(weight: .medium)).foregroundStyle(.appSecondary)
            }
        }
        .multilineTextAlignment(.leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct RemovedAgentNotice: View {
    let agent: HermesAddedAgent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("Hermes removed \(agent.title) from the marketplace").font(AppFont.subheadline(weight: .semibold))
                if let reason = agent.removalReason?.nonEmpty { Text(verbatim: reason).font(AppFont.footnote()) }
                if agent.hasPausedTasks { Text("Its Tasks are paused.").font(AppFont.footnote()) }
            }
        } icon: {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.appSurface), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}
