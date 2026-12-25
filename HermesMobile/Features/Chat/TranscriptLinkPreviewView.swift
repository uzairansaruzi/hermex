@preconcurrency import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TranscriptLinkPreviewView: View {
    let url: URL

    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    @State private var snapshot: TranscriptLinkPreviewSnapshot?
    @State private var previewImage: UIImage?
    @State private var didFail = false
    @State private var admittedURL: URL?

    var body: some View {
        Button {
            openURL(url)
        } label: {
            compactCard
        }
        .buttonStyle(.chatTactile(.card))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens the web page")
        .loadsOnceVisible(id: url) { admittedURL = $0 }
        .task(id: admittedURL) {
            guard admittedURL == url else { return }
            await loadMetadataIfNeeded()
        }
    }

    private func loadMetadataIfNeeded() async {
        guard snapshot == nil, !didFail else { return }

        if let cachedSnapshot = TranscriptLinkPreviewCache.snapshot(for: url) {
            apply(cachedSnapshot)
            return
        }

        do {
            try Task.checkCancellation()
            let provider = LPMetadataProvider()
            let metadata = try await withTaskCancellationHandler {
                try await provider.startFetchingMetadata(for: url)
            } onCancel: {
                provider.cancel()
            }
            let imageData = await loadPreviewImageData(from: metadata)
            try Task.checkCancellation()

            let loadedSnapshot = TranscriptLinkPreviewSnapshot(
                title: metadata.title,
                displayURL: metadata.originalURL ?? url,
                imageData: imageData
            )
            apply(loadedSnapshot)
            TranscriptLinkPreviewCache.store(loadedSnapshot, for: url)
        } catch {
            if !Task.isCancelled, !error.isCancellation {
                didFail = true
            }
        }
    }

    private func apply(_ snapshot: TranscriptLinkPreviewSnapshot) {
        self.snapshot = snapshot
        previewImage = snapshot.imageData.flatMap(UIImage.init(data:))
    }

    private func loadPreviewImageData(from metadata: LPLinkMetadata) async -> Data? {
        guard !Task.isCancelled, let itemProvider = metadata.imageProvider ?? metadata.iconProvider else { return nil }
        let data = await withCheckedContinuation { continuation in
            _ = itemProvider.loadDataRepresentation(for: .image) { data, _ in
                continuation.resume(returning: data)
            }
        }
        guard let data else { return nil }
        return await ImagePreviewDownsampler.previewDataAsync(from: data, maxPixelSize: 328)
    }
}

private extension TranscriptLinkPreviewView {
    private var accessibilityLabel: String {
        if let host = url.host, !host.isEmpty {
            return String(localized: "Link preview for \(host)")
        }

        return String(localized: "Link preview")
    }

    private var compactCard: some View {
        HStack(spacing: 10) {
            thumbnail

            VStack(alignment: .leading, spacing: 4) {
                Text(displayTitle)
                    .font(AppFont.subheadline(weight: .semibold))
                    .lineLimit(2)

                Text(displaySubtitle)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 10)
        }
        .frame(minHeight: 84, alignment: .center)
        .background(.appMaterial(.thinMaterial), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.appSeparator).opacity(colorScheme == .dark ? 0.42 : 0.28), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let previewImage {
            Image(uiImage: previewImage)
                .resizable()
                .scaledToFill()
                .frame(width: 84, height: 84)
                .clipped()
        } else {
            Image(systemName: "link")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 84, height: 84)
                .background(Color.accentColor.opacity(0.12))
        }
    }

    private var displayTitle: String {
        if let title = snapshot?.title {
            return title
        }

        if let host = url.host, !host.isEmpty {
            return host
        }

        return String(localized: "Link")
    }

    private var displaySubtitle: String {
        if let host = displayURL?.host, !host.isEmpty {
            return host
        }

        return url.absoluteString
    }

    private var displayURL: URL? {
        snapshot?.displayURL ?? url
    }
}
