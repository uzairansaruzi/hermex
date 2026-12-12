import SwiftUI
import UIKit

private let documentBadgeSize = CGSize(width: 58, height: 68)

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

private struct AttachmentBadge: ViewModifier {
    let mark: AttachmentTransfer.Mark?
    var compact = false
    var filename: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomLeading) {
                if let mark {
                    let size: CGFloat = compact ? 15 : 19
                    Image(systemName: mark.symbol)
                        .font(.system(size: compact ? 9 : 11, weight: .bold))
                        .foregroundStyle(mark == .preparing || mark == .uploading ? Color(.appOnAccent) : .white)
                        .frame(width: size, height: size)
                        .background(mark.color, in: Circle())
                        .overlay(Circle().stroke(Color(.appCanvas), lineWidth: 1.5))
                        .padding([.bottom, .leading], -3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard let mark else { return "" }
        guard let filename else { return mark.label }
        return String(localized: "\(filename), \(mark.label)")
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
                HStack(spacing: 10) {
                    ForEach(attachments) { attachment in
                        ComposerAttachmentThumbnailView(
                            attachment: attachment,
                            mark: transfer?[attachment.id],
                            isSending: sendingAttachmentIDs.contains(attachment.id),
                            onRemove: { onRemove(attachment.id) },
                            onOpen: { onPreview(attachment) }
                        )
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }
            .frame(height: stripHeight)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollPosition($position)
            .onChange(of: transfer?.highlightedFile?.id, initial: true) { _, id in
                if let id, attachments.contains(where: { $0.id == id }) { position.scrollTo(id: id) }
            }
        }
    }

    private var stripHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 132 : 108
    }
}

struct ComposerAttachmentPillPreview: View {
    let attachments: [PendingAttachment]
    let transfer: AttachmentTransfer?
    let onPreview: (PendingAttachment) -> Void
    let onExpand: () -> Void

    private let tileSize: CGFloat = 30
    private let visibleLimit = 3

    var body: some View {
        if !attachments.isEmpty {
            HStack(spacing: 4) {
                ForEach(attachments.prefix(visibleLimit)) { attachment in
                    Button {
                        onPreview(attachment)
                    } label: {
                        ComposerPillTile(attachment: attachment, tileSize: tileSize).equatable()
                    }
                    .buttonStyle(.chatTactile(.thumbnail))
                    .accessibilityLabel("Open attachment \(attachment.name)")
                    .modifier(AttachmentBadge(mark: transfer?[attachment.id], compact: true))
                }

                if attachments.count > visibleLimit {
                    let hidden = attachments.dropFirst(visibleLimit)
                    let highlighted = transfer?.highlightedFile.flatMap { file in
                        hidden.contains { $0.id == file.id } ? file : nil
                    }
                    let mark = highlighted?.mark ?? overflowMark(for: hidden)
                    let count = Text("+\(hidden.count)")
                        .font(AppFont.fixed(size: 11, weight: .bold))
                        .foregroundStyle(Color(.appTextSecondary))
                        .offset(y: mark == nil ? 0 : -2)
                        .frame(width: tileSize, height: tileSize)
                        .background(Color(.appFillTertiary), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Group {
                        if mark != nil {
                            Button(action: onExpand) { count }
                                .buttonStyle(.chatTactile(.thumbnail))
                        } else {
                            count
                        }
                    }
                    .accessibilityLabel(Text("\(hidden.count) more attachments"))
                    .modifier(AttachmentBadge(mark: mark, compact: true, filename: highlighted?.name))
                }
            }
        }
    }

    private func overflowMark(for hidden: ArraySlice<PendingAttachment>) -> AttachmentTransfer.Mark? {
        guard let transfer else { return nil }
        if hidden.contains(where: { transfer[$0.id] == .waiting }) { return .waiting }
        return hidden.allSatisfy { transfer[$0.id] == .done } ? .done : nil
    }
}

private struct ComposerPillTile: View, Equatable {
    let attachment: PendingAttachment
    let tileSize: CGFloat

    var body: some View {
        Group {
            if attachment.isImage,
               let thumbnailData = attachment.thumbnailData,
               let uiImage = UIImage(data: thumbnailData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else if attachment.isImage {
                placeholderTile(systemName: "photo")
            } else {
                ComposerDocumentThumbnail(attachment: attachment) { thumbnail in
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholderTile(systemName: "doc")
                    }
                }
            }
        }
        .frame(width: tileSize, height: tileSize)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func placeholderTile(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(.appTextSecondary))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.appFillTertiary))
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
    let mark: AttachmentTransfer.Mark?
    let isSending: Bool
    let onRemove: () -> Void
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onOpen) {
                ComposerAttachmentPreview(attachment: attachment, usesAccessibilityLayout: dynamicTypeSize.isAccessibilitySize)
                    .equatable()
            }
            .buttonStyle(.chatTactile(.thumbnail))
            .accessibilityLabel("Open attachment \(attachment.name)")
            .modifier(AttachmentBadge(mark: mark))

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(AppFont.fixed(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color(.appCanvas)))
                    .foregroundStyle(Color(.appText))
                    .overlay(Circle().stroke(Color(.appSeparator).opacity(0.35), lineWidth: 0.5))
            }
            .buttonStyle(.chatTactile(
                .icon,
                shadow: ChatTactileButtonStyle.Shadow(
                    color: .black,
                    opacity: 0.12,
                    radius: 3,
                    y: 1,
                    pressedOpacity: 0.06,
                    pressedRadius: 1,
                    pressedY: 0
                )
            ))
            .offset(x: RTLLayout.horizontalOffset(6, isRightToLeft: layoutDirection == .rightToLeft), y: -6)
            .accessibilityLabel("Remove attachment \(attachment.name)")
            .disabled(isSending)
        }
    }
}

private struct ComposerAttachmentPreview: View, Equatable {
    let attachment: PendingAttachment
    let usesAccessibilityLayout: Bool

    var body: some View {
        if attachment.isImage {
            imagePreview
        } else {
            filePreview
        }
    }

    @ViewBuilder
    private var imagePreview: some View {
        Group {
            if let thumbnailData = attachment.thumbnailData,
               let uiImage = UIImage(data: thumbnailData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.appFill))
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 30, weight: .regular))
                            .foregroundStyle(Color(.appTextTertiary))
                    )
            }
        }
        .frame(width: imagePreviewSize, height: imagePreviewSize)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(previewBorder(cornerRadius: 14))
        .accessibilityLabel("Image attachment \(attachment.name)")
    }

    private var filePreview: some View {
        HStack(alignment: .center, spacing: 12) {
            ComposerDocumentThumbnail(attachment: attachment) { thumbnail in
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: documentBadgeSize.width, height: documentBadgeSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(previewBorder(cornerRadius: 10))
                } else {
                    fileBadge
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(attachment.name)
                    .font(AppFont.subheadline(weight: .medium))
                    .foregroundStyle(Color(.appText))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(fileDetailText)
                    .font(AppFont.caption())
                    .foregroundStyle(Color(.appTextSecondary))
                    .lineLimit(usesAccessibilityLayout ? 2 : 1)
            }
            .frame(width: usesAccessibilityLayout ? 160 : 128, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, usesAccessibilityLayout ? 10 : 0)
        .frame(width: usesAccessibilityLayout ? 260 : 222)
        .frame(minHeight: usesAccessibilityLayout ? 112 : 92)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.appSurface))
        )
        .overlay(previewBorder(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("File attachment \(attachment.name), \(fileDetailText)")
    }

    private var fileBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(fileBadgeColor.opacity(0.15))

            VStack(spacing: 3) {
                Image(systemName: fileIconName)
                    .font(.system(size: 24, weight: .semibold))
                Text(fileExtensionLabel)
                    .font(AppFont.fixed(size: 9, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(fileBadgeColor)
        }
        .frame(width: documentBadgeSize.width, height: documentBadgeSize.height)
    }

    private func previewBorder(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .stroke(Color(.appSeparator).opacity(0.25), lineWidth: 0.5)
    }

    private var fileExtensionLabel: String {
        let ext = URL(fileURLWithPath: attachment.name).pathExtension.uppercased()
        return ext.isEmpty ? String(localized: "FILE") : String(ext.prefix(5))
    }

    private var fileIconName: String {
        switch URL(fileURLWithPath: attachment.name).pathExtension.lowercased() {
        case "csv", "tsv", "xls", "xlsx":
            "tablecells"
        case "json", "md", "txt", "log", "xml", "yaml", "yml":
            "doc.text"
        case "pdf":
            "doc.richtext"
        case "zip", "tar", "gz", "tgz":
            "archivebox"
        default:
            "doc"
        }
    }

    private var fileBadgeColor: Color {
        switch URL(fileURLWithPath: attachment.name).pathExtension.lowercased() {
        case "csv", "tsv", "xls", "xlsx":
            Color.green
        case "pdf":
            Color.red
        case "json", "md", "txt", "log", "xml", "yaml", "yml":
            Color.blue
        default:
            Color.accentColor
        }
    }

    private var fileDetailText: String {
        if let size = attachment.size {
            ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        } else {
            fileExtensionLabel
        }
    }

    private var imagePreviewSize: CGFloat {
        usesAccessibilityLayout ? 108 : 96
    }
}
