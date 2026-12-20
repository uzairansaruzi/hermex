import ImageIO
import SwiftUI
import UIKit

struct HermexPickedMedia: Sendable {
    let data: Data
    let filename: String
}

private enum HermexAttachmentPickerMode: Equatable {
    case menu
    case camera
}

enum HermexAttachmentSource {
    case files
    case photos
}

enum HermexAttachmentPickerPolicy {
    static let maximumBotAttachments = 8
    static let maximumSessionImages = 10

    static func availableCapacity(existingCount: Int, maximum: Int = maximumBotAttachments) -> Int {
        max(0, maximum - existingCount)
    }
}

struct HermexAttachmentLifecycleFence {
    private(set) var activeID: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        activeID = id
        return id
    }

    mutating func invalidate() {
        activeID = nil
    }

    mutating func consume(_ id: UUID) -> Bool {
        guard activeID == id else { return false }
        activeID = nil
        return true
    }
}

enum HermexPickedPhotoImporter {
    static func prepare(
        _ loaders: [@Sendable () async throws -> Data?],
        batchName: String
    ) async throws -> [HermexPickedMedia] {
        var prepared: [HermexPickedMedia] = []
        prepared.reserveCapacity(loaders.count)
        for (index, load) in loaders.enumerated() {
            try Task.checkCancellation()
            guard let data = try await load(), !data.isEmpty else {
                throw HermexAttachmentPickerError.unreadablePhoto
            }
            prepared.append(try await HermexAttachmentImageProcessor.prepare(
                data: data,
                filename: "\(batchName)_\(index + 1).jpg"
            ))
        }
        return prepared
    }
}

private enum HermexAttachmentPickerError: LocalizedError {
    case unreadablePhoto
    case photoTooLarge

    var errorDescription: String? {
        switch self {
        case .unreadablePhoto:
            String(localized: "Could not read one of the selected photos.")
        case .photoTooLarge:
            String(localized: "One of the selected photos is too large to attach.")
        }
    }
}

enum HermexAttachmentImageProcessor {
    private static let maximumSourceBytes = 32 * 1_024 * 1_024
    private static let maximumOutputBytes = 8 * 1_024 * 1_024

    static func prepare(data: Data, filename: String) async throws -> HermexPickedMedia {
        let worker = Task.detached(priority: .userInitiated) {
            try prepareSynchronously(data: data, filename: filename)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func prepareSynchronously(data: Data, filename: String) throws -> HermexPickedMedia {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= maximumSourceBytes else {
            throw HermexAttachmentPickerError.photoTooLarge
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw HermexAttachmentPickerError.unreadablePhoto
        }

        for edge in [3_072, 2_048, 1_536, 1_024] {
            try Task.checkCancellation()
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                thumbnailOptions as CFDictionary
            ) else {
                throw HermexAttachmentPickerError.unreadablePhoto
            }
            let alpha = image.alphaInfo
            let hasAlpha = alpha == .first || alpha == .last || alpha == .premultipliedFirst
                || alpha == .premultipliedLast || alpha == .alphaOnly
            for quality in hasAlpha ? [1.0] : [0.86, 0.72, 0.58] {
                try Task.checkCancellation()
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    output,
                    (hasAlpha ? "public.png" : "public.jpeg") as CFString,
                    1,
                    nil
                ) else {
                    throw HermexAttachmentPickerError.unreadablePhoto
                }
                let options: [CFString: Any] = hasAlpha
                    ? [:]
                    : [kCGImageDestinationLossyCompressionQuality: quality]
                CGImageDestinationAddImage(destination, image, options as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    throw HermexAttachmentPickerError.unreadablePhoto
                }
                if output.length <= maximumOutputBytes {
                    let base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
                    let safeBase = base.isEmpty ? "Photo" : base
                    let ext = hasAlpha ? "png" : "jpg"
                    return HermexPickedMedia(data: output as Data, filename: "\(safeBase).\(ext)")
                }
            }
        }
        throw HermexAttachmentPickerError.photoTooLarge
    }
}

enum HermexAttachmentPickerLayoutMetrics {
    static let menuMaximumWidth: CGFloat = 280
    static let menuLeadingPadding: CGFloat = 12

    static func menuWidth(containerWidth: CGFloat) -> CGFloat {
        min(menuMaximumWidth, max(1, containerWidth - (menuLeadingPadding * 2)))
    }
}

private struct HermexAttachmentPickerLayout {
    static let expandedMaximumWidth: CGFloat = 620
    static let expandedMaximumHeight: CGFloat = 700

    let panelSize: CGSize
    let leadingPadding: CGFloat
    let bottomPadding: CGFloat

    static func resolve(containerSize: CGSize, mode: HermexAttachmentPickerMode, menuRowCount: Int, showsTools: Bool) -> Self {
        let width = max(1, containerSize.width)
        let height = max(1, containerSize.height)
        let expanded = mode == .camera
        let edgePadding: CGFloat = expanded && width >= 700 ? 28 : 12
        let availableWidth = max(1, width - edgePadding * 2)
        let panelWidth = min(expanded ? expandedMaximumWidth : (showsTools ? 420 : HermexAttachmentPickerLayoutMetrics.menuMaximumWidth), availableWidth)
        let leadingPadding = expanded
            ? (width - panelWidth) / 2
            : HermexAttachmentPickerLayoutMetrics.menuLeadingPadding
        let bottomPadding: CGFloat = expanded ? (width >= 700 ? 18 : 8) : 74
        let availableHeight = max(1, height - bottomPadding - 12)
        let preferredExpandedHeight = max(460, height * 0.85)
        let menuHeight = showsTools ? CGFloat(menuRowCount) * 50 + 90 : CGFloat(menuRowCount) * 66 + 24
        let panelHeight = expanded
            ? min(expandedMaximumHeight, min(preferredExpandedHeight, availableHeight))
            : min(menuHeight, availableHeight)
        return Self(
            panelSize: CGSize(width: panelWidth, height: panelHeight),
            leadingPadding: leadingPadding,
            bottomPadding: bottomPadding
        )
    }
}

enum HermexAttachmentPickerPresentation {
    static let overlayHostAccessibilityIdentifier = "HermexAttachmentPickerOverlay"
}

struct HermexKeyboardRetainingOverlay<Overlay: View>: UIViewControllerRepresentable {
    @Environment(\.scenePhase) private var scenePhase
    let isPresented: Bool
    private let overlay: () -> Overlay

    init(isPresented: Bool, @ViewBuilder overlay: @escaping () -> Overlay) {
        self.isPresented = isPresented
        self.overlay = overlay
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view = HermexKeyboardGuideAnchorView()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.update(
            isPresented: isPresented,
            anchor: controller,
            overlay: AnyView(overlay().environment(\.scenePhase, scenePhase).appRootFont())
        )
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor final class Coordinator {
        private var host: UIHostingController<AnyView>?
        private var wantsPresentation = false
        private var latestOverlay = AnyView(EmptyView())

        func update(isPresented: Bool, anchor: UIViewController, overlay: AnyView) {
            wantsPresentation = isPresented
            latestOverlay = overlay

            guard isPresented else {
                removeOverlay()
                return
            }

            if let host {
                host.rootView = overlay
                return
            }

            guard let root = anchor.view.window?.rootViewController else {
                DispatchQueue.main.async { [weak self, weak anchor] in
                    guard let self, let anchor, self.wantsPresentation else { return }
                    self.attachIfPossible(to: anchor)
                }
                return
            }
            attach(to: root, anchor: anchor)
        }

        private func attachIfPossible(to anchor: UIViewController) {
            guard host == nil,
                  wantsPresentation,
                  let root = anchor.view.window?.rootViewController
            else { return }
            attach(to: root, anchor: anchor)
        }

        private func attach(to root: UIViewController, anchor: UIViewController) {
            guard let container = root.view.superview ?? root.view.window else { return }

            let host = UIHostingController(rootView: latestOverlay)
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            host.view.accessibilityViewIsModal = true
            host.view.accessibilityIdentifier = HermexAttachmentPickerPresentation.overlayHostAccessibilityIdentifier

            container.addSubview(host.view)
            let column = (anchor.parent ?? root).view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: root.view.topAnchor),
                host.view.leadingAnchor.constraint(equalTo: column.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                host.view.bottomAnchor.constraint(equalTo: root.view.keyboardLayoutGuide.topAnchor)
            ])
            self.host = host
        }

        func removeOverlay() {
            guard let host else { return }
            host.view.removeFromSuperview()
            self.host = nil
        }

        func stop() {
            wantsPresentation = false
            removeOverlay()
        }
    }
}

final class HermexKeyboardGuideAnchorView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        window?.rootViewController?.view.keyboardLayoutGuide.followsUndockedKeyboard = true
    }
}

struct HermexAttachmentPanelSurface: ViewModifier {
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    Color(.appSurface)
                } else {
                    Rectangle().fill(.appMaterial(.regularMaterial))
                }
            }
            .shadow(color: .black.opacity(0.24), radius: 27, y: 12)
            .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
    }
}

struct HermexAttachmentPickerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var errorMessage: String?
    @StateObject private var cameraController = HermexAttachmentCameraController()
    @State private var mode = HermexAttachmentPickerMode.menu
    @State private var preparationTask: Task<Void, Never>?
    @State private var preparationFence = HermexAttachmentLifecycleFence()
    @State private var activePreparationID: UUID?
    @State private var transitionTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var isDismissing = false

    let imageCapacity: Int
    let onChooseSource: (HermexAttachmentSource) -> Void
    var tools: [ComposerTool] = []
    var onChooseTool: (ComposerTool) -> Void = { _ in }
    var onRecordVoiceNote: (() -> Void)? = nil
    var onExpand: () -> Void = {}
    let onAdd: ([HermexPickedMedia]) -> Void
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = HermexAttachmentPickerLayout.resolve(
                containerSize: proxy.size, mode: mode, menuRowCount: onRecordVoiceNote == nil ? 3 : 4,
                showsTools: !tools.isEmpty
            )
            ZStack(alignment: .bottomLeading) {
                Button(action: dismissPicker) {
                    Color.black.opacity(isVisible ? (mode == .menu ? 0.08 : 0.2) : 0)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDismissing)
                .accessibilityLabel("Close attachment picker")

                panel(size: layout.panelSize)
                    .padding(.leading, layout.leadingPadding)
                    .padding(.bottom, layout.bottomPadding)
                    .opacity(isVisible ? 1 : 0)
                    .scaleEffect(isVisible ? 1 : 0.96, anchor: .bottomLeading)
                    .offset(y: isVisible ? 0 : 8)
                    .allowsHitTesting(!isDismissing)
            }
        }
        .presentationBackground(.clear)
        .interactiveDismissDisabled(isBusy || isDismissing)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismissPicker)
        .onAppear(perform: presentPicker)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                cancelPreparation()
            }
        }
        .onDisappear(perform: cancelLifecycle)
        .alert("Couldn’t add media", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func panel(size: CGSize) -> some View {
        ZStack {
            if mode == .menu { menuPanel.transition(.opacity) }
            if mode == .camera {
                HermexAttachmentCameraPanel(
                    controller: cameraController,
                    isBusy: isBusy,
                    onBack: backToMenu,
                    onCaptured: addCameraCapture
                )
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .modifier(HermexAttachmentPanelSurface(reduceTransparency: reduceTransparency))
        .compositingGroup()
        .clipShape(RoundedRectangle(cornerRadius: 46, style: .continuous))
    }

    private var menuPanel: some View {
        ScrollView {
            VStack(spacing: 0) {
                if !tools.isEmpty {
                    ComposerToolButtons(tools: tools, inMenu: true) { tool in
                        guard !isDismissing else { return }
                        onChooseTool(tool)
                        animateDismissal()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 7)
                }
                menuRows
            }
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Composer options")
    }

    @ViewBuilder private var menuRows: some View {
        menuRow(title: tools.isEmpty ? "Files" : "Attach File", systemImage: "paperclip", enabled: !isBusy) {
            choose(.files)
        }
        menuRow(title: "Camera", systemImage: "camera", enabled: imageChoicesAreEnabled) {
            onExpand()
            animate { mode = .camera }
        }
        menuRow(title: "Photos", systemImage: "photo.on.rectangle.angled", enabled: imageChoicesAreEnabled) {
            choose(.photos)
        }
        if let onRecordVoiceNote {
            menuRow(title: "Voice note", systemImage: "waveform", enabled: !isBusy) {
                guard !isDismissing else { return }
                onRecordVoiceNote()
                animateDismissal()
            }
        }
    }

    private func menuRow(
        title: LocalizedStringKey,
        systemImage: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Group {
            if tools.isEmpty {
                HermexAttachmentMenuRow(title: Text(title), systemImage: systemImage, action: action)
            } else {
                Button(action: action) {
                    HStack(spacing: 13) {
                        Image(systemName: systemImage)
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(.appSecondary)
                            .frame(width: 26)
                        Text(title)
                            .font(AppFont.body(weight: .medium))
                            .foregroundStyle(.appPrimary)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 21)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(!enabled)
    }

    private var isBusy: Bool {
        preparationTask != nil
    }

    private var imageChoicesAreEnabled: Bool {
        !isBusy && !isDismissing && imageCapacity > 0
    }

    private func choose(_ source: HermexAttachmentSource) {
        guard !isBusy, !isDismissing else { return }
        onChooseSource(source)
        animateDismissal()
    }

    private func backToMenu() {
        guard !isBusy else { return }
        animate { mode = .menu }
    }

    private func addCameraCapture(_ data: Data) {
        guard preparationTask == nil, imageCapacity > 0, !data.isEmpty else { return }
        let filename = "camera_\(Int(Date().timeIntervalSince1970)).jpg"
        let operationID = preparationFence.begin()
        activePreparationID = operationID
        preparationTask = Task { @MainActor in
            defer {
                if activePreparationID == operationID {
                    preparationFence.invalidate()
                    activePreparationID = nil
                    preparationTask = nil
                }
            }
            do {
                let photo = try await HermexAttachmentImageProcessor.prepare(data: data, filename: filename)
                try Task.checkCancellation()
                guard preparationFence.consume(operationID) else { return }
                onAdd([photo])
                animateDismissal()
            } catch is CancellationError {
                return
            } catch {
                guard preparationFence.consume(operationID) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelPreparation() {
        preparationFence.invalidate()
        activePreparationID = nil
        preparationTask?.cancel()
        preparationTask = nil
    }

    private func cancelLifecycle() {
        cancelPreparation()
        transitionTask?.cancel()
        transitionTask = nil
    }

    private func presentPicker() {
        guard !isVisible else { return }
        guard !reduceMotion else {
            isVisible = true
            return
        }
        transitionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.2)) {
                isVisible = true
            }
            transitionTask = nil
        }
    }

    private func animateDismissal() {
        guard !isDismissing else { return }
        isDismissing = true
        transitionTask?.cancel()

        guard !reduceMotion else {
            onDismiss()
            return
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            isVisible = false
        }
        transitionTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }

    private func dismissPicker() {
        cancelPreparation()
        animateDismissal()
    }

    private func animate(_ changes: () -> Void) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28), changes)
    }
}

struct HermexAttachmentMenuRow: View {
    let title: Text
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .frame(width: 42, height: 42)
                    .background(.primary.opacity(0.08), in: Circle())
                title
                    .font(AppFont.title3(weight: .regular))
                    .foregroundStyle(.appPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
