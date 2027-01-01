import SwiftUI

struct ChatOutputsView: View {
    let chat: ChatViewModel
    let files: HermesWorkspaceFileClient
    let namespace: String
    let navigation: ChatOutputNavigation
    let loadEarlier: () async -> Bool
    let showInChat: (ChatOutputs.Item) -> Void
    let onMention: ((WorkspaceFileMention) -> Void)?

    private struct SnapshotID: Equatable {
        let revision: Int
        let streamingAssistantID: String?
        let outcome: TranscriptTurnRunOutcome?
        let completedTools: [ToolCall]
        let liveSelection: String?
        let pageID: ObjectIdentifier?
    }

    private struct MentionScope: Equatable {
        let workspace: String
        let generation: Int
    }

    private var snapshotID: SnapshotID {
        let streamingID = chat.streamingAssistantMessageID
        return SnapshotID(revision: chat.transcriptRevision, streamingAssistantID: streamingID,
                          outcome: chat.latestRunOutcome, completedTools: chat.liveToolCalls.filter(ChatOutputs.isOutputCandidate),
                          liveSelection: streamingID == nil ? nil : pendingReveal, pageID: navigation.page?.id)
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var snapshot: (id: SnapshotID, outputs: ChatOutputs)?
    @State private var pendingReveal: String?
    @State private var requestsEarlier = false
    @State private var earlierFailed = false
    @State private var gallery: ImageLightboxGallery<ChatOutputs.Item>?
    @State private var openedFile: ChatOutputs.Item?
    @State private var mentionScope: MentionScope?
    @State private var mentionRequest: FileMentionRequest?

    var body: some View {
        VStack(spacing: 0) {
            if let outputs = snapshot?.outputs {
                if outputs.images.isEmpty && outputs.files.isEmpty {
                    ContentUnavailableView("No files in this chat", systemImage: "folder")
                    footer.padding(.horizontal)
                } else {
                    contents(outputs)
                }
            } else {
                Text("Loading files...")
                    .foregroundStyle(.appSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.appGroupedCanvas))
        .task(id: snapshotID) { await refresh() }
        .task(id: requestedMentionScope) {
            guard let scope = requestedMentionScope else {
                mentionScope = nil
                return
            }
            let allowed = (try? await files.allowsWorkspaceSearch()) == true
            guard !Task.isCancelled, requestedMentionScope == scope else { return }
            mentionScope = allowed ? scope : nil
        }
        .modifier(confirmsMention(on: .list))
        .onChange(of: chat.attachmentLoadKey) { mentionRequest = nil }
        .task(id: requestsEarlier) {
            guard requestsEarlier, isCurrent, !Task.isCancelled else { return }
            let loaded = await loadEarlier()
            guard !Task.isCancelled, isCurrent else { return }
            earlierFailed = !loaded && chat.hasOlderMessages
            requestsEarlier = false
        }
        .onDisappear {
            requestsEarlier = false
            pendingReveal = nil
        }
        .fullScreenCover(item: $gallery) { gallery in
            ImageLightboxPager(gallery: gallery, onPageChange: { mentionRequest = nil }) { output, page in
                TranscriptMediaImageLightbox(
                    server: files.context.server, files: files, item: output.preview, page: page,
                    onMention: mentionAction(for: output, on: .gallery)
                )
            }
            .modifier(confirmsMention(on: .gallery))
            .preserveNavigationOnResize()
        }
        .sheet(item: $openedFile) { output in
            Group {
                if output.reference.isVideoCandidate {
                    TranscriptMediaPreviewView(
                        server: files.context.server, files: files, openMedia: { path in
                            guard isCurrent else { throw BotFailure.stale }
                            return try chat.hermesMediaFile(path: path)
                        },
                        item: output.preview,
                        onMention: mentionAction(for: output, on: .file)
                    )
                    .preserveNavigationOnResize()
                } else {
                    BotArtifactPreview(reference: output.reference, onMention: mentionAction(for: output, on: .file), downloadOriginal: {
                        guard isCurrent else { throw BotFailure.stale }
                        let file = try await files.mediaExportFile(path: output.reference.rawReference, name: output.name)
                        guard isCurrent else { throw CancellationError() }
                        return file
                    }) {
                        guard isCurrent else { throw BotFailure.stale }
                        return try await files.mediaData(path: output.reference.rawReference)
                    }
                    .preserveNavigationOnResize()
                }
            }
            .modifier(confirmsMention(on: .file))
        }
    }

    private func contents(_ outputs: ChatOutputs) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !outputs.images.isEmpty {
                    let folder = sharedFolder(of: outputs.images)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Images")
                            .font(AppFont.headline())
                            .accessibilityAddTraits(.isHeader)
                            .layoutPriority(1)
                        if let folder {
                            Text(verbatim: folder)
                                .font(AppFont.footnote())
                                .foregroundStyle(.appSecondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    let tiled = outputs.images.count > 1 || dynamicTypeSize >= .xxLarge
                    let columns = tiled && !dynamicTypeSize.isAccessibilitySize
                        ? GridItem(.adaptive(minimum: 146), spacing: 10) : GridItem(.flexible())
                    LazyVGrid(columns: [columns], alignment: .leading, spacing: 10) {
                        ForEach(outputs.images) { item in
                            outputRow(item, tiled: tiled, sharedFolder: folder)
                                .background(Color(.appGroupedSurface), in: .rect(cornerRadius: 18))
                        }
                    }
                    .padding(.bottom, 4)
                }
                if !outputs.files.isEmpty {
                    Text("Files").font(AppFont.headline()).accessibilityAddTraits(.isHeader)
                    LazyVStack(spacing: 0) {
                        ForEach(outputs.files) { item in
                            outputRow(item)
                                .overlay(alignment: .bottom) {
                                    if item.id != outputs.files.last?.id { Divider().padding(.leading, 52) }
                                }
                        }
                    }
                    .background(Color(.appGroupedSurface), in: .rect(cornerRadius: 18))
                }
                footer
            }
            .padding()
        }
        .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.workspace)
    }

    private func sharedFolder(of images: [ChatOutputs.Item]) -> String? {
        guard images.count > 1, let folder = images.first?.folder else { return nil }
        return images.dropFirst().allSatisfy { $0.folder == folder } ? folder : nil
    }

    private func outputRow(_ item: ChatOutputs.Item, tiled: Bool = false, sharedFolder: String? = nil) -> some View {
        let layout = tiled
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 12))
        return Button { open(item) } label: {
            layout {
                if item.reference.isRasterImageCandidate {
                    ChatOutputThumbnail(reference: item.reference, chat: chat, namespace: namespace)
                        .frame(maxHeight: 210)
                        .frame(width: tiled ? nil : 108)
                        .padding(.trailing, tiled ? 8 : 0)
                } else {
                    FileIcon.resolve(item.name).image
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                }
                fileLabel(item, tiled: tiled, sharedFolder: sharedFolder)
                    .padding(.trailing, 54)
                    .padding(.vertical, tiled ? 6 : 0)
                    .frame(minHeight: tiled ? 52 : 32)
            }
            .padding(.leading, tiled ? 8 : 16)
            .padding(.top, tiled ? 8 : 12)
            .padding(.bottom, tiled ? 2 : 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: item.displayPath))
        .accessibilityValue(Text(item.kind))
        .contextMenu {
            if let mention = mentionAction(for: item, on: .list) {
                Button("Mention in Chat", systemImage: "at", action: mention)
            }
            Button("Show in Chat", systemImage: "text.bubble") { revealOutput(at: item.id) }
        }
        .overlay(alignment: tiled ? .bottomTrailing : .trailing) {
            revealButton(item)
                .padding(.trailing, tiled ? 4 : 8)
                .padding(.bottom, tiled ? 6 : 0)
        }
        .accessibilityElement(children: .contain)
    }

    private func revealButton(_ item: ChatOutputs.Item) -> some View {
        Button { revealOutput(at: item.id) } label: {
            Label("Show in Chat", systemImage: "text.bubble")
                .labelStyle(.iconOnly)
                .font(AppFont.subheadline(weight: .medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.appPrimary)
                .frame(width: 34, height: 34)
                .background(Color(.appFillTertiary), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.chatTactile(.icon))
        .accessibilityValue(Text(verbatim: item.displayPath))
    }

    private func fileLabel(_ item: ChatOutputs.Item, tiled: Bool, sharedFolder: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: item.name)
                .font(tiled ? AppFont.subheadline(weight: .medium) : AppFont.body(weight: .medium))
                .foregroundStyle(.appPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : (tiled ? 2 : 3))
            if sharedFolder == nil, let folder = item.folder {
                Text(verbatim: folder)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, tiled ? 4 : 0)
        .truncationMode(.middle)
        .multilineTextAlignment(.leading)
    }

    @ContentBuilder private var footer: some View {
        if chat.hasOlderMessages {
            let loading = requestsEarlier || chat.isLoadingOlderMessages
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(earlierFailed ? "Could Not Load Messages" : "From loaded messages")
                    .foregroundStyle(.appSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    requestsEarlier = true
                } label: {
                    Text(loading ? "Loading older messages" : earlierFailed ? "Try Again" : "Load earlier")
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .disabled(loading)
            }
            .font(AppFont.footnote())
        }
    }

    private func open(_ item: ChatOutputs.Item) {
        guard isCurrent else { return }
        pendingReveal = nil
        mentionRequest = nil
        if item.reference.opensInImageLightbox, let outputs = snapshot?.outputs {
            gallery = ImageLightboxGallery(tapped: item, siblings: outputs.images, isImage: \.reference.opensInImageLightbox)
        } else {
            openedFile = item
        }
    }

    private var isCurrent: Bool {
        !chat.isViewingCachedData && chat.hermesWorkspace == files.context && chat.hermesAttachmentCacheNamespace == namespace
    }

    private var requestedMentionScope: MentionScope? {
        guard onMention != nil, isCurrent, snapshot?.outputs.offersMention == true,
              let generation = chat.attachmentLoadKey else { return nil }
        return MentionScope(workspace: files.scope, generation: generation)
    }

    private func mentionAction(for item: ChatOutputs.Item, on surface: FileMentionRequest.Surface) -> (() -> Void)? {
        guard let onMention, let mention = item.mention, let scope = mentionScope,
              scope == requestedMentionScope else { return nil }
        return {
            guard requestedMentionScope == scope else { return }
            pendingReveal = nil
            guard mentionRequest?.item != item else { return }
            mentionRequest = FileMentionRequest(item: item, surface: surface, generation: scope.generation,
                                                insert: { onMention(mention) })
        }
    }

    private func confirmsMention(on surface: FileMentionRequest.Surface) -> FileMentionConfirmation {
        FileMentionConfirmation(request: $mentionRequest, surface: surface) { request in
            guard onMention != nil, let mention = request.item.mention, isCurrent else { throw CancellationError() }
            let confirmation: Result<Void, Error>
            do { confirmation = .success(try await files.confirmMention(mention)) } catch { confirmation = .failure(error) }
            guard !Task.isCancelled, mentionRequest == request, isCurrent,
                  chat.attachmentLoadKey == request.generation else { throw CancellationError() }
            try confirmation.get()
            request.insert()
        }
    }

    private func revealOutput(at path: String) {
        guard isCurrent else { return }
        mentionRequest = nil
        guard let snapshot, snapshot.id == snapshotID, snapshot.id.streamingAssistantID == nil else {
            pendingReveal = path
            return
        }
        if let item = snapshot.outputs.item(at: path) { showInChat(item) }
    }

    private func refresh() async {
        guard isCurrent, !Task.isCancelled else { return }
        let source = snapshotID
        guard let result = try? await ChatOutputs.build(
            messages: chat.displayedTranscriptMessages, toolGroups: chat.completedToolCallGroups,
            workspaceRoot: files.context.cwd, streamingAssistantID: source.streamingAssistantID,
            liveTools: .init(anchorID: chat.toolCallAnchorMessageID, calls: chat.liveToolCalls, segments: chat.liveActivitySegments),
            page: navigation.page
        ), !Task.isCancelled, isCurrent, source == snapshotID else { return }
        snapshot = (source, result)
        if let pendingReveal {
            self.pendingReveal = nil
            if let item = result.item(at: pendingReveal) { showInChat(item) }
        }
    }
}

private struct FileMentionRequest: Equatable {
    enum Surface { case list, gallery, file }

    let id = UUID()
    let item: ChatOutputs.Item
    let surface: Surface
    let generation: Int
    let insert: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

private struct FileMentionConfirmation: ViewModifier {
    @Binding var request: FileMentionRequest?
    let surface: FileMentionRequest.Surface
    let confirm: (FileMentionRequest) async throws -> Void
    @State private var failure: String?

    private var pending: FileMentionRequest? { request?.surface == surface ? request : nil }

    func body(content: Content) -> some View {
        content
            .task(id: pending?.id) {
                guard let pending else { return }
                do {
                    try await confirm(pending)
                } catch {
                    guard request == pending else { return }
                    if !(error is CancellationError) { failure = error.localizedDescription }
                }
                if request == pending { request = nil }
            }
            .onDisappear { if pending != nil { request = nil } }
            .messageAlert("Could Not Load File", message: $failure)
    }
}

private extension ChatOutputs.Item {
    var preview: TranscriptMediaPreviewItem {
        TranscriptMediaPreviewItem(reference: reference, displayPath: displayPath)
    }
}

private struct ChatOutputThumbnail: View {
    let reference: TranscriptMediaReference
    let chat: ChatViewModel
    let namespace: String

    @State private var admitted: TranscriptMediaImageCacheKey?
    @State private var image: UIImage?

    var body: some View {
        let key = TranscriptMediaImageCacheKey(namespace: namespace, reference: reference)
        let generation = chat.attachmentLoadKey
        Color(.appFillTertiary)
            .aspectRatio(1.6, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.appSecondary)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect)
            .loadsOnceVisible(id: key) { admitted = $0 }
            .task(id: TranscriptMediaLoadID(key: admitted, attach: generation)) {
                guard admitted == key, image == nil, let generation else { return }
                let loaded = await TranscriptImageCache.shared.image(forKey: key.cacheKey, generation: generation) {
                    try await chat.transcriptMediaThumbnail(for: reference, expectedHermesNamespace: namespace)
                }
                guard !Task.isCancelled, chat.attachmentLoadKey == generation,
                      chat.hermesAttachmentCacheNamespace == namespace else { return }
                image = loaded
            }
    }
}
