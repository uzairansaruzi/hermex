import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TranscriptMediaPreviewItem: Identifiable, Equatable {
    let reference: TranscriptMediaReference
    var name: String? = nil

    var id: String {
        reference.id
    }
}

extension EnvironmentValues {
    var chatWorkspaceRoot: String? {
        get { self[ChatWorkspaceRootKey.self] }
        set { self[ChatWorkspaceRootKey.self] = newValue }
    }

    var resolvesBareMediaPaths: Bool {
        get { self[BareMediaPathsKey.self] }
        set { self[BareMediaPathsKey.self] = newValue }
    }

    var previewsHermesDocuments: Bool {
        get { self[HermesDocumentPreviewKey.self] }
        set { self[HermesDocumentPreviewKey.self] = newValue }
    }
}

private struct ChatWorkspaceRootKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct BareMediaPathsKey: EnvironmentKey {
    static let defaultValue = false
}

private struct HermesDocumentPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

struct TranscriptMediaContentView: View {
    let segments: [TranscriptMediaSegment]
    let cacheNamespace: String
    let loadMediaImage: TranscriptMediaImageLoader?
    let loadMediaData: ((TranscriptMediaReference) async -> Data?)?
    let onPreviewMedia: ((TranscriptMediaReference) -> Void)?
    let isStreaming: Bool
    @Environment(\.previewsHermesDocuments) private var previewsHermesDocuments

    init(
        segments: [TranscriptMediaSegment],
        cacheNamespace: String,
        loadMediaImage: TranscriptMediaImageLoader?,
        loadMediaData: ((TranscriptMediaReference) async -> Data?)?,
        onPreviewMedia: ((TranscriptMediaReference) -> Void)?,
        isStreaming: Bool = false
    ) {
        self.segments = segments
        self.cacheNamespace = cacheNamespace
        self.loadMediaImage = loadMediaImage
        self.loadMediaData = loadMediaData
        self.onPreviewMedia = onPreviewMedia
        self.isStreaming = isStreaming
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case let .text(text):
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MarkdownRenderer(content: text, isStreaming: isStreaming)
                    }
                case let .media(reference):
                    let thumbnail = TranscriptMediaThumbnailView(
                        reference: reference,
                        cacheNamespace: cacheNamespace,
                        loadMediaImage: loadMediaImage,
                        loadMediaData: loadMediaData,
                        onPreviewMedia: onPreviewMedia,
                        isStreaming: isStreaming
                    )
                    if previewsHermesDocuments
                        && (reference.isHermesDocumentCandidate || reference.isHTMLReportCandidate)
                        && onPreviewMedia != nil && loadMediaData != nil {
                        thumbnail
                    } else {
                        thumbnail.forcedLeftToRight()
                    }
                }
            }
        }
    }
}

private struct TranscriptMediaThumbnailView: View {
    let reference: TranscriptMediaReference
    let cacheNamespace: String
    let loadMediaImage: TranscriptMediaImageLoader?
    let loadMediaData: ((TranscriptMediaReference) async -> Data?)?
    let onPreviewMedia: ((TranscriptMediaReference) -> Void)?
    let isStreaming: Bool
    @Environment(\.previewsHermesDocuments) private var previewsHermesDocuments
    @Environment(\.transcriptHTMLReportLoader) private var htmlReportLoader

    @State private var image: UIImage?
    @State private var didAttemptLoad = false
    @State private var admittedImageKey: TranscriptMediaImageCacheKey?
    @State private var loadedImageKey: TranscriptMediaImageCacheKey?

    private let thumbnailWidth: CGFloat = 210
    private let thumbnailHeight: CGFloat = 132

    var body: some View {
        switch reference.mediaKind {
        case .image where reference.isExtensionlessRemoteMediaCandidate && loadMediaData != nil:
            if let loadMediaData {
                TranscriptMediaResolvedRemoteView(
                    reference: reference,
                    cacheNamespace: cacheNamespace,
                    loadMediaData: loadMediaData,
                    onPreviewMedia: onPreviewMedia
                )
            } else {
                TranscriptMediaUnavailableChip(reference: reference)
            }

        case .image where loadMediaImage != nil:
            Button {
                onPreviewMedia?(reference)
            } label: {
                thumbnailContent
            }
            .buttonStyle(.chatTactile(.thumbnail))
            .accessibilityLabel(imageButtonAccessibilityLabel)
            .loadsOnceVisible(id: imageCacheKey) { admittedImageKey = $0 }
            .task(id: TranscriptMediaImageLoadID(key: admittedImageKey, attach: htmlReportLoader?.loadKey)) {
                guard let loadMediaImage, admittedImageKey == imageCacheKey else { return }
                if TranscriptMediaImageLoadPolicy.reusesLoadedImage(hasImage: image != nil, loadedKey: loadedImageKey,
                                                                    key: imageCacheKey) { return }
                let attach = htmlReportLoader?.loadKey
                let waitsForAttach = TranscriptMediaImageLoadPolicy.waitsForAttach(
                    reference, hasHermesLoader: htmlReportLoader != nil, attachKey: attach
                )
                image = nil
                didAttemptLoad = false
                let reference = reference
                let key = imageCacheKey
                let loadedImage = await TranscriptImageCache.shared.image(
                    forKey: key.cacheKey, generation: attach, retries: !waitsForAttach
                ) {
                    try await loadMediaImage(reference)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    image = loadedImage
                    loadedImageKey = loadedImage == nil ? nil : key
                    didAttemptLoad = loadedImage != nil || !waitsForAttach
                }
            }
        case .audio where loadMediaData != nil:
            if let loadMediaData {
                TranscriptMediaAudioExportView(
                    reference: reference,
                    loadMediaData: {
                        await loadMediaData(reference)
                    }
                )
            } else {
                TranscriptMediaUnavailableChip(reference: reference)
            }

        case .video:
            Button {
                onPreviewMedia?(reference)
            } label: {
                TranscriptMediaVideoPosterTile(
                    reference: reference,
                    cacheNamespace: cacheNamespace,
                    loadPosterData: loadMediaImage
                )
            }
            .buttonStyle(.chatTactile(.thumbnail))
            .accessibilityLabel(String(localized: "Open media video \(reference.displayName)"))

        case .unsupported where loadMediaData != nil:
            if let loadMediaData {
                let fileCard = TranscriptMediaFileExportView(
                    reference: reference,
                    loadMediaData: {
                        await loadMediaData(reference)
                    },
                    onPreview: previewsHermesDocuments
                        && (reference.isHermesDocumentCandidate || reference.isHTMLReportCandidate)
                        ? onPreviewMedia.map { preview in { preview(reference) } } : nil
                )
                if HTMLReport.rendersInline(reference, loader: htmlReportLoader, isStreaming: isStreaming),
                   let htmlReportLoader, let onPreviewMedia {
                    TranscriptHTMLReportView(
                        reference: reference,
                        cacheNamespace: cacheNamespace,
                        loader: htmlReportLoader,
                        onExpand: { onPreviewMedia(reference) },
                        fileCard: { fileCard }
                    )
                } else {
                    fileCard
                }
            } else {
                TranscriptMediaUnavailableChip(reference: reference)
            }

        default:
            TranscriptMediaUnavailableChip(reference: reference)
        }
    }

    private var imageCacheKey: TranscriptMediaImageCacheKey {
        TranscriptMediaImageCacheKey(namespace: cacheNamespace, reference: reference)
    }

    private var imageButtonAccessibilityLabel: String {
        if image == nil, didAttemptLoad, reference.isExtensionlessRemoteMediaCandidate {
            return String(localized: "Open media video \(reference.displayName)")
        }

        return String(localized: "Open media image \(reference.accessibilityName)")
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: thumbnailWidth, height: thumbnailHeight)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
                )
        } else if didAttemptLoad {
            if reference.isExtensionlessRemoteMediaCandidate {
                TranscriptMediaVideoTile(reference: reference)
            } else {
                TranscriptMediaUnavailableChip(reference: reference)
            }
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.appFill))
                .frame(width: thumbnailWidth, height: thumbnailHeight)
                .overlay {
                    ProgressView()
                        .tint(Color(.appTextTertiary))
                }
        }
    }
}

private struct TranscriptMediaResolvedRemoteView: View {
    let reference: TranscriptMediaReference
    let cacheNamespace: String
    let loadMediaData: (TranscriptMediaReference) async -> Data?
    let onPreviewMedia: ((TranscriptMediaReference) -> Void)?
    @Environment(\.transcriptHTMLReportLoader) private var htmlReportLoader

    @State private var resolved: (key: TranscriptMediaImageCacheKey, media: ResolvedMedia)?
    @State private var admittedCacheKey: TranscriptMediaImageCacheKey?

    var body: some View {
        Group {
            switch resolved?.key == imageCacheKey ? resolved?.media : nil {
            case let .image(image):
                Button {
                    onPreviewMedia?(reference)
                } label: {
                    thumbnailContent(image)
                }
                .buttonStyle(.chatTactile(.thumbnail))
                .accessibilityLabel(String(localized: "Open media image \(reference.displayName)"))

            case let .audio(data):
                TranscriptMediaAudioExportView(
                    reference: reference,
                    initialData: data,
                    loadMediaData: { data }
                )

            case .videoPending:
                videoButton(poster: nil)

            case let .video(poster):
                videoButton(poster: poster)

            case .unavailable:
                TranscriptMediaUnavailableChip(reference: reference)

            case nil:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.appFill))
                    .frame(width: 210, height: 132)
                    .overlay {
                        ProgressView()
                            .tint(Color(.appTextTertiary))
                    }
            }
        }
        .loadsOnceVisible(id: imageCacheKey) { admittedCacheKey = $0 }
        .task(id: admittedCacheKey) {
            let key = imageCacheKey
            guard admittedCacheKey == key, !(resolved?.key == key && resolved?.media.isFinal == true) else { return }
            guard let data = await loadMediaData(reference) else {
                guard !Task.isCancelled else { return }
                resolved = (key, .unavailable)
                return
            }

            guard !Task.isCancelled else { return }
            if let image = UIImage(data: data) {
                resolved = (key, .image(image))
                return
            }

            if (try? AVAudioPlayer(data: data)) != nil {
                resolved = (key, .audio(data))
                return
            }

            guard data.count <= TranscriptVideoPoster.maximumDownloadBytes else {
                resolved = (key, .video(nil))
                return
            }
            resolved = (key, .videoPending)
            let poster = await TranscriptMediaRemoteVideoPoster.loadPoster(
                from: data,
                reference: reference,
                cacheNamespace: cacheNamespace,
                generation: htmlReportLoader?.loadKey
            )
            guard !Task.isCancelled else { return }
            resolved = (key, .video(poster))
        }
    }

    private var imageCacheKey: TranscriptMediaImageCacheKey {
        TranscriptMediaImageCacheKey(namespace: cacheNamespace, reference: reference)
    }

    private func videoButton(poster: UIImage?) -> some View {
        Button {
            onPreviewMedia?(reference)
        } label: {
            TranscriptMediaVideoPosterFrame(reference: reference, poster: poster)
        }
        .buttonStyle(.chatTactile(.thumbnail))
        .accessibilityLabel(String(localized: "Open media video \(reference.displayName)"))
    }

    private func thumbnailContent(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 210, height: 132)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
            )
    }

    private enum ResolvedMedia {
        case image(UIImage)
        case audio(Data)
        case videoPending
        case video(UIImage?)
        case unavailable

        var isFinal: Bool {
            if case .videoPending = self { return false }
            return true
        }
    }
}

private struct TranscriptMediaAudioExportView: View {
    let reference: TranscriptMediaReference
    let loadMediaData: () async -> Data?

    @State private var cachedData: Data?
    @State private var exportDocument = ExportedFileDocument(data: Data())
    @State private var exportContentType = UTType.audio
    @State private var exportFilename = String(localized: "Hermes Media")
    @State private var isFileExporterPresented = false
    @State private var isExporting = false
    @State private var errorMessage: String?

    init(
        reference: TranscriptMediaReference,
        initialData: Data? = nil,
        loadMediaData: @escaping () async -> Data?
    ) {
        self.reference = reference
        self.loadMediaData = loadMediaData
        _cachedData = State(initialValue: initialData)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            InlineAudioPlayerView(title: reference.displayName) {
                await audioData()
            }
            .frame(maxWidth: 280)

            Button {
                Task { await exportAudio() }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(.chatTactile(.icon))
            .disabled(isExporting)
            .accessibilityLabel(String(localized: "Export audio \(reference.displayName)"))
        }
        .accessibilityElement(children: .contain)
        .fileExporter(
            isPresented: $isFileExporterPresented,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { result in
            if case let .failure(error) = result {
                errorMessage = error.localizedDescription
            }
        }
        .alert(
            "Media Action Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        errorMessage = nil
                    }
                }
            )
        ) {
            Button("OK") {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func audioData() async -> Data? {
        if let cachedData {
            return cachedData
        }

        let data = await loadMediaData()
        guard !Task.isCancelled else { return nil }
        cachedData = data
        return data
    }

    private func exportAudio() async {
        isExporting = true
        defer {
            isExporting = false
        }

        guard let data = await audioData() else {
            errorMessage = String(localized: "Could not load media.")
            return
        }

        let payload = TranscriptMediaExportSupport.payload(for: reference, data: data, resolvedKind: .audio)
        exportDocument = ExportedFileDocument(data: payload.data)
        exportContentType = payload.contentType
        exportFilename = payload.filename
        isFileExporterPresented = true
    }
}

private struct TranscriptMediaFileExportView: View {
    let reference: TranscriptMediaReference
    let loadMediaData: () async -> Data?
    let onPreview: (() -> Void)?

    @State private var cachedData: Data?
    @State private var exportDocument = ExportedFileDocument(data: Data())
    @State private var exportContentType = UTType.data
    @State private var exportFilename = String(localized: "Hermes Media")
    @State private var isFileExporterPresented = false
    @State private var isExporting = false
    @State private var errorMessage: String?

    init(
        reference: TranscriptMediaReference,
        initialData: Data? = nil,
        loadMediaData: @escaping () async -> Data?,
        onPreview: (() -> Void)? = nil
    ) {
        self.reference = reference
        self.loadMediaData = loadMediaData
        self.onPreview = onPreview
        _cachedData = State(initialValue: initialData)
    }

    var body: some View {
        HStack(spacing: 8) {
            if let onPreview {
                Button(action: onPreview) {
                    HStack(spacing: 8) {
                        fileLabel
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(.appTextSecondary))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.chatTactile(.thumbnail))
                .accessibilityLabel(String(localized: "Preview \(reference.displayName)"))
            } else {
                fileLabel
            }

            Button {
                Task { await exportFile() }
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(.chatTactile(.icon))
            .disabled(isExporting)
            .accessibilityLabel(String(localized: "Download \(reference.displayName)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 240, alignment: .leading)
        .background(Color(.appSurface))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .fileExporter(
            isPresented: $isFileExporterPresented,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { result in
            if case let .failure(error) = result {
                errorMessage = error.localizedDescription
            }
        }
        .alert(
            "Download Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        errorMessage = nil
                    }
                }
            )
        ) {
            Button("OK") {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var fileLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(.appTextSecondary))

            VStack(alignment: .leading, spacing: 2) {
                Text(reference.displayName)
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(Color(.appText))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isExporting {
                    Text("Loading…")
                        .font(AppFont.caption2())
                        .foregroundStyle(Color(.appTextSecondary))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
        }
    }

    private func fileData() async -> Data? {
        if let cachedData {
            return cachedData
        }

        let data = await loadMediaData()
        guard !Task.isCancelled else { return nil }
        cachedData = data
        return data
    }

    private func exportFile() async {
        isExporting = true
        defer {
            isExporting = false
        }

        guard let data = await fileData() else {
            errorMessage = String(localized: "Could not load file.")
            return
        }

        let payload = TranscriptMediaExportSupport.payload(for: reference, data: data, resolvedKind: .data)
        exportDocument = ExportedFileDocument(data: payload.data)
        exportContentType = payload.contentType
        exportFilename = payload.filename
        isFileExporterPresented = true
    }
}

private struct TranscriptMediaVideoTile: View {
    let reference: TranscriptMediaReference

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.appSurface))
                .frame(width: 210, height: 132)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
                )

            VStack(spacing: 8) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text(reference.displayName)
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(Color(.appText))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 172)
            }
            .padding(.horizontal, 14)
        }
    }
}

private struct TranscriptMediaVideoPosterFrame: View {
    let reference: TranscriptMediaReference
    let poster: UIImage?

    var body: some View {
        if let poster {
            ZStack {
                Image(uiImage: poster)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 210, height: 132)
                    .clipped()

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color.black.opacity(0.45))
                    .shadow(color: .black.opacity(0.3), radius: 4)
            }
            .frame(width: 210, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
            )
        } else {
            TranscriptMediaVideoTile(reference: reference)
        }
    }
}

private struct TranscriptMediaVideoPosterTile: View {
    let reference: TranscriptMediaReference
    let cacheNamespace: String
    let loadPosterData: TranscriptMediaImageLoader?
    @Environment(\.transcriptHTMLReportLoader) private var htmlReportLoader

    @State private var poster: (key: String, image: UIImage)?
    @State private var admittedKey: String?
    @State private var finishedLoad: TranscriptMediaPosterLoadID?

    var body: some View {
        TranscriptMediaVideoPosterFrame(
            reference: reference,
            poster: poster?.key == posterKey ? poster?.image : nil
        )
        .loadsUntilFar(id: posterKey) { admittedKey = $0 }
        .task(id: TranscriptMediaPosterLoadID(key: admittedKey, attach: htmlReportLoader?.loadKey)) {
            let key = posterKey
            let attach = htmlReportLoader?.loadKey
            let load = TranscriptMediaPosterLoadID(key: key, attach: attach)
            guard let loadPosterData, admittedKey == key, poster?.key != key, finishedLoad != load else { return }
            let reference = reference
            let image = await TranscriptImageCache.shared.image(forKey: key, generation: attach, retries: false) {
                try await loadPosterData(reference)
            }
            guard !Task.isCancelled else { return }
            finishedLoad = load
            poster = image.map { (key: key, image: $0) }
        }
    }

    private var posterKey: String {
        TranscriptVideoPoster.cacheKey(
            forMediaKey: TranscriptMediaImageCacheKey(namespace: cacheNamespace, reference: reference).cacheKey
        )
    }
}

private struct TranscriptMediaPosterLoadID: Hashable {
    let key: String?
    let attach: Int?
}

enum TranscriptMediaRemoteVideoPoster {
    static func loadPoster(
        from data: Data,
        reference: TranscriptMediaReference,
        cacheNamespace: String,
        generation: Int?,
        cache: TranscriptImageCache = .shared
    ) async -> UIImage? {
        let mediaKey = TranscriptMediaImageCacheKey(namespace: cacheNamespace, reference: reference).cacheKey
        let posterKey = TranscriptVideoPoster.cacheKey(forMediaKey: mediaKey)
        let fileExtension = reference.videoFileExtension
        return await cache.image(forKey: posterKey, generation: generation, retries: false) {
            await TranscriptVideoPoster.posterData(fromVideoData: data, fileExtension: fileExtension)
        }
    }
}

private struct TranscriptMediaUnavailableChip: View {
    let reference: TranscriptMediaReference

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(.appTextSecondary))

            VStack(alignment: .leading, spacing: 2) {
                Text(reference.displayName)
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(Color(.appText))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("Media unavailable")
                    .font(AppFont.caption2())
                    .foregroundStyle(Color(.appTextSecondary))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 240, alignment: .leading)
        .background(Color(.appSurface))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Media unavailable \(reference.displayName)"))
    }

    private var iconName: String {
        switch reference.mediaKind {
        case .image:
            "photo"
        case .audio:
            "waveform"
        case .video:
            "play.rectangle"
        case .unsupported:
            "doc"
        }
    }
}

struct TranscriptMediaImageLoadID: Hashable {
    let key: TranscriptMediaImageCacheKey?
    let attach: Int?
}

enum TranscriptMediaImageLoadPolicy {
    static func reusesLoadedImage(hasImage: Bool, loadedKey: TranscriptMediaImageCacheKey?,
                                  key: TranscriptMediaImageCacheKey) -> Bool {
        hasImage && loadedKey == key
    }

    static func waitsForAttach(_ reference: TranscriptMediaReference, hasHermesLoader: Bool, attachKey: Int?) -> Bool {
        guard hasHermesLoader, attachKey == nil, case .localPath = reference.source else { return false }
        return true
    }
}

struct TranscriptMediaImageCacheKey: Hashable {
    let namespace: String
    let referenceID: String

    init(namespace: String, reference: TranscriptMediaReference) {
        self.namespace = namespace
        referenceID = reference.id
    }

    var cacheKey: String {
        "media|\(namespace.utf8.count)|\(namespace)|\(referenceID)"
    }
}

struct TranscriptMediaPreviewView: View {
    let onAPIError: (Error) -> Void

    private let item: TranscriptMediaPreviewItem
    @State private var viewModel: TranscriptMediaPreviewViewModel
    @State private var exportDocument = ExportedFileDocument(data: Data())
    @State private var exportContentType = UTType.data
    @State private var exportFilename = String(localized: "Hermes Media")
    @State private var isFileExporterPresented = false
    @State private var isExportingMedia = false
    @State private var isSavingToPhotos = false
    @State private var isPreparingShare = false
    @State private var sharedFile: QuickLookTemporaryFile?
    @State private var saveConfirmationMessage: String?
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(
        server: URL,
        files: (any WorkspaceFileClient)?,
        openMedia: (@MainActor (String) throws -> HermesMediaFile)? = nil,
        item: TranscriptMediaPreviewItem,
        onAPIError: @escaping (Error) -> Void
    ) {
        self.item = item
        self.onAPIError = onAPIError
        _viewModel = State(
            initialValue: TranscriptMediaPreviewViewModel(
                server: server,
                files: files,
                openMedia: openMedia,
                reference: item.reference,
                name: item.name
            )
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.isLoading && viewModel.previewData == nil {
                    Group {
                        if let fraction = viewModel.transferFraction {
                            ProgressView(value: fraction)
                                .padding()
                                .accessibilityLabel(String(localized: "Download \(title)"))
                        } else {
                            ProgressView("Loading media...")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage = viewModel.errorMessage, viewModel.previewData == nil {
                    VStack(spacing: 0) {
                        transferProgress
                            .padding()
                        ContentUnavailableView {
                            Label("Could Not Load Media", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("Try Again") {
                                Task { await loadMedia(force: true) }
                            }
                        }
                    }
                } else if let image = viewModel.previewImage {
                    imageContent(image)
                } else if let audioData = viewModel.audioData {
                    audioContent(audioData)
                } else if let asset = viewModel.videoAsset {
                    videoContent(asset)
                } else if let videoURL = viewModel.videoFileURL {
                    videoContent(AVURLAsset(url: videoURL))
                } else {
                    unavailableContent()
                }
            }
            .themedPageBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if viewModel.canSaveMediaToPhotos {
                        Button {
                            Task { await saveMediaToPhotos() }
                        } label: {
                            Image(systemName: "photo")
                        }
                        .disabled(exportActionsAreDisabled)
                        .accessibilityLabel("Save media to Photos")
                    }

                    if viewModel.canExportMedia {
                        Button {
                            Task { await exportMedia() }
                        } label: {
                            Image(systemName: viewModel.exportsOriginalFile ? "square.and.arrow.down" : "square.and.arrow.up")
                        }
                        .disabled(exportActionsAreDisabled)
                        .accessibilityLabel("Export media")
                    }

                    if viewModel.exportsOriginalFile {
                        Button {
                            Task { await shareOriginalVideo() }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(exportActionsAreDisabled)
                        .accessibilityLabel(String(localized: "Share \(title)"))
                    }
                }
            }
            .task {
                await loadMedia()
            }
            .refreshable {
                await loadMedia(force: true)
            }
            .sheet(item: $sharedFile) { file in
                FileShareSheet(fileURL: file.url)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            .fileExporter(
                isPresented: $isFileExporterPresented,
                document: exportDocument,
                contentTypes: [exportContentType],
                defaultFilename: exportFilename
            ) { result in
                exportDocument.releaseFile()
                if case let .failure(error) = result {
                    errorMessage = error.localizedDescription
                }
            } onCancellation: {
                exportDocument.releaseFile()
            }
            .alert(
                "Saved",
                isPresented: Binding(
                    get: { saveConfirmationMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            saveConfirmationMessage = nil
                        }
                    }
                )
            ) {
                Button("OK") {
                    saveConfirmationMessage = nil
                }
            } message: {
                Text(saveConfirmationMessage ?? "")
            }
            .alert(
                "Media Action Failed",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            errorMessage = nil
                        }
                    }
                )
            ) {
                Button("OK") {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "")
            }
            .onDisappear {
                exportDocument.releaseFile()
                viewModel.cleanupTemporaryFiles()
            }
        }
        .adaptivePagePresentation()
    }

    private func imageContent(_ image: UIImage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                mediaHeader

                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(item.reference.displayName)
            }
            .padding()
        }
        .background(Color(.appCanvas))
    }

    private func audioContent(_ data: Data) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            mediaHeader

            InlineAudioPlayerView(title: item.reference.displayName) {
                data
            }
            .frame(maxWidth: 360)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.appCanvas))
    }

    private func videoContent(_ asset: AVURLAsset) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            mediaHeader

            TranscriptVideoPreviewPlayerView(asset: asset) { error in
                viewModel.playbackFailed(error)
                if let error { onAPIError(error) }
            }
                .frame(maxWidth: .infinity)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5)
                )
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.appCanvas))
    }

    private func unavailableContent(_ message: String? = nil) -> some View {
        ContentUnavailableView {
            Label("No Preview", systemImage: unavailableIconName)
        } description: {
            VStack(spacing: 8) {
                if let message {
                    Text(message)
                }
                Text(item.reference.rawReference)
                    .font(AppFont.footnote())
                    .fontDesign(.monospaced)
                    .foregroundStyle(.appSecondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var unavailableIconName: String {
        switch item.reference.mediaKind {
        case .image:
            "photo"
        case .audio:
            "waveform"
        case .video:
            "play.rectangle"
        case .unsupported:
            "doc.questionmark"
        }
    }

    private var mediaHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.reference.rawReference)
                .font(AppFont.caption())
                .fontDesign(.monospaced)
                .foregroundStyle(.appSecondary)
                .textSelection(.enabled)

            if let originalByteCount = viewModel.originalByteCount {
                Text(ByteCountFormatter.string(fromByteCount: Int64(originalByteCount), countStyle: .file))
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }

            transferProgress
        }
    }

    @ViewBuilder
    private var transferProgress: some View {
        if viewModel.isTransferring {
            Group {
                if let fraction = viewModel.transferFraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                }
            }
            .accessibilityLabel(String(localized: "Download \(title)"))
        }
    }

    private var title: String {
        item.name ?? item.reference.displayName
    }

    private func loadMedia(force: Bool = false) async {
        await viewModel.load(force: force)
        if let lastError = viewModel.lastError {
            onAPIError(lastError)
        }
    }

    private func exportMedia() async {
        isExportingMedia = true
        defer {
            isExportingMedia = false
        }

        do {
            if viewModel.exportsOriginalFile {
                let target = viewModel.originalVideoTarget
                exportDocument = ExportedFileDocument(file: try await viewModel.originalVideo())
                exportContentType = target.contentType
                exportFilename = target.filename
            } else {
                let payload = try await viewModel.exportPayload()
                exportDocument = ExportedFileDocument(data: payload.data)
                exportContentType = payload.contentType
                exportFilename = payload.filename
            }
            isFileExporterPresented = true
        } catch {
            errorMessage = error.localizedDescription
            onAPIError(error)
        }
    }

    private func shareOriginalVideo() async {
        isPreparingShare = true
        defer { isPreparingShare = false }

        do {
            sharedFile = try await viewModel.originalVideo()
        } catch {
            errorMessage = error.localizedDescription
            onAPIError(error)
        }
    }

    private func saveMediaToPhotos() async {
        isSavingToPhotos = true
        defer {
            isSavingToPhotos = false
        }

        do {
            if viewModel.exportsOriginalFile {
                let file = try await viewModel.originalVideo()
                try await PhotoLibrarySaver.saveVideoFile(at: file.url)
                withExtendedLifetime(file) {}
                saveConfirmationMessage = String(localized: "Media saved to Photos.")
                return
            }
            let payload = try await viewModel.exportPayload()
            if payload.isImage {
                guard UIImage(data: payload.data) != nil else {
                    throw PhotoLibrarySaveError.notImage
                }
                try await PhotoLibrarySaver.saveImageData(payload.data)
            } else if payload.isVideo {
                guard let videoFileURL = viewModel.videoFileURL else {
                    throw PhotoLibrarySaveError.videoFileUnavailable
                }
                try await PhotoLibrarySaver.saveVideoFile(at: videoFileURL)
            } else {
                throw PhotoLibrarySaveError.notPhotosMedia
            }

            saveConfirmationMessage = String(localized: "Media saved to Photos.")
        } catch {
            errorMessage = error.localizedDescription
            onAPIError(error)
        }
    }

    private var exportActionsAreDisabled: Bool {
        viewModel.isLoading || isSavingToPhotos || isExportingMedia || isPreparingShare
    }
}

private struct TranscriptVideoPreviewPlayerView: View {
    let asset: AVURLAsset
    let onFailure: (Error?) -> Void

    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: asset.url) {
            player?.pause()
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.automaticallyWaitsToMinimizeStalling = asset.resourceLoader.delegate == nil
            self.player = player
            let stopped = NotificationCenter.default
                .publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
                .map { $0.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error ?? item.error }
            let failure = item.publisher(for: \.status)
                .filter { $0 == .failed }
                .map { _ in item.error }
                .merge(with: stopped)
                .first()
            for await error in failure.values {
                guard !Task.isCancelled else { return }
                onFailure(error)
            }
        }
        .onDisappear {
            player?.pause()
        }
    }
}
