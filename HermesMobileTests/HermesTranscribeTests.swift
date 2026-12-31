import XCTest
@testable import HermesMobile

@MainActor final class HermesTranscribeTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")


    func testOneJSONUploadForTheChatsProfileCarriesTheRecording() async throws {
        let (transcribe, _) = transcriber { request in
            request.url?.path == "/api/audio/transcribe"
                ? .json(200, .object(["ok": .bool(true), "transcript": .string("Ship it"), "provider": .string("local")]))
                : nil
        }

        let reply = try await transcribe(Data("m4a-bytes".utf8), "dictation.m4a")

        XCTAssertEqual(reply.transcript, "Ship it")
        XCTAssertNil(reply.error)
        let uploads = HermesHostFixture.requests.filter { $0.url?.path == "/api/audio/transcribe" }
        XCTAssertEqual(uploads.count, 1)
        let upload = try XCTUnwrap(uploads.first)
        XCTAssertEqual(upload.httpMethod, "POST")
        XCTAssertEqual(upload.url?.query, "profile=research")
        XCTAssertEqual(upload.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(HermesCronFixture.body(upload), .object([
            "data_url": .string("data:audio/m4a;base64,bTRhLWJ5dGVz"), "mime_type": .string("audio/m4a")
        ]))
        XCTAssertEqual(HermesHostFixture.count("/api/transcribe"), 0, "Never the webui's route")
    }

    func testTheUploadWaitsOnTheLongDeadline() async throws {
        let parked = expectation(description: "Upload in flight")
        HermesHostFixture.onPark = { parked.fulfill() }
        let (transcribe, connections) = transcriber { request in
            request.url?.path == "/api/audio/transcribe" ? .park : nil
        }

        let running = Task { try await transcribe(Data("clip".utf8), "dictation.m4a") }
        await fulfillment(of: [parked], timeout: 2)
        let http = connections.connection(for: record, server: server)
        let onStandard = await http.session.allTasks.contains { $0.originalRequest?.url?.path == "/api/audio/transcribe" }
        let onLong = await http.provisioningSession.allTasks.contains { $0.originalRequest?.url?.path == "/api/audio/transcribe" }
        HermesHostFixture.releaseParked(.json(200, .object(["ok": .bool(true), "transcript": .string("done")])))
        _ = try await running.value

        XCTAssertEqual([onStandard, onLong], [false, true])
    }

    func testTheHostsDetailBecomesTheError() async throws {
        let refusals: [(status: Int, detail: String)] = [
            (400, "Local transcription failed: Unable to download faster-whisper model 'base'"),
            (404, "Profile 'research' does not exist."),
            (500, "Transcription failed: boom")
        ]
        for refusal in refusals {
            HermesHostFixture.reset()
            let (transcribe, _) = transcriber { request in
                request.url?.path == "/api/audio/transcribe"
                    ? .json(refusal.status, .object(["detail": .string(refusal.detail)]))
                    : nil
            }

            let reply = try await transcribe(Data("clip".utf8), "dictation.m4a")

            XCTAssertEqual(reply.ok, false, "\(refusal.status)")
            XCTAssertNil(reply.transcript, "\(refusal.status)")
            XCTAssertEqual(reply.error, refusal.detail)
        }
    }

    func testATunnelTimeoutThrowsTheConnectionsCopy() async {
        let (transcribe, _) = transcriber { request in
            request.url?.path == "/api/audio/transcribe" ? .json(524, .string("A timeout occurred")) : nil
        }

        do {
            _ = try await transcribe(Data("clip".utf8), "dictation.m4a")
            XCTFail("A 524 is no transcript")
        } catch {
            XCTAssertEqual(error as? BotFailure, .rejected(524))
        }
    }

    func testAKeptRecordingNeverUploadsAfterItsSignInIsRemoved() async throws {
        let (transcribe, connections) = transcriber { request in
            request.url?.path == "/api/audio/transcribe" ? .json(500, .object(["detail": .string("boom")])) : nil
        }
        _ = try await transcribe(Data("clip".utf8), "dictation.m4a")
        connections.retire(server: server)

        do {
            _ = try await transcribe(Data("clip".utf8), "dictation.m4a")
            XCTFail("A removed sign-in must not receive the recording")
        } catch {
            XCTAssertEqual(error as? BotFailure, .stale)
        }
        XCTAssertEqual(HermesHostFixture.count("/api/audio/transcribe"), 1)
    }

    func testLiveDictationStreamsToTheChatsProfileWithoutReadingVoiceConfig() async throws {
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { _ in nil } })
        var upgrades: [URLRequest] = []
        let socket = DictationTestSocket()
        socket.onSend = { [weak socket] message in
            if case .string(let text) = message, text.contains("eos") {
                socket?.enqueue(#"{"type":"final","transcript":"streamed words","provider":"openai"}"#)
            }
        }
        let factory = HermesTranscription.liveTranscriber(for: chat, connections: connections) { request, _ in
            upgrades.append(request)
            return socket
        }

        let transcript = try await factory(24_000).finish()

        XCTAssertEqual(transcript, "streamed words")
        XCTAssertEqual(HermesHostFixture.count("/api/audio/voice-config"), 0, "voice-config can carry provider keys")
        let upgrade = try XCTUnwrap(upgrades.first)
        let parts = try XCTUnwrap(URLComponents(url: try XCTUnwrap(upgrade.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "wss")
        XCTAssertEqual(parts.path, "/api/audio/transcribe-stream")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "profile" }?.value, "research")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "ticket" }?.value, "ticket")
    }

    func testAHostWithoutLiveSpeechGetsTheWholeTakeOnOnePreviewSocket() async throws {
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { _ in nil } })
        let live = DictationTestSocket()
        live.refuseAfterFirstAudio()
        let preview = DictationTestSocket()
        let chunks = [Data([1, 2]), Data([3, 4]), Data([5, 6]), Data([7, 8])]
        let replayed = expectation(description: "Take reached the preview")
        preview.onSend = { if case .data(Data([7, 8])) = $0 { replayed.fulfill() } }
        var upgrades: [URLRequest] = []
        let factory = HermesTranscription.liveTranscriber(for: chat, connections: connections) { request, _ in
            upgrades.append(request)
            return upgrades.count == 1 ? live : preview
        }
        let stream = factory(24_000)
        for chunk in chunks { stream.push(chunk) }
        await fulfillment(of: [replayed], timeout: 2)

        let transcript = try await stream.finish()

        XCTAssertEqual(transcript, "", "The recording is still uploaded for the final text")
        XCTAssertEqual(live.sent, [.text(#"{"sample_rate":24000}"#), .audio(chunks[0])])
        XCTAssertEqual(preview.sent, [.text(#"{"sample_rate":24000}"#)] + chunks.map { .audio($0) })
        let queries = upgrades.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        XCTAssertEqual(queries.map { $0.first { $0.name == "mode" }?.value }, [nil, "preview"])
        XCTAssertEqual(queries.map { $0.first { $0.name == "profile" }?.value }, ["research", "research"])
        XCTAssertEqual(HermesHostFixture.count("/api/auth/ws-ticket"), 2, "A ticket opens one socket")
        XCTAssertEqual(HermesHostFixture.count("/api/audio/voice-config"), 0, "voice-config can carry provider keys")
    }

    func testRetiringTheConnectionEndsItsLiveDictation() async throws {
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { _ in nil } })
        let socket = DictationTestSocket()
        let opened = expectation(description: "Dictation socket opened")
        var host: HermesConnection?
        let factory = HermesTranscription.liveTranscriber(for: chat, connections: connections) { _, http in
            host = http
            opened.fulfill()
            return socket
        }
        let live = factory(24_000)
        await fulfillment(of: [opened], timeout: 2)

        try XCTUnwrap(host).retire()
        socket.enqueue(#"{"type":"final","transcript":"late words","provider":"openai"}"#)

        do {
            let late = try await live.finish()
            XCTFail("A retired connection's text must not land: \(late)")
        } catch {}
        XCTAssertFalse(socket.sent.contains(.text(#"{"eos":true}"#)))
    }

    private var chat: HermesSessionChat {
        HermesSessionChat(server: server, connection: record,
                          target: .session(profile: "research", key: "20261006_120000_abc123"))
    }

    private func transcriber(_ script: @escaping (URLRequest) -> HermesHostFixture.Reply?) -> (ComposerTranscriber, HermesConnections) {
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration(script) })
        return (HermesTranscription.transcriber(for: chat, connections: connections), connections)
    }
}

@MainActor final class HermesDictationStreamTests: XCTestCase {
    func testAudioRecordedBeforeTheSocketOpensReachesTheHostInOrder() async throws {
        let socket = DictationTestSocket()
        socket.onSend = { [weak socket] message in
            if case .string(let text) = message, text.contains("eos") {
                socket?.enqueue(#"{"type":"partial","text":"one"}"#)
                socket?.enqueue(#"{"type":"final","transcript":"one two","provider":"openai"}"#)
            }
        }
        let opened = AsyncStream<Void>.makeStream()
        let stream = HermesDictationStream(sampleRate: 24_000) { _, _ in
            for await _ in opened.stream {}
            return socket
        }
        stream.push(Data([1, 2]))
        stream.push(Data([3, 4]))
        opened.continuation.finish()

        let transcript = try await stream.finish()

        XCTAssertEqual(transcript, "one two")
        let sent = socket.sent
        XCTAssertEqual(sent.count, 4)
        guard sent.count == 4, case .text(let start) = sent[0], case .text(let end) = sent[3] else { return XCTFail("\(sent)") }
        XCTAssertEqual(try JSONDecoder().decode(BotJSON.self, from: Data(start.utf8))["sample_rate"].integer, 24_000)
        XCTAssertEqual(Array(sent[1...2]), [.audio(Data([1, 2])), .audio(Data([3, 4]))])
        XCTAssertEqual(try JSONDecoder().decode(BotJSON.self, from: Data(end.utf8))["eos"].flag, true)
    }

    func testAHostErrorOrDroppedSocketFailsTheStreamAndStopsCapture() async {
        for drops in [false, true] {
            let socket = DictationTestSocket()
            let stream = HermesDictationStream(sampleRate: 16_000) { _, _ in socket }
            let stopped = expectation(description: "Capture told to stop")
            stream.onFailure = { stopped.fulfill() }
            if drops { socket.drop() } else { socket.enqueue(#"{"type":"error","message":"live transcription timed out"}"#) }
            await fulfillment(of: [stopped], timeout: 2)
            stream.push(Data([1, 2]))

            do {
                _ = try await stream.finish()
                XCTFail("A failed stream has no transcript")
            } catch {}
            XCTAssertFalse(socket.sent.contains(.audio(Data([1, 2]))))
        }
    }

    func testAHostThatAlsoRefusesThePreviewIsAskedOnce() async {
        var modes: [HermesDictationStream.Mode] = []
        let stream = HermesDictationStream(sampleRate: 16_000) { _, mode in
            modes.append(mode)
            let socket = DictationTestSocket()
            socket.enqueue(DictationTestSocket.noLiveProvider)
            return socket
        }
        let stopped = expectation(description: "Capture told to stop")
        stream.onFailure = { stopped.fulfill() }
        for _ in 0..<4 { stream.push(Data([1, 2])) }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(modes, [.live, .preview])
    }

    func testThePreviewStopsSendingAtItsLimitButKeepsItsWords() async throws {
        let preview = DictationTestSocket()
        let stream = HermesDictationStream(sampleRate: 1) { _, mode in
            guard mode == .live else { return preview }
            let live = DictationTestSocket()
            live.enqueue(DictationTestSocket.noLiveProvider)
            live.drop()
            return live
        }
        let limit = HermesDictationStream.previewSeconds * 2
        let first = Data(repeating: 1, count: limit - 2)
        let full = expectation(description: "Audio limit reported once")
        stream.onAudioLimit = { full.fulfill() }
        let words = expectation(description: "Last words shown")
        stream.onPartial = { if $0 == "last words" { words.fulfill() } }
        stream.onFailure = { XCTFail("The words must stay") }
        stream.push(first)
        stream.push(Data([2, 2, 2, 2]))
        stream.push(Data([3, 3]))
        await fulfillment(of: [full], timeout: 2)
        preview.enqueue(#"{"type":"partial","text":"last words"}"#)
        await fulfillment(of: [words], timeout: 2)
        _ = try await stream.finish()
        XCTAssertEqual(preview.sent.dropFirst(), [.audio(first)])
    }

    func testAHostThatNeverAnswersTimesOut() async {
        let socket = DictationTestSocket()
        let stream = HermesDictationStream(sampleRate: 16_000, resultDeadline: .zero) { _, _ in socket }
        do {
            _ = try await stream.finish()
            XCTFail("No final frame")
        } catch HermesDictationStream.Failure.timedOut {
        } catch {
            XCTFail("Unexpected \(error)")
        }
    }
}

final class DictationTestSocket: BotSocket, @unchecked Sendable {
    static let noLiveProvider = #"{"type":"error","message":"no live STT for the configured provider"}"#
    private let lock = NSLock()
    private var inbox: [URLSessionWebSocketTask.Message] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var closed = false
    enum Frame: Equatable { case text(String), audio(Data) }
    private var outbound: [Frame] = []
    var onSend: ((URLSessionWebSocketTask.Message) -> Void)?

    var sent: [Frame] { lock.withLock { outbound } }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty { let next = inbox.removeFirst(); lock.unlock(); continuation.resume(returning: next) }
            else if closed { lock.unlock(); continuation.resume(throwing: BotFailure.transport) }
            else { waiter = continuation; lock.unlock() }
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        try lock.withLock {
            guard !closed else { throw BotFailure.transport }
            switch message {
            case .string(let text): outbound.append(.text(text))
            case .data(let data): outbound.append(.audio(data))
            @unknown default: break
            }
        }
        onSend?(message)
    }

    func enqueue(_ text: String) {
        lock.lock()
        if let waiter { self.waiter = nil; lock.unlock(); waiter.resume(returning: .string(text)) }
        else { inbox.append(.string(text)); lock.unlock() }
    }

    func drop() { cancel() }

    func refuseAfterFirstAudio() {
        onSend = { [weak self] message in
            guard case .data = message else { return }
            self?.enqueue(Self.noLiveProvider)
            self?.drop()
        }
    }

    func cancel() {
        lock.lock()
        closed = true
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(throwing: BotFailure.transport)
    }
}
