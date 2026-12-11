import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class TranscriptMediaPreviewViewModel {
    private let files: (any WorkspaceFileClient)?
    private let openMedia: (@MainActor (String) throws -> HermesMediaFile)?
    private let reference: TranscriptMediaReference
    private let name: String?
    private let apiClient: APIClient
    private var didLoad = false
    private var loadGeneration = 0
    private var originalGeneration = 0
    private var originalData: Data?
    private var isPastPreviewCap = false
    private var temporaryVideoURL: URL?
    private var mediaFile: HermesMediaFile?
    private var originalFile: QuickLookTemporaryFile?
    private var originalTransfer: Task<QuickLookTemporaryFile, Error>?

    private(set) var previewData: Data? {
        didSet { previewImage = previewData.flatMap(UIImage.init(data:)) }
    }
    private(set) var previewImage: UIImage?
    private(set) var audioData: Data?
    private(set) var videoFileURL: URL?
    private(set) var videoAsset: AVURLAsset?
    private(set) var isTransferring = false
    private(set) var transferFraction: Double?
    private(set) var originalByteCount: Int?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastError: Error?

    init(
        server: URL,
        files: (any WorkspaceFileClient)?,
        openMedia: (@MainActor (String) throws -> HermesMediaFile)? = nil,
        reference: TranscriptMediaReference,
        name: String? = nil,
        apiClient: APIClient? = nil
    ) {
        self.files = files
        self.openMedia = openMedia
        self.reference = reference
        self.name = name
        self.apiClient = apiClient ?? APIClient(baseURL: server)
    }

    var canSaveImageToPhotos: Bool {
        reference.isRasterImageCandidate && previewData != nil
    }

    var canSaveVideoToPhotos: Bool {
        (videoFileURL != nil && originalData != nil) || exportsOriginalFile
    }

    var canSaveMediaToPhotos: Bool {
        canSaveImageToPhotos || canSaveVideoToPhotos
    }

    var canExportMedia: Bool {
        originalData != nil || isPastPreviewCap || exportsOriginalFile
    }

    var exportsOriginalFile: Bool {
        mediaFile != nil
    }

    var originalVideoTarget: (filename: String, contentType: UTType) {
        TranscriptMediaExportSupport.videoFile(for: reference, named: name)
    }

    func load(force: Bool = false) async {
        guard force || !didLoad else { return }
        loadGeneration += 1
        let generation = loadGeneration
        didLoad = true
        previewData = nil
        audioData = nil
        videoFileURL = nil
        originalByteCount = nil
        originalData = nil
        isPastPreviewCap = false
        removeTemporaryVideoFile()
        stopPlayback()

        guard reference.isRasterImageCandidate || reference.isVideoCandidate else {
            errorMessage = String(localized: "Preview is not available for this media type.")
            return
        }

        isLoading = true
        errorMessage = nil
        lastError = nil
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }

        if reference.isVideoCandidate, case let .localPath(path) = reference.source, let openMedia {
            do {
                let media = try openMedia(path)
                media.onRefusal = { [weak self, weak media] error in
                    guard let self, let media, self.mediaFile === media, self.videoAsset != nil else { return }
                    self.playbackFailed(error)
                }
                mediaFile = media
                if try await media.servesRanges() {
                    guard loadGeneration == generation else { return }
                    videoAsset = media.asset
                } else {
                    let original = try await originalVideo()
                    guard loadGeneration == generation else { return }
                    videoAsset = AVURLAsset(url: original.url)
                }
            } catch {
                guard !Task.isCancelled, loadGeneration == generation else { return }
                stopPlayback()
                lastError = error
                errorMessage = error.localizedDescription
            }
            return
        }

        do {
            let data = try await transcriptMediaData()
            guard !Task.isCancelled, loadGeneration == generation else { return }
            originalData = data
            originalByteCount = data.count

            if reference.isVideoCandidate {
                let fileURL = try writeTemporaryVideoFile(data)
                guard !Task.isCancelled, loadGeneration == generation else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                temporaryVideoURL = fileURL
                videoFileURL = fileURL
            } else if reference.isExtensionlessRemoteMediaCandidate, Self.isAudioData(data) {
                audioData = data
            } else {
                if let downsampled = await ImagePreviewDownsampler.previewDataAsync(
                    from: data,
                    maxPixelSize: ImagePreviewDownsampler.filePreviewMaxPixelSize
                ) {
                    guard !Task.isCancelled, loadGeneration == generation else { return }
                    previewData = downsampled
                } else {
                    guard !Task.isCancelled, loadGeneration == generation else { return }
                    if reference.isExtensionlessRemoteMediaCandidate {
                        let fileURL = try writeTemporaryVideoFile(data)
                        temporaryVideoURL = fileURL
                        videoFileURL = fileURL
                    } else {
                        errorMessage = String(localized: "Could not decode this image.")
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            lastError = error
            errorMessage = error.localizedDescription
            isPastPreviewCap = error as? BotArtifactFailure == .tooLarge
        }
    }

    func originalImageData() async throws -> Data {
        try await originalMediaData()
    }

    func originalMediaData() async throws -> Data {
        if let originalData {
            return originalData
        }

        let data = try await transcriptMediaData()
        try Task.checkCancellation()
        originalData = data
        originalByteCount = data.count
        return data
    }

    func exportPayload() async throws -> FileExportPayload {
        let data = if isPastPreviewCap, case let .localPath(path) = reference.source, let files {
            try await files.mediaExportData(path: path)
        } else {
            try await originalMediaData()
        }
        return TranscriptMediaExportSupport.payload(
            for: reference,
            data: data,
            resolvedKind: resolvedExportKind
        )
    }

    func originalVideo() async throws -> QuickLookTemporaryFile {
        if let originalFile { return originalFile }
        let generation = originalGeneration
        let transfer: Task<QuickLookTemporaryFile, Error>
        if let originalTransfer {
            transfer = originalTransfer
        } else {
            guard let mediaFile else { throw BotArtifactFailure.unavailable }
            let filename = originalVideoTarget.filename
            transfer = Task {
                try await mediaFile.download(name: filename) { [weak self] fraction in
                    guard let self, self.originalGeneration == generation, self.isTransferring else { return }
                    self.transferFraction = max(self.transferFraction ?? 0, fraction)
                }
            }
            originalTransfer = transfer
            isTransferring = true
            transferFraction = nil
        }
        defer {
            if originalGeneration == generation, originalTransfer == transfer {
                originalTransfer = nil
                isTransferring = false
                transferFraction = nil
            }
        }
        let file = try await transfer.value
        guard originalGeneration == generation else { throw CancellationError() }
        originalFile = file
        return file
    }

    func playbackFailed(_ error: Error?) {
        loadGeneration += 1
        stopPlayback()
        removeTemporaryVideoFile()
        videoFileURL = nil
        isLoading = false
        lastError = error
        errorMessage = error?.localizedDescription ?? String(localized: "Could not load media.")
    }

    private func stopPlayback() {
        mediaFile?.stopStreaming()
        videoAsset = nil
    }

    private func endStreaming() {
        originalGeneration += 1
        originalTransfer?.cancel()
        originalTransfer = nil
        isTransferring = false
        transferFraction = nil
        originalFile = nil
        let endedMedia = mediaFile
        mediaFile = nil
        endedMedia?.end()
        videoAsset = nil
    }

    private func transcriptMediaData() async throws -> Data {
        switch reference.source {
        case let .localPath(path):
            guard let files else { throw TranscriptMediaPreviewError.missingSessionID }
            return try await files.mediaData(path: path)
        case let .remoteURL(url):
            return try await apiClient.remoteTranscriptMediaData(from: url)
        }
    }

    func cleanupTemporaryFiles() {
        loadGeneration += 1
        isLoading = false
        audioData = nil
        removeTemporaryVideoFile()
        videoFileURL = nil
        endStreaming()
    }

    private func writeTemporaryVideoFile(_ data: Data) throws -> URL {
        let ext = reference.videoFileExtension
        let filename = "transcript-media-\(UUID().uuidString).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: [.atomic])
        return url
    }

    private func removeTemporaryVideoFile() {
        if let temporaryVideoURL {
            try? FileManager.default.removeItem(at: temporaryVideoURL)
        }
        temporaryVideoURL = nil
    }

    private static func isAudioData(_ data: Data) -> Bool {
        AttachmentAudioDetection.containerType(of: data) != nil
    }

    private var resolvedExportKind: TranscriptMediaResolvedExportKind? {
        if previewData != nil {
            return .image
        }

        if audioData != nil {
            return .audio
        }

        if videoFileURL != nil || videoAsset != nil {
            return .video
        }

        return nil
    }
}

enum TranscriptMediaPreviewError: LocalizedError {
    case missingSessionID

    var errorDescription: String? {
        String(localized: "Preview is not available for this media without a server session.")
    }
}

extension TranscriptMediaReference {
    var videoFileExtension: String {
        switch source {
        case let .remoteURL(url):
            let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            return ext.isEmpty ? "mp4" : ext
        case let .localPath(path):
            let ext = URL(fileURLWithPath: path).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            return ext.isEmpty ? "mp4" : ext
        }
    }
}
