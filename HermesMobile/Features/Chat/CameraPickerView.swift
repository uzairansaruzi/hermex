@preconcurrency import AVFoundation
import Combine
import SwiftUI
import UIKit

enum HermexAttachmentCameraStatus: Equatable {
    case idle
    case requestingPermission
    case configuring
    case ready
    case capturing
    case denied
    case restricted
    case unavailable
    case interrupted
    case failed(String)
}
enum HermexAttachmentCameraPermissionPolicy {
    static func status(for authorization: AVAuthorizationStatus) -> HermexAttachmentCameraStatus {
        switch authorization {
        case .authorized: .configuring
        case .notDetermined: .requestingPermission
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unavailable
        }
    }
}

final class HermexAttachmentCameraController: NSObject, ObservableObject, @unchecked Sendable {
    @Published private(set) var status: HermexAttachmentCameraStatus = .idle
    @Published private(set) var captureDevice: AVCaptureDevice?
    @Published private(set) var cameraPosition: AVCaptureDevice.Position = .back
    @Published private(set) var captureErrorMessage: String?
    @Published private(set) var flashMode: AVCaptureDevice.FlashMode = .auto
    @Published private(set) var supportsFlash = false

    let session = AVCaptureSession()

    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.hermex.attachment-camera.session")
    private var videoInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var activeToken: UUID?
    private var captureRotationAngle: CGFloat = 0
    private var captureCompletion: (@MainActor (Result<Data, Error>) -> Void)?
    private var captureFence = HermexAttachmentLifecycleFence()
    private var captureGenerationsBySettingsID: [Int64: UUID] = [:]
    private var notificationTokens: [NSObjectProtocol] = []
    private var pinch: (device: AVCaptureDevice, startZoom: CGFloat)?
    private static let maximumZoomOverWideAngle: CGFloat = 10

    override init() {
        super.init()
        observeSessionLifecycle()
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    @MainActor
    func start() {
        let token = UUID()
        publish(status: HermexAttachmentCameraPermissionPolicy.status(
            for: AVCaptureDevice.authorizationStatus(for: .video)
        ))
        sessionQueue.async { [weak self] in self?.activeToken = token }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart(token: token)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureAndStart(token: token)
                } else {
                    self.publish(status: .denied, ifActive: token)
                }
            }
        case .denied:
            publish(status: .denied, ifActive: token)
        case .restricted:
            publish(status: .restricted, ifActive: token)
        @unknown default:
            publish(status: .unavailable, ifActive: token)
        }
    }

    @MainActor
    func stop() {
        captureFence.invalidate()
        captureCompletion = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activeToken = nil
            self.pinch = nil
            self.captureGenerationsBySettingsID.removeAll()
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
        publish(status: .idle)
        publishCaptureError(nil)
    }

    @MainActor
    func setCaptureRotationAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in self?.captureRotationAngle = angle }
    }

    @MainActor
    func zoom(byPinch magnification: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let pinch = self.pinch ?? (device, device.videoZoomFactor)
            self.pinch = pinch
            guard pinch.device === device,
                  (try? device.lockForConfiguration()) != nil
            else { return }
            let maximum = min(
                device.maxAvailableVideoZoomFactor,
                Self.wideAngleZoomFactor(for: device) * Self.maximumZoomOverWideAngle
            )
            device.videoZoomFactor = min(max(pinch.startZoom * magnification, device.minAvailableVideoZoomFactor), maximum)
            device.unlockForConfiguration()
        }
    }

    @MainActor
    func endPinch() {
        sessionQueue.async { [weak self] in self?.pinch = nil }
    }

    @MainActor
    func cycleFlashMode() {
        flashMode = switch flashMode {
        case .auto: .on
        case .on: .off
        default: .auto
        }
    }

    func detachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        sessionQueue.async {
            layer.session = nil
        }
    }

    @MainActor
    func capturePhoto(completion: @MainActor @escaping (Result<Data, Error>) -> Void) {
        guard status == .ready else { return }
        status = .capturing
        captureErrorMessage = nil
        let captureGeneration = captureFence.begin()
        captureCompletion = completion
        let flashMode = flashMode

        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else {
                self?.completeCapture(
                    .failure(HermexAttachmentCameraError.sessionUnavailable),
                    generation: captureGeneration
                )
                return
            }

            let settings: AVCapturePhotoSettings
            if self.photoOutput.availablePhotoCodecTypes.contains(.jpeg) {
                settings = AVCapturePhotoSettings(format: [
                    AVVideoCodecKey: AVVideoCodecType.jpeg
                ])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.photoQualityPrioritization = .balanced
            if self.photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }

            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(self.captureRotationAngle) {
                connection.videoRotationAngle = self.captureRotationAngle
            }
            self.captureGenerationsBySettingsID[settings.uniqueID] = captureGeneration
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    @MainActor
    func switchCamera() {
        guard status == .ready else { return }
        status = .configuring
        sessionQueue.async { [weak self] in
            guard let self, let token = self.activeToken else { return }
            let nextPosition: AVCaptureDevice.Position = self.videoInput?.device.position == .front
                ? .back
                : .front
            guard let device = Self.camera(position: nextPosition) else {
                self.publish(status: .ready, ifActive: token)
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                self.session.beginConfiguration()
                if let current = self.videoInput {
                    self.session.removeInput(current)
                }
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.videoInput = input
                    self.publishDevice(device, ifActive: token)
                } else if let current = self.videoInput, self.session.canAddInput(current) {
                    self.session.addInput(current)
                }
                self.session.commitConfiguration()
                self.videoInput.map { Self.startAtWideAngleFraming($0.device) }
                self.publish(status: .ready, ifActive: token)
            } catch {
                self.publish(status: .failed(String(localized: "Camera switching failed.")), ifActive: token)
            }
        }
    }

    private func configureAndStart(token: UUID) {
        publish(status: .configuring, ifActive: token)
        sessionQueue.async { [weak self] in
            guard let self, self.activeToken == token else { return }
            do {
                if !self.isConfigured {
                    try self.configureSession(token: token)
                }
                guard self.activeToken == token else { return }
                self.videoInput.map { Self.startAtWideAngleFraming($0.device) }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                self.publish(status: .ready, ifActive: token)
            } catch HermexAttachmentCameraError.cameraUnavailable {
                self.publish(status: .unavailable, ifActive: token)
            } catch {
                self.publish(status: .failed(String(localized: "Camera could not start.")), ifActive: token)
            }
        }
    }

    private func configureSession(token: UUID) throws {
        guard let device = Self.camera(position: .back) else {
            throw HermexAttachmentCameraError.cameraUnavailable
        }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photoOutput) else {
            throw HermexAttachmentCameraError.sessionUnavailable
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .balanced
        videoInput = input
        isConfigured = true
        publishDevice(device, ifActive: token)
    }

    private static func camera(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let deviceTypes: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera]
        return deviceTypes.lazy
            .compactMap { AVCaptureDevice.default($0, for: .video, position: position) }
            .first ?? AVCaptureDevice.default(for: .video)
    }

    private static func wideAngleZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        guard device.constituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }),
              let switchOverFactor = device.virtualDeviceSwitchOverVideoZoomFactors.first
        else { return 1 }
        return CGFloat(truncating: switchOverFactor)
    }

    private static func startAtWideAngleFraming(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = wideAngleZoomFactor(for: device)
        device.unlockForConfiguration()
    }

    private func observeSessionLifecycle() {
        let center = NotificationCenter.default
        notificationTokens = [
            center.addObserver(
                forName: AVCaptureSession.wasInterruptedNotification,
                object: session,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async {
                    guard let token = self.activeToken else { return }
                    self.publish(status: .interrupted, ifActive: token)
                }
            },
            center.addObserver(
                forName: AVCaptureSession.interruptionEndedNotification,
                object: session,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async {
                    guard let token = self.activeToken else { return }
                    if !self.session.isRunning { self.session.startRunning() }
                    self.publish(status: .ready, ifActive: token)
                }
            },
            center.addObserver(
                forName: AVCaptureSession.runtimeErrorNotification,
                object: session,
                queue: nil
            ) { [weak self] notification in
                guard let self else { return }
                let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
                self.sessionQueue.async {
                    guard let token = self.activeToken else { return }
                    if error?.code == .mediaServicesWereReset {
                        if !self.session.isRunning { self.session.startRunning() }
                        self.publish(status: .ready, ifActive: token)
                    } else {
                        self.publish(status: .failed(String(localized: "Camera became unavailable.")), ifActive: token)
                    }
                }
            }
        ]
    }

    private func publish(status: HermexAttachmentCameraStatus, ifActive token: UUID? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let token {
                self.sessionQueue.async { [weak self] in
                    guard let self, self.activeToken == token else { return }
                    DispatchQueue.main.async { [weak self] in self?.status = status }
                }
            } else {
                self.status = status
            }
        }
    }

    private func publishDevice(_ device: AVCaptureDevice, ifActive token: UUID) {
        sessionQueue.async { [weak self] in
            guard let self, self.activeToken == token else { return }
            let supportsFlash = self.photoOutput.supportedFlashModes.contains(.on)
            DispatchQueue.main.async { [weak self] in
                self?.captureDevice = device
                self?.cameraPosition = device.position
                self?.supportsFlash = supportsFlash
            }
        }
    }

    private func publishCaptureError(_ message: String?) {
        DispatchQueue.main.async { [weak self] in self?.captureErrorMessage = message }
    }

    private func completeCapture(_ result: Result<Data, Error>, generation: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.captureFence.consume(generation) else { return }
            if self.status == .capturing {
                self.status = .ready
            }
            if case .failure = result {
                self.captureErrorMessage = String(localized: "Photo capture failed. Try again.")
            }
            let completion = self.captureCompletion
            self.captureCompletion = nil
            completion?(result)
        }
    }
}

extension HermexAttachmentCameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let result: Result<Data, Error>
        if let error {
            result = .failure(error)
        } else if let data = photo.fileDataRepresentation(), !data.isEmpty {
            result = .success(data)
        } else {
            result = .failure(HermexAttachmentCameraError.missingPhotoData)
        }
        let settingsID = photo.resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self,
                  let generation = self.captureGenerationsBySettingsID.removeValue(forKey: settingsID)
            else { return }
            self.completeCapture(result, generation: generation)
        }
    }
}

private enum HermexAttachmentCameraError: Error {
    case cameraUnavailable
    case sessionUnavailable
    case missingPhotoData
}

struct HermexAttachmentCameraPanel: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var controller: HermexAttachmentCameraController
    let isBusy: Bool
    let onBack: () -> Void
    let onCaptured: (Data) -> Void
    @GestureState private var isPinching = false
    @State private var showsOptions = false

    var body: some View {
        ZStack {
            Color.black
            if let device = controller.captureDevice {
                HermexAttachmentCameraPreview(
                    session: controller.session,
                    device: device,
                    onCaptureAngleChanged: controller.setCaptureRotationAngle,
                    detachPreviewLayer: controller.detachPreviewLayer
                )
                .transition(.opacity)
            }

            statusOverlay

            LinearGradient(
                colors: [.clear, .black.opacity(0.48)],
                startPoint: .center,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            controls
        }
        .contentShape(Rectangle())
        .gesture(pinchToZoom)
        .onChange(of: isPinching) { _, pinching in
            if !pinching { controller.endPinch() }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controller.captureDevice != nil)
        .onAppear {
            if scenePhase == .active { controller.start() }
        }
        .onDisappear { controller.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                controller.start()
            } else {
                controller.stop()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera attachment picker")
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch controller.status {
        case .idle, .requestingPermission, .configuring:
            ProgressView()
                .tint(.white)
                .controlSize(.large)
                .accessibilityLabel("Starting camera")
        case .denied, .restricted:
            VStack(spacing: 12) {
                Image(systemName: "camera.fill")
                    .font(AppFont.title())
                Text("Camera access is off")
                    .font(AppFont.headline())
                Text("Allow camera access in Settings to take a photo for this chat.")
                    .font(AppFont.caption())
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                Button("Open Settings", action: openSettings)
                    .buttonStyle(.appProminent)
                    .tint(.accentColor)
            }
            .foregroundStyle(.white)
            .padding(32)
        case .unavailable:
            cameraMessage("Camera unavailable")
        case .interrupted:
            cameraMessage("Camera paused")
        case .failed(let message):
            cameraMessage("Camera unavailable", detail: message)
        case .ready, .capturing:
            if let message = controller.captureErrorMessage {
                Text(message)
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(.bottom, 108)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private var controls: some View {
        HStack(alignment: .center) {
            cameraControl(
                systemImage: "chevron.left",
                label: "Back to attachment choices",
                enabled: !isBusy,
                action: onBack
            )

            Spacer()

            Button {
                controller.capturePhoto { result in
                    if case .success(let data) = result { onCaptured(data) }
                }
            } label: {
                ZStack {
                    Circle().fill(.white.opacity(controller.status == .ready ? 1 : 0.48))
                    Circle().stroke(.white.opacity(0.72), lineWidth: 4).padding(-7)
                    if controller.status == .capturing {
                        ProgressView().tint(.black)
                    }
                }
                .frame(width: 66, height: 66)
            }
            .buttonStyle(.plain)
            .disabled(controller.status != .ready || isBusy)
            .accessibilityLabel("Take photo")

            Spacer()

            AdaptiveGlassContainer(spacing: 12) {
                cameraControl(
                    systemImage: showsOptions ? "xmark" : "ellipsis",
                    label: showsOptions ? "Hide camera options" : "Camera options",
                    action: toggleOptions
                )
                .overlay(alignment: .bottom) {
                    if showsOptions {
                        cameraOptions
                            .padding(.bottom, 60)
                            .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
                    }
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 25)
        .padding(.bottom, 25)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var cameraOptions: some View {
        VStack(spacing: 12) {
            if controller.supportsFlash {
                cameraControl(
                    systemImage: flashSymbol,
                    label: "Flash",
                    enabled: !isBusy,
                    action: controller.cycleFlashMode
                )
                .accessibilityValue(flashModeName)
            }
            cameraControl(
                systemImage: "arrow.triangle.2.circlepath.camera",
                label: "Switch camera",
                enabled: controller.status == .ready && !isBusy,
                action: controller.switchCamera
            )
        }
    }

    private var flashSymbol: String {
        switch controller.flashMode {
        case .on: "bolt.fill"
        case .off: "bolt.slash.fill"
        default: "bolt.badge.automatic.fill"
        }
    }

    private var flashModeName: Text {
        switch controller.flashMode {
        case .on: Text("On")
        case .off: Text("Off")
        default: Text("Auto")
        }
    }

    private var pinchToZoom: some Gesture {
        MagnifyGesture()
            .updating($isPinching) { _, pinching, _ in pinching = true }
            .onChanged { controller.zoom(byPinch: $0.magnification) }
    }

    private func toggleOptions() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            showsOptions.toggle()
        }
    }

    private func cameraControl(
        systemImage: String,
        label: LocalizedStringKey,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(AppFont.body(weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.45))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
                .adaptiveGlass(isInteractive: enabled, fallbackMaterial: .ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func cameraMessage(_ title: LocalizedStringKey, detail: String? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "camera.fill")
                .font(AppFont.title())
            Text(title).font(AppFont.headline())
            if let detail {
                Text(detail)
                    .font(AppFont.caption())
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.white)
        .padding(32)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private struct HermexAttachmentCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice
    let onCaptureAngleChanged: (CGFloat) -> Void
    let detachPreviewLayer: (AVCaptureVideoPreviewLayer) -> Void

    func makeUIView(context: Context) -> HermexAttachmentCameraPreviewView {
        let view = HermexAttachmentCameraPreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: HermexAttachmentCameraPreviewView, context: Context) {
        view.detachPreviewLayer = detachPreviewLayer
        view.update(device: device, onCaptureAngleChanged: onCaptureAngleChanged)
    }

    static func dismantleUIView(_ view: HermexAttachmentCameraPreviewView, coordinator: Void) {
        view.teardown()
        if let detach = view.detachPreviewLayer {
            detach(view.previewLayer)
        } else {
            view.previewLayer.session = nil
        }
    }
}

private final class HermexAttachmentCameraPreviewView: UIView, @unchecked Sendable {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        guard let layer = layer as? AVCaptureVideoPreviewLayer else {
            preconditionFailure("Camera preview must use AVCaptureVideoPreviewLayer")
        }
        return layer
    }

    private var configuredDeviceID: String?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewObservation: NSKeyValueObservation?
    private var captureObservation: NSKeyValueObservation?
    private var captureAngleChanged: ((CGFloat) -> Void)?
    var detachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)?

    func update(device: AVCaptureDevice, onCaptureAngleChanged: @escaping (CGFloat) -> Void) {
        captureAngleChanged = onCaptureAngleChanged
        guard configuredDeviceID != device.uniqueID else { return }
        teardown()
        configuredDeviceID = device.uniqueID

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        previewObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            guard let view = self else { return }
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async { [weak view] in
                guard let view, let connection = view.previewLayer.connection else { return }
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
        }
        captureObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelCapture,
            options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            guard let view = self else { return }
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            DispatchQueue.main.async { [weak view] in view?.captureAngleChanged?(angle) }
        }
    }

    func teardown() {
        previewObservation?.invalidate()
        captureObservation?.invalidate()
        previewObservation = nil
        captureObservation = nil
        rotationCoordinator = nil
        configuredDeviceID = nil
    }
}
