import SwiftUI
import UIKit

private let documentBadgeSize = CGSize(width: 40, height: 40)

private extension AttachmentTransfer.Mark {
    var symbol: String {
        switch self {
        case .waiting: "ellipsis"
        case .preparing: "hourglass"
        case .uploading: "arrow.up"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    var label: String {
        switch self {
        case .waiting: String(localized: "Waiting")
        case .preparing: String(localized: "Preparing")
        case .uploading: String(localized: "Uploading…")
        case .done: String(localized: "Uploaded")
        case .failed: String(localized: "Failed")
        }
    }

    var color: Color {
        switch self {
        case .waiting: Color(white: 0.36)
        case .preparing, .uploading: .accentColor
        case .done: Color(red: 0.08, green: 0.5, blue: 0.29)
        case .failed: Color(red: 0.85, green: 0.17, blue: 0.16)
        }
    }
}

struct ComposerAttachmentStripView: View {
    let attachments: [PendingAttachment]
    let transfer: AttachmentTransfer?
    let sendingAttachmentIDs: Set<UUID>
    let onRemove: (UUID) -> Void
    let onPreview: (PendingAttachment) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var position = ScrollPosition(idType: UUID.self)

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attachments) { attachment in
                        ComposerAttachmentThumbnailView(
                            attachment: attachment,
                            title: title(for: attachment),
                            mark: transfer?[attachment.id],
                            isSending: sendingAttachmentIDs.contains(attachment.id),
                            height: stripHeight,
                            onRemove: { onRemove(attachment.id) },
                            onOpen: { onPreview(attachment) }
                        )
                        .containerRelativeFrame(.horizontal) { width, _ in
                            if dynamicTypeSize.isAccessibilitySize { return min(340, width) }
                            if attachments.count == 1 { return min(244, width) }
                            return min(230, max(164, (width - 8) / 2))
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.top, 8)
            }
            .contentMargins(.horizontal, 10, for: .scrollContent)
            .frame(height: stripHeight + 8)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollPosition($position)
            .onChange(of: transfer?.highlightedFile?.id, initial: true) { _, id in
                if let id, attachments.contains(where: { $0.id == id }) { position.scrollTo(id: id) }
            }
        }
    }

    private func title(for attachment: PendingAttachment) -> String {
        guard attachment.isImage,
              attachment.name.wholeMatch(of: /(?:photo_\d{10}_\d+|camera_\d{10}|image_\d{10}_[A-Fa-f0-9]{4})\.jpg/) != nil
        else { return attachment.name }
        let photos = attachments.filter(\.isImage)
        guard photos.count > 1, let index = photos.firstIndex(where: { $0.id == attachment.id }) else {
            return String(localized: "Photo")
        }
        return String(localized: "Photo \(index + 1)")
    }

    private var stripHeight: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 76 }
        return dynamicTypeSize > .xLarge ? 64 : 54
    }
}

private struct ComposerDocumentThumbnail<Content: View>: View {
    let attachment: PendingAttachment
    @ViewBuilder let content: (UIImage?) -> Content

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: UIImage?

    var body: some View {
        content(loaded ?? ComposerDocumentThumbnails.shared.cachedThumbnail(for: attachment))
            .task(id: attachment.draftFileName) {
                let image = await ComposerDocumentThumbnails.shared.thumbnail(
                    for: attachment,
                    size: documentBadgeSize,
                    scale: displayScale
                )
                guard !Task.isCancelled, image !== loaded else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { loaded = image }
            }
    }
}

private struct ComposerAttachmentThumbnailView: View {
    let attachment: PendingAttachment
    let title: String
    let mark: AttachmentTransfer.Mark?
    let isSending: Bool
    let height: CGFloat
    let onRemove: () -> Void
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let preview = ComposerAttachmentPreview(
            attachment: attachment, title: title, usesAccessibilityLayout: dynamicTypeSize.isAccessibilitySize
        )
        HStack(spacing: 0) {
            Button(action: onOpen) {
                preview.equatable()
            }
            .buttonStyle(.chatTactile(.thumbnail))
            .accessibilityLabel("Open attachment \(title)")
            .accessibilityValue(Text(verbatim: mark?.label ?? preview.fileDetailText))
            removeButton.disabled(isSending)
        }
        .frame(height: height)
        .background(Color(.appText).opacity(0.065), in: .rect(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15).strokeBorder(Color(.appSeparator).opacity(0.25), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomLeading) {
            if let mark {
                Image(systemName: mark.symbol)
                    .font(AppFont.fixed(size: 11, weight: .bold))
                    .foregroundStyle(mark == .preparing || mark == .uploading ? Color(.appOnAccent) : .white)
                    .frame(width: 19, height: 19)
                    .background(mark.color, in: Circle())
                    .overlay(Circle().stroke(Color(.appCanvas), lineWidth: 1.5))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark")
                .font(AppFont.fixed(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Color(.appText).opacity(0.06), in: Circle())
                .foregroundStyle(Color(.appText))
                .overlay(Circle().stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.chatTactile(.icon))
        .accessibilityLabel("Remove attachment \(title)")
    }
}

private struct ComposerAttachmentPreview: View, Equatable {
    let attachment: PendingAttachment
    let title: String
    let usesAccessibilityLayout: Bool

    var body: some View {
        HStack(spacing: 8) {
            thumbnail
                .frame(width: documentBadgeSize.width, height: documentBadgeSize.height)
                .background(Color(.appFillTertiary))
                .clipShape(.rect(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(AppFont.footnote(weight: .semibold))
                    .foregroundStyle(.appPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !usesAccessibilityLayout {
                    Text(verbatim: fileDetailText)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 7)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var thumbnail: some View {
        if attachment.isImage {
            if let data = attachment.thumbnailData, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.appSecondary)
            }
        } else if attachment.mime.hasPrefix("text/") {
            fileIcon
        } else {
            ComposerDocumentThumbnail(attachment: attachment) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    fileIcon
                }
            }
        }
    }

    private var fileIcon: some View {
        FileIcon.resolve(attachment.name).image
            .resizable()
            .scaledToFit()
            .frame(width: 24, height: 24)
    }

    var fileDetailText: String {
        if let size = attachment.size {
            return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }
        let ext = URL(fileURLWithPath: attachment.name).pathExtension
        return ext.isEmpty ? String(localized: "FILE") : ext.localizedUppercase
    }
}
