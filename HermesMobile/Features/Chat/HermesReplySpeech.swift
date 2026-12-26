import AVFoundation

@MainActor final class HermesReplySpeech {
    static let enabledKey = "Chat.readRepliesAloud"

    private let makeStream: () -> HermesSpeechStream
    private let makePlayer: () -> any HermesSpeechPlaying
    private let render: (String) async throws -> Data
    private var streams: [(messageID: String, stream: HermesSpeechStream)] = []
    private var turnMessageID: String?
    private var listeningMessageID: String? { streams.first?.messageID ?? turnMessageID }
    private var playback: Task<Void, Never>?
    private var player: (any HermesSpeechPlaying)?
    var onMessage: ((String?) -> Void)?
    var onInterruption: (() -> Void)?

    init(makeStream: @escaping () -> HermesSpeechStream, render: @escaping (String) async throws -> Data,
         makePlayer: @escaping () -> any HermesSpeechPlaying) {
        self.makeStream = makeStream
        self.render = render
        self.makePlayer = makePlayer
    }

    deinit {
        playback?.cancel()
        Task { @MainActor [streams, player] in
            streams.forEach { $0.stream.stop() }
            player?.stop()
        }
    }

    func feed(_ text: String, messageID: String) {
        if streams.last?.stream.acceptsText != true {
            turnMessageID = messageID
            let stream = makeStream()
            streams.append((messageID, stream))
            if streams.count == 1 { playNext() }
        }
        streams.last?.stream.feed(text)
    }

    func replaceMessageID(_ old: String, with new: String) {
        let isListening = listeningMessageID == old
        if turnMessageID == old { turnMessageID = new }
        for index in streams.indices where streams[index].messageID == old {
            streams[index].messageID = new
        }
        if isListening { onMessage?(new) }
    }

    func finish() {
        streams.last?.stream.finish()
    }

    func endTurn() {
        guard turnMessageID != nil else { return }
        turnMessageID = nil
        if streams.isEmpty { onMessage?(nil) }
    }

    func stop() {
        turnMessageID = nil
        playback?.cancel()
        playback = nil
        streams.forEach { $0.stream.stop() }
        streams.removeAll()
        player?.stop()
        player = nil
    }

    private func playNext() {
        onMessage?(listeningMessageID)
        guard let stream = streams.first?.stream else { return }
        let player = makePlayer()
        self.player = player
        playback = Task { [weak self, render] in
            do {
                for try await frame in stream.frames {
                    try Task.checkCancellation()
                    switch frame {
                    case .pcm(let bytes, let rate):
                        try await player.enqueue(bytes, sampleRate: rate)
                    case .fallback(let text):
                        guard let text = SpeechTextNormalizer.normalizedAssistantText(text) else { continue }
                        let audio = try await render(text)
                        try Task.checkCancellation()
                        try player.playFallback(audio)
                    }
                }
            } catch {
                if !Task.isCancelled { self?.onInterruption?() }
                return
            }
            guard !Task.isCancelled else { return }
            player.finish { [weak self] in self?.didFinish(stream) }
        }
    }

    private func didFinish(_ stream: HermesSpeechStream) {
        guard streams.first?.stream === stream else { return }
        streams.removeFirst()
        player?.stop()
        player = nil
        playback = nil
        playNext()
    }
}

@MainActor protocol HermesSpeechPlaying: AnyObject {
    func enqueue(_ bytes: Data, sampleRate: Int) async throws
    func playFallback(_ audio: Data) throws
    func finish(_ completion: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor final class HermesSpeechPlayer: HermesSpeechPlaying {
    private var engine: AVAudioEngine?
    private let node = AVAudioPlayerNode()
    private var fallback: ListenAudioPlayer?
    private static let bufferLimit = 4
    private let capacity = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var pending = 0
    private var onEnd: (@MainActor () -> Void)?
    private var active = false

    private func activate() throws {
        guard !ComposerAudioCaptureState.shared.isCapturing else { throw CancellationError() }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.soloAmbient, mode: .default)
        try session.setActive(true)
        active = true
    }

    func enqueue(_ bytes: Data, sampleRate: Int) async throws {
        try Task.checkCancellation()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1) else {
            throw BotFailure.unsupported
        }
        if engine == nil {
            try activate()
            let engine = AVAudioEngine()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            try engine.start()
            self.engine = engine
        }
        let samplesPerBuffer = sampleRate / Self.bufferLimit
        let total = bytes.count / 2
        var available = capacity.stream.makeAsyncIterator()
        for offset in stride(from: 0, to: total, by: samplesPerBuffer) {
            while pending >= Self.bufferLimit {
                guard await available.next() != nil else { throw CancellationError() }
            }
            guard !Task.isCancelled, engine?.isRunning == true else { throw CancellationError() }
            let count = min(samplesPerBuffer, total - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let samples = buffer.floatChannelData?[0] else { throw BotFailure.unsupported }
            buffer.frameLength = buffer.frameCapacity
            bytes.withUnsafeBytes { raw in
                for index in 0..<count {
                    let sample = raw.loadUnaligned(fromByteOffset: 2 * (offset + index), as: Int16.self)
                    samples[index] = Float(Int16(littleEndian: sample)) / 32768
                }
            }
            pending += 1
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.played() }
            }
            if !node.isPlaying { node.play() }
        }
    }

    func playFallback(_ audio: Data) throws {
        let player = try ListenAudioPlayer(data: audio)
        player.onFinish = { [weak self] in self?.played() }
        try activate()
        guard player.play() else { throw BotFailure.unsupported }
        pending = 1
        fallback = player
    }

    func finish(_ completion: @escaping @MainActor () -> Void) {
        if pending == 0 { completion() } else { onEnd = completion }
    }

    private func played() {
        guard pending > 0 else { return }
        pending -= 1
        if pending == Self.bufferLimit - 1 { capacity.continuation.yield() }
        if pending == 0 { onEnd?() }
    }

    func stop() {
        onEnd = nil
        capacity.continuation.finish()
        pending = 0
        fallback?.stop()
        fallback = nil
        if let engine {
            node.stop()
            engine.stop()
            self.engine = nil
        }
        guard active else { return }
        active = false
        if !ComposerAudioCaptureState.shared.isCapturing, AVAudioSession.sharedInstance().category == .soloAmbient {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
