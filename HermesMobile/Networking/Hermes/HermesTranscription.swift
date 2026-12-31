import Foundation

enum HermesTranscription {
    static let mimeType = "audio/m4a"

    @MainActor static func transcriber(for chat: HermesSessionChat,
                                       connections: HermesConnections? = nil) -> ComposerTranscriber {
        let (saved, server, profile) = (chat.connection, chat.server, chat.target.profile)
        let connections = connections ?? .shared
        var opened: HermesConnection?
        return { audio, _ in
            let http = opened ?? connections.connection(for: saved, server: server)
            opened = http
            guard !http.isRetired else { throw BotFailure.stale }
            let address = http.connection.address
            let upload = try await Self.request(audio, profile: profile, base: address)
            do {
                return try Self.response(try await http.reply(upload, deadline: .provisioning))
            } catch let error as URLError where error.code != .cancelled {
                return TranscribeResponse(ok: false, transcript: nil,
                                          error: BotConnectionAdvice.message(for: error, address: address))
            }
        }
    }

    @MainActor static func liveTranscriber(
        for chat: HermesSessionChat, connections: HermesConnections? = nil,
        socket: @escaping @MainActor (URLRequest, HermesConnection) -> any BotSocket = nativeSocket
    ) -> ComposerLiveTranscriber {
        let (saved, server, profile) = (chat.connection, chat.server, chat.target.profile)
        let connections = connections ?? .shared
        return { sampleRate in
            var opened: HermesConnection?
            return HermesDictationStream(sampleRate: sampleRate) { stream, mode in
                let http = opened ?? connections.connection(for: saved, server: server)
                opened = http
                http.trackDictation(stream)
                let upgrade = try await http.audioStreamUpgrade(.transcribeStream, profile: profile,
                                                                isPreview: mode == .preview)
                try Task.checkCancellation()
                guard !http.isRetired else { throw BotFailure.stale }
                return socket(upgrade, http)
            }
        }
    }

    @MainActor static func nativeSocket(_ upgrade: URLRequest, on http: HermesConnection) -> any BotSocket {
        let task = http.socketTask(with: upgrade, deadline: .transfer)
        task.resume()
        return NativeBotSocket(task: task, label: "c\(http.serial) dictation")
    }

    private static func request(_ audio: Data, profile: String, base: URL) async throws -> URLRequest {
        try HermesREST.transcribe(profile: profile, dataURL: "data:\(mimeType);base64," + audio.base64EncodedString(),
                                  mimeType: mimeType).request(base: base)
    }

    private static func response(_ reply: (body: Data, status: Int)) throws -> TranscribeResponse {
        let body = try? JSONDecoder().decode(BotJSON.self, from: reply.body)
        switch reply.status {
        case 200..<300:
            return TranscribeResponse(ok: body?["ok"].flag, transcript: body?["transcript"].text, error: nil)
        case 403, 502...504, 520...530: throw BotFailure.rejected(reply.status)
        default:
            if let detail = body?["detail"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return TranscribeResponse(ok: false, transcript: nil, error: detail)
            }
            throw APIError.http(statusCode: reply.status, body: String(data: reply.body, encoding: .utf8))
        }
    }
}

@MainActor final class HermesDictationStream: ComposerLiveTranscribing {
    enum Failure: Error {
        case refused(String?)
        case lostAudio
        case timedOut
        case closed
    }

    enum Mode { case live, preview }
    private enum Stage { case live, liveRefused, preview, previewFull }

    static let backlogChunks = 512
    static let previewSeconds = 30
    static let noLiveProvider = "no live STT for the configured provider"
    private static let closeGrace = Duration.seconds(1)
    nonisolated static let resultDeadline = Duration.seconds(30)

    private nonisolated let input: (stream: AsyncStream<Data>, continuation: AsyncStream<Data>.Continuation)
    private let resultDeadline: Duration
    private let open: @MainActor (HermesDictationStream, Mode) async throws -> any BotSocket
    private let sampleRate: Int
    private var stage = Stage.live
    private var isFinishing = false
    private var replay: [Data]? = []
    private var previewBytesLeft: Int
    private var socket: (any BotSocket)?
    private var writer: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var outcome: Result<String, Error>?
    private var waiter: CheckedContinuation<String, Error>?
    var onPartial: ((String) -> Void)?
    var onFailure: (() -> Void)?
    var onAudioLimit: (() -> Void)?

    init(sampleRate: Int, resultDeadline: Duration = HermesDictationStream.resultDeadline,
         open: @escaping @MainActor (HermesDictationStream, Mode) async throws -> any BotSocket) {
        input = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(Self.backlogChunks))
        self.resultDeadline = resultDeadline
        self.open = open
        self.sampleRate = sampleRate
        previewBytesLeft = Self.previewSeconds * sampleRate * MemoryLayout<Int16>.size
        writer = Task { [weak self, audio = input.stream] in
            do {
                try await self?.connect(.live)
                for await chunk in audio {
                    try Task.checkCancellation()
                    guard let self else { return }
                    try await self.forward(chunk)
                }
                try Task.checkCancellation()
                guard let self, self.stage == .live else { return }
                try await self.send(.string(#"{"eos":true}"#))
            } catch {
                guard !Task.isCancelled else { return }
                self?.settle(.failure(error))
            }
        }
    }

    deinit {
        writer?.cancel()
        reader?.cancel()
        deadline?.cancel()
        socket?.cancel()
        input.continuation.finish()
    }

    nonisolated func push(_ pcm: Data) {
        guard case .dropped = input.continuation.yield(pcm) else { return }
        abandon()
    }

    nonisolated func abandon() {
        Task { @MainActor [weak self] in
            guard let self, self.stage != .previewFull else { return }
            self.settle(.failure(Failure.lostAudio))
        }
    }

    func finish() async throws -> String {
        isFinishing = true
        input.continuation.finish()
        if outcome == nil, stage != .live { settle(.success("")) }
        if let outcome { return try outcome.get() }
        guard waiter == nil else { throw Failure.closed }
        let resultDeadline = resultDeadline
        deadline = Task { [weak self] in
            try? await Task.sleep(for: resultDeadline)
            guard !Task.isCancelled else { return }
            self?.settle(.failure(Failure.timedOut))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func cancel() {
        onFailure = nil
        settle(.failure(CancellationError()))
    }

    func connectionRetired() {
        settle(.failure(BotFailure.stale))
    }

    private func connect(_ mode: Mode) async throws {
        let socket = try await open(self, mode)
        guard !Task.isCancelled, outcome == nil else {
            socket.cancel()
            throw CancellationError()
        }
        listen(to: socket)
        try await send(.string(#"{"sample_rate":\#(sampleRate)}"#))
    }

    private func forward(_ chunk: Data) async throws {
        if stage == .liveRefused { try await openPreview() }
        let fitsPreview = chunk.count <= previewBytesLeft
        switch stage {
        case .live where fitsPreview:
            previewBytesLeft -= chunk.count
            replay?.append(chunk)
        case .live:
            replay = nil
        case .preview where fitsPreview:
            previewBytesLeft -= chunk.count
        case .preview:
            stage = .previewFull
            input.continuation.finish()
            onAudioLimit?()
            return
        case .liveRefused, .previewFull:
            return
        }
        try await send(.data(chunk))
    }

    private func openPreview() async throws {
        stage = .preview
        let taken = replay ?? []
        replay = nil
        try await connect(.preview)
        for chunk in taken {
            try await send(.data(chunk))
        }
    }

    private func canPreview(after refusal: String?) -> Bool {
        refusal == Self.noLiveProvider && stage == .live && replay != nil && !isFinishing
    }

    private func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard let socket else { return }
        do {
            try await socket.send(message)
        } catch {
            let closing = Task {
                try await Task.sleep(for: Self.closeGrace)
                socket.cancel()
            }
            await reader?.value
            closing.cancel()
        }
        try Task.checkCancellation()
    }

    private func listen(to socket: any BotSocket) {
        self.socket = socket
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard !Task.isCancelled, let self else { return }
                    if self.receive(message) { return }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.settle(.failure(error))
            }
        }
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) -> Bool {
        guard case .string(let text) = message,
              let frame = try? JSONDecoder().decode(BotJSON.self, from: Data(text.utf8)) else { return false }
        switch frame["type"].text {
        case "partial":
            if stage == .live { replay = nil }
            if let text = frame["text"].text { onPartial?(text) }
            return false
        case "final" where stage == .live:
            settle(.success(frame["transcript"].text ?? ""))
        case "error" where canPreview(after: frame["message"].text):
            stage = .liveRefused
            socket?.cancel()
            socket = nil
        case "error":
            settle(.failure(Failure.refused(frame["message"].text)))
        default:
            return false
        }
        return true
    }

    private func settle(_ result: Result<String, Error>) {
        guard outcome == nil else { return }
        outcome = result
        replay = nil
        input.continuation.finish()
        writer?.cancel()
        reader?.cancel()
        deadline?.cancel()
        socket?.cancel()
        socket = nil
        onPartial = nil
        onAudioLimit = nil
        let onFailure = self.onFailure
        self.onFailure = nil
        if case .failure = result { onFailure?() }
        waiter?.resume(with: result)
        waiter = nil
    }
}
