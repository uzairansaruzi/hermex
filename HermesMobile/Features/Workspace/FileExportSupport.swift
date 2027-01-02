import Foundation
import Photos
import SwiftUI
import UniformTypeIdentifiers

enum TemporaryFile: String, CaseIterable {
    case sessionExport = "session-exports"
    case quickLook = "quick-look"
    case transcriptMedia = "transcript-media"
    case transcriptPoster = "transcript-poster"
    case photoImport = "Hermex-Photo-Import"
    case listen
    case dictation = "hermex-composer-stt"
    case voiceNote = "voice-note"

    func newURL(fileExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(rawValue)-\(UUID().uuidString).\(fileExtension)", isDirectory: false)
    }

    func newDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(rawValue)-\(UUID().uuidString)", isDirectory: true)
    }

    static func sweepLeftovers(in directory: URL = FileManager.default.temporaryDirectory) {
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries where isLeftover(entry) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    private static func isLeftover(_ entry: URL) -> Bool {
        let name = entry.lastPathComponent
        if allCases.contains(where: { name == $0.rawValue || name.hasPrefix("\($0.rawValue)-") }) { return true }
        let isFileExporterCopy = UUID(uuidString: name) != nil
        return isFileExporterCopy && (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

struct ExportedFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    private let data: Data
    private let fileURL: URL?
    private let lease: ExportedFileLease?

    init(data: Data) {
        self.data = data
        fileURL = nil
        lease = nil
    }

    @MainActor init(file: QuickLookTemporaryFile) {
        data = Data()
        fileURL = file.url
        lease = ExportedFileLease(file: file)
    }

    init(configuration: ReadConfiguration) throws {
        self.init(data: configuration.file.regularFileContents ?? Data())
    }

    @MainActor func releaseFile() {
        lease?.file = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let fileURL { return try FileWrapper(url: fileURL) }
        return FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
private final class ExportedFileLease {
    var file: QuickLookTemporaryFile?

    init(file: QuickLookTemporaryFile) {
        self.file = file
    }
}

struct FileShareSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum PhotoLibrarySaver {
    static func saveImageData(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.notAuthorized
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { didSave, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if didSave {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotoLibrarySaveError.saveFailed)
                }
            }
        }
    }

    static func saveVideoFile(at sourceURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.notAuthorized
        }

        let stagedVideo = try StagedPhotoLibraryVideo(sourceURL: sourceURL)
        defer { stagedVideo.cleanup() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: stagedVideo.fileURL, options: nil)
            } completionHandler: { didSave, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if didSave {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotoLibrarySaveError.saveFailed)
                }
            }
        }
    }
}

private struct StagedPhotoLibraryVideo {
    let fileURL: URL

    private let directoryURL: URL
    private let fileManager: FileManager

    init(sourceURL: URL, fileManager: FileManager = .default) throws {
        guard sourceURL.isFileURL else {
            throw PhotoLibrarySaveError.videoFileUnavailable
        }

        let values: URLResourceValues
        do {
            values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
        } catch {
            throw PhotoLibrarySaveError.videoFileUnavailable
        }

        guard values.isRegularFile == true, values.isReadable != false else {
            throw PhotoLibrarySaveError.videoFileUnavailable
        }

        let directoryURL = TemporaryFile.photoImport.newDirectoryURL()
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: false)
            let filename = sourceURL.lastPathComponent.isEmpty ? "Hermex Video.mp4" : sourceURL.lastPathComponent
            let fileURL = directoryURL.appendingPathComponent(filename, isDirectory: false)
            try fileManager.copyItem(at: sourceURL, to: fileURL)
            self.fileURL = fileURL
            self.directoryURL = directoryURL
            self.fileManager = fileManager
        } catch {
            try? fileManager.removeItem(at: directoryURL)
            throw PhotoLibrarySaveError.videoFileUnavailable
        }
    }

    func cleanup() {
        try? fileManager.removeItem(at: directoryURL)
    }
}

enum PhotoLibrarySaveError: LocalizedError, Equatable {
    case notAuthorized
    case notImage
    case notPhotosMedia
    case videoFileUnavailable
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            String(localized: "Allow Photos access to save media from Hermex.")
        case .notImage:
            String(localized: "This file is not an image that can be saved to Photos.")
        case .notPhotosMedia:
            String(localized: "Photos can save images and videos. Export audio to Files instead.")
        case .videoFileUnavailable:
            String(localized: "This video is no longer available to save. Try loading it again.")
        case .saveFailed:
            String(localized: "Photos could not save this media.")
        }
    }
}
