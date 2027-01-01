import AVFoundation
import Foundation
import Observation
import os
import OSLog
import Speech
import UIKit

typealias ComposerTranscriber = @MainActor (Data, String) async throws -> TranscribeResponse
typealias ComposerLiveTranscriber = @MainActor (_ sampleRate: Int) -> any ComposerLiveTranscribing

@MainActor
protocol ComposerLiveTranscribing: AnyObject, Sendable {
    var onPartial: ((String) -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    var onAudioLimit: (() -> Void)? { get set }
    nonisolated func push(_ pcm: Data)
    nonisolated func abandon()
    func finish() async throws -> String
    func cancel()
}

struct ComposerVoiceRecording {
    let url: URL
    let transcribe: ComposerTranscriber
    let providerPreference: ComposerSTTProviderPreference
    let allowsRetry: Bool
    var duration: TimeInterval = 0
}

struct ComposerFailedTake {
    let recording: ComposerVoiceRecording
    let reason: String
    var isRetrying = false
}

private enum ComposerTakeRetry {
    case unavailable, onDeviceOnly, available
}

@MainActor
@Observable
final class ComposerVoiceInputController {
    enum State: Equatable {
        case idle
        case requestingPermission
        case listening
        case serverListening
        case transcribing
    }

    private(set) var state: State = .idle {
        didSet {
            if state == .listening || state == .serverListening {
                recordingLease.acquire()
                startMetering()
            } else {
                recordingLease.release()
                stopMetering()
                dictationPreview = nil
            }
            if state == .listening || state == .serverListening { discardFailedTake() }
            isTryingOnDevice = false
        }
    }
    private(set) var isTryingOnDevice = false
    private(set) var failedTake: ComposerFailedTake?
    @ObservationIgnored private var draftFailedTake: ComposerFailedTake?
    private(set) var dictationPreview: String?
    private(set) var errorMessage: String?
    private(set) var deniedPermission: ComposerVoicePermission?
    private(set) var captureStartedAt: Date?
    @ObservationIgnored let levelMeter = ComposerVoiceLevelMeter()

    private let speechRecognizerFactory: (Locale) -> (any ComposerSpeechRecognizing)?
    private let supportedLocales: () -> Set<Locale>
    private let audioEngineFactory: () -> AVAudioEngine
    private var speechRecognizer: (any ComposerSpeechRecognizing)?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let serverRecorder: any ComposerServerRecording
    private let liveAudioCapture: any ComposerLiveAudioCapturing
    private var liveTranscription: (any ComposerLiveTranscribing)?
    private var recording: ComposerVoiceRecording?
    private var draftUpdateSession = ComposerVoiceDraftUpdateSession()
    private var draftState: (() -> ComposerVoiceDraftState)?
    private var updateDraft: ((ComposerVoiceDraftUpdate) -> Void)?
    private var activatedAudioSessionForRecording = false
    private var audioTapInstalled = false
    private var ownsAudioCapture = false
    @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
    @ObservationIgnored private var toggleTask: Task<Void, Never>?
    @ObservationIgnored private var meteringTask: Task<Void, Never>?
    @ObservationIgnored private let onDeviceDecibels = OSAllocatedUnfairLock<Float?>(initialState: nil)
    private var activeTranscriptionID: UUID?
    @ObservationIgnored private let recordingLease = ComposerDictationLease.live()
    private static weak var captureOwner: ComposerVoiceInputController?
    private var startID: UUID?
    private var recognitionID: UUID?
    private var isSuspended = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    private var resumeWaiter: CheckedContinuation<Void, Never>?
    private let microphonePermission: () async -> Bool
    private let speechAuthorization: () async -> SFSpeechRecognizerAuthorizationStatus
    private let mayRecord: @MainActor () -> Bool
    private let logger = Logger.hermesVoiceInput

    @ObservationIgnored var transcribe: ComposerTranscriber?
    @ObservationIgnored var transcribeLive: ComposerLiveTranscriber?
    @ObservationIgnored var providerPreference = ComposerSTTProviderPreference.defaultValue
    @ObservationIgnored var allowsRetry = false

    init(
        speechRecognizerFactory: @escaping (Locale) -> (any ComposerSpeechRecognizing)? = { SFSpeechRecognizer(locale: $0) },
        supportedLocales: @escaping () -> Set<Locale> = { SFSpeechRecognizer.supportedLocales() },
        audioEngineFactory: @escaping () -> AVAudioEngine = { AVAudioEngine() },
        microphonePermission: @escaping () async -> Bool = { await AVAudioApplication.requestRecordPermission() },
        speechAuthorization: @escaping () async -> SFSpeechRecognizerAuthorizationStatus = {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        },
        serverRecorder: (any ComposerServerRecording)? = nil,
        liveAudioCapture: (any ComposerLiveAudioCapturing)? = nil,
        mayRecord: @escaping @MainActor () -> Bool = {
            UIApplication.shared.applicationState == .active && !AppLock.shared.isLocked
        }
    ) {
        self.speechRecognizerFactory = speechRecognizerFactory
        self.supportedLocales = supportedLocales
        self.audioEngineFactory = audioEngineFactory
        self.microphonePermission = microphonePermission
        self.speechAuthorization = speechAuthorization
        self.mayRecord = mayRecord
        self.serverRecorder = serverRecorder ?? ComposerServerAudioRecorder()
        self.liveAudioCapture = liveAudioCapture ?? ComposerLiveAudioCapture()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began { self.suspend() }
                else if type == .ended { self.resume() }
            }
        }
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }

    var isListening: Bool {
        state == .listening || state == .serverListening || state == .transcribing
    }

    var isRequestingPermission: Bool {
        state == .requestingPermission
    }

    @discardableResult
    func scheduleToggle(
        draftState: @escaping () -> ComposerVoiceDraftState,
        updateDraft: @escaping (ComposerVoiceDraftUpdate) -> Void
    ) -> Task<Void, Never> {
        toggleTask?.cancel()
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.toggle(draftState: draftState, updateDraft: updateDraft)
        }
        toggleTask = task
        return task
    }

    func toggle(
        draftState: @escaping () -> ComposerVoiceDraftState,
        updateDraft: @escaping (ComposerVoiceDraftUpdate) -> Void
    ) async {
        guard !Task.isCancelled else { return }
        if isListening {
            stopKeepingTranscript()
        } else {
            await start(draftState: draftState, updateDraft: updateDraft)
        }
    }

    func suspend() {
        toggleTask?.cancel()
        toggleTask = nil
        guard !isSuspended else { return }
        isSuspended = true
        startID = nil
        switch state {
        case .serverListening:
            cancelLiveTranscription()
            stopAudio(cancelTask: true)
            noteRecordingDuration()
            state = .transcribing
        case .listening, .requestingPermission:
            stopKeepingTranscript()
        case .idle, .transcribing:
            break
        }
    }

    func resume() {
        guard mayRecord() else { return }
        isSuspended = false
        resumeWaiter?.resume()
        resumeWaiter = nil
        if state == .transcribing, transcriptionTask == nil, let recording {
            beginTranscription(of: recording)
        }
    }

    private func waitUntilResumed() async {
        if !mayRecord() { isSuspended = true }
        if isSuspended, !Task.isCancelled {
            await withCheckedContinuation { resumeWaiter = $0 }
        }
    }

    func stopKeepingTranscript() {
        startID = nil
        switch state {
        case .serverListening:
            stopServerRecordingAndTranscribe()
        case .transcribing:
            cancelServerTranscription()
            stopAcceptingDraftUpdates()
            stopAudio(cancelTask: true)
            state = .idle
        case .idle, .requestingPermission, .listening:
            stopAcceptingDraftUpdates()
            stopAudio(cancelTask: false)
            state = .idle
        }
    }

    func cancel() {
        if let draftState, let updateDraft, let restored = draftUpdateSession.restoredDraft(current: draftState()) {
            updateDraft(restored)
        }
        stopBeforeSubmittingDraft()
    }

    func retryFailedTake(
        draftState: @escaping () -> ComposerVoiceDraftState,
        updateDraft: @escaping (ComposerVoiceDraftUpdate) -> Void
    ) {
        guard state == .idle, transcriptionTask == nil, var take = failedTake else { return }
        dismissError()
        self.draftState = draftState
        self.updateDraft = updateDraft
        take.isRetrying = true
        failedTake = take
        beginTranscription(of: take.recording)
    }

    func discardFailedTake() {
        guard let failedTake else { return }
        if failedTake.isRetrying { interruptRetry() }
        try? FileManager.default.removeItem(at: failedTake.recording.url)
        self.failedTake = nil
    }

    func prepareToSubmitDraft() {
        if isListening {
            stopBeforeSubmittingDraft()
        } else if failedTake?.isRetrying == true {
            interruptRetry()
        }
    }

    func beginFollowUp() {
        stopBeforeSubmittingDraft()
        dismissError()
        draftFailedTake = failedTake
        failedTake = nil
    }

    func endFollowUp() {
        stopBeforeSubmittingDraft()
        dismissError()
        discardFailedTake()
        failedTake = draftFailedTake
        draftFailedTake = nil
    }

    func leaveComposer() {
        stopBeforeSubmittingDraft()
        discardFailedTake()
        failedTake = draftFailedTake
        draftFailedTake = nil
        discardFailedTake()
    }

    private func interruptRetry() {
        cancelServerTranscription()
        stopAcceptingDraftUpdates()
    }

    func dismissError() {
        deniedPermission = nil
        errorMessage = nil
    }

    func stopBeforeSubmittingDraft() {
        toggleTask?.cancel()
        toggleTask = nil
        startID = nil
        cancelServerTranscription()
        stopAcceptingDraftUpdates()
        stopAudio(cancelTask: true)
        state = .idle
    }

    private func start(
        draftState: @escaping () -> ComposerVoiceDraftState,
        updateDraft: @escaping (ComposerVoiceDraftUpdate) -> Void
    ) async {
        guard state == .idle, mayRecord(), !Task.isCancelled else { return }
        if let owner = Self.captureOwner, owner !== self { owner.stopBeforeSubmittingDraft() }
        Self.captureOwner = self
        isSuspended = false
        let id = UUID()
        startID = id

        logger.info("Voice input start requested")
        dismissError()
        cancelServerTranscription()
        draftUpdateSession.begin(draftState())
        self.draftState = draftState
        self.updateDraft = updateDraft
        state = .requestingPermission

        let canUseServer = transcribe != nil
        let canUseOnDevice = onDeviceSpeechRecognizerForRecording() != nil
        let providers = ComposerSTTProviderPolicy.orderedProviders(
            preference: providerPreference,
            serverConfigured: canUseServer,
            onDeviceSupported: canUseOnDevice
        )

        guard let provider = providers.first else {
            fail(providerPreference == .onDeviceOnly
                ? String(localized: "On-device speech recognition is not available for the current locale.")
                : String(localized: "Speech-to-text is not available right now."))
            return
        }

        await start(provider: provider, startID: id)
        if Task.isCancelled, startID == id { stopBeforeSubmittingDraft() }
    }

    private func start(provider: ComposerSTTProvider, startID: UUID) async {
        switch provider {
        case .server:
            await startServerProvider(startID: startID)
        case .onDevice:
            await startOnDeviceProvider(startID: startID)
        }
    }

    private func startServerProvider(startID: UUID) async {
        let isMicrophonePermissionGranted = await microphonePermission()
        logger.info("Server voice input microphone permission completed granted=\(isMicrophonePermissionGranted, privacy: .public)")
        guard self.startID == startID, state == .requestingPermission, !Task.isCancelled else { return }
        guard isMicrophonePermissionGranted else {
            fail(
                String(localized: "Microphone access is disabled. Enable it in Settings to use voice input."),
                denied: .microphone
            )
            return
        }

        guard mayRecord() else {
            fail(ComposerVoiceInputError.appNotActive.localizedDescription)
            return
        }

        guard let transcribe else {
            fail(String(localized: "Server speech-to-text is not configured."))
            return
        }

        do {
            try startServerRecording(transcribe: transcribe)
            state = .serverListening
        } catch {
            await fallbackOrFail(from: .server, message: error.localizedDescription)
        }
    }

    private func startOnDeviceProvider(startID: UUID) async {
        guard let speechRecognizer = onDeviceSpeechRecognizerForRecording() else {
            await fallbackOrFail(
                from: .onDevice,
                message: String(localized: "On-device speech recognition is not available for the current locale.")
            )
            return
        }

        let speechStatus = await speechAuthorization()
        logger.info("Voice input speech authorization completed status=\(speechStatus.rawValue, privacy: .public)")
        guard self.startID == startID, state == .requestingPermission, !Task.isCancelled else { return }
        guard speechStatus == .authorized else {
            await fallbackOrFail(
                from: .onDevice,
                message: Self.speechAuthorizationMessage(for: speechStatus),
                denied: speechStatus == .denied ? .speechRecognition : nil
            )
            return
        }

        let isMicrophonePermissionGranted = await microphonePermission()
        logger.info("Voice input microphone permission completed granted=\(isMicrophonePermissionGranted, privacy: .public)")
        guard self.startID == startID, state == .requestingPermission, !Task.isCancelled else { return }
        guard isMicrophonePermissionGranted else {
            fail(
                String(localized: "Microphone access is disabled. Enable it in Settings to use voice input."),
                denied: .microphone
            )
            return
        }

        guard mayRecord() else {
            fail(ComposerVoiceInputError.appNotActive.localizedDescription)
            return
        }

        do {
            try startRecognition(speechRecognizer: speechRecognizer)
            state = .listening
        } catch {
            await fallbackOrFail(from: .onDevice, message: error.localizedDescription)
        }
    }

    private func fallbackOrFail(
        from failedProvider: ComposerSTTProvider,
        message: String,
        denied: ComposerVoicePermission? = nil
    ) async {
        guard let id = startID, !Task.isCancelled, !isSuspended else { return }
        let fallback = ComposerSTTProviderPolicy.fallbackProvider(
            after: failedProvider,
            preference: providerPreference,
            serverConfigured: transcribe != nil,
            onDeviceSupported: onDeviceSpeechRecognizerForRecording() != nil
        )

        guard let fallback else {
            fail(message, denied: denied)
            return
        }

        logger.info("Voice input falling back after \(String(describing: failedProvider), privacy: .public)")
        state = .requestingPermission
        await start(provider: fallback, startID: id)
    }

    static let serverRecordingSettings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: serverRecordingSampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: serverRecordingBitrate
    ]

    static let serverRecordingSampleRate = 24_000.0
    static let serverRecordingBitrate = 48_000
    static let serverRecordingFileExtension = "m4a"
    static let maximumServerRecordingUploadBytes = 19 * 1_024 * 1_024
    static let liveTranscriptionSampleRate = 24_000

    static func serverRecordingFileSize(at url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize else {
            throw CocoaError(.fileReadUnknown)
        }
        return size
    }

    static func loadServerRecordingForUpload(
        fileSize: Int,
        dataLoader: () throws -> Data
    ) rethrows -> Data? {
        guard fileSize <= maximumServerRecordingUploadBytes else {
            return nil
        }
        return try dataLoader()
    }

    private func startServerRecording(transcribe: @escaping ComposerTranscriber) throws {
        stopAudio(cancelTask: true)
        let id = startID
        serverRecorder.onFinish = { [weak self] in
            guard let self, self.startID == id, self.state == .serverListening else { return }
            if self.mayRecord() { self.stopKeepingTranscript() }
            else { self.suspend() }
        }
        recording = ComposerVoiceRecording(
            url: try serverRecorder.start(), transcribe: transcribe,
            providerPreference: providerPreference, allowsRetry: allowsRetry
        )
        ownsAudioCapture = true
        ComposerAudioCaptureState.shared.setCapturing(true)
        logger.info("Server voice input recording started")
        startLiveTranscription()
    }

    private func startLiveTranscription() {
        guard providerPreference == .serverFirst, let transcribeLive else { return }
        let live = transcribeLive(Self.liveTranscriptionSampleRate)
        live.onPartial = { [weak self, weak live] text in
            guard let self, let live, self.liveTranscription === live, self.state == .serverListening else { return }
            let preview = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !preview.isEmpty { self.dictationPreview = preview }
        }
        live.onFailure = { [weak self, weak live] in
            guard let self, let live, self.liveTranscription === live else { return }
            self.dictationPreview = nil
            self.liveAudioCapture.stop()
        }
        live.onAudioLimit = { [weak self, weak live] in
            guard let self, let live, self.liveTranscription === live else { return }
            self.liveAudioCapture.stop()
        }
        do {
            try liveAudioCapture.start(deliver: { live.push($0) }, lost: { live.abandon() })
            liveTranscription = live
        } catch {
            logger.error("Live dictation capture could not start")
            live.cancel()
        }
    }

    private func cancelLiveTranscription() {
        liveAudioCapture.stop()
        liveTranscription?.cancel()
        liveTranscription = nil
    }

    private func streamedTranscript(from live: any ComposerLiveTranscribing) async throws -> String? {
        do {
            let transcript = try await live.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            return transcript.isEmpty ? nil : transcript
        } catch BotFailure.stale {
            throw BotFailure.stale
        } catch {
            if !(error is CancellationError) { logger.info("Live dictation fell back to the upload") }
            return nil
        }
    }

    private func completeTranscription(_ transcript: String, of recording: ComposerVoiceRecording) {
        if !transcript.isEmpty {
            if failedTake != nil, let draftState { draftUpdateSession.beginInserting(atCaretOf: draftState()) }
            writeTranscript(transcript)
        }
        stopAcceptingDraftUpdates()
        finishTranscription(deleting: recording)
        state = .idle
    }

    private func stopServerRecordingAndTranscribe() {
        guard recording != nil else { return }
        stopAudio(cancelTask: true)
        noteRecordingDuration()
        state = .transcribing
        if let recording { beginTranscription(of: recording) }
    }

    private func noteRecordingDuration() {
        if let captureStartedAt { recording?.duration = Date().timeIntervalSince(captureStartedAt) }
    }

    private func beginTranscription(of recording: ComposerVoiceRecording) {
        let transcriptionID = UUID()
        activeTranscriptionID = transcriptionID
        transcriptionTask = Task { [weak self] in
            await self?.finishServerRecording(recording, transcriptionID: transcriptionID)
        }
    }

    private func finishServerRecording(_ recording: ComposerVoiceRecording, transcriptionID: UUID) async {
        await waitUntilResumed()
        guard isActiveTranscription(transcriptionID) else { return }

        if let live = liveTranscription {
            var streamed: String?
            var retiredConnection: Error?
            do { streamed = try await streamedTranscript(from: live) } catch { retiredConnection = error }
            if liveTranscription === live { liveTranscription = nil }
            await waitUntilResumed()
            guard isActiveTranscription(transcriptionID) else { return }
            if let retiredConnection {
                await fallbackFromServerFailure(
                    of: recording, transcriptionID: transcriptionID,
                    message: retiredConnection.localizedDescription, retry: .unavailable
                )
                return
            }
            if let streamed {
                completeTranscription(streamed, of: recording)
                return
            }
        }

        let fileSize: Int
        do {
            fileSize = try Self.serverRecordingFileSize(at: recording.url)
        } catch {
            finishTranscription(deleting: recording)
            fail(error.localizedDescription)
            return
        }

        let failure: String
        var retry = ComposerTakeRetry.available
        do {
            guard let audioData = try Self.loadServerRecordingForUpload(
                fileSize: fileSize,
                dataLoader: { try Data(contentsOf: recording.url) }
            ) else { throw CocoaError(.fileReadTooLarge) }
            let response = try await recording.transcribe(audioData, recording.url.lastPathComponent)

            await waitUntilResumed()
            guard isActiveTranscription(transcriptionID) else { return }

            let transcript = response.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !transcript.isEmpty || (response.ok == true && response.error == nil) {
                completeTranscription(transcript, of: recording)
                return
            }
            failure = response.error ?? String(localized: "Transcription returned no text.")
            if response.error == nil { retry = .unavailable }
        } catch {
            await waitUntilResumed()
            guard isActiveTranscription(transcriptionID) else { return }
            failure = error.localizedDescription
            switch error {
            case BotFailure.stale: retry = .unavailable
            case CocoaError.fileReadTooLarge: retry = .onDeviceOnly
            case is CocoaError: retry = .unavailable
            default: break
            }
        }
        await fallbackFromServerFailure(
            of: recording, transcriptionID: transcriptionID, message: failure, retry: retry
        )
    }

    private func fallbackFromServerFailure(
        of recording: ComposerVoiceRecording,
        transcriptionID: UUID,
        message: String,
        retry: ComposerTakeRetry
    ) async {
        guard ComposerSTTProviderPolicy.fallbackProvider(
            after: .server,
            preference: recording.providerPreference,
            serverConfigured: true,
            onDeviceSupported: onDeviceSpeechRecognizerForRecording() != nil
        ) == .onDevice,
              let speechRecognizer = onDeviceSpeechRecognizerForRecording()
        else {
            failTranscription(of: recording, message: message, retryReason: retry == .available ? message : nil)
            return
        }

        let speechStatus = await speechAuthorization()
        guard isActiveTranscription(transcriptionID) else { return }
        guard speechStatus == .authorized else {
            failTranscription(
                of: recording, message: Self.speechAuthorizationMessage(for: speechStatus),
                denied: speechStatus == .denied ? .speechRecognition : nil,
                retryReason: retry == .available ? message : nil
            )
            return
        }

        if state == .transcribing, recording.allowsRetry { isTryingOnDevice = true }
        var fallbackFailure = String(localized: "Transcription returned no text.")
        do {
            let transcript = try await recognizeRecordedFile(recording.url, speechRecognizer: speechRecognizer)
            await waitUntilResumed()
            guard isActiveTranscription(transcriptionID) else { return }
            if !transcript.isEmpty {
                completeTranscription(transcript, of: recording)
                return
            }
        } catch {
            await waitUntilResumed()
            guard isActiveTranscription(transcriptionID) else { return }
            fallbackFailure = error.localizedDescription
        }
        failTranscription(of: recording, message: fallbackFailure, retryReason: retry == .unavailable ? nil : message)
    }

    private func failTranscription(
        of recording: ComposerVoiceRecording,
        message: String,
        denied: ComposerVoicePermission? = nil,
        retryReason: String?
    ) {
        guard recording.allowsRetry, let retryReason else {
            finishTranscription(deleting: recording)
            fail(message, denied: denied)
            return
        }
        logger.error("Voice input kept a failed recording")
        self.recording = nil
        activeTranscriptionID = nil
        transcriptionTask = nil
        stopAcceptingDraftUpdates()
        failedTake = ComposerFailedTake(recording: recording, reason: retryReason)
        state = .idle
        if let denied {
            deniedPermission = denied
            errorMessage = message
        }
    }

    private func recognizeRecordedFile(
        _ recordingURL: URL,
        speechRecognizer: any ComposerSpeechRecognizing
    ) async throws -> String {
        let resumeBox = SpeechRecognitionContinuationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let request = SFSpeechURLRecognitionRequest(url: recordingURL)
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false

                resumeBox.recognition = speechRecognizer.recognitionTask(with: request) { result, error in
                    Task { @MainActor in
                        guard !resumeBox.didResume else { return }

                        if let error {
                            resumeBox.didResume = true
                            resumeBox.recognition = nil
                            continuation.resume(throwing: error)
                            return
                        }

                        guard let result, result.isFinal else { return }
                        let transcript = result.bestTranscription.formattedString
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        resumeBox.didResume = true
                        resumeBox.recognition = nil
                        continuation.resume(returning: transcript)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in resumeBox.recognition?.cancel() }
        }
    }

    private func isActiveTranscription(_ transcriptionID: UUID) -> Bool {
        activeTranscriptionID == transcriptionID
    }

    private func finishTranscription(deleting recording: ComposerVoiceRecording) {
        try? FileManager.default.removeItem(at: recording.url)
        if failedTake?.recording.url == recording.url { failedTake = nil }
        self.recording = nil
        activeTranscriptionID = nil
        transcriptionTask = nil
    }

    private func startRecognition(speechRecognizer: any ComposerSpeechRecognizing) throws {
        stopAudio(cancelTask: true)
        logger.info("Voice input audio startup preparing")

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            ComposerVoiceAudioSessionConfiguration.category,
            mode: ComposerVoiceAudioSessionConfiguration.mode,
            options: ComposerVoiceAudioSessionConfiguration.options
        )
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        activatedAudioSessionForRecording = true
        logger.info(
            "Voice input audio session active inputAvailable=\(audioSession.isInputAvailable, privacy: .public) sampleRate=\(audioSession.sampleRate, privacy: .public) inputChannels=\(audioSession.inputNumberOfChannels, privacy: .public)"
        )
        try ComposerVoiceInputStartPolicy.validateAudioSessionInput(
            isInputAvailable: audioSession.isInputAvailable,
            sampleRate: audioSession.sampleRate,
            inputNumberOfChannels: audioSession.inputNumberOfChannels
        )

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        recognitionRequest = request

        let audioEngine = audioEngineFactory()
        self.audioEngine = audioEngine

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        try ComposerVoiceInputPreflight.validate(recordingFormat: recordingFormat)
        logger.info(
            "Voice input installing audio tap sampleRate=\(recordingFormat.sampleRate, privacy: .public) channels=\(recordingFormat.channelCount, privacy: .public)"
        )
        let onDeviceDecibels = onDeviceDecibels
        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: recordingFormat) { [weak request] buffer, _ in
            request?.append(buffer)
            let decibels = ComposerVoiceLevelMeter.decibels(of: buffer)
            onDeviceDecibels.withLock { $0 = decibels }
        }
        audioTapInstalled = true
        logger.info("Voice input audio tap installed")

        audioEngine.prepare()

        let id = UUID()
        recognitionID = id
        recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.recognitionID == id else { return }
                self.handleRecognition(result: result, error: error)
            }
        }

        try audioEngine.start()
        ownsAudioCapture = true
        ComposerAudioCaptureState.shared.setCapturing(true)
        logger.info("Voice input audio engine started")
    }

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            guard writeTranscript(result.bestTranscription.formattedString) else {
                stopKeepingTranscript()
                return
            }
        }

        if error != nil || result?.isFinal == true {
            stopAcceptingDraftUpdates()
            stopAudio(cancelTask: false)
            state = .idle
            if let error { errorMessage = error.localizedDescription }
        }
    }

    @discardableResult
    private func writeTranscript(_ transcript: String) -> Bool {
        guard let draftState, let updateDraft else { return true }
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        guard let update = draftUpdateSession.update(for: transcript, current: draftState()) else {
            stopAcceptingDraftUpdates()
            errorMessage = String(localized: "Dictation stopped because the draft changed.")
            return false
        }
        updateDraft(update)
        return true
    }

    private func stopAcceptingDraftUpdates() {
        draftUpdateSession.stopAcceptingUpdates()
        draftState = nil
        updateDraft = nil
    }

    private func startMetering() {
        meteringTask?.cancel()
        levelMeter.reset()
        captureStartedAt = Date()
        meteringTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: ComposerVoiceLevelMeter.sampleInterval)
                guard let self, !Task.isCancelled else { return }
                let decibels = self.state == .serverListening
                    ? self.serverRecorder.decibels
                    : self.onDeviceDecibels.withLock { $0 }
                self.levelMeter.push(decibels: decibels)
            }
        }
    }

    private func stopMetering() {
        meteringTask?.cancel()
        meteringTask = nil
        captureStartedAt = nil
        onDeviceDecibels.withLock { $0 = nil }
    }

    private func stopAudio(cancelTask: Bool) {
        recognitionID = nil
        recordingLease.release()
        if ownsAudioCapture {
            ownsAudioCapture = false
            ComposerAudioCaptureState.shared.setCapturing(false)
        }

        liveAudioCapture.stop()
        serverRecorder.onFinish = nil
        serverRecorder.stop()

        if let audioEngine {
            if audioEngine.isRunning {
                audioEngine.stop()
                logger.info("Voice input audio engine stopped")
            }

            if audioTapInstalled {
                audioEngine.inputNode.removeTap(onBus: 0)
                audioTapInstalled = false
                logger.info("Voice input audio tap removed")
            }

            audioEngine.reset()
        }
        audioEngine = nil

        recognitionRequest?.endAudio()

        if cancelTask {
            recognitionTask?.cancel()
        }

        recognitionTask = nil
        recognitionRequest = nil

        if activatedAudioSessionForRecording {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            activatedAudioSessionForRecording = false
            logger.info("Voice input audio session deactivated")
        }
    }

    private func cancelServerTranscription() {
        cancelLiveTranscription()
        transcriptionTask?.cancel()
        transcriptionTask = nil
        activeTranscriptionID = nil
        resumeWaiter?.resume()
        resumeWaiter = nil
        if let recording {
            try? FileManager.default.removeItem(at: recording.url)
            self.recording = nil
        }
        if failedTake?.isRetrying == true { failedTake?.isRetrying = false }
    }

    private func onDeviceSpeechRecognizerForRecording() -> (any ComposerSpeechRecognizing)? {
        if let speechRecognizer {
            return speechRecognizer.supportsOnDeviceRecognition ? speechRecognizer : nil
        }

        let speechRecognizer = ComposerSpeechLocalePolicy.firstAvailable(
            in: ComposerSpeechLocalePolicy.candidates(
                current: .current,
                preferredLanguages: Locale.preferredLanguages
            ),
            supportedLocales: supportedLocales()
        ) { locale -> (any ComposerSpeechRecognizing)? in
            guard let recognizer = self.speechRecognizerFactory(locale),
                  recognizer.supportsOnDeviceRecognition
            else { return nil }
            return recognizer
        }
        self.speechRecognizer = speechRecognizer
        return speechRecognizer
    }

    private func fail(_ message: String, denied: ComposerVoicePermission? = nil) {
        logger.error("Voice input failed: \(message)")
        stopAcceptingDraftUpdates()
        cancelServerTranscription()
        stopAudio(cancelTask: true)
        state = .idle
        deniedPermission = denied
        errorMessage = message
    }

    private static func speechAuthorizationMessage(for status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .denied:
            return String(localized: "Speech recognition is disabled. Enable it in Settings to use voice input.")
        case .restricted:
            return String(localized: "Speech recognition is restricted on this device.")
        case .notDetermined:
            return String(localized: "Speech recognition permission was not granted.")
        case .authorized:
            return ""
        @unknown default:
            return String(localized: "Speech recognition is not available right now.")
        }
    }
}

@MainActor
private final class SpeechRecognitionContinuationBox {
    var didResume = false
    var recognition: SFSpeechRecognitionTask?
}

enum ComposerVoiceAudioSessionConfiguration {
    static let category = AVAudioSession.Category.playAndRecord
    static let mode = AVAudioSession.Mode.measurement
    static let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetooth]
}

enum ComposerVoiceInputError: LocalizedError {
    case noAudioInput
    case invalidInputFormat
    case appNotActive
    case audioRecorderStartFailed

    var errorDescription: String? {
        switch self {
        case .noAudioInput:
            return String(localized: "No microphone input is available. Check the Simulator or device microphone settings.")
        case .invalidInputFormat:
            return String(localized: "Voice input is not available because the microphone input format is invalid.")
        case .appNotActive:
            return String(localized: "Voice input can start only while Hermex is active.")
        case .audioRecorderStartFailed:
            return String(localized: "Voice input could not start recording. Try again in a moment.")
        }
    }
}

enum ComposerVoicePermission {
    case microphone
    case speechRecognition
}

enum ComposerSpeechLocalePolicy {
    static let preferredLanguageLimit = 3
    static let lastResortIdentifier = "en-US"

    static func candidates(current: Locale, preferredLanguages: [String]) -> [Locale] {
        let leading = distinct([current.identifier] + preferredLanguages).prefix(1 + preferredLanguageLimit)
        return distinct(leading + [lastResortIdentifier]).map(Locale.init(identifier:))
    }

    static func firstAvailable<Recognizer>(
        in candidates: [Locale],
        supportedLocales: Set<Locale>,
        recognizer: (Locale) -> Recognizer?
    ) -> Recognizer? {
        let supported = supportedLocales.sorted { $0.identifier < $1.identifier }
        let byExactIdentifier = Dictionary(
            supported.map { (exactIdentifier($0.identifier), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let byLanguageAndRegion = Dictionary(
            supported.map { (normalizedIdentifier($0.identifier), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for candidate in candidates {
            let match = byExactIdentifier[exactIdentifier(candidate.identifier)]
                ?? byLanguageAndRegion[normalizedIdentifier(candidate.identifier)]
            if let match, let result = recognizer(match) {
                return result
            }
        }
        return nil
    }

    static func normalizedIdentifier(_ identifier: String) -> String {
        let language = Locale(identifier: identifier).language
        if let code = language.languageCode?.identifier, let region = language.region?.identifier {
            return "\(code)-\(region)".lowercased()
        }
        return exactIdentifier(identifier)
    }

    private static func exactIdentifier(_ identifier: String) -> String {
        let base = identifier.split(separator: "@", maxSplits: 1).first.map(String.init) ?? identifier
        return base.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func distinct<Identifiers: Sequence<String>>(_ identifiers: Identifiers) -> [String] {
        var seen = Set<String>()
        return identifiers.filter { seen.insert(normalizedIdentifier($0)).inserted }
    }
}

enum ComposerVoiceInputStartPolicy {
    static func validateAudioSessionInput(
        isInputAvailable: Bool,
        sampleRate: Double,
        inputNumberOfChannels: Int
    ) throws {
        guard isInputAvailable else {
            throw ComposerVoiceInputError.noAudioInput
        }

        try ComposerVoiceInputPreflight.validate(
            sampleRate: sampleRate,
            channelCount: UInt32(max(inputNumberOfChannels, 0))
        )
    }
}

enum ComposerVoiceInputPreflight {
    static let validSampleRateRange: ClosedRange<Double> = 8_000...192_000
    static let validChannelCountRange: ClosedRange<UInt32> = 1...16

    static func validate(sampleRate: Double, channelCount: UInt32) throws {
        guard sampleRate.isFinite,
              validSampleRateRange.contains(sampleRate),
              validChannelCountRange.contains(channelCount)
        else {
            throw ComposerVoiceInputError.invalidInputFormat
        }
    }

    static func validate(recordingFormat: AVAudioFormat) throws {
        try validate(
            sampleRate: recordingFormat.sampleRate,
            channelCount: recordingFormat.channelCount
        )
    }
}

struct ComposerVoiceDraftState {
    let text: String
    let selection: ComposerSelection
}

struct ComposerVoiceDraftUpdate: Equatable {
    let text: String
    let caret: NSRange
}

enum ComposerVoiceDraftComposer {
    static func replacing(_ range: NSRange, in text: String, with transcript: String) -> ComposerVoiceDraftUpdate? {
        let draft = text as NSString
        guard range.location >= 0, range.length >= 0, range.upperBound <= draft.length,
              isCharacterBoundary(range.location, in: draft),
              isCharacterBoundary(range.upperBound, in: draft)
        else { return nil }

        let transcript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = transcript.first, let last = transcript.last else { return nil }

        let before = range.location > 0 ? character(at: range.location - 1, in: draft) : nil
        let after = range.upperBound < draft.length ? character(at: range.upperBound, in: draft) : nil
        let leading = before.map { needsSpace(between: $0, and: first) } == true ? " " : ""
        let trailing = after.map { needsSpace(between: last, and: $0) } == true ? " " : ""

        let insertion = leading + transcript + trailing
        return ComposerVoiceDraftUpdate(
            text: draft.replacingCharacters(in: range, with: insertion),
            caret: NSRange(location: range.location + (insertion as NSString).length, length: 0)
        )
    }

    private static func needsSpace(between left: Character, and right: Character) -> Bool {
        guard !isUnspacedScript(left), !isUnspacedScript(right) else { return false }
        let endsWord = left.isLetter || left.isNumber || left.isSymbol || ".,;:!?)]}\u{201D}\u{2019}\u{2026}".contains(left)
        let startsWord = right.isLetter || right.isNumber || right.isSymbol || "/@#([{\u{201C}\u{2018}".contains(right)
        return endsWord && startsWord
    }

    private static func isUnspacedScript(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x2E80...0x303F,
             0x3040...0x30FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0xFF00...0xFFEF,
             0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    private static func isCharacterBoundary(_ index: Int, in text: NSString) -> Bool {
        index == text.length || text.rangeOfComposedCharacterSequence(at: index).location == index
    }

    private static func character(at index: Int, in text: NSString) -> Character? {
        text.substring(with: text.rangeOfComposedCharacterSequence(at: index)).first
    }
}

struct ComposerVoiceDraftUpdateSession {
    private struct Ownership {
        let original: ComposerVoiceDraftUpdate
        let generation: Int
        var expectedText: String
        var range: NSRange
        var hasWritten = false

        init(_ draft: ComposerVoiceDraftState, range: NSRange) {
            original = ComposerVoiceDraftUpdate(text: draft.text, caret: draft.selection.range)
            generation = draft.selection.publishGeneration
            expectedText = draft.text
            self.range = range
        }

        init(insertingAtCaretOf draft: ComposerVoiceDraftState) {
            let caret = min(max(0, draft.selection.range.location), (draft.text as NSString).length)
            self.init(draft, range: NSRange(location: caret, length: 0))
        }
    }

    private var ownership: Ownership?

    mutating func begin(_ draft: ComposerVoiceDraftState) {
        ownership = Ownership(draft, range: draft.selection.range)
    }

    mutating func beginInserting(atCaretOf draft: ComposerVoiceDraftState) {
        ownership = Ownership(insertingAtCaretOf: draft)
    }

    mutating func stopAcceptingUpdates() {
        ownership = nil
    }

    mutating func update(for transcript: String, current: ComposerVoiceDraftState) -> ComposerVoiceDraftUpdate? {
        guard var ownership else { return nil }
        var update = Self.isUnchanged(current, since: ownership)
            ? ComposerVoiceDraftComposer.replacing(ownership.range, in: current.text, with: transcript)
            : nil
        if update == nil, !ownership.hasWritten {
            ownership = Ownership(insertingAtCaretOf: current)
            update = ComposerVoiceDraftComposer.replacing(ownership.range, in: current.text, with: transcript)
        }
        guard let update else { return nil }

        ownership.expectedText = update.text
        ownership.range.length = update.caret.location - ownership.range.location
        ownership.hasWritten = true
        self.ownership = ownership
        return update
    }

    func restoredDraft(current: ComposerVoiceDraftState) -> ComposerVoiceDraftUpdate? {
        guard let ownership, Self.isUnchanged(current, since: ownership),
              current.text != ownership.original.text
        else { return nil }
        return ownership.original
    }

    private static func isUnchanged(_ current: ComposerVoiceDraftState, since ownership: Ownership) -> Bool {
        current.text == ownership.expectedText
            && current.selection.publishGeneration == ownership.generation
    }
}

@MainActor
@Observable
final class ComposerVoiceLevelMeter {
    static let sampleInterval = Duration.milliseconds(80)
    private static let sampleCount = 64
    private static let noiseFloorDecibels: Float = -60

    private(set) var levels = [Float](repeating: 0, count: sampleCount)

    func reset() {
        levels = [Float](repeating: 0, count: Self.sampleCount)
    }

    func push(decibels: Float?) {
        levels.removeFirst()
        levels.append(Self.level(decibels: decibels))
    }

    private static func level(decibels: Float?) -> Float {
        guard let decibels, decibels.isFinite, decibels > noiseFloorDecibels else { return 0 }
        guard decibels < 0 else { return 1 }
        let floor = pow(10, noiseFloorDecibels / 20)
        return ((pow(10, decibels / 20) - floor) / (1 - floor)).squareRoot()
    }

    nonisolated static func decibels(of buffer: AVAudioPCMBuffer) -> Float? {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        let rms = (sum / Float(count)).squareRoot()
        return rms > 0 ? 20 * log10(rms) : nil
    }
}

private extension Logger {
    static let hermesVoiceInput = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HermesMobile",
        category: "VoiceInput"
    )
}

@MainActor
final class ComposerDictationLease {
    private let readIdle: () -> Bool
    private let writeIdle: (Bool) -> Void
    private let writeOrientation: (UIInterfaceOrientationMask?) -> Void
    private var previousIdle: Bool?
    private weak var scene: UIWindowScene?
    private static var lockedSceneID: String?
    private static var lockedOrientation: UIInterfaceOrientationMask?

    init(readIdle: @escaping () -> Bool, writeIdle: @escaping (Bool) -> Void,
         writeOrientation: @escaping (UIInterfaceOrientationMask?) -> Void) {
        self.readIdle = readIdle
        self.writeIdle = writeIdle
        self.writeOrientation = writeOrientation
    }

    static func live() -> ComposerDictationLease {
        ComposerDictationLease(
            readIdle: { UIApplication.shared.isIdleTimerDisabled },
            writeIdle: { UIApplication.shared.isIdleTimerDisabled = $0 },
            writeOrientation: { mask in lockedOrientation = mask }
        )
    }

    func acquire() {
        guard previousIdle == nil else { return }
        scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let scene else { return }
        Self.lockedSceneID = scene.session.persistentIdentifier
        acquire(isPhone: scene.traitCollection.userInterfaceIdiom == .phone,
                orientation: scene.interfaceOrientation)
        invalidateOrientation()
    }

    func acquire(isPhone: Bool, orientation: UIInterfaceOrientation) {
        guard isPhone, previousIdle == nil else { return }
        previousIdle = readIdle()
        writeIdle(true)
        let mask: UIInterfaceOrientationMask
        switch orientation {
        case .landscapeLeft: mask = .landscapeLeft
        case .landscapeRight: mask = .landscapeRight
        case .portraitUpsideDown: mask = .portraitUpsideDown
        default: mask = .portrait
        }
        writeOrientation(mask)
    }

    func release() {
        guard let previousIdle else { return }
        self.previousIdle = nil
        writeIdle(previousIdle)
        writeOrientation(nil)
        invalidateOrientation()
        scene = nil
    }

    static func supportedOrientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
        if let scene = window?.windowScene,
           scene.session.persistentIdentifier == lockedSceneID, let lockedOrientation {
            return lockedOrientation
        }
        return window?.traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    private func invalidateOrientation() {
        for window in scene?.windows ?? [] {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

protocol ComposerSpeechRecognizing: AnyObject {
    var supportsOnDeviceRecognition: Bool { get }
    func recognitionTask(
        with request: SFSpeechRecognitionRequest,
        resultHandler: @escaping (SFSpeechRecognitionResult?, (any Error)?) -> Void
    ) -> SFSpeechRecognitionTask
}

extension SFSpeechRecognizer: ComposerSpeechRecognizing {}

@MainActor
protocol ComposerServerRecording: AnyObject {
    var onFinish: (() -> Void)? { get set }
    var decibels: Float? { get }
    func start() throws -> URL
    func stop()
}

@MainActor
private final class ComposerServerAudioRecorder: NSObject, ComposerServerRecording, AVAudioRecorderDelegate {
    var onFinish: (() -> Void)?
    private var recorder: AVAudioRecorder?
    private var ownsAudioSession = false

    func start() throws -> URL {
        let session = AVAudioSession.sharedInstance()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hermex-composer-stt-\(UUID().uuidString)")
            .appendingPathExtension(ComposerVoiceInputController.serverRecordingFileExtension)
        do {
            try session.setCategory(ComposerVoiceAudioSessionConfiguration.category,
                                    mode: ComposerVoiceAudioSessionConfiguration.mode,
                                    options: ComposerVoiceAudioSessionConfiguration.options)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            ownsAudioSession = true
            try ComposerVoiceInputStartPolicy.validateAudioSessionInput(
                isInputAvailable: session.isInputAvailable, sampleRate: session.sampleRate,
                inputNumberOfChannels: session.inputNumberOfChannels)
            let recorder = try AVAudioRecorder(url: url, settings: ComposerVoiceInputController.serverRecordingSettings)
            self.recorder = recorder
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            recorder.prepareToRecord()
            guard recorder.record() else { throw ComposerVoiceInputError.audioRecorderStartFailed }
            return url
        } catch {
            stop()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    var decibels: Float? {
        guard let recorder else { return nil }
        recorder.updateMeters()
        return recorder.averagePower(forChannel: 0)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.onFinish?()
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.onFinish?()
        }
    }

    func stop() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }
}

@MainActor
protocol ComposerLiveAudioCapturing: AnyObject {
    func start(deliver: @escaping @Sendable (Data) -> Void, lost: @escaping @Sendable () -> Void) throws
    func stop()
}

@MainActor
private final class ComposerLiveAudioCapture: ComposerLiveAudioCapturing {
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?

    func start(deliver: @escaping @Sendable (Data) -> Void, lost: @escaping @Sendable () -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        try ComposerVoiceInputPreflight.validate(recordingFormat: format)
        let converter = try ComposerLiveAudioConverter(
            from: format, sampleRate: Double(ComposerVoiceInputController.liveTranscriptionSampleRate))
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { @Sendable buffer, _ in
            guard let pcm = converter.convert(buffer) else { return lost() }
            if !pcm.isEmpty { deliver(pcm) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in lost() }
    }

    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        guard let engine else { return }
        self.engine = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.reset()
    }
}

final class ComposerLiveAudioConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat

    init(from input: AVAudioFormat, sampleRate: Double) throws {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output)
        else { throw ComposerVoiceInputError.invalidInputFormat }
        converter.downmix = true
        self.converter = converter
        self.output = output
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            guard !supplied else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = converted.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: Int(converted.frameLength) * MemoryLayout<Int16>.size)
    }
}
