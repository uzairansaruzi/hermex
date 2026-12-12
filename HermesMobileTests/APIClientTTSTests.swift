import XCTest
@testable import HermesMobile

final class APIClientTTSTests: APIClientTestCase {
    func testSynthesizeSpeechPostsJSONAndReturnsRawAudioBytes() async throws {
        let audioBytes = Data([0xFF, 0xF3, 0x18, 0xC4, 0x00, 0x01])
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/tts")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

            guard let body = apiTestBodyData(from: request) else {
                XCTFail("Missing request body")
                throw URLError(.badServerResponse)
            }
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["text"] as? String, "Hello from Hermex.")
            XCTAssertEqual(json["voice"] as? String, "en-US-AriaNeural")
            XCTAssertEqual(json["engine"] as? String, "edge")
            XCTAssertEqual(json.count, 3)

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, audioBytes)
        }

        let data = try await client.synthesizeSpeech(text: "Hello from Hermex.", voice: "en-US-AriaNeural")

        XCTAssertEqual(data, audioBytes)
    }

    func testProviderEngineIsExplicitAndAbsentVoiceUsesProviderConfiguration() async throws {
        for engine in [TTSEngine.openai, .elevenlabs] {
            let client = makeClient { request in
                let body = try XCTUnwrap(apiTestBodyData(from: request))
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(json["text"] as? String, "Hello")
                XCTAssertEqual(json["engine"] as? String, engine.rawValue)
                XCTAssertNil(json["voice"], "No voice lets the provider's configured one apply")
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data([1]))
            }
            let audio = try await client.synthesizeSpeech(text: "Hello", voice: nil, engine: engine)
            XCTAssertEqual(audio, Data([1]))
        }
    }

    func testSettingsDecodesTTSPreferencesTolerantly() async throws {
        for (json, engine, voice) in [
            (#"{"tts_engine":"edge","tts_voice":"tr-TR-EmelNeural"}"#, "edge", "tr-TR-EmelNeural"),
            (#"{}"#, nil, nil),
            (#"{"tts_engine":null,"tts_voice":null}"#, nil, nil),
            (#"{"tts_engine":[],"tts_voice":{"future":true}}"#, nil, nil),
            (#"{"tts_engine":12,"tts_voice":false}"#, nil, nil)
        ] as [(String, String?, String?)] {
            let client = makeClient { request in
                XCTAssertEqual(request.url?.path, "/api/settings")
                return apiTestJSONResponse(json, for: request)
            }
            let settings = try await client.settings()
            XCTAssertEqual(settings.ttsEngine, engine)
            XCTAssertEqual(settings.ttsVoice, voice)
        }
    }
}

@MainActor final class HermesSpeechStreamTests: XCTestCase {
    func testDeltasAreSentInOrderAndAnOddFrameBoundaryPreservesBothSamples() async throws {
        let socket = BotScriptedSocket(ready: nil)
        socket.withholdReply = { [weak socket] request in
            if request["done"].flag == true {
                socket?.enqueue(.string(#"{"type":"start","sample_rate":22050,"channels":1}"#))
                socket?.enqueue(.data(Data([1, 2, 3])))
                socket?.enqueue(.data(Data([4])))
                socket?.enqueue(.string(#"{"type":"end"}"#))
            }
            return true
        }
        let stream = HermesSpeechStream { socket }
        stream.feed("First. ")
        stream.feed("Second.")
        stream.finish()
        var audio = Data()
        for try await frame in stream.frames {
            guard case .pcm(let bytes, let rate) = frame else { return XCTFail("Unexpected fallback") }
            XCTAssertEqual(rate, 22050)
            audio.append(bytes)
        }
        XCTAssertEqual(audio, Data([1, 2, 3, 4]))
        XCTAssertEqual(socket.outbound.compactMap { $0["text"].text }, ["First. ", "Second."])
        XCTAssertEqual(socket.outbound.last?["done"].flag, true)
    }

    func testStopDiscardsLateAudioAndDoesNotRequestFallback() async throws {
        let socket = BotScriptedSocket(ready: nil)
        let sent = expectation(description: "Host received the first words")
        let stopped = expectation(description: "The host was asked to stop")
        socket.withholdReply = { request in
            if request["text"].text != nil { sent.fulfill() }
            if request["stop"].flag == true { stopped.fulfill() }
            return true
        }
        let stream = HermesSpeechStream { socket }
        stream.feed("Before stop.")
        let playback = Task {
            for try await _ in stream.frames { XCTFail("A stopped stream must be silent") }
        }
        await fulfillment(of: [sent], timeout: 2)
        stream.stop()
        socket.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
        socket.enqueue(.data(Data([1, 2])))
        do { try await playback.value } catch is CancellationError {}
        await fulfillment(of: [stopped], timeout: 2)
    }

    func testAClosedSocketAfterAudioNeverSpeaksTheTextAgain() async throws {
        let socket = BotScriptedSocket(ready: nil)
        socket.withholdReply = { [weak socket] _ in
            socket?.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
            socket?.enqueue(.data(Data([0, 1])))
            return true
        }
        let stream = HermesSpeechStream { socket }
        stream.feed("Already spoken.")
        var audio = Data()
        do {
            for try await frame in stream.frames {
                guard case .pcm(let bytes, _) = frame else { return XCTFail("Repeated speech") }
                audio.append(bytes)
                socket.cancel()
            }
        } catch BotFailure.transport {}
        XCTAssertEqual(audio, Data([0, 1]))
        XCTAssertFalse(stream.acceptsText)
    }
}
