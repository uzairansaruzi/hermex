import SwiftUI

struct ChatOutputsView: View {
    let chat: ChatViewModel
    let files: HermesWorkspaceFileClient
    let namespace: String
    let navigation: ChatOutputNavigation
    let onAPIError: (Error) -> Void
    let loadEarlier: () async -> Bool
    let showInChat: (ChatOutputs.Item) -> Void

    private struct SnapshotID: Equatable {
        let revision: Int
        let streamingAssistantID: String?
        let outcome: TranscriptTurnRunOutcome?
        let completedTools: [ToolCall]
        let liveSelection: String?
        let pageID: ObjectIdentifier?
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
            ImageLightboxPager(gallery: gallery) { output, page in
                TranscriptMediaImageLightbox(
                    server: files.context.server, files: files, item: output.preview, page: page, onAPIError: onAPIError
                )
            }
        }
        .sheet(item: $openedFile) { output in
            if output.reference.isVideoCandidate {
                TranscriptMediaPreviewView(
                    server: files.context.server, files: files, openMedia: { path in
                        guard isCurrent else { throw BotFailure.stale }
                        return try chat.hermesMediaFile(path: path)
                    },
                    item: output.preview, onAPIError: onAPIError
                )
            } else {
                BotArtifactPreview(reference: output.reference, downloadOriginal: {
                    guard isCurrent else { throw BotFailure.stale }
                    let file = try await files.mediaExportFile(path: output.reference.rawReference, name: output.name)
                    guard isCurrent else { throw CancellationError() }
                    return file
                }) {
                    guard isCurrent else { throw BotFailure.stale }
                    return try await files.mediaData(path: output.reference.rawReference)
                }
            }
        }
    }

    private func contents(_ outputs: ChatOutputs) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !outputs.images.isEmpty {
                    Text("Images").font(AppFont.headline()).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                        ForEach(outputs.images) { item in
                            outputButton(item) {
                                ChatOutputThumbnail(reference: item.reference, chat: chat, namespace: namespace)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                if !outputs.files.isEmpty {
                    Text("Files").font(AppFont.headline()).accessibilityAddTraits(.isHeader)
                    LazyVStack(spacing: 0) {
                        ForEach(outputs.files) { item in
                            outputButton(item) { fileLabel(item) }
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

    private func outputButton(_ item: ChatOutputs.Item, @ContentBuilder label: () -> some View) -> some View {
        let reveal = { revealOutput(at: item.id) }
        return Button { open(item) } label: { label() }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: item.displayPath))
            .accessibilityValue(Text(item.kind))
            .accessibilityAction(named: "Show in Chat", reveal)
            .contextMenu {
                Button("Show in Chat", systemImage: "bubble.left", action: reveal)
            }
    }

    private func fileLabel(_ item: ChatOutputs.Item) -> some View {
        HStack(spacing: 12) {
            FileIcon.resolve(item.name).image
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name)
                    .font(AppFont.body())
                    .foregroundStyle(.appPrimary)
                if let folder = item.folder {
                    Text(verbatim: folder)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                }
            }
            .lineLimit(2)
            .truncationMode(.middle)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(AppFont.footnote(weight: .semibold))
                .foregroundStyle(.appTertiary)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .contentShape(.rect)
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
        if item.reference.opensInImageLightbox, let outputs = snapshot?.outputs {
            gallery = ImageLightboxGallery(tapped: item, siblings: outputs.images, isImage: \.reference.opensInImageLightbox)
        } else {
            openedFile = item
        }
    }

    private var isCurrent: Bool {
        !chat.isViewingCachedData && chat.hermesWorkspace == files.context && chat.hermesAttachmentCacheNamespace == namespace
    }

    private func revealOutput(at path: String) {
        guard isCurrent else { return }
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
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(.appSecondary)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect)
            .loadsOnceVisible(id: key) { admitted = $0 }
            .task(id: TranscriptMediaImageLoadID(key: admitted, attach: generation)) {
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
