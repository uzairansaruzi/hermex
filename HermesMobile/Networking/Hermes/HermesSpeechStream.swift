import Foundation

@MainActor final class HermesSpeechStream {
    enum Frame: Sendable {
        case pcm(Data, sampleRate: Int)
        case fallback(String)
    }

    private let input = AsyncStream<String>.makeStream()
    private let demand = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let output = AsyncThrowingStream<Frame, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var socket: (any BotSocket)?
    private var sampleRate: Int?
    private var trailingByte: UInt8?
    private var sentText = false
    private var unspoken: String? = ""
    private var needsFallback = false
    private var stopped = false
    private(set) var acceptsText = true
    var frames: AsyncThrowingStream<Frame, Error> {
        AsyncThrowingStream(unfolding: { try await self.nextFrame() })
    }

    private func nextFrame() async throws -> Frame? {
        try Task.checkCancellation()
        demand.continuation.yield()
        var iterator = output.stream.makeAsyncIterator()
        let frame = try await iterator.next()
        guard !stopped, !Task.isCancelled else { throw CancellationError() }
        return frame
    }

    init(open: @escaping @MainActor () async throws -> any BotSocket) {
        reader = Task { [weak self, demand = demand.stream] in
            do {
                var requests = demand.makeAsyncIterator()
                guard await requests.next() != nil else { return }
                try Task.checkCancellation()
                let socket = try await open()
                guard !Task.isCancelled, self != nil else { socket.cancel(); return }
                self?.startWriter(socket)
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard !Task.isCancelled, let delivered = try self?.receive(message) else { return }
                    if delivered, await requests.next() == nil { return }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.close(error)
            }
        }
    }

    deinit {
        reader?.cancel()
        writer?.cancel()
        socket?.cancel()
        input.continuation.finish()
        demand.continuation.finish()
        output.continuation.finish()
    }

    func feed(_ text: String) {
        guard acceptsText, !text.isEmpty else { return }
        unspoken?.append(text)
        if !needsFallback { input.continuation.yield(text) }
    }

    func finish() {
        guard acceptsText else { return }
        acceptsText = false
        input.continuation.finish()
        if needsFallback { fallBack() }
    }

    func stop() {
        stopped = true
        acceptsText = false
        unspoken = nil
        reader?.cancel()
        writer?.cancel()
        input.continuation.finish()
        demand.continuation.finish()
        output.continuation.finish(throwing: CancellationError())
        guard let socket else { return }
        self.socket = nil
        let cutoff = Task {
            try await Task.sleep(for: .seconds(1))
            socket.cancel()
        }
        Task {
            try? await socket.send(.string(#"{"stop":true}"#))
            cutoff.cancel()
            socket.cancel()
        }
    }

    private func startWriter(_ socket: any BotSocket) {
        self.socket = socket
        writer = Task { [weak self, input = input.stream] in
            do {
                for await text in input {
                    try Task.checkCancellation()
                    let data = try JSONEncoder().encode(["text": text])
                    try await socket.send(.string(String(decoding: data, as: UTF8.self)))
                    try Task.checkCancellation()
                    self?.sentText = true
                }
                try Task.checkCancellation()
                try await socket.send(.string(#"{"done":true}"#))
            } catch {
                guard !Task.isCancelled else { return }
                self?.reader?.cancel()
                self?.close(error)
            }
        }
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) throws -> Bool {
        switch message {
        case .string(let text):
            let frame = try JSONDecoder().decode(BotJSON.self, from: Data(text.utf8))
            switch frame["type"].text {
            case "start":
                guard sampleRate == nil, frame["channels"].integer == 1,
                      let rate = frame["sample_rate"].integer, (8_000...192_000).contains(rate)
                else { throw BotFailure.unsupported }
                sampleRate = rate
            case "end":
                guard sampleRate != nil, trailingByte == nil else { throw BotFailure.unsupported }
                close(nil)
                return true
            case "fallback":
                close(BotFailure.unsupported, hostRequestedFallback: true)
                return true
            default: break
            }
        case .data(var data):
            guard let sampleRate else { throw BotFailure.unsupported }
            if let trailingByte { data.insert(trailingByte, at: data.startIndex) }
            trailingByte = data.count.isMultiple(of: 2) ? nil : data.removeLast()
            if !data.isEmpty {
                unspoken = nil
                output.continuation.yield(.pcm(data, sampleRate: sampleRate))
                return true
            }
        @unknown default: break
        }
        return false
    }

    private func close(_ error: Error?, hostRequestedFallback: Bool = false) {
        writer?.cancel()
        socket?.cancel()
        socket = nil
        input.continuation.finish()
        demand.continuation.finish()
        if error != nil, unspoken != nil {
            needsFallback = true
            if !hostRequestedFallback, sentText || sampleRate != nil { acceptsText = false }
            if !acceptsText { fallBack() }
        } else {
            acceptsText = false
            output.continuation.finish(throwing: error)
        }
    }

    private func fallBack() {
        if let unspoken { output.continuation.yield(.fallback(unspoken)) }
        unspoken = nil
        output.continuation.finish()
    }

    func clip(for text: String) async throws -> HermesSpeechClip {
        defer { stop() }
        feed(text)
        finish()
        return try await HermesSpeechClip.write(frames)
    }
}

final class HermesSpeechClip: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("listen-\(UUID().uuidString).wav")

    private init() {}

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    fileprivate static func write(_ frames: AsyncThrowingStream<HermesSpeechStream.Frame, Error>) async throws -> HermesSpeechClip {
        try Task.checkCancellation()
        let clip = HermesSpeechClip()
        try Data(count: 44).write(to: clip.url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        let file = try FileHandle(forWritingTo: clip.url)
        defer { try? file.close() }
        try file.seekToEnd()
        var sampleRate: Int?
        for try await frame in frames {
            try Task.checkCancellation()
            guard case .pcm(let bytes, let rate) = frame else { throw BotFailure.unsupported }
            sampleRate = rate
            try file.write(contentsOf: bytes)
        }
        try Task.checkCancellation()
        guard let sampleRate, let size = UInt32(exactly: try file.offset() - 8) else {
            throw BotFailure.unsupported
        }
        var header = Data("RIFF".utf8)
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        write(size)
        header.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(sampleRate))
        write(UInt32(sampleRate * 2))
        write(UInt16(2))
        write(UInt16(16))
        header.append(contentsOf: "data".utf8)
        write(size - 36)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header)
        return clip
    }
}
