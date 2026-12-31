import Foundation

enum HermesTranscription {
    static let mimeType = "audio/m4a"

    @MainActor static func transcriber(for chat: HermesSessionChat,
                                       connections: HermesConnections? = nil) -> ComposerTranscriber {
        let (saved, server, profile) = (chat.connection, chat.server, chat.target.profile)
        let connections = connections ?? .shared
        return { audio, _ in
            let http = connections.connection(for: saved, server: server)
            let upload = try await Self.request(audio, profile: profile, base: http.connection.address)
            return try Self.response(try await http.reply(upload, deadline: .provisioning))
        }
    }

    @MainActor static func liveTranscriber(
        for chat: HermesSessionChat, connections: HermesConnections? = nil,
        socket: @escaping @MainActor (URLRequest, HermesConnection) -> any BotSocket = nativeSocket
    ) -> ComposerLiveTranscriber {
        let (saved, server, profile) = (chat.connection, chat.server, chat.target.profile)
        let connections = connections ?? .shared
        return { sampleRate in
            HermesDictationStream(sampleRate: sampleRate) { stream in
                let http = connections.connection(for: saved, server: server)
                http.trackDictation(stream)
                let upgrade = try await http.audioStreamUpgrade(.transcribeStream, profile: profile)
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

    static let backlogChunks = 512
    nonisolated static let resultDeadline = Duration.seconds(30)

    private nonisolated let input: (stream: AsyncStream<Data>, continuation: AsyncStream<Data>.Continuation)
    private let resultDeadline: Duration
    private var socket: (any BotSocket)?
    private var writer: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var outcome: Result<String, Error>?
    private var waiter: CheckedContinuation<String, Error>?
    var onPartial: ((String) -> Void)?
    var onFailure: (() -> Void)?

    init(sampleRate: Int, resultDeadline: Duration = HermesDictationStream.resultDeadline,
         open: @escaping @MainActor (HermesDictationStream) async throws -> any BotSocket) {
        input = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(Self.backlogChunks))
        self.resultDeadline = resultDeadline
        writer = Task { [weak self, audio = input.stream] in
            do {
                guard let owner = self else { return }
                let socket = try await open(owner)
                guard !Task.isCancelled, let self else { socket.cancel(); return }
                self.listen(to: socket)
                try await socket.send(.string(#"{"sample_rate":\#(sampleRate)}"#))
                for await chunk in audio {
                    try Task.checkCancellation()
                    try await socket.send(.data(chunk))
                }
                try Task.checkCancellation()
                try await socket.send(.string(#"{"eos":true}"#))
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
        Task { @MainActor [weak self] in self?.settle(.failure(Failure.lostAudio)) }
    }

    func finish() async throws -> String {
        input.continuation.finish()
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
            if let text = frame["text"].text { onPartial?(text) }
            return false
        case "final":
            settle(.success(frame["transcript"].text ?? ""))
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
        input.continuation.finish()
        writer?.cancel()
        reader?.cancel()
        deadline?.cancel()
        socket?.cancel()
        socket = nil
        onPartial = nil
        let onFailure = self.onFailure
        self.onFailure = nil
        if case .failure = result { onFailure?() }
        waiter?.resume(with: result)
        waiter = nil
    }
}
