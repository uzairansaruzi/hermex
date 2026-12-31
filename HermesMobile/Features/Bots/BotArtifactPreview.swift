import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class BotArtifactPreviewModel {
    struct Export {
        let file: QuickLookTemporaryFile
        var filename: String { file.url.lastPathComponent }
        var contentType: UTType { UTType(filenameExtension: file.url.pathExtension) ?? .data }
    }

    private(set) var export: Export?
    private(set) var fileURL: URL?
    private(set) var html: String?
    private(set) var sourceText: String?
    private(set) var errorMessage: String?
    private var generation = 0

    func prepareExport(using download: (() async throws -> QuickLookTemporaryFile)?) async throws -> Export {
        if let export { return export }
        guard let download else { throw BotArtifactFailure.unavailable }
        let owner = generation
        let file = try await download()
        guard owner == generation, !Task.isCancelled else { throw CancellationError() }
        let original = Export(file: file)
        export = original
        return original
    }

    func load(name: String, decodesHTML: Bool = false, download: () async throws -> Data) async {
        cleanup()
        let owner = generation
        errorMessage = nil
        do {
            let data = try await download()
            try Task.checkCancellation()
            guard owner == generation else { return }
            let written = try await QuickLookTemporaryFile.write(data: data, name: name)
            guard !Task.isCancelled, owner == generation else { return }
            export = Export(file: written)
            fileURL = written.url
            if decodesHTML { html = String(decoding: data, as: UTF8.self) }
            if Self.typeScriptExtensions.contains(written.url.pathExtension.lowercased()),
               data.count <= Self.maximumSourceBytes, !data.contains(0) {
                sourceText = String(data: data, encoding: .utf8)
            }
        } catch {
            guard !Task.isCancelled, owner == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func cleanup() {
        generation += 1
        fileURL = nil
        export = nil
        html = nil
        sourceText = nil
    }

    private static let typeScriptExtensions: Set<String> = ["cts", "mts", "ts"]
    private static let maximumSourceBytes = 5 * 1024 * 1024
}

struct BotArtifactPreview: View {
    private enum Destination { case save, share }

    let reference: TranscriptMediaReference
    var title: String? = nil
    var onMention: (() async throws -> Void)? = nil
    var downloadOriginal: (() async throws -> QuickLookTemporaryFile)? = nil
    let download: () async throws -> Data
    @Environment(\.dismiss) private var dismiss
    @State private var model = BotArtifactPreviewModel()
    @State private var attempt = 0
    @State private var destination: Destination?
    @State private var isMentioning = false
    @State private var sharedFile: QuickLookTemporaryFile?
    @State private var exportDocument: ExportedFileDocument?
    @State private var isFileExporterPresented = false
    @State private var exportErrorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if let html = model.html {
                    HTMLReportSheetPage(html: html)
                } else if let sourceText = model.sourceText {
                    SourceFileSurface(content: sourceText, path: name, serverLanguage: nil, onRefresh: { attempt += 1 })
                } else if let url = model.fileURL {
                    QuickLookFileView(url: url)
                } else if let error = model.errorMessage {
                    ContentUnavailableView {
                        Label("Could Not Load File", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                            .disabled(destination != nil)
                    }
                } else {
                    Text("Loading file...").foregroundStyle(.appSecondary)
                }
            }
            .themedPageBackground()
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if onMention != nil, model.fileURL != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Mention in Chat", systemImage: "at") { isMentioning = true }
                            .disabled(isMentioning)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.export != nil || (model.errorMessage != nil && downloadOriginal != nil) {
                        Button {
                            destination = .save
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        .disabled(destination != nil)
                        .accessibilityLabel(String(localized: "Save \(name) to Files"))
                        Button {
                            destination = .share
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(destination != nil)
                        .accessibilityLabel(String(localized: "Share \(name)"))
                    }
                }
            }
        }
        .sheet(item: $sharedFile) { file in
            FileShareSheet(fileURL: file.url)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .fileExporter(
            isPresented: $isFileExporterPresented,
            document: exportDocument,
            contentTypes: [model.export?.contentType ?? .data],
            defaultFilename: model.export?.filename
        ) { result in
            exportDocument?.releaseFile()
            if case let .failure(error) = result {
                exportErrorMessage = error.localizedDescription
            }
        } onCancellation: {
            exportDocument?.releaseFile()
        }
        .messageAlert("Export Failed", message: $exportErrorMessage)
        .confirmsFileMention($isMentioning, perform: onMention)
        .task(id: attempt) {
            await model.load(name: name, decodesHTML: reference.isHTMLReportCandidate, download: download)
        }
        .task(id: destination) {
            guard let destination else { return }
            defer { if !Task.isCancelled { self.destination = nil } }
            do {
                let original = try await model.prepareExport(using: downloadOriginal)
                guard !Task.isCancelled else { return }
                switch destination {
                case .save:
                    exportDocument = ExportedFileDocument(file: original.file)
                    isFileExporterPresented = true
                case .share:
                    sharedFile = original.file
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                exportErrorMessage = error.localizedDescription
            }
        }
        .onDisappear {
            destination = nil
            model.cleanup()
        }
    }

    private var name: String { title ?? reference.displayName }
}
