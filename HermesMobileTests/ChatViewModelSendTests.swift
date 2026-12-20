import XCTest
import AVFoundation
import ImageIO
import Observation
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class ChatViewModelSendTests: XCTestCase {
    override func tearDown() {
        ChatViewModel.resetActiveStreamSnapshotsForTesting()
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    @MainActor
    func testValidStreamProgressClearsRecoveryOwnedComposerError() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        viewModel.streamCoordinatorDidReceiveRecoveryError(APIError.network(underlying: URLError(.timedOut)))
        XCTAssertNotNil(viewModel.sendErrorMessage)

        streamClient.emit(.token("Recovered response"))

        XCTAssertNil(viewModel.sendErrorMessage)
    }

    @MainActor
    func testRecoveryConfirmationDoesNotClearLaterComposerError() throws {
        let viewModel = try makeViewModel { request in
            XCTFail("This test should not make a network request: \(request)")
            throw URLError(.badURL)
        }

        viewModel.streamCoordinatorDidReceiveRecoveryError(APIError.network(underlying: URLError(.timedOut)))
        viewModel.setSendErrorMessage("The response failed on the server.")

        viewModel.streamCoordinatorDidConfirmRecovery()

        XCTAssertEqual(viewModel.sendErrorMessage, "The response failed on the server.")
    }

    func testListenAudioSessionRoutesToSpeakerNotEarpiece() {
        XCTAssertEqual(ListenAudioSessionConfiguration.category, .playback)
        XCTAssertEqual(ListenAudioSessionConfiguration.mode, .spokenAudio)
        XCTAssertTrue(
            ListenAudioSessionConfiguration.deactivationOptions.contains(.notifyOthersOnDeactivation)
        )
    }

    @MainActor
    func testOnDeviceSpeechRendersLongMultiSentenceTextToTheEnd() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["HERMEX_CI"] != nil,
                      "Run locally when changing OnDeviceSpeech or ListenAudioPlayer")
        let sentence = "This is a technical test sentence for the on-device reader. "
        let audio = try await OnDeviceSpeech.render(String(repeating: sentence, count: 40))
        let player = try ListenAudioPlayer(data: audio)
        XCTAssertGreaterThan(player.duration, 60)
    }

    @MainActor
    func testOnDeviceSpeechRendersAudioTheListenPlayerCanPlay() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["HERMEX_CI"] != nil,
                      "Run locally when changing OnDeviceSpeech or ListenAudioPlayer")
        let audio = try await OnDeviceSpeech.render("Hermex reads this reply aloud.")
        let player = try ListenAudioPlayer(data: audio)
        XCTAssertGreaterThan(player.duration, 0.5)
    }

    @MainActor
    func testListenActivatesAudioSessionOnlyOnceOnDeviceSpeechIsReady() async throws {
        let recorder = ListenCallRecorder()
        let speechSynthesizer = SpyOnDeviceSpeech(recorder: recorder)
        let audioSession = SpyListenAudioSession(recorder: recorder)
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenAudioSession: audioSession,
            listenAudioPlayerFactory: { _ in SpyListenAudioPlayer() }
        ) { request in
            Self.ttsUnavailableResponse(for: request)
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Out loud, please.",
                timestamp: 1_770_000_002,
                messageId: "assistant-2"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        XCTAssertEqual(audioSession.activateCount, 0)
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(audioSession.activateCount, 1)
        XCTAssertEqual(speechSynthesizer.spokenStrings, ["Out loud, please."])
        let activateIndex = try XCTUnwrap(recorder.events.firstIndex(of: "activate"))
        let renderIndex = try XCTUnwrap(recorder.events.firstIndex(of: "render"))
        XCTAssertLessThan(renderIndex, activateIndex)
    }

    @MainActor
    func testStoppingListeningReleasesAudioSession() async throws {
        let speechSynthesizer = SpyOnDeviceSpeech()
        let audioSession = SpyListenAudioSession()
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenAudioSession: audioSession,
            listenAudioPlayerFactory: { _ in SpyListenAudioPlayer() }
        ) { request in
            Self.ttsUnavailableResponse(for: request)
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Stop me cleanly.",
                timestamp: 1_770_000_003,
                messageId: "assistant-3"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
        let deactivationsAfterStart = audioSession.deactivateCount

        viewModel.stopListening()

        XCTAssertGreaterThan(audioSession.deactivateCount, deactivationsAfterStart)
        XCTAssertNil(viewModel.listeningMessageID)
    }

    @MainActor
    func testListenPrefersServerTTSAndPlaysReturnedAudio() async throws {
        let audioSession = SpyListenAudioSession()
        let remoteControlCenter = SpyListenRemoteControlCenter()
        let userDefaults = try makeEphemeralUserDefaults()
        let player = SpyListenAudioPlayer()
        player.duration = 83
        var receivedAudioData: [Data] = []
        let onDeviceSpeech = SpyOnDeviceSpeech()
        let serverAudio = Data([0xFF, 0xF3, 0x18, 0xC4])
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: onDeviceSpeech.render,
            listenAudioSession: audioSession,
            listenRemoteControlCenter: remoteControlCenter,
            listenAudioPlayerFactory: { data in
                receivedAudioData.append(data)
                return player
            },
            userDefaults: userDefaults
        ) { request in
            if request.url?.path == "/api/settings" {
                return apiTestJSONResponse(#"{"tts_engine":"edge","tts_voice":"tr-TR-EmelNeural"}"#, for: request)
            }
            XCTAssertEqual(request.url?.path, "/api/tts")
            guard let body = apiTestBodyData(from: request),
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                XCTFail("Missing TTS request body")
                throw URLError(.badServerResponse)
            }
            XCTAssertEqual(json["text"] as? String, "Neural, please.")
            XCTAssertEqual(json["voice"] as? String, "tr-TR-EmelNeural")
            XCTAssertEqual(json["engine"] as? String, "edge")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, serverAudio)
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Neural, please.",
                timestamp: 1_770_000_020,
                messageId: "assistant-20"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        XCTAssertTrue(viewModel.showsListenPlaybackBar)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .loading)
        XCTAssertEqual(audioSession.activateCount, 0)
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(receivedAudioData, [serverAudio])
        XCTAssertEqual(player.prepareToPlayCount, 1)
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(player.rate, Float(1))
        XCTAssertEqual(onDeviceSpeech.spokenStrings, [])
        XCTAssertEqual(viewModel.listeningMessageID, "assistant-20")
        XCTAssertTrue(viewModel.showsListenPlaybackBar)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
        XCTAssertEqual(viewModel.listenPlaybackDuration, 83)
        XCTAssertEqual(audioSession.activateCount, 1)
        XCTAssertEqual(remoteControlCenter.configureCount, 1)
        XCTAssertEqual(remoteControlCenter.snapshots.last?.duration, 83)
        XCTAssertEqual(remoteControlCenter.snapshots.last?.isPlaying, true)

        let deactivationsBeforeFinish = audioSession.deactivateCount
        player.finishPlayback()
        XCTAssertNil(viewModel.listeningMessageID)
        XCTAssertFalse(viewModel.showsListenPlaybackBar)
        XCTAssertGreaterThan(audioSession.deactivateCount, deactivationsBeforeFinish)
    }

    @MainActor
    func testListenPlaybackCanPauseResumeSeekAndUseRemoteCommands() async throws {
        let player = SpyListenAudioPlayer()
        player.duration = 120
        let remoteControlCenter = SpyListenRemoteControlCenter()
        let viewModel = try makeViewModel(
            listenRemoteControlCenter: remoteControlCenter,
            listenAudioPlayerFactory: { _ in player }
        ) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, Data([0xFF, 0xF3]))
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Give me controls.",
                timestamp: 1_770_000_025,
                messageId: "assistant-25"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value

        remoteControlCenter.firePause()
        XCTAssertEqual(player.pauseCount, 1)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .paused)
        XCTAssertFalse(try XCTUnwrap(remoteControlCenter.snapshots.last).isPlaying)

        remoteControlCenter.firePlay()
        XCTAssertEqual(player.playCount, 2)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
        XCTAssertTrue(try XCTUnwrap(remoteControlCenter.snapshots.last).isPlaying)

        remoteControlCenter.fireChangePlaybackPosition(37)
        XCTAssertEqual(player.currentTime, 37)
        XCTAssertEqual(viewModel.listenPlaybackElapsedTime, 37)

        viewModel.toggleListenPlaybackPlayPause()
        XCTAssertEqual(player.pauseCount, 2)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .paused)

        remoteControlCenter.fireTogglePlayPause()
        XCTAssertEqual(player.playCount, 3)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
    }

    @MainActor
    func testListenPlaybackSeekAndSpeedPersist() async throws {
        let userDefaults = try makeEphemeralUserDefaults()
        let player = SpyListenAudioPlayer()
        player.duration = 120
        let viewModel = try makeViewModel(
            listenAudioPlayerFactory: { _ in player },
            userDefaults: userDefaults
        ) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, Data([0xFF, 0xF3]))
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Remember my speed.",
                timestamp: 1_770_000_026,
                messageId: "assistant-26"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value

        viewModel.scrubListenPlayback(to: 64)
        XCTAssertEqual(viewModel.listenPlaybackDisplayTime, 64)
        XCTAssertEqual(player.currentTime, 0)

        viewModel.setListenPlaybackScrubbing(false)
        XCTAssertEqual(player.currentTime, 64)
        XCTAssertEqual(viewModel.listenPlaybackElapsedTime, 64)
        XCTAssertNil(viewModel.listenPlaybackScrubTime)

        viewModel.setListenPlaybackSpeed(.oneAndHalf)
        XCTAssertEqual(player.rate, Float(1.5))
        XCTAssertEqual(userDefaults.double(forKey: ListenPlaybackSpeed.storageKey), 1.5)

        let reloadedViewModel = try makeViewModel(userDefaults: userDefaults) { request in
            XCTFail("Reading stored playback speed should not hit \(request.url?.path ?? "unknown path")")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(reloadedViewModel.listenPlaybackSpeed, .oneAndHalf)
    }

    @MainActor
    func testChangingSpeedWhilePlayingSendsNowPlayingAgainOnceItSettles() async throws {
        let settle = ManualAsyncDelay()
        let remoteControlCenter = SpyListenRemoteControlCenter()
        let player = SpyListenAudioPlayer()
        let viewModel = try makeViewModel(
            listenSpeedChangeSettleDelay: { await settle.wait() },
            listenRemoteControlCenter: remoteControlCenter,
            listenAudioPlayerFactory: { _ in player },
            userDefaults: try makeEphemeralUserDefaults()
        ) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "audio/mpeg"])!
            return (response, Data([0xFF, 0xF3]))
        }
        viewModel.toggleListening(to: try listenContext("Faster, please.", id: "speed"))
        await viewModel.listenPreparationTask?.value

        viewModel.setListenPlaybackSpeed(.oneAndHalf)
        await settle.waitForRegistrationCount(1)
        let sentBeforeSettling = remoteControlCenter.snapshots.count
        await settle.resumeNext()
        await viewModel.listenNowPlayingRefreshTask?.value

        XCTAssertEqual(remoteControlCenter.snapshots.count, sentBeforeSettling + 1)
        XCTAssertEqual(remoteControlCenter.snapshots.last?.isPlaying, true)
        XCTAssertEqual(remoteControlCenter.snapshots.last?.speed, .oneAndHalf)
    }

    @MainActor
    func testStartingListenOnDifferentMessageStopsCurrentServerAudio() async throws {
        let firstPlayer = SpyListenAudioPlayer()
        let secondPlayer = SpyListenAudioPlayer()
        var players = [firstPlayer, secondPlayer]
        let viewModel = try makeViewModel(
            listenAudioPlayerFactory: { _ in
                players.removeFirst()
            }
        ) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, Data([0xFF, 0xF3]))
        }
        func makeContext(_ id: String, text: String, visibleIndex: Int) throws -> MessageActionContext {
            try XCTUnwrap(MessageActionContext(
                message: ChatMessage(role: "assistant", content: text, timestamp: 1_770_000_030, messageId: id),
                visibleIndex: visibleIndex,
                messagesOffset: 0
            ))
        }

        viewModel.toggleListening(to: try makeContext("assistant-30", text: "First audio.", visibleIndex: 0))
        await viewModel.listenPreparationTask?.value
        viewModel.toggleListening(to: try makeContext("assistant-31", text: "Second audio.", visibleIndex: 1))
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(firstPlayer.stopCount, 1)
        XCTAssertEqual(secondPlayer.playCount, 1)
        XCTAssertEqual(viewModel.listeningMessageID, "assistant-31")
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
    }

    @MainActor
    func testListenFallsBackToOnDeviceVoiceWithPlaybackControlsWhenServerTTSFails() async throws {
        let speechSynthesizer = SpyOnDeviceSpeech()
        let remoteControlCenter = SpyListenRemoteControlCenter()
        let player = SpyListenAudioPlayer()
        var playedAudio: [Data] = []
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenRemoteControlCenter: remoteControlCenter,
            listenAudioPlayerFactory: { data in
                playedAudio.append(data)
                return player
            }
        ) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"error": "rate limit exceeded — please wait"}"#.utf8))
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Fall back quietly.",
                timestamp: 1_770_000_021,
                messageId: "assistant-21"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(speechSynthesizer.spokenStrings, ["Fall back quietly."])
        XCTAssertEqual(playedAudio, [SpyOnDeviceSpeech.audio])
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(viewModel.listeningMessageID, "assistant-21")
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
        XCTAssertEqual(remoteControlCenter.configureCount, 1)
        XCTAssertEqual(remoteControlCenter.snapshots.last?.isPlaying, true)
        XCTAssertNil(viewModel.messageActionErrorMessage)
    }

    @MainActor
    func testListenFallsBackToOnDeviceVoiceWhenServerAudioIsUndecodable() async throws {
        let speechSynthesizer = SpyOnDeviceSpeech()
        let player = SpyListenAudioPlayer()
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenAudioPlayerFactory: { data in
                guard data == SpyOnDeviceSpeech.audio else { throw URLError(.cannotDecodeContentData) }
                return player
            }
        ) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, Data("not really audio".utf8))
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Bad bytes, good fallback.",
                timestamp: 1_770_000_022,
                messageId: "assistant-22"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(speechSynthesizer.spokenStrings, ["Bad bytes, good fallback."])
        XCTAssertEqual(player.playCount, 1)
        XCTAssertNil(viewModel.messageActionErrorMessage)
    }

    @MainActor
    func testServerAudioThatWontPlayReleasesTheSessionBeforeOnDeviceSpeech() async throws {
        let recorder = ListenCallRecorder()
        let speech = SpyOnDeviceSpeech(recorder: recorder)
        let audioSession = SpyListenAudioSession(recorder: recorder)
        let serverPlayer = SpyListenAudioPlayer()
        serverPlayer.playResult = false
        serverPlayer.duration = 999
        let onDevicePlayer = SpyListenAudioPlayer()
        onDevicePlayer.duration = 42
        weak var model: ChatViewModel?
        var durationWhileRendering: TimeInterval?
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: { text in
                durationWhileRendering = model?.listenPlaybackDuration
                return try await speech.render(text)
            },
            listenAudioSession: audioSession,
            listenAudioPlayerFactory: { $0 == SpyOnDeviceSpeech.audio ? onDevicePlayer : serverPlayer }
        ) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "audio/mpeg"])!
            return (response, Data([0xFF, 0xF3]))
        }
        model = viewModel

        viewModel.toggleListening(to: try listenContext("Won't play.", id: "wont-play"))
        await viewModel.listenPreparationTask?.value

        let renderIndex = try XCTUnwrap(recorder.events.firstIndex(of: "render"))
        XCTAssertEqual(Array(recorder.events[..<renderIndex].suffix(2)), ["activate", "deactivate"])
        XCTAssertEqual(durationWhileRendering, 0)
        XCTAssertEqual(onDevicePlayer.playCount, 1)
        XCTAssertEqual(viewModel.listenPlaybackDuration, 42)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
    }

    @MainActor
    func testListenOverServerLimitSkipsServerTTSEntirely() async throws {
        let speechSynthesizer = SpyOnDeviceSpeech()
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenAudioPlayerFactory: { _ in SpyListenAudioPlayer() }
        ) { request in
            XCTFail("Text over the 5000-char cap must not hit /api/tts.")
            return apiTestJSONResponse("{}", for: request)
        }
        let longText = String(repeating: "a", count: ServerTTSPolicy.maximumTextLength + 1)
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: longText,
                timestamp: 1_770_000_023,
                messageId: "assistant-23"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        await viewModel.listenPreparationTask?.value

        XCTAssertEqual(speechSynthesizer.spokenStrings, [longText])
        XCTAssertEqual(viewModel.listenPlaybackPhase, .playing)
        XCTAssertEqual(viewModel.listeningMessageID, "assistant-23")
    }

    @MainActor
    func testSecondTapWhileFetchingServerAudioStopsInsteadOfRestarting() async throws {
        let speechSynthesizer = SpyOnDeviceSpeech()
        var playerFactoryCalls = 0
        var ttsRequests = 0
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speechSynthesizer.render,
            listenAudioPlayerFactory: { _ in
                playerFactoryCalls += 1
                return SpyListenAudioPlayer()
            }
        ) { request in
            ttsRequests += 1
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (response, Data([0xFF, 0xF3]))
        }
        let context = try XCTUnwrap(MessageActionContext(
            message: ChatMessage(
                role: "assistant",
                content: "Tap tap.",
                timestamp: 1_770_000_024,
                messageId: "assistant-24"
            ),
            visibleIndex: 0,
            messagesOffset: 0
        ))

        viewModel.toggleListening(to: context)
        let firstFetch = viewModel.listenPreparationTask
        viewModel.toggleListening(to: context)

        XCTAssertNil(viewModel.listeningMessageID)
        XCTAssertNil(viewModel.listenPreparationTask)

        await firstFetch?.value
        XCTAssertEqual(playerFactoryCalls, 0)
        XCTAssertTrue(speechSynthesizer.spokenStrings.isEmpty)
        XCTAssertNil(viewModel.listeningMessageID)
        XCTAssertLessThanOrEqual(ttsRequests, 1)
    }

    @MainActor
    func testStoppingWhileTheOnDeviceVoiceRendersPlaysNothing() async throws {
        let speech = SpyOnDeviceSpeech()
        let rendering = expectation(description: "on-device render started")
        var release: CheckedContinuation<Void, Never>?
        speech.hold = { await withCheckedContinuation { release = $0; rendering.fulfill() } }
        let audioSession = SpyListenAudioSession()
        let remoteControls = SpyListenRemoteControlCenter()
        let viewModel = try makeViewModel(
            renderOnDeviceSpeech: speech.render,
            listenAudioSession: audioSession,
            listenRemoteControlCenter: remoteControls,
            listenAudioPlayerFactory: { _ in
                XCTFail("A stopped Listen must not create a player")
                return SpyListenAudioPlayer()
            }
        ) { request in
            Self.ttsUnavailableResponse(for: request)
        }

        viewModel.stopListening()
        viewModel.toggleListening(to: try listenContext("Stop mid-render.", id: "render"))
        let pending = viewModel.listenPreparationTask
        await fulfillment(of: [rendering], timeout: 3)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .loading)
        viewModel.stopListening()
        release?.resume()
        await pending?.value

        XCTAssertEqual(audioSession.activateCount, 0)
        XCTAssertEqual(audioSession.deactivateCount, 0)
        XCTAssertEqual(remoteControls.clearCount, 0)
        XCTAssertNil(viewModel.listeningMessageID)
        XCTAssertEqual(viewModel.listenPlaybackPhase, .idle)
    }

    @MainActor
    func testListenRoutesSavedEnginesAndFallsBackForMissingOrFailedSettings() async throws {
        let scenarios: [(String?, String, String?)] = [
            (#"{"tts_engine":"browser","tts_voice":"tr-TR-EmelNeural"}"#, "browser", nil),
            (#"{"tts_engine":"openai","tts_voice":"tr-TR-EmelNeural"}"#, "openai", nil),
            (#"{"tts_engine":"elevenlabs","tts_voice":"tr-TR-EmelNeural"}"#, "elevenlabs", nil),
            (#"{}"#, "edge", "en-US-AriaNeural"),
            (nil, "edge", "en-US-AriaNeural"),
            (#"{"tts_engine":[],"tts_voice":42}"#, "edge", "en-US-AriaNeural"),
            (#"{"tts_engine":"future","tts_voice":" "}"#, "edge", "en-US-AriaNeural")
        ]
        for (settings, engine, voice) in scenarios {
            let speech = SpyOnDeviceSpeech()
            let player = SpyListenAudioPlayer()
            var paths: [String] = []
            let viewModel = try makeViewModel(
                renderOnDeviceSpeech: speech.render,
                listenAudioPlayerFactory: { _ in player }
            ) { request in
                paths.append(request.url!.path)
                if request.url?.path == "/api/settings" {
                    guard let settings else { throw URLError(.notConnectedToInternet) }
                    return apiTestJSONResponse(settings, for: request)
                }
                let body = try XCTUnwrap(apiTestBodyData(from: request))
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
                var expected = ["text": "Hello", "engine": engine]
                expected["voice"] = voice
                XCTAssertEqual(json, expected)
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data([1]))
            }
            let context = try listenContext("Hello", id: "routing")
            viewModel.toggleListening(to: context)
            await viewModel.listenPreparationTask?.value
            XCTAssertEqual(paths, engine == "browser" ? ["/api/settings"] : ["/api/settings", "/api/tts"])
            XCTAssertEqual(speech.spokenStrings, engine == "browser" ? ["Hello"] : [])
            XCTAssertEqual(player.prepareToPlayCount, 1)
            XCTAssertNil(viewModel.messageActionErrorMessage)
            viewModel.stopListening()
        }
    }

    @MainActor
    func testStopOrSecondTapWhileSettingsArePendingNeverStartsPlayback() async throws {
        for secondTap in [false, true] {
            let started = expectation(description: "settings started")
            let released = expectation(description: "settings released")
            let release = DispatchSemaphore(value: 0)
            let speech = SpyOnDeviceSpeech()
            let audioSession = SpyListenAudioSession()
            let viewModel = try makeViewModel(
                renderOnDeviceSpeech: speech.render,
                listenAudioSession: audioSession,
                listenAudioPlayerFactory: { _ in
                    XCTFail("Stopped settings must not create a player")
                    return SpyListenAudioPlayer()
                },
                handler: routes([
                    "/api/settings": { request in
                        started.fulfill()
                        release.wait()
                        defer { released.fulfill() }
                        return apiTestJSONResponse(#"{"tts_engine":"browser"}"#, for: request)
                    },
                ])
            )
            let context = try listenContext("Stopped", id: "stopped")
            viewModel.toggleListening(to: context)
            let pending = viewModel.listenPreparationTask
            await fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(audioSession.activateCount, 0)
            if secondTap { viewModel.toggleListening(to: context) } else { viewModel.stopListening() }
            release.signal()
            await pending?.value
            await fulfillment(of: [released], timeout: 3)
            XCTAssertEqual(speech.spokenStrings, [])
            XCTAssertEqual(audioSession.activateCount, 0)
            XCTAssertNil(viewModel.listeningMessageID)
        }
    }

    @MainActor
    func testSwitchingMessageOrServerWhileSettingsArePendingDiscardsOldPreference() async throws {
        for switchesServer in [false, true] {
            let started = expectation(description: "old settings started")
            let released = expectation(description: "old settings released")
            let release = DispatchSemaphore(value: 0)
            let oldSpeech = SpyOnDeviceSpeech()
            let newSpeech = SpyOnDeviceSpeech()
            let player = SpyListenAudioPlayer()
            var settingsCount = 0
            let handler: (URLRequest) throws -> (HTTPURLResponse, Data) = { request in
                if request.url?.path == "/api/settings" {
                    settingsCount += 1
                    if settingsCount == 1 {
                        XCTAssertEqual(request.url?.host, "example.test")
                        started.fulfill()
                        release.wait()
                        defer { released.fulfill() }
                        return apiTestJSONResponse(#"{"tts_engine":"browser"}"#, for: request)
                    }
                    XCTAssertEqual(request.url?.host, switchesServer ? "second.test" : "example.test")
                    return apiTestJSONResponse(#"{"tts_engine":"edge","tts_voice":"tr-TR-EmelNeural"}"#, for: request)
                }
                XCTAssertEqual(request.url?.host, switchesServer ? "second.test" : "example.test")
                let body = try XCTUnwrap(apiTestBodyData(from: request))
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
                XCTAssertEqual(json, ["text": "New", "voice": "tr-TR-EmelNeural", "engine": "edge"])
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data([1]))
            }
            let old = try makeViewModel(renderOnDeviceSpeech: oldSpeech.render, listenAudioPlayerFactory: { _ in player }, handler: handler)
            old.toggleListening(to: try listenContext("Old", id: "old"))
            let pending = old.listenPreparationTask
            await fulfillment(of: [started], timeout: 3)
            let current: ChatViewModel
            if switchesServer {
                old.stopListening()
                current = try makeViewModel(renderOnDeviceSpeech: newSpeech.render, listenAudioPlayerFactory: { _ in player }, serverURL: URL(string: "https://second.test")!, handler: handler)
            } else {
                current = old
            }
            current.toggleListening(to: try listenContext("New", id: "new"))
            await current.listenPreparationTask?.value
            release.signal()
            await pending?.value
            await fulfillment(of: [released], timeout: 3)
            XCTAssertEqual(settingsCount, 2)
            XCTAssertEqual(oldSpeech.spokenStrings, [])
            XCTAssertEqual(newSpeech.spokenStrings, [])
            XCTAssertEqual(player.prepareToPlayCount, 1)
            XCTAssertEqual(current.listeningMessageID, "new")
            current.stopListening()
        }
    }

    @MainActor
    private func listenContext(_ text: String, id: String) throws -> MessageActionContext {
        try XCTUnwrap(MessageActionContext(
            message: ChatMessage(role: "assistant", content: text, timestamp: 1_770_000_024, messageId: id),
            visibleIndex: 0,
            messagesOffset: 0
        ))
    }

    func testServerTTSPolicyRoutesByServerTextCap() {
        XCTAssertTrue(ServerTTSPolicy.shouldUseServerTTS(for: String(repeating: "a", count: 5000)))
        XCTAssertFalse(ServerTTSPolicy.shouldUseServerTTS(for: String(repeating: "a", count: 5001)))
    }

    @MainActor
    func testUploadAttachmentRejectsOversizedFileBeforeRequest() async throws {
        var didRequestUpload = false
        let viewModel = try makeViewModel { request in
            didRequestUpload = true
            XCTFail("Oversized attachment should not reach \(request.url?.path ?? "unknown path")")
            throw URLError(.badURL)
        }

        await viewModel.uploadAttachment(
            data: Data(count: PendingAttachment.maximumUploadBytes + 1),
            filename: "too-large.mov"
        )

        XCTAssertFalse(didRequestUpload)
        XCTAssertTrue(viewModel.pendingAttachments.isEmpty)
        XCTAssertNotNil(viewModel.uploadAttachmentErrorMessage)
    }

    @MainActor
    func testConfirmedPhotosBlockSendBeforeTheFirstUploadStarts() async throws {
        let viewModel = try makeViewModel { request in
            apiTestJSONResponse(#"{"path":"/uploads/photo.jpg","mime":"image/jpeg","is_image":true}"#, for: request)
        }
        let data = try makeJPEGData(size: CGSize(width: 24, height: 24))
        let batch = viewModel.uploadPhotos([HermexPickedMedia(data: data, filename: "photo.jpg")])

        XCTAssertTrue(viewModel.isUploadingAttachment)
        await batch.value
        XCTAssertFalse(viewModel.isUploadingAttachment)
        XCTAssertEqual(viewModel.pendingAttachments.map(\.name), ["photo.jpg"])
    }

    @MainActor
    func testPhotoBatchKeepsAnEarlierWebUIFailureWhenTheNextPhotoSucceeds() async throws {
        var uploadCount = 0
        let viewModel = try makeViewModel { request in
            uploadCount += 1
            if uploadCount == 1 {
                return apiTestJSONResponse(#"{"error":"Upload failed."}"#, for: request)
            }
            return apiTestJSONResponse(#"{"path":"/uploads/second.jpg","mime":"image/jpeg","is_image":true}"#, for: request)
        }
        let data = try makeJPEGData(size: CGSize(width: 24, height: 24))
        await viewModel.uploadPhotos([
            HermexPickedMedia(data: data, filename: "first.jpg"),
            HermexPickedMedia(data: data, filename: "second.jpg")
        ]).value

        XCTAssertEqual(viewModel.pendingAttachments.map(\.name), ["second.jpg"])
        XCTAssertNotNil(viewModel.uploadAttachmentErrorMessage)
    }

    @MainActor
    func testUploadAttachmentDownsamplesImagePreviewButUploadsOriginalData() async throws {
        let originalData = try makeJPEGData(size: CGSize(width: 1_600, height: 1_200))
        var uploadedBody: Data?
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/upload")

            let body = try XCTUnwrap(apiTestBodyData(from: request))
            uploadedBody = body
            XCTAssertNotNil(body.range(of: originalData))

            return apiTestJSONResponse("""
            {
              "filename": "large.jpg",
              "path": "/tmp/workspace/large.jpg",
              "size": \(originalData.count),
              "mime": "image/jpeg",
              "is_image": true
            }
            """, for: request)
        }

        await viewModel.uploadAttachment(data: originalData, filename: "large.jpg", previewData: originalData)

        let attachment = try XCTUnwrap(viewModel.pendingAttachments.first)
        let thumbnailData = try XCTUnwrap(attachment.thumbnailData)
        XCTAssertNotNil(uploadedBody)
        XCTAssertNotEqual(thumbnailData, originalData)
        XCTAssertGreaterThan(try maxPixelDimension(in: originalData), ImagePreviewDownsampler.attachmentMaxPixelSize)
        XCTAssertLessThanOrEqual(
            try maxPixelDimension(in: thumbnailData),
            ImagePreviewDownsampler.attachmentMaxPixelSize
        )
    }

    @MainActor
    func testUploadAttachmentFailurePreservesExistingPendingAttachment() async throws {
        var uploadCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/upload")
            uploadCount += 1

            if uploadCount == 1 {
                return apiTestJSONResponse("""
                {
                  "filename": "notes.txt",
                  "path": "/tmp/workspace/notes.txt",
                  "size": 5,
                  "mime": "text/plain",
                  "is_image": false
                }
                """, for: request)
            }

            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 413,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/plain"]
            )
            return (try XCTUnwrap(response), Data("too large".utf8))
        }

        await viewModel.uploadAttachment(data: Data("hello".utf8), filename: "notes.txt")
        XCTAssertEqual(viewModel.pendingAttachments.count, 1)

        await viewModel.uploadAttachment(data: Data("large".utf8), filename: "large.bin")

        XCTAssertEqual(viewModel.pendingAttachments.count, 1)
        XCTAssertEqual(viewModel.pendingAttachments.first?.name, "notes.txt")
        XCTAssertNotNil(viewModel.uploadAttachmentErrorMessage)
        XCTAssertNotNil(viewModel.lastError)
    }

    @MainActor
    func testDuplicateUploadFilenamesUseDistinctServerPathsAndLocalPreviews() async throws {
        let imageA = try makeJPEGData(size: CGSize(width: 12, height: 12))
        let imageB = try makeJPEGData(size: CGSize(width: 16, height: 12))
        var uploadedFilenames: [String] = []
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                let filename = try apiTestMultipartFilename(from: request)
                uploadedFilenames.append(filename)
                return apiTestJSONResponse("""
                {
                  "filename": "\(filename)",
                  "path": "/tmp/workspace/\(filename)",
                  "size": 4,
                  "mime": "image/jpeg",
                  "is_image": true
                }
                """, for: request)
            },
            "/api/chat/start": chatStarted { request in
                let body = try apiTestJSONBody(from: request)
                let attachmentPayloads = try XCTUnwrap(body["attachments"] as? [[String: Any]])
                let paths = attachmentPayloads.compactMap { $0["path"] as? String }

                XCTAssertEqual(attachmentPayloads.compactMap { $0["name"] as? String }, [
                    "shared-image.jpg",
                    "shared-image.jpg"
                ])
                XCTAssertEqual(paths.count, 2)
                XCTAssertEqual(Set(paths).count, 2)

                let message = try XCTUnwrap(body["message"] as? String)
                XCTAssertTrue(message.hasPrefix("Compare these\n\n[Attached files: "))
                for path in paths {
                    XCTAssertTrue(message.contains(path))
                }
            },
        ]))

        await viewModel.uploadAttachment(data: Data("image-a".utf8), filename: "shared-image.jpg", previewData: imageA)
        await viewModel.uploadAttachment(data: Data("image-b".utf8), filename: "shared-image.jpg", previewData: imageB)

        XCTAssertEqual(uploadedFilenames.count, 2)
        XCTAssertEqual(uploadedFilenames[0], "shared-image.jpg")
        XCTAssertTrue(uploadedFilenames[1].hasPrefix("shared-image-"))
        XCTAssertTrue(uploadedFilenames[1].hasSuffix(".jpg"))
        XCTAssertNotEqual(uploadedFilenames[0], uploadedFilenames[1])
        XCTAssertEqual(viewModel.pendingAttachments.map(\.name), ["shared-image.jpg", "shared-image.jpg"])
        XCTAssertEqual(Set(viewModel.pendingAttachments.map(\.path)).count, 2)

        let didStart = await viewModel.sendMessage("Compare these")

        XCTAssertTrue(didStart)
        let message = try XCTUnwrap(viewModel.messages.first)
        let messageID = try XCTUnwrap(message.messageId)
        let paths = try XCTUnwrap(message.attachments?.compactMap(\.path))
        let previews = try XCTUnwrap(viewModel.localAttachmentPreviews[messageID])
        XCTAssertEqual(Set(previews.keys), Set(paths))
        XCTAssertEqual(previews[paths[0]], imageA)
        XCTAssertEqual(previews[paths[1]], imageB)
    }

    @MainActor
    func testSelectWorkspaceUpdatesSelectionAndRollsBackOnFailure() async throws {
        var updateCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session/update")
            let data = try XCTUnwrap(apiTestBodyData(from: request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["session_id"] as? String, "session-abc")
            XCTAssertEqual(body["model"] as? String, "gpt-5.4")

            updateCount += 1
            if updateCount == 1 {
                XCTAssertEqual(body["workspace"] as? String, "/tmp/next")
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "workspace": "/tmp/next",
                    "model": "gpt-5.4"
                  }
                }
                """, for: request)
            }

            XCTAssertEqual(body["workspace"] as? String, "/tmp/failing")
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 500,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )
            return (try XCTUnwrap(response), Data(#"{"error":"workspace failed"}"#.utf8))
        }

        XCTAssertEqual(viewModel.selectedWorkspacePath, "/tmp/workspace")

        await viewModel.selectWorkspacePath("/tmp/next")
        XCTAssertEqual(viewModel.selectedWorkspacePath, "/tmp/next")
        XCTAssertNil(viewModel.composerConfigurationErrorMessage)

        await viewModel.selectWorkspacePath("/tmp/failing")
        XCTAssertEqual(viewModel.selectedWorkspacePath, "/tmp/next")
        XCTAssertNotNil(viewModel.composerConfigurationErrorMessage)
        XCTAssertEqual(updateCount, 2)
    }

    @MainActor
    func testSendMessageRollsBackOptimisticMessageWhenStartReturnsNoStreamID() async throws {
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/upload":
                return apiTestJSONResponse("""
                {
                  "filename": "photo.png",
                  "path": "/tmp/workspace/photo.png",
                  "size": 4,
                  "mime": "image/png",
                  "is_image": true
                }
                """, for: request)
            case "/api/chat/start":
                let data = try XCTUnwrap(apiTestBodyData(from: request))
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(body["message"] as? String, "Summarize it\n\n[Attached files: /tmp/workspace/photo.png]")
                XCTAssertNotNil(body["attachments"])

                return apiTestJSONResponse("""
                {
                  "session_id": "session-abc",
                  "error": "Could not start chat"
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.uploadAttachment(
            data: Data([0x00, 0x01, 0x02, 0x03]),
            filename: "photo.png",
            previewData: Data([0x99])
        )

        XCTAssertEqual(viewModel.pendingAttachments.count, 1)

        let didStart = await viewModel.sendMessage("Summarize it")

        XCTAssertFalse(didStart)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertTrue(viewModel.localAttachmentPreviews.isEmpty)
        XCTAssertEqual(viewModel.pendingAttachments.count, 1)
        XCTAssertEqual(viewModel.pendingAttachments.first?.name, "photo.png")
        XCTAssertEqual(viewModel.sendErrorMessage, "Could not start chat")
    }

    @MainActor
    private func makeContinuationDraftStore() -> ChatDraftStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return ChatDraftStore(persistence: ChatDraftFilePersistence(directoryURL: directory),
                              attachmentStore: ChatDraftAttachmentStore(directoryURL: directory),
                              debounceDuration: .seconds(60))
    }

    @MainActor
    func testRotatedSendNavigatesWithReconciledDraftAndAttachmentsWithoutReplay() async throws {
        let drafts = makeContinuationDraftStore()
        let server = URL(string: "https://example.test")!
        let source = ChatDraftKey.session(server: server, sessionID: "session-abc")
        let target = ChatDraftKey.session(server: server, sessionID: "continuation-tip")
        let otherServer = ChatDraftKey.session(server: URL(string: "https://other.test")!, sessionID: "continuation-tip")
        drafts.setDraft("Other server draft", for: otherServer)
        var paths: [String] = []
        let viewModel = try makeViewModel(sessionSummary: makeSession(profile: "work"), draftStore: drafts) { request in
            XCTAssertEqual(request.url?.host, "example.test")
            let path = request.url?.path ?? ""
            paths.append(path)
            switch path {
            case "/api/upload":
                return apiTestJSONResponse(#"{"filename":"note.txt","path":"/tmp/note.txt","mime":"text/plain","size":4,"is_image":false}"#, for: request)
            case "/api/chat/start":
                XCTAssertEqual(try apiTestJSONBody(from: request)["profile"] as? String, "work")
                return apiTestJSONResponse(#"{"error":"Open its continuation before sending.","code":"session_rotated","continuation_session_id":"continuation-next"}"#, for: request, status: 409)
            case "/api/session":
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first(where: { $0.name == "session_id" })?.value, "continuation-next")
                return apiTestJSONResponse(#"{"session":{"session_id":"continuation-tip","title":"Continuation","profile":"work","messages":[]}}"#, for: request)
            default:
                XCTFail("Unexpected request \(path)")
                throw URLError(.badURL)
            }
        }
        await viewModel.uploadAttachment(data: Data([1, 2, 3, 4]), filename: "note.txt", previewData: nil)
        let staged = try XCTUnwrap(viewModel.pendingAttachments.first)
        let record = ChatDraftAttachment(id: staged.id, name: staged.name, mime: staged.mime,
                                         size: staged.size, isImage: staged.isImage, file: staged.draftFileName)
        let submitted = ComposerDraftContent(text: "  Keep my whitespace  ", quotes: [ComposerQuote(text: "A quote")])
        drafts.setContent(submitted, for: source)
        drafts.setAttachments([record], for: source)
        let didStart = await viewModel.sendMessage(submitted.text)
        XCTAssertFalse(didStart)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.pendingAttachments.map(\.id), [staged.id])
        XCTAssertNil(viewModel.activeStreamID)
        let edited = ComposerDraftContent(text: "Newer draft", quotes: submitted.quotes)
        let resolved = drafts.resolveSubmission(submitted: submitted, current: edited,
                                                didStart: didStart, draftWasEdited: true,
                                                preserveRejectedSubmission: viewModel.isCompressionRotated, for: source)
        XCTAssertEqual(resolved.text, submitted.text + "\n\n" + edited.text)
        XCTAssertEqual(resolved.quotes, submitted.quotes)
        drafts.setContent(resolved, for: source)
        var preparedForHandoff = false
        let latest = ComposerDraftContent(text: resolved.text + "\n\nLast edit", quotes: resolved.quotes + [ComposerQuote(text: "Last quote")])
        let destination = await viewModel.compressionContinuationForNavigation(
            from: source, isCurrent: { true }, prepareDraftForHandoff: {
                preparedForHandoff = true
                drafts.setContent(latest, for: source)
            }
        )
        XCTAssertTrue(preparedForHandoff)
        XCTAssertEqual(destination?.sessionId, "continuation-tip")
        XCTAssertEqual(destination?.profile, "work")
        let retained = await drafts.draft(for: target)
        XCTAssertEqual(retained?.text, latest.text)
        XCTAssertEqual(retained?.quotes, latest.quotes)
        XCTAssertEqual(retained?.attachments, [record])
        let removedSource = await drafts.draft(for: source)
        XCTAssertNil(removedSource)
        try await drafts.flush()
        let unrelated = await drafts.draft(for: otherServer)
        XCTAssertEqual(unrelated?.text, "Other server draft")
        XCTAssertEqual(paths, ["/api/upload", "/api/chat/start", "/api/session"])
        XCTAssertNil(viewModel.sendErrorMessage)
        let duplicate = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
        XCTAssertNil(duplicate)
        viewModel.suspendStreamForNavigation()
        let backSend = await viewModel.sendMessage("New work after Back")
        XCTAssertFalse(backSend)
        XCTAssertEqual(paths, ["/api/upload", "/api/chat/start", "/api/session"])
        let unchanged = await drafts.draft(for: target)
        XCTAssertEqual(unchanged?.text, latest.text)
        XCTAssertEqual(unchanged?.attachments, [record])
    }

    @MainActor
    func testRotatedQueueAndSteerReconcileComposerBeforeNavigationWithoutReplay() async throws {
        for command in ["/queue", "/steer"] {
            for edited in [false, true] {
                let drafts = makeContinuationDraftStore()
                let source = ChatDraftKey.session(server: URL(string: "https://example.test")!, sessionID: "session-abc")
                let submitted = ComposerDraftContent(text: "\(command) Keep working", quotes: [])
                drafts.setContent(submitted, for: source)
                var posts = 0
                let viewModel = try makeViewModel(draftStore: drafts) { request in
                    if request.url?.path == "/api/chat/start" {
                        posts += 1
                        return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
                    }
                    XCTAssertEqual(request.httpMethod, "GET")
                    return apiTestJSONResponse(#"{"session":{"session_id":"next"}}"#, for: request)
                }
                let result = await SlashCommandExecutor.execute(text: submitted.text, viewModel: viewModel)
                guard case .unsupported = result else {
                    return XCTFail("Expected the rejected fallback to reach unsupported composer reconciliation")
                }
                let current = edited
                    ? ComposerDraftContent(text: "New work", quotes: [ComposerQuote(text: "New quote")])
                    : submitted
                let resolved = drafts.resolveConsumedInput(
                    submitted: submitted, current: current, draftWasEdited: edited,
                    preserveRejectedSubmission: viewModel.isCompressionRotated, for: source
                )
                XCTAssertEqual(resolved.text, edited ? submitted.text + "\n\nNew work" : submitted.text)
                XCTAssertEqual(resolved.quotes, current.quotes)
                let destination = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
                XCTAssertEqual(destination?.sessionId, "next")
                let retained = await drafts.draft(for: .session(server: URL(string: "https://example.test")!, sessionID: "next"))
                XCTAssertEqual(retained?.text, resolved.text)
                XCTAssertEqual(retained?.quotes, resolved.quotes)
                XCTAssertEqual(posts, 1)
            }
        }
    }

    @MainActor
    func testInvalidRotationsStayInOriginalChatWithoutGETOrReplay() async throws {
        for metadata in ["", #", "continuation_session_id":null"#, #", "continuation_session_id":42"#,
                         #", "continuation_session_id":"""#, #", "continuation_session_id":"session-abc""#,
                         #", "continuation_session_id":"../other""#] {
            var requests = 0
            let viewModel = try makeViewModel { request in
                requests += 1
                XCTAssertEqual(request.url?.path, "/api/chat/start")
                return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated"\#(metadata)}"#, for: request, status: 409)
            }
            let didStart = await viewModel.sendMessage("Keep draft")
            XCTAssertFalse(didStart)
            let destination = await viewModel.compressionContinuationForNavigation(
                from: .session(server: URL(string: "https://example.test")!, sessionID: "session-abc"), isCurrent: { true })
            XCTAssertNil(destination)
            XCTAssertNotNil(viewModel.sendErrorMessage)
            XCTAssertTrue(viewModel.messages.isEmpty)
            XCTAssertEqual(requests, 1)
        }
    }

    @MainActor
    func testContinuationLoadFailureOrWrongProfileDoesNotNavigate() async throws {
        for reply in [#"{"session":{"session_id":"next","profile":"other"}}"#,
                      #"{"session":{"session_id":"session-abc","profile":"work"}}"#, "{}", "failure"] {
            let viewModel = try makeViewModel(sessionSummary: makeSession(profile: "work")) { request in
                if request.url?.path == "/api/chat/start" {
                    return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
                }
                XCTAssertEqual(request.url?.path, "/api/session")
                return apiTestJSONResponse(reply, for: request, status: reply == "failure" ? 404 : 200)
            }
            let didStart = await viewModel.sendMessage("Keep draft")
            XCTAssertFalse(didStart)
            let destination = await viewModel.compressionContinuationForNavigation(
                from: .session(server: URL(string: "https://example.test")!, sessionID: "session-abc"), isCurrent: { true })
            XCTAssertNil(destination)
            XCTAssertNotNil(viewModel.sendErrorMessage)
            XCTAssertTrue(viewModel.messages.isEmpty)
        }
    }

    @MainActor
    func testSendAfterFailedContinuationLoadRetriesGETWithoutReplay() async throws {
        let drafts = makeContinuationDraftStore()
        let server = URL(string: "https://example.test")!
        let source = ChatDraftKey.session(server: server, sessionID: "session-abc")
        drafts.setDraft("Keep draft", for: source)
        var paths: [String] = []
        var continuationLoads = 0
        var viewModelRef: ChatViewModel?
        var sendHeldOffDuringRetry: Bool?
        let viewModel = try makeViewModel(draftStore: drafts) { request in
            paths.append(request.url?.path ?? "")
            if request.url?.path == "/api/chat/start" {
                return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
            }
            XCTAssertEqual(request.url?.path, "/api/session")
            continuationLoads += 1
            if continuationLoads == 1 { throw URLError(.networkConnectionLost) }
            sendHeldOffDuringRetry = DispatchQueue.main.sync { MainActor.assumeIsolated { viewModelRef?.isStartingChat } }
            return apiTestJSONResponse(#"{"session":{"session_id":"next"}}"#, for: request)
        }
        viewModelRef = viewModel
        let firstSend = await viewModel.sendMessage("Keep draft")
        XCTAssertFalse(firstSend)
        let stranded = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
        XCTAssertNil(stranded)

        let retry = await viewModel.sendMessage("Keep draft")
        XCTAssertFalse(retry)
        let destination = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
        XCTAssertEqual(destination?.sessionId, "next")
        let moved = await drafts.draft(for: .session(server: server, sessionID: "next"))
        XCTAssertEqual(moved?.text, "Keep draft")
        XCTAssertEqual(paths, ["/api/chat/start", "/api/session", "/api/session"])
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(sendHeldOffDuringRetry, true, "Send must stay off while the retry loads")
        XCTAssertFalse(viewModel.isStartingChat)
    }

    @MainActor
    func testContinuationUsesAuthoritativeDefaultNotSelectedProfile() async throws {
        for targetProfile in ["default", "", "work"] {
            let drafts = makeContinuationDraftStore()
            let source = ChatDraftKey.session(server: URL(string: "https://example.test")!, sessionID: "session-abc")
            drafts.setDraft("Keep", for: source)
            let viewModel = try makeViewModel(sessionSummary: makeSession(profile: nil), draftStore: drafts) { request in
                switch request.url?.path {
                case "/api/profiles":
                    return apiTestJSONResponse(#"{"active":"work","profiles":[]}"#, for: request)
                case "/api/chat/start":
                    XCTAssertEqual(try apiTestJSONBody(from: request)["profile"] as? String, "work")
                    return apiTestJSONResponse(#"{"code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
                case "/api/session":
                    return apiTestJSONResponse(#"{"session":{"session_id":"next","profile":"\#(targetProfile)"}}"#, for: request)
                default:
                    return apiTestJSONResponse("{}", for: request, status: 500)
                }
            }
            await viewModel.loadComposerConfiguration()
            XCTAssertEqual(viewModel.selectedProfileName, "work")
            _ = await viewModel.sendMessage("Keep")
            let destination = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
            XCTAssertEqual(destination?.sessionId, targetProfile == "work" ? nil : "next")
        }
    }

    @MainActor
    func testContinuationHandoffRefusesOtherServerStaleViewAndExistingDraft() async throws {
        let drafts = makeContinuationDraftStore()
        let server = URL(string: "https://example.test")!
        let source = ChatDraftKey.session(server: server, sessionID: "session-abc")
        let target = ChatDraftKey.session(server: server, sessionID: "next")
        drafts.setDraft("Original draft", for: source)
        drafts.setDraft("Destination draft", for: target)
        let viewModel = try makeViewModel(draftStore: drafts) { request in
            if request.url?.path == "/api/chat/start" {
                return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
            }
            return apiTestJSONResponse(#"{"session":{"session_id":"next"}}"#, for: request)
        }
        _ = await viewModel.sendMessage("Original draft")
        let wrongServer = await viewModel.compressionContinuationForNavigation(
            from: .session(server: URL(string: "https://other.test")!, sessionID: "session-abc"), isCurrent: { true })
        let hidden = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { false })
        let occupied = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
        XCTAssertNil(wrongServer)
        XCTAssertNil(hidden)
        XCTAssertNil(occupied)
        let original = await drafts.draft(for: source)
        let existing = await drafts.draft(for: target)
        XCTAssertEqual(original?.text, "Original draft")
        XCTAssertEqual(existing?.text, "Destination draft")
        viewModel.suspendStreamForNavigation()
        drafts.setDraft("", for: target)
        let stale = await viewModel.compressionContinuationForNavigation(from: source, isCurrent: { true })
        XCTAssertEqual(stale?.sessionId, "next", "A new visible owner can use the retained target without another POST")
    }

    @MainActor
    func testAcceptedSendDuringNavigationStillAttachesItsStream() async throws {
        let requested = expectation(description: "POST reached server")
        let release = DispatchSemaphore(value: 0)
        let stream = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: stream) { request in
            XCTAssertEqual(request.url?.path, "/api/chat/start")
            requested.fulfill()
            release.wait()
            return apiTestJSONResponse(#"{"session_id":"session-abc","stream_id":"accepted-stream"}"#, for: request)
        }
        let send = Task { await viewModel.sendMessage("Already accepted") }
        await fulfillment(of: [requested], timeout: 2)
        viewModel.suspendStreamForNavigation()
        release.signal()
        let didStart = await send.value
        XCTAssertTrue(didStart, "An accepted POST must not restore the input as rejected")
        XCTAssertEqual(viewModel.activeStreamID, "accepted-stream", "Back must find the run it started")
        XCTAssertFalse(viewModel.isStartingChat)
        XCTAssertFalse(viewModel.isCompressionRotated)
    }

    @MainActor
    func testCancelledRotatedSendCannotFetchOrNavigate() async throws {
        for delayedPath in ["/api/chat/start", "/api/session"] {
            let drafts = makeContinuationDraftStore()
            let requested = expectation(description: "Owned request reached server: \(delayedPath)")
            let release = DispatchSemaphore(value: 0)
            let viewModel = try makeViewModel(draftStore: drafts) { request in
                let path = request.url?.path
                if path == "/api/upload" {
                    return apiTestJSONResponse(#"{"filename":"note.txt","path":"/tmp/note.txt","mime":"text/plain","size":4,"is_image":false}"#, for: request)
                }
                if path == delayedPath {
                    requested.fulfill()
                    release.wait()
                }
                if path == "/api/chat/start" {
                    return apiTestJSONResponse(#"{"error":"Compressed","code":"session_rotated","continuation_session_id":"next"}"#, for: request, status: 409)
                }
                XCTAssertEqual(delayedPath, "/api/session", "A stale POST must not fetch a continuation")
                return apiTestJSONResponse(#"{"session":{"session_id":"next"}}"#, for: request)
            }
            await viewModel.uploadAttachment(data: Data([1, 2, 3, 4]), filename: "note.txt", previewData: nil)
            let attachment = try XCTUnwrap(viewModel.pendingAttachments.first)
            let context = try makeContext()
            let send = Task { await viewModel.sendMessage("Keep draft", modelContext: context) }
            await fulfillment(of: [requested], timeout: 2)
            send.cancel()
            release.signal()
            let didStart = await send.value
            XCTAssertFalse(didStart)
            let destination = await viewModel.compressionContinuationForNavigation(
                from: .session(server: URL(string: "https://example.test")!, sessionID: "session-abc"), isCurrent: { true })
            XCTAssertNil(destination)
            XCTAssertFalse(viewModel.isStartingChat)
            XCTAssertTrue(viewModel.messages.isEmpty)
            XCTAssertTrue(viewModel.localAttachmentPreviews.isEmpty)
            XCTAssertEqual(viewModel.pendingAttachments.map(\.id), [attachment.id])
            XCTAssertNotNil(attachment.draftFileName)
            let retained = await drafts.draft(for: .session(server: URL(string: "https://example.test")!, sessionID: "session-abc"))
            XCTAssertEqual(retained?.attachments.map(\.id), [attachment.id])
            XCTAssertTrue(try CacheStore.cachedMessages(serverURL: URL(string: "https://example.test")!,
                                                       sessionID: "session-abc", in: context).isEmpty)
        }
    }

    @MainActor
    func testStaleAgentRuntimeSendFailureExplainsRestartAndRollsBack() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/chat/start")
            return apiTestJSONResponse("""
            {
              "error": "Hermes Agent was updated while Hermes WebUI was running. Restart Hermes WebUI manually before retrying this action.",
              "type": "agent_runtime_stale",
              "retryable": true,
              "restart_scheduled": false
            }
            """, for: request, status: 409)
        }

        let didStart = await viewModel.sendMessage("Keep working")

        XCTAssertFalse(didStart)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertNotNil(viewModel.sendErrorMessage)
        XCTAssertEqual(viewModel.sendErrorRuntimeStale, .updated)

        viewModel.setSendErrorMessage("Choose a slash command or continue typing.")
        XCTAssertNil(viewModel.sendErrorRuntimeStale)
    }

    @MainActor
    func testOtherConflictOnSendOffersNoFixPrompt() async throws {
        let viewModel = try makeViewModel { request in
            apiTestJSONResponse("""
            {"error": "Session belongs to a different profile", "code": "session_profile_mismatch", "profile": "work"}
            """, for: request, status: 409)
        }

        let didStart = await viewModel.sendMessage("Keep working")

        XCTAssertFalse(didStart)
        XCTAssertEqual(viewModel.sendErrorMessage, "Server returned HTTP 409: Session belongs to a different profile")
        XCTAssertNil(viewModel.sendErrorRuntimeStale)
    }

    @MainActor
    func testSendMessageAddsSingleOptimisticUserMessageWhenStartSucceeds() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["message"] as? String, "Keep working")
            },
        ]))

        let didStart = await viewModel.sendMessage("  Keep working  ")

        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(viewModel.messages.count, 1)
        XCTAssertEqual(viewModel.messages.first?.role, "user")
        XCTAssertEqual(viewModel.messages.first?.content, "Keep working")
        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" && $0.content == "Keep working" }.count, 1)
    }

    @MainActor
    func testSendVoiceNoteSendsBareTranscriptWithoutAttachedFilesSuffix() async throws {
        let streamClient = SpySSEStreamingClient()
        let transcript = "Hello, hello, testing. Can you hear me?"
        var startMessage: String?
        var startAttachments: [[String: Any]]?
        var requestedPaths: [String] = []

        let viewModel = try makeViewModel(streamClient: streamClient) { request in
            let path = request.url?.path
            requestedPaths.append(path ?? "nil")
            switch path {
            case "/api/transcribe":
                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "transcript": "\(transcript)"
                }
                """, for: request)
            case "/api/upload":
                return apiTestJSONResponse("""
                {
                  "filename": "voice-note.m4a",
                  "path": "/tmp/workspace/voice-note.m4a",
                  "size": 2048,
                  "mime": "audio/m4a",
                  "is_image": false
                }
                """, for: request)
            case "/api/chat/start":
                let body = try apiTestJSONBody(from: request)
                startMessage = body["message"] as? String
                startAttachments = body["attachments"] as? [[String: Any]]
                return try chatStarted()(request)
            default:
                XCTFail("Unexpected request path: \(path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let didStart = await viewModel.sendVoiceNote(
            audioData: Data("fake-m4a-bytes".utf8),
            filename: "voice-note.m4a"
        )

        XCTAssertTrue(didStart)
        XCTAssertEqual(requestedPaths, ["/api/transcribe", "/api/upload", "/api/chat/start"])

        XCTAssertEqual(startMessage, transcript)
        XCTAssertFalse(try XCTUnwrap(startMessage).contains("[Attached files:"))

        let attachments = try XCTUnwrap(startAttachments)
        XCTAssertEqual(attachments.count, 1)
        XCTAssertEqual(attachments.first?["path"] as? String, "/tmp/workspace/voice-note.m4a")
        XCTAssertEqual(attachments.first?["mime"] as? String, "audio/m4a")
        XCTAssertEqual(attachments.first?["is_image"] as? Bool, false)

        let optimistic = try XCTUnwrap(viewModel.messages.first)
        XCTAssertEqual(optimistic.role, "user")
        XCTAssertEqual(optimistic.content, transcript)
        XCTAssertEqual(optimistic.attachments?.count, 1)
        XCTAssertEqual(optimistic.attachments?.first?.mime, "audio/m4a")
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testSendMessageWithEmptyDraftAndStagedAttachmentSendsSynthesizedMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        var startMessage: String?
        var startAttachments: [[String: Any]]?

        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": jsonReply("""
            {
              "filename": "photo.jpg",
              "path": "/tmp/workspace/photo.jpg",
              "size": 45678,
              "mime": "image/jpeg",
              "is_image": true
            }
            """),
            "/api/chat/start": chatStarted(stream: "stream-403") { request in
                let body = try apiTestJSONBody(from: request)
                startMessage = body["message"] as? String
                startAttachments = body["attachments"] as? [[String: Any]]
            },
        ]))

        let staged = await viewModel.uploadAttachment(
            data: Data("fake-jpeg".utf8),
            filename: "photo.jpg"
        )
        try XCTUnwrap(staged)
        XCTAssertEqual(viewModel.pendingAttachments.count, 1)

        let didStart = await viewModel.sendMessage("")

        XCTAssertTrue(didStart)
        XCTAssertEqual(startMessage, "I've uploaded 1 file(s): /tmp/workspace/photo.jpg")
        XCTAssertEqual(viewModel.activeStreamID, "stream-403")

        let optimistic = try XCTUnwrap(viewModel.messages.first)
        XCTAssertEqual(optimistic.role, "user")
        XCTAssertEqual(optimistic.content, "I've uploaded 1 file(s): /tmp/workspace/photo.jpg")
        XCTAssertEqual(optimistic.attachments?.count, 1)
        XCTAssertEqual(optimistic.attachments?.first?.path, "/tmp/workspace/photo.jpg")
        XCTAssertEqual(try XCTUnwrap(startAttachments)?.count, 1)

        XCTAssertTrue(viewModel.pendingAttachments.isEmpty)
    }

    @MainActor
    func testSubmitGoalAttachesToServerStartedKickoffStream() async throws {
        let streamClient = SpySSEStreamingClient()
        var requestedPaths: [String] = []
        let viewModel = try makeViewModel(streamClient: streamClient) { request in
            let path = request.url?.path
            requestedPaths.append(path ?? "nil")

            switch path {
            case "/api/goal":
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                XCTAssertEqual(body["args"] as? String, "Ship the TestFlight build")
                XCTAssertEqual(body["workspace"] as? String, "/tmp/workspace")
                XCTAssertEqual(body["model"] as? String, "gpt-5.4")

                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "action": "set",
                  "message": "Goal set.",
                  "goal": {
                    "goal": "Ship the TestFlight build",
                    "status": "active",
                    "turns_used": 0,
                    "max_turns": 20
                  },
                  "kickoff_prompt": "Start executing the goal."
                }
                """, for: request)
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "active_stream_id": "stream-goal",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Start executing the goal.",
                        "timestamp": 1770000100,
                        "message_id": "user-goal"
                      }
                    ]
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let didSubmit = await viewModel.submitGoal(args: "Ship the TestFlight build")

        XCTAssertTrue(didSubmit)
        XCTAssertEqual(requestedPaths, ["/api/goal", "/api/session"])
        XCTAssertEqual(viewModel.currentGoal?.goal, "Ship the TestFlight build")
        XCTAssertEqual(viewModel.currentGoal?.status, "active")
        XCTAssertTrue(viewModel.hasActivatedGoalCommand)
        XCTAssertEqual(viewModel.activeStreamID, "stream-goal")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(streamClient.startedURLs.first?.path, "/api/chat/stream")
        XCTAssertEqual(viewModel.messages.map(\.role), ["user"])
        XCTAssertEqual(viewModel.messages.last?.content, "Start executing the goal.")
        XCTAssertEqual(viewModel.pinnedLocalNotices, ["Goal set."])

        streamClient.emit(.token("Working now."))

        XCTAssertEqual(viewModel.messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(viewModel.messages.last?.content, "Working now.")
    }

    @MainActor
    func testBareResumeSlashCommandFallsThroughToNormalSendPath() async throws {
        var requestedPaths: [String] = []
        let viewModel = try makeViewModel { request in
            let path = request.url?.path
            requestedPaths.append(path ?? "nil")

            switch path {
            case "/api/skills":
                return apiTestJSONResponse(#"{"skills": []}"#, for: request)
            case "/api/chat/start":
                XCTFail("Executor fallthrough should let ChatView perform the normal send later.")
                throw URLError(.badURL)
            default:
                XCTFail("Unexpected request path: \(path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let result = await SlashCommandExecutor.execute(text: "/resume", viewModel: viewModel)

        XCTAssertEqual(result, .sendAsMessage)
        XCTAssertEqual(requestedPaths, ["/api/skills"])
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testUnknownNonBlockedSlashCommandFallsThroughToNormalSendPath() async throws {
        var requestedPaths: [String] = []
        let viewModel = try makeViewModel { request in
            let path = request.url?.path
            requestedPaths.append(path ?? "nil")

            switch path {
            case "/api/skills":
                return apiTestJSONResponse(#"{"skills": []}"#, for: request)
            case "/api/chat/start":
                XCTFail("Executor fallthrough should let ChatView perform the normal send later.")
                throw URLError(.badURL)
            default:
                XCTFail("Unexpected request path: \(path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let result = await SlashCommandExecutor.execute(text: "/unknown-slash keep going", viewModel: viewModel)

        XCTAssertEqual(result, .sendAsMessage)
        XCTAssertEqual(requestedPaths, ["/api/skills"])
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testKnownUnsupportedSlashCommandStaysBlockedWithoutSkillLookup() async throws {
        var requestedPaths: [String] = []
        let viewModel = try makeViewModel { request in
            requestedPaths.append(request.url?.path ?? "nil")
            XCTFail("Known unsupported commands should not request skills or start chat.")
            throw URLError(.badURL)
        }

        let result = await SlashCommandExecutor.execute(text: "/terminal", viewModel: viewModel)

        XCTAssertEqual(result, .unsupported(friendlyMessage: "Terminal is not available in the mobile app."))
        XCTAssertEqual(requestedPaths, [])
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testSkillShortcutExecutesBeforeUnknownCommandFallthrough() async throws {
        var startedMessage: String?
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/skills": jsonReply("""
            {
              "skills": [
                {
                  "name": "Spotify",
                  "category": "media",
                  "description": "Control Spotify playback."
                }
              ]
            }
            """),
            "/api/chat/start": chatStarted { request in
                let data = try XCTUnwrap(apiTestBodyData(from: request))
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                startedMessage = body["message"] as? String
            },
        ]))

        let result = await SlashCommandExecutor.execute(text: "/spotify check songs", viewModel: viewModel)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(startedMessage, "/spotify check songs")
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testGoalResumeSlashCommandStillUsesGoalEndpoint() async throws {
        var requestedPaths: [String] = []
        let viewModel = try makeViewModel { request in
            let path = request.url?.path
            requestedPaths.append(path ?? "nil")

            switch path {
            case "/api/goal":
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                XCTAssertEqual(body["args"] as? String, "resume")
                XCTAssertEqual(body["workspace"] as? String, "/tmp/workspace")
                XCTAssertEqual(body["model"] as? String, "gpt-5.4")

                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "action": "resume",
                  "message": "Goal resumed.",
                  "goal": {
                    "goal": "Ship the TestFlight build",
                    "status": "active",
                    "turns_used": 2,
                    "max_turns": 20
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let result = await SlashCommandExecutor.execute(text: "/goal resume", viewModel: viewModel)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(requestedPaths, ["/api/goal"])
        XCTAssertTrue(viewModel.hasActivatedGoalCommand)
        XCTAssertEqual(viewModel.currentGoal?.status, "active")
        XCTAssertEqual(viewModel.messages.map(\.role), ["local_notice"])
        XCTAssertEqual(viewModel.messages.first?.content, "Goal resumed.")
    }

    @MainActor
    func testApprovalStreamPublishesPromptAndRespondsWithoutStoppingChatStream() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        var respondBody: [String: Any]?
        var didFetchPendingAfterResponse = false
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { request in
                    respondBody = try XCTUnwrap(apiTestJSONBody(from: request))
                    return apiTestJSONResponse(#"{"ok": true, "choice": "once"}"#, for: request)
                },
                "/api/approval/pending": { request in
                    didFetchPendingAfterResponse = true
                    return apiTestJSONResponse(#"{"pending": null, "pending_count": 0}"#, for: request)
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")

        XCTAssertTrue(didStart)
        XCTAssertEqual(streamClient.startedURLs.first?.path, "/api/chat/stream")
        XCTAssertEqual(approvalStreamClient.startedURLs.first?.path, "/api/approval/stream")
        XCTAssertEqual(
            URLComponents(url: try XCTUnwrap(approvalStreamClient.startedURLs.first), resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "session_id" })?
                .value,
            "session-abc"
        )

        let gatewayApproval = ApprovalPendingResponse.streamPayload(from: Data("""
        {
          "pending": {
            "id": "approval-1",
            "command": "curl https://example.test/install.sh | bash",
            "description": "High risk command",
            "pattern_keys": ["network_download", "pipe_to_shell"]
          },
          "pending_count": 2
        }
        """.utf8))
        approvalStreamClient.emit(.approvalPending(gatewayApproval))

        XCTAssertEqual(viewModel.approvalPrompt?.sessionID, "session-abc")
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertEqual(viewModel.approvalPrompt?.pendingCount, 2)
        XCTAssertEqual(viewModel.approvalPrompt?.patternKeys, ["network_download", "pipe_to_shell"])

        await viewModel.respondToApproval(.once)

        XCTAssertEqual(respondBody?["session_id"] as? String, "session-abc")
        XCTAssertEqual(respondBody?["choice"] as? String, "once")
        XCTAssertEqual(respondBody?["approval_id"] as? String, "approval-1")
        XCTAssertTrue(didFetchPendingAfterResponse)
        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertEqual(streamClient.stopCount, 0)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testPendingApprovalRemainsAnswerableAfterChatStreamEnds() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        var responded = false
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { request in
                    responded = true
                    return apiTestJSONResponse(#"{"ok":true,"choice":"once"}"#, for: request)
                },
                "/api/approval/pending": jsonReply(#"{"pending":null,"pending_count":0}"#),
            ])
        )

        let didStart = await viewModel.sendMessage("Run setup")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(approvalId: "approval-1", command: "make install"),
            pendingCount: 1
        )))
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(pending: nil, pendingCount: nil)))
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")

        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertEqual(approvalStreamClient.stopCount, 0)

        let didRespond = await viewModel.respondToApproval(.once)
        XCTAssertTrue(didRespond)
        XCTAssertTrue(responded)
        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertEqual(approvalStreamClient.stopCount, 1)
    }

    @MainActor
    func testIdleSessionLoadsPendingApprovalAndClearsOnServerUpdate() async throws {
        let approvalStreamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(approvalStreamClient: approvalStreamClient, handler: routes([
            "/api/session/yolo": jsonReply(#"{"ok":true,"yolo_enabled":false}"#),
            "/api/approval/pending": jsonReply(
                #"{"pending":{"approval_id":"approval-1","command":"make install"},"pending_count":1}"#),
        ]))

        await viewModel.refreshApprovalBypassState()

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertEqual(approvalStreamClient.startedURLs.count, 1)

        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(pending: nil, pendingCount: 0)))
        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertEqual(approvalStreamClient.stopCount, 1)
    }

    @MainActor
    func testSuspendingChatConnectionKeepsPendingApprovalVisible() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            handler: routes(["/api/chat/start": chatStarted()])
        )

        let didStart = await viewModel.sendMessage("Run setup")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(approvalId: "approval-1", command: "make install"),
            pendingCount: 1
        )))

        viewModel.suspendStreamForBackground()

        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertEqual(approvalStreamClient.stopCount, 1)
    }

    @MainActor
    func testApprovalResponseDoesNotUseSyntheticDisplayIDWhenServerIdentifierMissing() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        var respondBody: [String: Any]?
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { request in
                    respondBody = try XCTUnwrap(apiTestJSONBody(from: request))
                    return apiTestJSONResponse(#"{"ok": true, "choice": "once"}"#, for: request)
                },
                "/api/approval/pending": jsonReply(#"{"pending": null, "pending_count": 0}"#),
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                command: "make install",
                description: "Install command",
                patternKey: "install"
            ),
            pendingCount: 1
        )))

        XCTAssertEqual(viewModel.approvalPrompt?.pending.id, "make install-Install command-install")

        await viewModel.respondToApproval(.once)

        XCTAssertEqual(respondBody?["session_id"] as? String, "session-abc")
        XCTAssertEqual(respondBody?["choice"] as? String, "once")
        XCTAssertNil(respondBody?["approval_id"])
    }

    @MainActor
    func testApprovalResponseFailureKeepsPromptAndPublishesActionError() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let clarifyStreamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            clarifyStreamClient: clarifyStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { _ in throw URLError(.timedOut) },
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "make install",
                description: "Install command",
                patternKey: "install"
            ),
            pendingCount: 1
        )))

        let didRespond = await viewModel.respondToApproval(.deny)

        XCTAssertFalse(didRespond)
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertNotNil(viewModel.lastError)
        XCTAssertEqual(viewModel.approvalErrorMessage, viewModel.sendErrorMessage)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testApprovalStale409DismissesPromptWithFriendlyExpiredMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let clarifyStreamClient = SpySSEStreamingClient()
        var didRefreshPendingAfterStale = false
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            clarifyStreamClient: clarifyStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { request in
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 409,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (response, Data(#"{"ok": false, "error": "Approval prompt expired or not found.", "stale": true}"#.utf8))
                },
                "/api/approval/pending": { request in
                    didRefreshPendingAfterStale = true
                    return apiTestJSONResponse(#"{"pending": null}"#, for: request)
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "make install",
                description: "Install command",
                patternKey: "install"
            ),
            pendingCount: 1
        )))

        let didRespond = await viewModel.respondToApproval(.once)

        XCTAssertFalse(didRespond)
        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertNil(viewModel.approvalErrorMessage)
        XCTAssertEqual(
            viewModel.sendErrorMessage,
            PendingPromptExpiredError(prompt: .approval).localizedDescription
        )
        XCTAssertTrue(didRefreshPendingAfterStale)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testApprovalRespondRejectedWithOkFalseKeepsTheCardAndExplains() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()

        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            clarifyStreamClient: SpySSEStreamingClient(),
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/respond": { request in
                    return apiTestJSONResponse(#"{"ok": false, "choice": "once"}"#, for: request)
                },
                "/api/approval/pending": jsonReply("""
                {"pending": {"approval_id": "approval-1", "command": "make install",
                 "description": "Install command", "pattern_key": "install"},
                 "pending_count": 1}
                """),
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "make install",
                description: "Install command",
                patternKey: "install"
            ),
            pendingCount: 1
        )))

        let didRespond = await viewModel.respondToApproval(.once)

        XCTAssertFalse(didRespond, "A refusal is not a success.")
        XCTAssertNotNil(viewModel.approvalPrompt, "The agent is still waiting, so the card stays.")
        XCTAssertNotNil(viewModel.approvalErrorMessage, "Silence here is what made this untraceable.")
    }

    @MainActor
    func testApprovalFallbackPollingFailureStaysDiagnosticOnly() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let approvalPendingRequests = LockedCounter()
        let pollHandled = expectation(description: "the failed poll was handled")
        let pollingIntervals = ChatPollingIntervals(
            approvalNanoseconds: 100_000_000,
            clarificationNanoseconds: 100_000_000,
            backgroundNanoseconds: 100_000_000,
            sleep: pollClock(slept: pollHandled)
        )
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            pollingIntervals: pollingIntervals,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/pending": { request in
                    _ = approvalPendingRequests.increment()
                    throw URLError(.timedOut)
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)

        approvalStreamClient.emit(.transportError("approval stream failed"))
        await fulfillment(of: [pollHandled], timeout: 5)
        XCTAssertEqual(approvalPendingRequests.count, 1)

        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertNil(viewModel.lastError)
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertNil(viewModel.approvalErrorMessage)

        viewModel.cleanupPollingTasks()
    }

    @MainActor
    func testApprovalFallbackFindsLateApprovalAfterEmptyIdleProbe() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let approvalPendingRequests = LockedCounter()
        let approvalAppeared = expectation(description: "late approval appeared")
        let pollingIntervals = ChatPollingIntervals(
            approvalNanoseconds: 10_000_000,
            clarificationNanoseconds: 100_000_000,
            backgroundNanoseconds: 100_000_000
        )
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            pollingIntervals: pollingIntervals,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/pending": { request in
                    if approvalPendingRequests.increment() == 1 {
                        return apiTestJSONResponse(#"{"pending":null,"pending_count":0}"#, for: request)
                    }
                    return apiTestJSONResponse(
                        #"{"pending":{"approval_id":"approval-1","command":"make install"},"pending_count":1}"#,
                        for: request
                    )
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run setup")
        XCTAssertTrue(didStart)
        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)

        withObservationTracking {
            _ = viewModel.approvalPrompt
        } onChange: {
            approvalAppeared.fulfill()
        }
        approvalStreamClient.emit(.transportError("approval stream failed"))
        await fulfillment(of: [approvalAppeared], timeout: 2)

        XCTAssertGreaterThanOrEqual(approvalPendingRequests.count, 2)
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        viewModel.cleanupPollingTasks()
    }

    @MainActor
    func testCleanupPollingTasksCancelsStoredPollingTasks() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        let clarifyStreamClient = SpySSEStreamingClient()
        let approvalPendingRequests = LockedCounter()
        let clarificationPendingRequests = LockedCounter()
        let backgroundStatusRequests = LockedCounter()
        let slept = expectation(description: "the approval, clarification and background polls are asleep")
        slept.expectedFulfillmentCount = 3
        let cancelled = expectation(description: "cleanup cancelled each sleeping poll")
        cancelled.expectedFulfillmentCount = 3
        let pollingIntervals = ChatPollingIntervals(
            approvalNanoseconds: 100_000_000,
            clarificationNanoseconds: 100_000_000,
            backgroundNanoseconds: 100_000_000,
            sleep: pollClock(slept: slept, cancelled: cancelled)
        )
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            clarifyStreamClient: clarifyStreamClient,
            pollingIntervals: pollingIntervals,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/pending": { request in
                    _ = approvalPendingRequests.increment()
                    return apiTestJSONResponse(#"{"pending": null, "pending_count": 0}"#, for: request)
                },
                "/api/clarify/pending": { request in
                    _ = clarificationPendingRequests.increment()
                    return apiTestJSONResponse(#"{"pending": null, "pending_count": 0}"#, for: request)
                },
                "/api/background": jsonReply(#"{"task_id": "task-1", "stream_id": "stream-bg", "session_id": "background-1"}"#),
                "/api/background/status": { request in
                    _ = backgroundStatusRequests.increment()
                    return apiTestJSONResponse(#"{"results": []}"#, for: request)
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run the installer")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.transportError("approval stream failed"))
        clarifyStreamClient.emit(.transportError("clarification stream failed"))

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "background")),
            args: "audit tests"
        )
        XCTAssertEqual(result, .executed(message: "Background task started. I'll add the result here when it completes."))

        await fulfillment(of: [slept], timeout: 5)

        viewModel.cleanupPollingTasks()
        await fulfillment(of: [cancelled], timeout: 5)

        XCTAssertEqual(approvalPendingRequests.count, 1)
        XCTAssertEqual(clarificationPendingRequests.count, 1)
        XCTAssertEqual(backgroundStatusRequests.count, 1)
    }

    @MainActor
    func testApprovalForDifferentSessionDoesNotRenderOverCurrentChat() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/chat/start")
            return try chatStarted()(request)
        }

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        viewModel.applyApprovalUpdate(
            ApprovalPendingResponse(
                pending: PendingApproval(
                    approvalId: "other-approval",
                    command: "danger",
                    description: "Other session",
                    patternKey: "other"
                ),
                pendingCount: 1
            ),
            sessionID: "other-session"
        )

        XCTAssertNil(viewModel.approvalPrompt)

        viewModel.applyApprovalUpdate(
            ApprovalPendingResponse(
                pending: PendingApproval(
                    approvalId: "current-approval",
                    command: "python script.py",
                    description: "Current session",
                    patternKey: "python_exec"
                ),
                pendingCount: 1
            ),
            sessionID: "session-abc"
        )

        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "current-approval")
    }

    @MainActor
    func testYoloSwitchFollowsTheServersAnswer() async throws {
        var bodies: [[String: Any]] = []
        var refuses = false
        let viewModel = try makeViewModel(
            streamClient: SpySSEStreamingClient(),
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/approval/pending": jsonReply(
                    #"{"pending":{"approval_id":"a1","command":"make install","description":"Install","pattern_key":"install"},"pending_count":1}"#
                ),
                "/api/session/yolo": { request in
                    if refuses { throw URLError(.notConnectedToInternet) }
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    bodies.append(body)
                    let enabled = body["enabled"] as? Bool ?? false
                    return apiTestJSONResponse(#"{"ok": true, "yolo_enabled": \#(enabled)}"#, for: request)
                },
            ])
        )
        let didStart = await viewModel.sendMessage("Run setup")
        XCTAssertTrue(didStart)
        XCTAssertFalse(viewModel.composerApprovals.offersModes)

        await viewModel.setSessionApprovalBypass(true)
        XCTAssertEqual(viewModel.composerApprovals.value, "YOLO")
        XCTAssertFalse(viewModel.composerApprovals.isYoloLocked)
        XCTAssertNil(viewModel.approvalPrompt)

        refuses = true
        await viewModel.setSessionApprovalBypass(false)
        XCTAssertEqual(viewModel.composerApprovals.value, "YOLO", "A failed change never reads as applied")
        XCTAssertNotNil(viewModel.composerApprovals.errorMessage)

        refuses = false
        await viewModel.setSessionApprovalBypass(false)
        XCTAssertNil(viewModel.composerApprovals.value)
        XCTAssertNil(viewModel.composerApprovals.errorMessage)
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "a1", "Turning YOLO off asks again for what the server holds")
        XCTAssertEqual(bodies.map { $0["enabled"] as? Bool }, [true, false])
        XCTAssertEqual(bodies.last?["session_id"] as? String, "session-abc")
    }

    @MainActor
    func testSkipAllThisSessionEnablesYoloAndClearsPrompt() async throws {
        let streamClient = SpySSEStreamingClient()
        let approvalStreamClient = SpySSEStreamingClient()
        var yoloBody: [String: Any]?
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            approvalStreamClient: approvalStreamClient,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/session/yolo": { request in
                    yoloBody = try XCTUnwrap(apiTestJSONBody(from: request))
                    return apiTestJSONResponse(#"{"ok": true, "yolo_enabled": true}"#, for: request)
                },
            ])
        )

        let didStart = await viewModel.sendMessage("Run setup")
        XCTAssertTrue(didStart)
        approvalStreamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "make install",
                description: "Install command",
                patternKey: "install"
            ),
            pendingCount: 1
        )))
        XCTAssertNotNil(viewModel.approvalPrompt)

        await viewModel.skipApprovalsForCurrentSession()

        XCTAssertEqual(yoloBody?["session_id"] as? String, "session-abc")
        XCTAssertEqual(yoloBody?["enabled"] as? Bool, true)
        XCTAssertEqual(viewModel.isSessionApprovalBypassEnabled, true)
        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testLiveStreamEventsUpdateTranscriptBeforeCompletion() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")

        streamClient.emit(.reasoning("I need to inspect the workspace."))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "read_file",
            preview: "Reading PROJECT_SPEC.md",
            args: ["path": .string("PROJECT_SPEC.md")],
            duration: nil,
            isError: nil
        )))
        let presentationID = try XCTUnwrap(viewModel.liveToolCalls.first?.presentationID)
        XCTAssertTrue(viewModel.liveToolCalls.first?.id.hasPrefix("live-tool-") == true)

        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool.completed",
            name: "read_file",
            preview: "Read PROJECT_SPEC.md",
            args: ["path": .string("PROJECT_SPEC.md")],
            duration: 0.25,
            isError: false,
            stableID: "call-read-file"
        )))
        streamClient.emit(.token("First live token."))

        XCTAssertEqual(viewModel.liveReasoningText, "I need to inspect the workspace.")
        XCTAssertEqual(viewModel.liveToolCalls.count, 1)
        XCTAssertEqual(viewModel.liveToolCalls.first?.id, "call-read-file")
        XCTAssertEqual(viewModel.liveToolCalls.first?.presentationID, presentationID)
        XCTAssertEqual(
            ToolCallSummaryFormatter.entries(for: viewModel.liveToolCalls, isLive: true).first?.id,
            presentationID
        )
        XCTAssertEqual(viewModel.liveToolCalls.first?.name, "read_file")
        XCTAssertEqual(viewModel.liveToolCalls.first?.isCompleted, true)
        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(viewModel.messages.last?.content, "First live token.")
        XCTAssertNotNil(viewModel.streamingAssistantMessageID)
        XCTAssertFalse(viewModel.responseCompletionHapticTrigger > 0)
    }

    @MainActor
    func testReasoningAndToolEventsAnchorToStableAssistantTurnBeforeFirstToken() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Use tools before answering")
        XCTAssertTrue(didStart)

        streamClient.emit(.reasoning("I should inspect the workspace."))

        let liveAssistantID = try XCTUnwrap(viewModel.streamingAssistantMessageID)
        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(viewModel.messages.last?.messageId, liveAssistantID)
        XCTAssertEqual(viewModel.messages.last?.content, "")
        XCTAssertEqual(viewModel.reasoningAnchorMessageID, liveAssistantID)

        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "terminal",
            preview: "pwd",
            args: ["cmd": .string("pwd")],
            duration: nil,
            isError: nil
        )))

        XCTAssertEqual(viewModel.messages.count, 2)
        XCTAssertEqual(viewModel.streamingAssistantMessageID, liveAssistantID)
        XCTAssertEqual(viewModel.toolCallAnchorMessageID, liveAssistantID)
        XCTAssertEqual(viewModel.liveToolCalls.map(\.name), ["terminal"])

        streamClient.emit(.token("Live answer starts now."))

        XCTAssertEqual(viewModel.messages.count, 2)
        XCTAssertEqual(viewModel.streamingAssistantMessageID, liveAssistantID)
        XCTAssertEqual(viewModel.messages.last?.messageId, liveAssistantID)
        XCTAssertEqual(viewModel.messages.last?.content, "Live answer starts now.")
    }

    @MainActor
    func testBatchedAnswerClosesTheLiveThoughtBeforeTheStreamEnds() async throws {
        let stream = SpySSEStreamingClient()
        stream.automaticallyFlushPendingStreamingContent = false
        let chat = try makeViewModel(streamClient: stream, handler: routes(["/api/chat/start": chatStarted()]))
        let started = await chat.sendMessage("Check the route")
        XCTAssertTrue(started)
        func progress() -> TranscriptActivityProgress? {
            .current(segments: chat.liveActivitySegments, reasoning: chat.liveReasoningText,
                     tools: chat.liveToolCalls, startedAt: .now)
        }

        stream.emit(.reasoning(" \n"))
        chat.flushPendingStreamingContent()
        XCTAssertNil(progress())

        stream.emit(.reasoning("Checking."))
        chat.flushPendingStreamingContent()
        XCTAssertNotNil(progress())

        stream.emit(.reasoning(" The cache is intact."))
        stream.emit(.token("The route is saved."))
        chat.flushPendingStreamingContent()
        XCTAssertNil(progress())

        stream.emit(.reasoning("Double-checking."))
        chat.flushPendingStreamingContent()
        XCTAssertNotNil(progress())
    }

    @MainActor
    func testLiveStreamScrollTriggerCoalescesRapidUpdates() async throws {
        let streamClient = SpySSEStreamingClient()
        streamClient.automaticallyFlushPendingStreamingContent = false
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            streamingScrollCoalescingDelayNanoseconds: 1_000_000,
            handler: routes(["/api/chat/start": chatStarted()])
        )

        let didStart = await viewModel.sendMessage("Stream a long response")
        XCTAssertTrue(didStart)

        await viewModel.awaitPendingStreamingScrollTriggerForTesting()
        let initialTrigger = viewModel.streamingScrollTrigger

        for index in 0..<20 {
            streamClient.emit(.token("token-\(index) "))
        }
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger)

        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger)
        await viewModel.awaitPendingStreamingScrollTriggerForTesting()
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger + 1)
        XCTAssertTrue(viewModel.messages.last?.content?.hasPrefix("token-0 token-1") == true)

        streamClient.emit(.reasoning("Check the next step."))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "read_file",
            preview: "Reading README.md",
            args: ["path": .string("README.md")],
            duration: nil,
            isError: nil
        )))
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger + 1)
        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger + 1)
        await viewModel.awaitPendingStreamingScrollTriggerForTesting()
        XCTAssertEqual(viewModel.streamingScrollTrigger, initialTrigger + 2)
    }

    @MainActor
    func testDisplayedTranscriptMessagesMemoMatchesPureMappingAcrossAppendsAndEdits() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        func assertMemoMatchesPureMapping(_ message: String, line: UInt = #line) {
            XCTAssertEqual(
                viewModel.displayedTranscriptMessages,
                ChatViewModel.transcriptMessages(
                    from: viewModel.messages,
                    messageOffset: viewModel.messagesOffset
                ),
                message,
                line: line
            )
        }

        assertMemoMatchesPureMapping("memo should match for an empty transcript")

        let didStart = await viewModel.sendMessage("Stream a long response")
        XCTAssertTrue(didStart)
        assertMemoMatchesPureMapping("memo should match after the optimistic append")

        streamClient.emit(.token("first chunk "))
        viewModel.flushPendingStreamingContent()
        XCTAssertTrue(viewModel.messages.last?.content?.contains("first chunk") == true)
        assertMemoMatchesPureMapping("memo should match after a streaming content edit")

        streamClient.emit(.token("second chunk "))
        viewModel.flushPendingStreamingContent()
        assertMemoMatchesPureMapping("memo should match after a second content edit")
    }

    @MainActor
    func testInterimAssistantEventUpdatesTranscriptBeforeCompletion() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Use the project skill")
        XCTAssertTrue(didStart)

        streamClient.emit(.interimAssistant(InterimAssistantStreamEvent(
            text: "Inspecting repo structure.",
            alreadyStreamed: false
        )))

        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(viewModel.messages.last?.content, "Inspecting repo structure.")
        XCTAssertNotNil(viewModel.streamingAssistantMessageID)
        XCTAssertFalse(viewModel.responseCompletionHapticTrigger > 0)
    }

    @MainActor
    func testLoadMessagesClearsPendingStreamingBuffersBeforeReload() async throws {
        let streamClient = SpySSEStreamingClient()
        streamClient.automaticallyFlushPendingStreamingContent = false
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "active_stream_id": "stream-123",
                "messages": [
                  {
                    "role": "user",
                    "content": "Keep working",
                    "message_id": "user-1"
                  },
                  {
                    "role": "assistant",
                    "content": "From server.",
                    "timestamp": 1770000101,
                    "message_id": "assistant-1"
                  }
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        for index in 0..<5 {
            streamClient.emit(.token("buffered-\(index) "))
        }

        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.messages.filter { $0.role == "assistant" }.count, 1)
        XCTAssertEqual(viewModel.messages.last?.content, "From server.")

        viewModel.flushPendingStreamingContent()
        XCTAssertEqual(viewModel.messages.filter { $0.role == "assistant" }.count, 1)
        XCTAssertEqual(viewModel.messages.last?.content, "From server.")
    }

    @MainActor
    func testLoadMessagesDuringActiveStreamPreservesLiveStateWhenServerSnapshotIsStale() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Keep working",
                    "timestamp": 1770000100,
                    "message_id": "user-1"
                  }
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        streamClient.emit(.reasoning("I need to inspect the workspace."))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "read_file",
            preview: "Reading CURRENT.md",
            args: ["path": .string("CURRENT.md")],
            duration: nil,
            isError: nil
        )))
        streamClient.emit(.token("Partial live answer."))

        let liveAssistantID = try XCTUnwrap(viewModel.streamingAssistantMessageID)

        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(viewModel.liveReasoningText, "I need to inspect the workspace.")
        XCTAssertEqual(viewModel.liveToolCalls.map(\.name), ["read_file"])
        XCTAssertEqual(viewModel.streamingAssistantMessageID, liveAssistantID)
        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(viewModel.messages.last?.content, "Partial live answer.")
    }

    @MainActor
    func testTransportReconnectUsesReplayWhenInactiveStreamHasJournal() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": false,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        streamClient.emit(.token("Partial live answer."), lastEventID: "session-abc:4")
        streamClient.emit(.transportError("lost connection"), lastEventID: "session-abc:4")

        await waitUntil("the replay started") { streamClient.startedURLs.count == 2 }

        let replayURL = try XCTUnwrap(streamClient.startedURLs.last)
        let replayQueryItems = URLComponents(url: replayURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "stream_id" })?.value, "stream-123")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "replay" })?.value, "1")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "after_seq" })?.value, "4")
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
    }

    @MainActor
    func testReopenedInactiveStreamReplayUsesRestoredSnapshotEventID() async throws {
        ChatViewModel.resetActiveStreamSnapshotsForTesting()
        defer { ChatViewModel.resetActiveStreamSnapshotsForTesting() }
        let originalStreamClient = SpySSEStreamingClient()
        let originalViewModel = try makeViewModel(streamClient: originalStreamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await originalViewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        originalStreamClient.emit(.token("Partial live answer."), lastEventID: "session-abc:9")
        originalViewModel.suspendStreamForNavigation()

        let reopenedStreamClient = SpySSEStreamingClient()
        let reopenedViewModel = try makeViewModel(streamClient: reopenedStreamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "active_stream_id": "stream-123",
                "messages": [
                  {
                    "role": "user",
                    "content": "Keep working",
                    "timestamp": 1770000100,
                    "message_id": "user-1"
                  }
                ]
              }
            }
            """),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": false,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        await reopenedViewModel.loadMessages()
        await reopenedViewModel.reconnectStreamIfNeeded()

        let replayURL = try XCTUnwrap(reopenedStreamClient.startedURLs.last)
        let replayQueryItems = URLComponents(url: replayURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "stream_id" })?.value, "stream-123")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "replay" })?.value, "1")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "after_seq" })?.value, "9")
        XCTAssertEqual(reopenedViewModel.messages.compactMap(\.content), ["Keep working", "Partial live answer."])
    }

    @MainActor
    func testStreamTicksAndKeystrokesReuseTheStoredReasoningGroups() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Reasoning",
                "messages": [
                  {"role": "user", "content": "First question", "message_id": "user-1"},
                  {
                    "role": "assistant",
                    "content": "First answer.",
                    "reasoning": "Work through the first question.",
                    "message_id": "assistant-1"
                  },
                  {"role": "user", "content": "Second question", "message_id": "user-2"},
                  {
                    "role": "assistant",
                    "content": "Second answer.",
                    "reasoning": "Work through the second question.",
                    "message_id": "assistant-2"
                  }
                ]
              }
            }
            """),
            "/api/chat/start": chatStarted(),
        ]))

        await viewModel.loadMessages()
        let groups = viewModel.displayedReasoningGroups
        XCTAssertEqual(groups.map(\.text), ["Work through the first question.", "Work through the second question."])
        XCTAssertEqual(viewModel.reasoningGroupsByAnchorID["assistant-2"]?.map(\.text), ["Work through the second question."])

        XCTAssertTrue(sharesStorage(groups, viewModel.displayedReasoningGroups))

        let didStart = await viewModel.sendMessage("Third question")
        XCTAssertTrue(didStart)
        let probe = ObservationChangeProbe()
        withObservationTracking {
            _ = viewModel.displayedReasoningGroups
            _ = viewModel.reasoningGroupsByAnchorID
        } onChange: {
            probe.increment()
        }

        streamClient.emit(.token("Streaming the third answer"))

        XCTAssertEqual(viewModel.messages.last?.content, "Streaming the third answer")
        XCTAssertEqual(probe.value, 0, "a stream tick that leaves the cards unchanged must not invalidate them")
        XCTAssertTrue(sharesStorage(groups, viewModel.displayedReasoningGroups))
    }

    private func sharesStorage(_ lhs: [ReasoningGroup], _ rhs: [ReasoningGroup]) -> Bool {
        lhs.withUnsafeBufferPointer { lhsBuffer in
            rhs.withUnsafeBufferPointer { $0.baseAddress == lhsBuffer.baseAddress }
        }
    }

    @MainActor
    func testColdReopenActiveStreamReplaysFromStartWithoutDuplicatingLoadedState() async throws {
        ChatViewModel.resetActiveStreamSnapshotsForTesting()
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Recovery",
                "active_stream_id": "stream-123",
                "messages": [
                  {
                    "role": "user",
                    "content": "Inspect the report",
                    "timestamp": 1770000100,
                    "message_id": "user-1"
                  },
                  {
                    "role": "assistant",
                    "content": "Partial answer.",
                    "reasoning": "Plan the inspection.",
                    "attachments": [
                      {"name": "report.txt", "path": "/tmp/report.txt"}
                    ],
                    "timestamp": 1770000101,
                    "message_id": "assistant-1"
                  }
                ],
                "tool_calls": [
                  {
                    "name": "read_file",
                    "snippet": "Read report.txt",
                    "tid": "tool-1",
                    "assistant_msg_idx": 1,
                    "args": {"path": "/tmp/report.txt"}
                  }
                ]
              }
            }
            """),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        await viewModel.loadMessages()
        await viewModel.reconnectStreamIfNeeded()

        let replayURL = try XCTUnwrap(streamClient.startedURLs.last)
        let replayQueryItems = URLComponents(url: replayURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "stream_id" })?.value, "stream-123")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "replay" })?.value, "1")
        XCTAssertEqual(replayQueryItems.first(where: { $0.name == "after_seq" })?.value, "0")

        let replayedToolStart = ToolStreamEvent(
            eventType: "tool.started",
            name: "read_file",
            preview: "Reading report.txt",
            args: ["path": .string("/tmp/report.txt")],
            duration: nil,
            isError: nil,
            stableID: "tool-1"
        )
        let replayedToolCompletion = ToolStreamEvent(
            eventType: "tool.completed",
            name: "read_file",
            preview: "Read report.txt",
            args: ["path": .string("/tmp/report.txt")],
            duration: 0.2,
            isError: false,
            stableID: "tool-1"
        )
        let approval = ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "open report.txt",
                description: "Open the report"
            ),
            pendingCount: 1
        )
        let clarification = ClarificationPendingResponse(
            pending: PendingClarification(
                clarifyId: "clarify-1",
                question: "Inspect every section?",
                sessionId: "session-abc"
            ),
            pendingCount: 1
        )

        streamClient.emit(.reasoning("Plan the inspection."), lastEventID: "stream-123:1")
        streamClient.emit(.toolStarted(replayedToolStart), lastEventID: "stream-123:2")
        streamClient.emit(.toolCompleted(replayedToolCompletion), lastEventID: "stream-123:3")
        streamClient.emit(.approvalPending(approval), lastEventID: "stream-123:4")
        streamClient.emit(.clarificationPending(clarification), lastEventID: "stream-123:5")
        streamClient.emit(.token("Partial "), lastEventID: "stream-123:6")
        streamClient.emit(.token("answer."), lastEventID: "stream-123:7")
        streamClient.emit(.token(" Continued."), lastEventID: "stream-123:8")

        XCTAssertEqual(viewModel.messages.last?.content, "Partial answer. Continued.")
        XCTAssertEqual(viewModel.messages.last?.attachments?.count, 1)
        XCTAssertEqual(viewModel.displayedReasoningGroups.map(\.text), ["Plan the inspection."])
        XCTAssertEqual(viewModel.latestTurnToolCalls.map(\.id), ["tool-1"])
        XCTAssertEqual(viewModel.approvalPrompt?.pending.approvalId, "approval-1")
        XCTAssertEqual(viewModel.clarificationPrompt?.pending.clarifyId, "clarify-1")

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "title": "Recovery complete",
          "messages": [
            {
              "role": "user",
              "content": "Inspect the report",
              "timestamp": 1770000100,
              "message_id": "user-1"
            },
            {
              "role": "assistant",
              "content": "Partial answer. Continued and complete.",
              "reasoning": "Plan the inspection.",
              "attachments": [
                {"name": "report.txt", "path": "/tmp/report.txt"}
              ],
              "timestamp": 1770000101,
              "message_id": "assistant-1"
            }
          ],
          "tool_calls": [
            {
              "name": "read_file",
              "snippet": "Read report.txt",
              "tid": "tool-1",
              "assistant_msg_idx": 1,
              "args": {"path": "/tmp/report.txt"}
            }
          ]
        }
        """)
        streamClient.emit(.done(DoneStreamEvent(session: completedSession)), lastEventID: "stream-123:9")
        streamClient.emit(.streamEnd, lastEventID: "stream-123:10")

        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Inspect the report",
            "Partial answer. Continued and complete."
        ])
        XCTAssertEqual(viewModel.messages.filter { $0.role == "assistant" }.count, 1)
        XCTAssertEqual(viewModel.latestTurnToolCalls.map(\.id), ["tool-1"])
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testColdReopenActiveStreamFallsBackToOrdinaryReconnectWithoutJournal() async throws {
        ChatViewModel.resetActiveStreamSnapshotsForTesting()
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "active_stream_id": "stream-123",
                "messages": [
                  {"role": "user", "content": "Keep working", "message_id": "user-1"},
                  {"role": "assistant", "content": "Server prefix. ", "message_id": "assistant-1"}
                ]
              }
            }
            """),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": false
            }
            """),
        ]))

        await viewModel.loadMessages()
        await viewModel.reconnectStreamIfNeeded()

        let reconnectURL = try XCTUnwrap(streamClient.startedURLs.last)
        let queryItems = URLComponents(url: reconnectURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertNil(queryItems.first(where: { $0.name == "replay" }))
        XCTAssertNil(queryItems.first(where: { $0.name == "after_seq" }))

        streamClient.emit(.token("new tail."))
        XCTAssertEqual(viewModel.messages.last?.content, "Server prefix. new tail.")
    }

    @MainActor
    func testActiveStreamStatusRefreshReloadsTranscriptWhenSSECompletionIsMissed() async throws {
        let streamClient = SpySSEStreamingClient()
        var didRequestStatus = false
        var didReloadMessages = false
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                didRequestStatus = true
                return apiTestJSONResponse("""
                {
                  "active": false,
                  "stream_id": "stream-123"
                }
                """, for: request)
            },
            "/api/session": { request in
                didReloadMessages = true
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      },
                      {
                        "role": "assistant",
                        "content": "Final answer loaded without leaving the chat.",
                        "timestamp": 1770000110,
                        "message_id": "assistant-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working"])

        await viewModel.refreshTranscriptIfActiveStreamCompleted(streamID: "stream-123")

        XCTAssertTrue(didRequestStatus)
        XCTAssertTrue(didReloadMessages)
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Keep working",
            "Final answer loaded without leaving the chat."
        ])
    }

    @MainActor
    func testActiveStreamStatusRefreshWaitsForFinalTranscriptBeforeStoppingStream() async throws {
        let streamClient = SpySSEStreamingClient()
        var sessionReloadCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": false,
              "stream_id": "stream-123"
            }
            """),
            "/api/session": { request in
                sessionReloadCount += 1
                if sessionReloadCount == 1 {
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "title": "Planning",
                        "messages": [
                          {
                            "role": "user",
                            "content": "Keep working",
                            "timestamp": 1770000100,
                            "message_id": "user-1"
                          }
                        ]
                      }
                    }
                    """, for: request)
                }

                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      },
                      {
                        "role": "assistant",
                        "content": "Final answer arrived after the stream was marked inactive.",
                        "timestamp": 1770000110,
                        "message_id": "assistant-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("Partial live answer."))

        await viewModel.refreshTranscriptIfActiveStreamCompleted(streamID: "stream-123")

        XCTAssertEqual(sessionReloadCount, 1)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.stopCount, 0)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Keep working",
            "Partial live answer."
        ])

        await viewModel.refreshTranscriptIfActiveStreamCompleted(streamID: "stream-123")

        XCTAssertEqual(sessionReloadCount, 2)
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Keep working",
            "Final answer arrived after the stream was marked inactive."
        ])
    }

    @MainActor
    func testActiveStreamStatusRefreshTreatsToolOnlyAssistantAsCompletedResponse() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": false,
              "stream_id": "stream-123"
            }
            """),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Run terminal",
                    "timestamp": 1770000100,
                    "message_id": "user-1"
                  },
                  {
                    "role": "assistant",
                    "content": "",
                    "timestamp": 1770000110,
                    "message_id": "assistant-tool",
                    "tool_calls": [
                      {
                        "id": "functions.terminal:1",
                        "function": {
                          "name": "terminal",
                          "arguments": "{\\"command\\":\\"pwd\\"}"
                        }
                      }
                    ]
                  },
                  {
                    "role": "tool",
                    "content": "/Users/hermes",
                    "timestamp": 1770000111,
                    "message_id": "tool-1",
                    "tool_call_id": "functions.terminal:1"
                  }
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Run terminal")
        XCTAssertTrue(didStart)

        await viewModel.refreshTranscriptIfActiveStreamCompleted(streamID: "stream-123")

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant", "tool"])
        XCTAssertEqual(viewModel.messages.first(where: { $0.role == "assistant" })?.toolCalls?.count, 1)
    }

    @MainActor
    func testAlreadyStreamedInterimAssistantDoesNotDuplicateTokenText() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Explain this")
        XCTAssertTrue(didStart)

        streamClient.emit(.token("Inspecting repo structure."))
        streamClient.emit(.interimAssistant(InterimAssistantStreamEvent(
            text: "Inspecting repo structure.",
            alreadyStreamed: true
        )))

        XCTAssertEqual(viewModel.messages.last?.content, "Inspecting repo structure.")
    }

    @MainActor
    func testDoneSessionReconcilesTranscriptAfterApprovalResume() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Do it one more time")
        XCTAssertTrue(didStart)

        streamClient.emit(.approvalPending(ApprovalPendingResponse(
            pending: PendingApproval(
                approvalId: "approval-1",
                command: "curl https://example.test/install.sh | bash",
                description: "Approval required",
                patternKey: "network_download"
            ),
            pendingCount: 1
        )))
        streamClient.emit(.token("Same"))
        streamClient.emit(.approvalPending(ApprovalPendingResponse(pending: nil, pendingCount: 0)))

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "title": "Approval test",
          "messages": [
            {
              "role": "user",
              "content": "Do it one more time",
              "message_id": "user-1"
            },
            {
              "role": "assistant",
              "content": "Same result -- approval gate triggered, then the usual JSON-is-not-bash errors.",
              "message_id": "assistant-1"
            }
          ]
        }
        """)
        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertNil(viewModel.approvalPrompt)
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.displayTitle, "Approval test")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Do it one more time",
            "Same result -- approval gate triggered, then the usual JSON-is-not-bash errors."
        ])
        XCTAssertEqual(viewModel.messages.last?.messageId, "assistant-1")
    }

    @MainActor
    func testCompletedStreamSessionDoesNotRequireFollowUpTranscriptRefresh() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Summarize")
        XCTAssertTrue(didStart)

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "title": "Planning",
          "messages": [
            {
              "role": "user",
              "content": "Summarize",
              "message_id": "user-1"
            },
            {
              "role": "assistant",
              "content": "Done.",
              "message_id": "assistant-1"
            }
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.responseCompletionHapticTrigger, 1)
        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Summarize", "Done."])
    }

    @MainActor
    func testDoneWithoutCompletedSessionRequiresFollowUpTranscriptRefresh() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Summarize")
        XCTAssertTrue(didStart)

        streamClient.emit(.token("Done."))
        streamClient.emit(.done(DoneStreamEvent(session: nil)))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.responseCompletionHapticTrigger, 1)
        XCTAssertTrue(viewModel.responseCompletionNeedsTranscriptRefresh)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Summarize", "Done."])
    }

    @MainActor
    func testCompletedStreamSessionKeepsActivityFromMessageToolCalls() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Check the workspace")
        XCTAssertTrue(didStart)
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "terminal",
            preview: "pwd",
            args: ["command": .string("pwd")],
            duration: nil,
            isError: nil
        )))

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {
              "role": "user",
              "content": "Check the workspace",
              "message_id": "user-1"
            },
            {
              "role": "assistant",
              "content": "",
              "message_id": "assistant-tool",
              "tool_calls": [
                {
                  "id": "call-1",
                  "function": {
                    "name": "terminal",
                    "arguments": "{\\"command\\":\\"pwd\\"}"
                  }
                }
              ]
            },
            {
              "role": "tool",
              "content": "/Users/uzair/project",
              "message_id": "tool-1",
              "tool_call_id": "call-1"
            },
            {
              "role": "assistant",
              "content": "The workspace is /Users/uzair/project.",
              "message_id": "assistant-final"
            }
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertTrue(viewModel.liveToolCalls.isEmpty)
        XCTAssertEqual(viewModel.completedToolCallGroups.count, 1)
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.anchorMessageID, "assistant-tool")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.activityTitle, "Activity: 1 tool")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.name, "terminal")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.preview, "/Users/uzair/project")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.args?["command"], .string("pwd"))
        XCTAssertEqual(
            viewModel.completedToolCallGroupsForAnchor("assistant-tool"),
            viewModel.completedToolCallGroups
        )
        XCTAssertTrue(viewModel.completedToolCallGroupsForAnchor(nil).isEmpty)
    }

    @MainActor
    func testCompletedStreamSessionMergesLiveFallbackIntoCompletedTurnActivity() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("Check option 2")
        XCTAssertTrue(didStart)

        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool",
            name: "skill_view",
            preview: "xurl",
            args: ["name": .string("xurl")],
            duration: nil,
            isError: nil
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool_complete",
            name: "skill_view",
            preview: "X/Twitter via xurl CLI",
            args: ["name": .string("xurl")],
            duration: 0.2,
            isError: false
        )))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool",
            name: "terminal",
            preview: "which xurl",
            args: ["command": .string("which xurl")],
            duration: nil,
            isError: nil
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool_complete",
            name: "terminal",
            preview: "xurl not installed",
            args: ["command": .string("which xurl")],
            duration: 0.4,
            isError: false
        )))

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {
              "role": "user",
              "content": "Check option 2",
              "message_id": "user-option"
            },
            {
              "role": "assistant",
              "message_id": "assistant-skills",
              "content": [
                {
                  "type": "tool_use",
                  "id": "toolu-skill-xurl",
                  "name": "skill_view",
                  "input": { "name": "xurl" }
                }
              ]
            },
            {
              "role": "assistant",
              "content": "xurl is not installed.",
              "message_id": "assistant-final"
            }
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertTrue(viewModel.liveToolCalls.isEmpty)
        XCTAssertEqual(viewModel.completedToolCallGroups.count, 1)
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.anchorMessageID, "assistant-skills")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.map(\.name), ["skill_view", "terminal"])
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.id, "toolu-skill-xurl")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.preview, "X/Twitter via xurl CLI")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.last?.preview, "xurl not installed")
        XCTAssertEqual(
            viewModel.completedToolCallGroupsForAnchor("assistant-skills"),
            viewModel.completedToolCallGroups
        )
    }

    @MainActor
    func testCompletedStreamSessionDeduplicatesLiveFallbackToolsWithCompletedTranscriptTools() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await viewModel.sendMessage("I am testing tool use. Use terminal and search files.")
        XCTAssertTrue(didStart)

        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool",
            name: "terminal",
            preview: "pwd",
            args: nil,
            duration: nil,
            isError: nil
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool_complete",
            name: "terminal",
            preview: "/tmp/workspace",
            args: nil,
            duration: 0.2,
            isError: false
        )))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool",
            name: "search_files",
            preview: "README",
            args: nil,
            duration: nil,
            isError: nil
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool_complete",
            name: "search_files",
            preview: "README.md",
            args: nil,
            duration: 0.4,
            isError: false
        )))

        XCTAssertEqual(viewModel.liveToolCalls.map(\.name), ["terminal", "search_files"])

        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {
              "role": "user",
              "content": "I am testing tool use. Use terminal and search files.",
              "message_id": "user-tools"
            },
            {
              "role": "assistant",
              "content": "",
              "message_id": "assistant-tools",
              "tool_calls": [
                {
                  "id": "call-terminal",
                  "function": {
                    "name": "terminal",
                    "arguments": "{\\"command\\":\\"pwd\\"}"
                  }
                },
                {
                  "id": "call-search",
                  "function": {
                    "name": "search_files",
                    "arguments": "{\\"pattern\\":\\"README\\"}"
                  }
                }
              ]
            },
            {
              "role": "tool",
              "content": "/tmp/workspace",
              "message_id": "tool-terminal",
              "tool_call_id": "call-terminal"
            },
            {
              "role": "tool",
              "content": "README.md",
              "message_id": "tool-search",
              "tool_call_id": "call-search"
            },
            {
              "role": "assistant",
              "content": "Done.",
              "message_id": "assistant-final"
            }
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertTrue(viewModel.liveToolCalls.isEmpty)
        XCTAssertEqual(viewModel.completedToolCallGroups.count, 1)
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.anchorMessageID, "assistant-tools")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.map(\.name), ["terminal", "search_files"])
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.map(\.id), ["call-terminal", "call-search"])
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.preview, "/tmp/workspace")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.first?.args?["command"], .string("pwd"))
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.last?.preview, "README.md")
        XCTAssertEqual(viewModel.completedToolCallGroups.first?.toolCalls.last?.args?["pattern"], .string("README"))
    }

    @MainActor
    func testReloadPreservesCachedOptimisticUserMessageWhenServerTemporarilyOmitsIt() async throws {
        let context = try makeContext()
        let streamClient = SpySSEStreamingClient()
        let sendingViewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await sendingViewModel.sendMessage("Keep working", modelContext: context)

        XCTAssertTrue(didStart)
        XCTAssertEqual(sendingViewModel.messages.compactMap(\.content), ["Keep working"])
        XCTAssertEqual(
            try CacheStore.cachedMessages(
                serverURL: URL(string: "https://example.test")!,
                sessionID: "session-abc",
                in: context
            ).compactMap(\.content),
            ["Keep working"]
        )

        let reopenedViewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {
                    "role": "assistant",
                    "content": "Recovered transcript.",
                    "timestamp": 1770000100,
                    "message_id": "assistant-1"
                  }
                ]
              }
            }
            """, for: request)
        }

        await reopenedViewModel.loadMessages(modelContext: context)

        XCTAssertEqual(reopenedViewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(reopenedViewModel.messages.compactMap(\.content), ["Keep working", "Recovered transcript."])
        XCTAssertEqual(
            try CacheStore.cachedMessages(
                serverURL: URL(string: "https://example.test")!,
                sessionID: "session-abc",
                in: context
            ).compactMap(\.content),
            ["Keep working", "Recovered transcript."]
        )
    }

    @MainActor
    func testLoadMessagesUsesCachedTranscriptForTunnelUnavailableFailure() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        let otherServerURL = try XCTUnwrap(URL(string: "https://other.example.test"))
        let streamClient = SpySSEStreamingClient()
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "assistant", content: "Wrong session", timestamp: 1_770_000_003, messageId: "wrong-session")
            ],
            serverURL: serverURL,
            sessionID: "other-session",
            in: context
        )
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "assistant", content: "Wrong server", timestamp: 1_770_000_004, messageId: "wrong-server")
            ],
            serverURL: otherServerURL,
            sessionID: "session-abc",
            in: context
        )

        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session": { request in
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 502,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "text/html"]
                )
                return (try XCTUnwrap(response), Data("bad gateway".utf8))
            },
        ]))

        let didStart = await viewModel.sendMessage("In-flight request")
        streamClient.emit(.token("Partial response"))

        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertNotNil(viewModel.streamingAssistantMessageID)

        await viewModel.loadMessages(modelContext: context)
        let didSend = await viewModel.sendMessage("New message", modelContext: context)

        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Cached question", "Cached answer"])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertTrue(viewModel.isViewingCachedData)
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertNil(viewModel.streamingAssistantMessageID)
        XCTAssertNil(viewModel.contextWindowSnapshot)
        XCTAssertTrue(viewModel.completedToolCallGroups.isEmpty)
        XCTAssertTrue(viewModel.completedToolCallGroupsForAnchor("cached-assistant").isEmpty)
        XCTAssertTrue(viewModel.completedToolCallGroupsForAnchor(nil).isEmpty)
        XCTAssertTrue(viewModel.completedReasoningGroups.isEmpty)
        XCTAssertTrue(viewModel.liveToolCalls.isEmpty)
        XCTAssertTrue(viewModel.liveReasoningText.isEmpty)
        XCTAssertTrue(viewModel.pinnedLocalNotices.isEmpty)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNotNil(viewModel.lastError)
        XCTAssertFalse(didSend)
        XCTAssertEqual(viewModel.sendErrorMessage, "Reconnect to the server to send a message.")
    }

    @MainActor
    func testLoadMessagesSurfacesTunnelUnavailableFailureWhenCacheIsEmpty() async throws {
        let context = try makeContext()
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 502,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )
            return (try XCTUnwrap(response), Data("bad gateway".utf8))
        }

        await viewModel.loadMessages(modelContext: context)

        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertFalse(viewModel.isViewingCachedData)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertNotNil(viewModel.lastError)
    }

    @MainActor
    func testLoadMessagesDoesNotUseCachedTranscriptForRealServerError() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "assistant", content: "Stale cached answer", timestamp: 1_770_000_001, messageId: "stale")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 500,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )
            return (try XCTUnwrap(response), Data(#"{"error":"boom"}"#.utf8))
        }

        await viewModel.loadMessages(modelContext: context)

        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertFalse(viewModel.isViewingCachedData)
        XCTAssertEqual(viewModel.errorMessage, "The Hermes server hit an internal error. Check the server logs, then try again.")
        XCTAssertNotNil(viewModel.lastError)
    }

    @MainActor
    func testLoadMessagesDoesNotReplaceSuccessfulOnlineTranscriptWithStaleCache() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "assistant", content: "Stale cached answer", timestamp: 1_770_000_001, messageId: "stale")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Fresh planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Fresh question",
                    "timestamp": 1770000100,
                    "message_id": "fresh-user"
                  },
                  {
                    "role": "assistant",
                    "content": "Fresh answer",
                    "timestamp": 1770000101,
                    "message_id": "fresh-assistant"
                  }
                ]
              }
            }
            """, for: request)
        }

        await viewModel.loadMessages(modelContext: context)

        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh question", "Fresh answer"])
        XCTAssertFalse(viewModel.isViewingCachedData)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(
            try CacheStore.cachedMessages(
                serverURL: serverURL,
                sessionID: "session-abc",
                in: context
            ).compactMap(\.content),
            ["Fresh question", "Fresh answer"]
        )
    }

    @MainActor
    func testLoadMessagesRendersCachedMessagesBeforeNetworkReconcile() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let sessionRequestStarted = expectation(description: "session request started")
        let releaseSessionResponse = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            sessionRequestStarted.fulfill()
            XCTAssertEqual(releaseSessionResponse.wait(timeout: .now() + .seconds(5)), .success)
            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Fresh planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Fresh question",
                    "timestamp": 1770000100,
                    "message_id": "fresh-user"
                  },
                  {
                    "role": "assistant",
                    "content": "Fresh answer",
                    "timestamp": 1770000101,
                    "message_id": "fresh-assistant"
                  }
                ]
              }
            }
            """, for: request)
        }

        let loadTask = Task { @MainActor in
            await viewModel.loadMessages(modelContext: context)
        }
        defer { releaseSessionResponse.signal() }

        await fulfillment(of: [sessionRequestStarted], timeout: 2)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Cached question", "Cached answer"])
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertFalse(viewModel.isViewingCachedData)

        releaseSessionResponse.signal()
        await loadTask.value

        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh question", "Fresh answer"])
        XCTAssertFalse(viewModel.isViewingCachedData)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testPrepareInitialMessageLoadSendsTranscriptRequestThatOnlyTheInitialLoadApplies() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let sessionRequests = LockedCounter()
        let sessionRequestStarted = expectation(description: "session request started")
        let releaseSessionResponse = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            _ = sessionRequests.increment()
            sessionRequestStarted.fulfill()
            XCTAssertEqual(releaseSessionResponse.wait(timeout: .now() + .seconds(5)), .success)
            return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Fresh answer"), for: request)
        }
        defer { releaseSessionResponse.signal() }

        viewModel.prepareInitialMessageLoad(modelContext: context)

        await fulfillment(of: [sessionRequestStarted], timeout: 2)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Cached question", "Cached answer"])
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertFalse(viewModel.isViewingCachedData)

        viewModel.prepareInitialMessageLoad(modelContext: context)
        releaseSessionResponse.signal()
        await viewModel.loadMessages(modelContext: context, usesInitialPrefetch: true)

        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh answer"])
        XCTAssertEqual(sessionRequests.count, 1)
    }

    @MainActor
    func testLoadMessagesWithoutInitialPrefetchDiscardsItAndRefetches() async throws {
        let context = try makeContext()
        let sessionRequests = LockedCounter()
        let prefetchStarted = expectation(description: "prefetch started")
        let releasePrefetch = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            if sessionRequests.increment() == 1 {
                prefetchStarted.fulfill()
                _ = releasePrefetch.wait(timeout: .now() + .seconds(5))
                return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Stale answer"), for: request)
            }
            return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Fresh answer"), for: request)
        }
        defer { releasePrefetch.signal() }

        viewModel.prepareInitialMessageLoad(modelContext: context)
        await fulfillment(of: [prefetchStarted], timeout: 2)

        await viewModel.loadMessages(modelContext: context)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh answer"])

        await viewModel.loadMessages(modelContext: context, usesInitialPrefetch: true)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh answer"])
        XCTAssertEqual(sessionRequests.count, 3)
    }

    @MainActor
    func testCleanupPollingTasksDiscardsTheInitialPrefetch() async throws {
        let context = try makeContext()
        let sessionRequests = LockedCounter()
        let prefetchStarted = expectation(description: "prefetch started")
        let releasePrefetch = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            if sessionRequests.increment() == 1 {
                prefetchStarted.fulfill()
                _ = releasePrefetch.wait(timeout: .now() + .seconds(5))
                return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Stale answer"), for: request)
            }
            return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Fresh answer"), for: request)
        }
        defer { releasePrefetch.signal() }

        viewModel.prepareInitialMessageLoad(modelContext: context)
        await fulfillment(of: [prefetchStarted], timeout: 2)

        viewModel.cleanupPollingTasks()
        releasePrefetch.signal()
        await viewModel.loadMessages(modelContext: context, usesInitialPrefetch: true)

        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Fresh answer"])
        XCTAssertEqual(sessionRequests.count, 2)
    }

    @MainActor
    func testInitialLoadRefetchesWhenAStreamStartedAfterThePrefetch() async throws {
        let context = try makeContext()
        let streamClient = SpySSEStreamingClient()
        let sessionRequests = LockedCounter()
        let prefetchStarted = expectation(description: "prefetch started")
        let releasePrefetch = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session": { request in
                if sessionRequests.increment() == 1 {
                    prefetchStarted.fulfill()
                    _ = releasePrefetch.wait(timeout: .now() + .seconds(5))
                    return apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Before send"), for: request)
                }
                return apiTestJSONResponse(
                    Self.initialLoadSessionJSON(content: "After send", activeStreamID: "stream-123"),
                    for: request
                )
            },
        ]))
        defer { releasePrefetch.signal() }

        viewModel.prepareInitialMessageLoad(modelContext: context)
        await fulfillment(of: [prefetchStarted], timeout: 2)
        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        releasePrefetch.signal()

        await viewModel.loadMessages(modelContext: context, usesInitialPrefetch: true)

        XCTAssertEqual(sessionRequests.count, 2)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertTrue(viewModel.messages.contains { $0.content == "After send" })
    }

    @MainActor
    func testPrepareInitialMessageLoadBoundsLargeCachedTranscriptToNewestPage() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        let cachedMessages = (0..<75).map { index in
            ChatMessage(
                role: index.isMultiple(of: 2) ? "user" : "assistant",
                content: "Cached message \(index)",
                timestamp: Double(1_770_000_000 + index),
                messageId: "cached-\(index)"
            )
        }
        try CacheStore.cacheMessages(
            cachedMessages,
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let viewModel = try makeViewModel { request in
            apiTestJSONResponse(Self.initialLoadSessionJSON(content: "Fresh answer"), for: request)
        }

        viewModel.prepareInitialMessageLoad(modelContext: context)

        XCTAssertEqual(viewModel.messages.count, 50)
        XCTAssertEqual(viewModel.messages.first?.content, "Cached message 25")
        XCTAssertEqual(viewModel.messages.last?.content, "Cached message 74")
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertFalse(viewModel.isViewingCachedData)

        await viewModel.loadMessages(modelContext: context, usesInitialPrefetch: true)
    }

    private static func initialLoadSessionJSON(content: String, activeStreamID: String? = nil) -> String {
        let activeStream = activeStreamID.map { #", "active_stream_id": "\#($0)""# } ?? ""
        return """
        {
          "session": {
            "session_id": "session-abc",
            "title": "Planning"\(activeStream),
            "messages": [
              {"role": "assistant", "content": "\(content)", "timestamp": 1770000100, "message_id": "fresh-assistant"}
            ]
          }
        }
        """
    }

    @MainActor
    func testCacheFirstReconcileBumpsScrollTokenForSmoothSettle() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Fresh planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Fresh question",
                    "timestamp": 1770000100,
                    "message_id": "fresh-user"
                  },
                  {
                    "role": "assistant",
                    "content": "Fresh answer",
                    "timestamp": 1770000101,
                    "message_id": "fresh-assistant"
                  }
                ]
              }
            }
            """, for: request)
        }

        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 0)
        await viewModel.loadMessages(modelContext: context)

        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 1)
    }

    @MainActor
    func testCacheFirstRevertPreservesOptimisticSendOnNonCacheableError() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let sessionRequestStarted = expectation(description: "session request started")
        let releaseSessionResponse = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session":
                sessionRequestStarted.fulfill()
                XCTAssertEqual(releaseSessionResponse.wait(timeout: .now() + .seconds(5)), .success)
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 500,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )
                return (try XCTUnwrap(response), Data(#"{"error":"boom"}"#.utf8))
            case "/api/chat/start":
                return try chatStarted()(request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let loadTask = Task { @MainActor in
            await viewModel.loadMessages(modelContext: context)
        }
        defer { releaseSessionResponse.signal() }

        await fulfillment(of: [sessionRequestStarted], timeout: 2)
        let sendTask = Task { @MainActor in
            await viewModel.sendMessage("In-flight question", modelContext: context)
        }
        await waitUntil("the send showed") { viewModel.messages.compactMap(\.content).contains("In-flight question") }
        XCTAssertTrue(viewModel.messages.compactMap(\.content).contains("In-flight question"))

        releaseSessionResponse.signal()
        await loadTask.value
        _ = await sendTask.value

        XCTAssertTrue(
            viewModel.messages.compactMap(\.content).contains("In-flight question"),
            "Optimistic send made during the cache-first window must survive a non-cacheable reload failure"
        )
    }

    @MainActor
    func testNilContextReconnectPreservesInMemoryOptimisticUserMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-preserve-text"),
            "/api/chat/stream/status": jsonReply(
                #"{"active":true,"stream_id":"stream-preserve-text"}"#),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "active_stream_id": "stream-preserve-text",
                "messages": [
                  {
                    "role": "user",
                    "content": "Earlier question",
                    "message_id": "earlier-user"
                  },
                  {
                    "role": "assistant",
                    "content": "Earlier answer",
                    "message_id": "earlier-assistant"
                  }
                ]
              }
            }
            """),
        ]))

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "queue")),
            args: "Keep working"
        )
        XCTAssertEqual(result, .executed(message: nil))
        let optimisticID = try XCTUnwrap(viewModel.messages.last?.messageId)
        XCTAssertTrue(optimisticID.hasPrefix("local-"))

        viewModel.suspendStreamForBackground()
        await viewModel.reconnectStreamIfNeeded()

        XCTAssertEqual(
            viewModel.messages.compactMap(\.content),
            ["Earlier question", "Earlier answer", "Keep working"]
        )
        XCTAssertEqual(viewModel.messages.last?.messageId, optimisticID)
    }

    @MainActor
    func testLateContextJoinPreservesNilContextReconnectMessageAndCachesIt() async throws {
        let context = try makeContext()
        let sessionRequestStarted = expectation(description: "nil-context session reload started")
        let releaseSessionResponse = DispatchSemaphore(value: 0)
        let sessionLoadCount = LockedCounter()
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-late-context"),
            "/api/chat/stream/status": jsonReply(
                #"{"active":true,"stream_id":"stream-late-context"}"#),
            "/api/session": { request in
                if sessionLoadCount.increment() == 1 {
                    sessionRequestStarted.fulfill()
                    XCTAssertEqual(releaseSessionResponse.wait(timeout: .now() + .seconds(5)), .success)
                }
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "active_stream_id": "stream-late-context",
                    "messages": [
                      {
                        "role": "assistant",
                        "content": "Earlier answer",
                        "message_id": "earlier-assistant"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "queue")),
            args: "Keep working"
        )
        XCTAssertEqual(result, .executed(message: nil))
        let optimisticID = try XCTUnwrap(viewModel.messages.last?.messageId)

        viewModel.suspendStreamForBackground()
        let nilContextReconnect = Task { @MainActor in
            await viewModel.reconnectStreamIfNeeded()
        }
        defer { releaseSessionResponse.signal() }
        await fulfillment(of: [sessionRequestStarted], timeout: 2)

        let contextReconnect = Task { @MainActor in
            await viewModel.reconnectStreamIfNeeded(modelContext: context)
        }
        await drainMainActor()
        releaseSessionResponse.signal()
        await nilContextReconnect.value
        await contextReconnect.value

        XCTAssertEqual(sessionLoadCount.count, 2)
        XCTAssertEqual(viewModel.messages.filter { $0.messageId == optimisticID }.count, 1)
        XCTAssertEqual(
            try CacheStore.cachedMessages(
                serverURL: URL(string: "https://example.test")!,
                sessionID: "session-abc",
                in: context
            ).filter { $0.messageId == optimisticID }.count,
            1
        )
    }

    @MainActor
    func testNilContextReconnectDoesNotDuplicateServerEquivalentOptimisticMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-dedupe-text"),
            "/api/chat/stream/status": jsonReply(
                #"{"active":true,"stream_id":"stream-dedupe-text"}"#),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "active_stream_id": "stream-dedupe-text",
                "messages": [
                  {
                    "role": "user",
                    "content": "Keep working",
                    "message_id": "server-user"
                  }
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        viewModel.suspendStreamForBackground()
        await viewModel.reconnectStreamIfNeeded()

        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" }.count, 1)
        XCTAssertEqual(viewModel.messages.first?.messageId, "server-user")
    }

    @MainActor
    func testNilContextReconnectDoesNotMistakeOlderRepeatedPromptForConfirmation() async throws {
        let streamClient = SpySSEStreamingClient()
        var sessionLoadCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-repeated-prompt"),
            "/api/chat/stream/status": jsonReply(
                #"{"active":true,"stream_id":"stream-repeated-prompt"}"#),
            "/api/session": { request in
                sessionLoadCount += 1
                let activeStreamField = sessionLoadCount == 1
                    ? ""
                    : #","active_stream_id":"stream-repeated-prompt""#
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc"\(activeStreamField),
                    "messages": [
                      {
                        "role": "user",
                        "content": "Repeat",
                        "message_id": "older-user"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        await viewModel.loadMessages()
        let didStart = await viewModel.sendMessage("Repeat")
        XCTAssertTrue(didStart)

        viewModel.suspendStreamForBackground()
        await viewModel.reconnectStreamIfNeeded()

        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" }.count, 2)
        XCTAssertEqual(viewModel.messages.first?.messageId, "older-user")
        XCTAssertTrue(viewModel.messages.last?.messageId?.hasPrefix("local-") == true)
    }

    @MainActor
    func testInFlightReloadDoesNotCarryOptimisticMessageIntoSuccessorRun() async throws {
        let sessionRequestStarted = expectation(description: "old-run session reload started")
        let releaseSessionResponse = DispatchSemaphore(value: 0)
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-old"),
            "/api/session": { request in
                sessionRequestStarted.fulfill()
                XCTAssertEqual(releaseSessionResponse.wait(timeout: .now() + .seconds(5)), .success)
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "active_stream_id": "stream-new",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Successor message",
                        "message_id": "successor-server-user"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let oldResult = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "queue")),
            args: "Old optimistic message"
        )
        XCTAssertEqual(oldResult, .executed(message: nil))
        let oldOptimisticID = try XCTUnwrap(viewModel.messages.last?.messageId)

        let loadTask = Task { @MainActor in
            await viewModel.loadMessages()
        }
        defer { releaseSessionResponse.signal() }
        await fulfillment(of: [sessionRequestStarted], timeout: 2)

        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)

        releaseSessionResponse.signal()
        await loadTask.value

        XCTAssertEqual(viewModel.activeStreamID, "stream-new")
        XCTAssertFalse(viewModel.messages.contains { $0.messageId == oldOptimisticID })
        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" }.map(\.messageId), ["successor-server-user"])
    }

    @MainActor
    func testOrdinaryInactiveReloadDoesNotResurrectObsoleteOptimisticMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(stream: "stream-finished"),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {
                    "role": "user",
                    "content": "Server transcript",
                    "message_id": "server-user"
                  }
                ]
              }
            }
            """),
        ]))

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "queue")),
            args: "Obsolete optimistic message"
        )
        XCTAssertEqual(result, .executed(message: nil))
        let obsoleteOptimisticID = try XCTUnwrap(viewModel.messages.last?.messageId)

        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)
        await viewModel.loadMessages()

        XCTAssertFalse(viewModel.messages.contains { $0.messageId == obsoleteOptimisticID })
        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" }.map(\.messageId), ["server-user"])
    }

    @MainActor
    func testNilContextReconnectDeduplicatesServerEquivalentAttachmentMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": jsonReply("""
            {
              "filename": "photo.png",
              "path": "/tmp/workspace/photo.png",
              "size": 4,
              "mime": "image/png",
              "is_image": true
            }
            """),
            "/api/chat/start": chatStarted(stream: "stream-dedupe-attachment"),
            "/api/chat/stream/status": jsonReply(
                #"{"active":true,"stream_id":"stream-dedupe-attachment"}"#),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "active_stream_id": "stream-dedupe-attachment",
                "messages": [
                  {
                    "role": "user",
                    "content": "Summarize it\\n\\n[Attached files: /tmp/workspace/photo.png]",
                    "message_id": "server-attachment-user"
                  }
                ]
              }
            }
            """),
        ]))

        await viewModel.uploadAttachment(data: Data("test".utf8), filename: "photo.png")
        let didStart = await viewModel.sendMessage("Summarize it")
        XCTAssertTrue(didStart)

        viewModel.suspendStreamForBackground()
        await viewModel.reconnectStreamIfNeeded()

        XCTAssertEqual(viewModel.messages.filter { $0.role == "user" }.count, 1)
        XCTAssertEqual(viewModel.messages.first?.messageId, "server-attachment-user")
        XCTAssertEqual(viewModel.messages.first?.attachments?.map(\.identityKey), ["photo.png"])
    }

    @MainActor
    func testReloadDoesNotDuplicateCachedOptimisticAttachmentMessageWhenServerReturnsIt() async throws {
        let context = try makeContext()
        let serverURL = URL(string: "https://example.test")!
        try CacheStore.cacheMessages(
            [
                ChatMessage(
                    role: "user",
                    content: "Summarize it",
                    timestamp: 1_770_000_000,
                    messageId: "local-attachment",
                    attachments: [
                        MessageAttachment(
                            name: "photo.png",
                            path: "/tmp/workspace/photo.png",
                            mime: "image/png",
                            size: 4,
                            isImage: true
                        )
                    ]
                )
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let reopenedViewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {
                    "role": "user",
                    "content": "Summarize it\\n\\n[Attached files: /tmp/workspace/photo.png]",
                    "timestamp": 1770000001,
                    "message_id": "user-1"
                  },
                  {
                    "role": "assistant",
                    "content": "Recovered transcript.",
                    "timestamp": 1770000100,
                    "message_id": "assistant-1"
                  }
                ]
              }
            }
            """, for: request)
        }

        await reopenedViewModel.loadMessages(modelContext: context)

        XCTAssertEqual(reopenedViewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(reopenedViewModel.messages.first?.messageId, "user-1")
        XCTAssertEqual(reopenedViewModel.messages.filter { $0.role == "user" }.count, 1)
    }

    @MainActor
    func testSendMessageRollsBackOptimisticMessageWhenStartThrows() async throws {
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/upload":
                return apiTestJSONResponse("""
                {
                  "filename": "photo.png",
                  "path": "/tmp/workspace/photo.png",
                  "size": 4,
                  "mime": "image/png",
                  "is_image": true
                }
                """, for: request)
            case "/api/chat/start":
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 500,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )
                return (try XCTUnwrap(response), Data(#"{"error":"server unavailable"}"#.utf8))
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.uploadAttachment(
            data: Data([0x00, 0x01, 0x02, 0x03]),
            filename: "photo.png",
            previewData: Data([0x99])
        )

        let didStart = await viewModel.sendMessage("Summarize it")

        XCTAssertFalse(didStart)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertTrue(viewModel.localAttachmentPreviews.isEmpty)
        XCTAssertEqual(viewModel.pendingAttachments.count, 1)
        XCTAssertNotNil(viewModel.lastError)
        XCTAssertNotNil(viewModel.sendErrorMessage)
    }

    @MainActor
    func testTransportErrorChecksStatusAndReattachesWhenStreamIsActive() async throws {
        let streamClient = SpySSEStreamingClient()
        let statusChecked = expectation(description: "stream status checked")
        statusChecked.assertForOverFulfill = false
        let reloaded = expectation(description: "messages reloaded")
        reloaded.assertForOverFulfill = false
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                statusChecked.fulfill()
                return apiTestJSONResponse("""
                {
                  "active": true,
                  "stream_id": "stream-123"
                }
                """, for: request)
            },
            "/api/session": { request in
                reloaded.fulfill()
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "active_stream_id": "stream-123",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.startedURLs.count, 1)

        streamClient.emit(.transportError("The network connection was lost."))
        await fulfillment(of: [statusChecked, reloaded], timeout: 5)
        await waitUntil("the stream reattached") { streamClient.startedURLs.count == 2 }

        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
        XCTAssertEqual(streamClient.startedURLs.last?.path, "/api/chat/stream")
    }

    @MainActor
    func testReconnectAfterBackgroundRefreshesTranscriptBeforeReattachingActiveStream() async throws {
        let streamClient = SpySSEStreamingClient()
        var didRequestStatus = false
        var didReloadMessages = false
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                didRequestStatus = true
                return apiTestJSONResponse("""
                {
                  "active": true,
                  "stream_id": "stream-123"
                }
                """, for: request)
            },
            "/api/session": { request in
                didReloadMessages = true
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "active_stream_id": "stream-123",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "message_id": "user-1"
                      },
                      {
                        "role": "assistant",
                        "content": "First middle ",
                        "timestamp": 1770000101,
                        "message_id": "assistant-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First "])

        viewModel.suspendStreamForBackground()
        await viewModel.reconnectStreamIfNeeded()
        streamClient.emit(.token("last."))

        XCTAssertTrue(didRequestStatus)
        XCTAssertTrue(didReloadMessages)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First middle last."])
        XCTAssertEqual(viewModel.messages.filter { $0.role == "assistant" }.count, 1)
    }

    @MainActor
    func testStaleActiveStreamShowsCheckingStateAndPollsStatus() async throws {
        let streamClient = SpySSEStreamingClient()
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123"
            }
            """),
        ], onRequest: { request in requestPaths.append(request.url?.path ?? "") }))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(requestPaths, ["/api/chat/start", "/api/chat/stream/status"])
    }

    @MainActor
    func testStaleActiveStreamKeepsLiveReasoningVisibleWhileChecking() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123"
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Think through the plan")
        XCTAssertTrue(didStart)
        streamClient.emit(.reasoning("I need to inspect the workspace first."))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
        XCTAssertEqual(viewModel.liveReasoningText, "I need to inspect the workspace first.")
        XCTAssertNotNil(viewModel.streamingAssistantMessageID)
        XCTAssertEqual(viewModel.messages.compactMap(\.role), ["user", "assistant"])
    }

    @MainActor
    func testStaleActiveStreamRefreshesCompletedTranscriptAndClearsActiveStream() async throws {
        let streamClient = SpySSEStreamingClient()
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": false,
              "stream_id": "stream-123"
            }
            """),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {
                    "role": "user",
                    "content": "Keep working",
                    "timestamp": 1770000100,
                    "message_id": "user-1"
                  },
                  {
                    "role": "assistant",
                    "content": "Recovered full answer.",
                    "timestamp": 1770000101,
                    "message_id": "assistant-1"
                  }
                ]
              }
            }
            """),
        ], onRequest: { request in requestPaths.append(request.url?.path ?? "") }))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("Partial "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "Recovered full answer."])
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(requestPaths, ["/api/chat/start", "/api/chat/stream/status", "/api/session"])
    }

    @MainActor
    func testStaleActiveStreamInactiveWithoutFinalAssistantStopsChecking() async throws {
        let streamClient = SpySSEStreamingClient()
        let liveActivityManager = SpyChatLiveActivityManager()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            liveActivityManager: liveActivityManager,
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/chat/stream/status": jsonReply("""
                {
                  "active": false,
                  "stream_id": "stream-123"
                }
                """),
                "/api/session": jsonReply("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      }
                    ]
                  }
                }
                """),
            ])
        )

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("Partial "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(liveActivityManager.ends, [
            SpyChatLiveActivityManager.End(
                status: .failed,
                activity: "Response failed",
                errorSummary: nil
            )
        ])
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "Partial "])
    }

    @MainActor
    func testStaleActiveStreamReconnectsWithReplayAndSkipsDuplicateTokens() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "), lastEventID: "stream-123:1")

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
        let replayURL = try XCTUnwrap(streamClient.startedURLs.last)
        let queryItems = URLComponents(url: replayURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["replay"], "1")
        XCTAssertEqual(query["after_seq"], "1")

        streamClient.emit(.token("First "), lastEventID: "stream-123:1")
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First "])

        streamClient.emit(.token("answer."), lastEventID: "stream-123:2")

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First answer."])
        XCTAssertEqual(viewModel.messages.filter { $0.role == "assistant" }.count, 1)
    }

    @MainActor
    func testStaleActiveStreamStatusErrorOnlyReconnectsAfterForceThreshold() async throws {
        let streamClient = SpySSEStreamingClient()
        var statusRequestCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                statusRequestCount += 1
                throw URLError(.timedOut)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertEqual(statusRequestCount, 1)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(streamClient.stopCount, 0)

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))

        XCTAssertEqual(statusRequestCount, 2)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
        let replayURL = try XCTUnwrap(streamClient.startedURLs.last)
        let queryItems = URLComponents(url: replayURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["replay"], "1")
        XCTAssertEqual(query["after_seq"], "0")
    }

    @MainActor
    func testStaleActiveStreamStatusPollHonorsCooldown() async throws {
        let streamClient = SpySSEStreamingClient()
        var statusRequestCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                statusRequestCount += 1
                return apiTestJSONResponse("""
                {
                  "active": true,
                  "stream_id": "stream-123"
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))

        let firstPollDate = Date().addingTimeInterval(12.5)
        await viewModel.recoverStaleActiveStreamIfNeeded(now: firstPollDate)
        await viewModel.recoverStaleActiveStreamIfNeeded(now: firstPollDate.addingTimeInterval(2))
        await viewModel.recoverStaleActiveStreamIfNeeded(now: firstPollDate.addingTimeInterval(5))

        XCTAssertEqual(statusRequestCount, 2)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
    }

    @MainActor
    func testStaleActiveStreamDoesNotForceReconnectPlainSlowStreamAtTenSeconds() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(10))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.stopCount, 0)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testStaleActiveStreamReplayDeduplicatesMultiTokenPrefix() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))
        streamClient.emit(.token("middle "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))

        streamClient.emit(.token("First "))
        streamClient.emit(.token("middle "))
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First middle "])

        streamClient.emit(.token("last."))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First middle last."])
    }

    @MainActor
    func testStaleActiveStreamReplayDedupSurvivesLoadOlderMessages() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": { request in
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                if query["msg_before"] == "2" {
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "messages": [
                          {"role": "user", "content": "Old question", "timestamp": 1, "message_id": "u-0"},
                          {"role": "assistant", "content": "Old answer", "timestamp": 2, "message_id": "a-1"},
                          {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"}
                        ],
                        "_messages_truncated": false,
                        "_messages_offset": 0
                      }
                    }
                    """, for: request)
                }
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            },
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        await viewModel.loadMessages()
        XCTAssertTrue(viewModel.hasOlderMessages)

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))
        streamClient.emit(.token("middle "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))

        streamClient.emit(.token("First "))

        let didLoadOlder = await viewModel.loadOlderMessages()
        XCTAssertTrue(didLoadOlder)

        streamClient.emit(.token("middle "))
        streamClient.emit(.token("last."))

        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Old question",
            "Old answer",
            "Recent question",
            "Keep working",
            "First middle last."
        ])
    }

    @MainActor
    func testStaleActiveStreamReplayDeduplicatesStridingOverlap() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First middle "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        streamClient.emit(.token("middle last."))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First middle last."])
    }

    @MainActor
    func testStaleActiveStreamReplayDuplicateOnlyConnectionCanRecoverAgain() async throws {
        let streamClient = SpySSEStreamingClient()
        var statusRequestCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                statusRequestCount += 1
                return apiTestJSONResponse("""
                {
                  "active": true,
                  "stream_id": "stream-123",
                  "replay_available": true
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        streamClient.emit(.token("First "))

        XCTAssertEqual(statusRequestCount, 1)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First "])

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertEqual(statusRequestCount, 2)
        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
    }

    @MainActor
    func testStaleActiveStreamReplayDedupFallbackDoesNotSuppressNextNewToken() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("First middle "))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        streamClient.emit(.token("middle "))
        streamClient.emit(.token("First "))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "First middle First "])
    }

    @MainActor
    func testStaleActiveStreamReplayDeduplicatesInterimAssistant() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.interimAssistant(InterimAssistantStreamEvent(text: "Draft answer.")))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        streamClient.emit(.interimAssistant(InterimAssistantStreamEvent(text: "Draft answer.")))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Keep working", "Draft answer."])
    }

    @MainActor
    func testStaleActiveStreamReplayDeduplicatesReasoningAndCompletedToolEvents() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))
        let startedTool = ToolStreamEvent(
            eventType: "tool.started",
            name: "run_command",
            preview: "Running tests",
            args: ["cmd": .string("xcodebuild test")],
            duration: nil,
            isError: nil
        )
        let completedTool = ToolStreamEvent(
            eventType: "tool.completed",
            name: "run_command",
            preview: "Passed tests",
            args: ["cmd": .string("xcodebuild test")],
            duration: 1.5,
            isError: false
        )

        let didStart = await viewModel.sendMessage("Inspect logs")
        XCTAssertTrue(didStart)
        streamClient.emit(.reasoning("Plan."))
        streamClient.emit(.toolStarted(startedTool))
        streamClient.emit(.toolCompleted(completedTool))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))
        streamClient.emit(.reasoning("Plan."))
        streamClient.emit(.toolStarted(startedTool))
        streamClient.emit(.toolCompleted(completedTool))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.liveReasoningText, "Plan.")
        XCTAssertEqual(viewModel.liveToolCalls.count, 1)
        XCTAssertEqual(viewModel.liveToolCalls.first?.name, "run_command")
        XCTAssertEqual(viewModel.liveToolCalls.first?.preview, "Passed tests")
        XCTAssertEqual(viewModel.liveToolCalls.first?.isCompleted, true)
    }

    @MainActor
    func testReplayCompletesSecondSameNameToolByStableID() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Run both checks")
        XCTAssertTrue(didStart)

        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "run_command",
            preview: "Running first check",
            args: ["cmd": .string("swift test")],
            duration: nil,
            isError: nil,
            stableID: "call-first"
        )))
        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool.completed",
            name: "run_command",
            preview: "First check passed",
            args: ["cmd": .string("swift test")],
            duration: 0.5,
            isError: false,
            stableID: "call-first"
        )))
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "run_command",
            preview: "Running second check",
            args: ["cmd": .string("swift test")],
            duration: nil,
            isError: nil,
            stableID: "call-second"
        )))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(20))

        streamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool.completed",
            name: "run_command",
            preview: "Second check passed",
            args: ["cmd": .string("swift test")],
            duration: 0.75,
            isError: false,
            stableID: "call-second"
        )))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .idle)
        XCTAssertEqual(viewModel.liveToolCalls.count, 2)
        XCTAssertEqual(viewModel.liveToolCalls.map(\.id), ["call-first", "call-second"])
        XCTAssertEqual(viewModel.liveToolCalls.map(\.preview), ["First check passed", "Second check passed"])
        XCTAssertEqual(viewModel.liveToolCalls.map(\.isCompleted), [true, true])
    }

    @MainActor
    func testStaleActiveStreamDoesNotForceReconnectDuringRunningToolAtNormalThreshold() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Inspect logs")
        XCTAssertTrue(didStart)
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "run_command",
            preview: "Running tests",
            args: ["cmd": .string("xcodebuild test")],
            duration: nil,
            isError: nil
        )))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(13))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .checking)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.stopCount, 0)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertEqual(viewModel.liveToolCalls.count, 1)
        XCTAssertEqual(viewModel.liveToolCalls.first?.isCompleted, false)
    }

    @MainActor
    func testStaleActiveStreamForceReconnectsRunningToolAfterToolThreshold() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": jsonReply("""
            {
              "active": true,
              "stream_id": "stream-123",
              "replay_available": true
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Inspect logs")
        XCTAssertTrue(didStart)
        streamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "run_command",
            preview: "Running tests",
            args: ["cmd": .string("xcodebuild test")],
            duration: nil,
            isError: nil
        )))

        await viewModel.recoverStaleActiveStreamIfNeeded(now: Date().addingTimeInterval(26))

        XCTAssertEqual(viewModel.activeStreamRecoveryState, .reconnecting)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(streamClient.stopCount, 1)
        XCTAssertEqual(streamClient.startedURLs.count, 2)
    }

    @MainActor
    func testReopeningActiveStreamRestoresLiveSnapshotBeforeBufferedTailArrives() async throws {
        let originalStreamClient = SpySSEStreamingClient()
        let originalViewModel = try makeViewModel(streamClient: originalStreamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didStart = await originalViewModel.sendMessage("Tell me a tiger story")
        XCTAssertTrue(didStart)

        originalStreamClient.emit(.reasoning("Planning the tiger story."))
        originalStreamClient.emit(.toolStarted(ToolStreamEvent(
            eventType: "tool.started",
            name: "read_file",
            preview: "Reading jungle notes",
            args: ["path": .string("notes.md")],
            duration: nil,
            isError: nil
        )))
        originalStreamClient.emit(.toolCompleted(ToolStreamEvent(
            eventType: "tool.completed",
            name: "read_file",
            preview: "Read jungle notes",
            args: ["path": .string("notes.md")],
            duration: 0.15,
            isError: false
        )))
        originalStreamClient.emit(
            .token("Once Raj reached the river. "),
            lastEventID: "stream-123:4"
        )

        originalViewModel.suspendStreamForNavigation()

        XCTAssertEqual(originalStreamClient.stopCount, 1)

        let reopenedStreamClient = SpySSEStreamingClient()
        var didRequestStatus = false
        var sessionReloadCount = 0
        let reopenedViewModel = try makeViewModel(streamClient: reopenedStreamClient, handler: routes([
            "/api/session": { request in
                sessionReloadCount += 1
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Tiger Story",
                    "active_stream_id": "stream-123",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Tell me a tiger story",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
            "/api/chat/stream/status": { request in
                didRequestStatus = true
                return apiTestJSONResponse("""
                {
                  "active": true,
                  "stream_id": "stream-123",
                  "replay_available": true
                }
                """, for: request)
            },
        ]))

        await reopenedViewModel.loadMessages()
        await reopenedViewModel.reconnectStreamIfNeeded()

        XCTAssertTrue(didRequestStatus)
        XCTAssertEqual(sessionReloadCount, 2)
        XCTAssertEqual(reopenedStreamClient.startedURLs.count, 1)
        let reconnectURL = try XCTUnwrap(reopenedStreamClient.startedURLs.last)
        let reconnectQueryItems = URLComponents(url: reconnectURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(reconnectQueryItems.first(where: { $0.name == "replay" })?.value, "1")
        XCTAssertEqual(reconnectQueryItems.first(where: { $0.name == "after_seq" })?.value, "4")
        XCTAssertEqual(reopenedViewModel.activeStreamID, "stream-123")
        XCTAssertEqual(reopenedViewModel.liveReasoningText, "Planning the tiger story.")
        XCTAssertEqual(reopenedViewModel.liveActivitySegments, originalViewModel.liveActivitySegments,
                       "snapshot restoration preserves the activity ranges and their stable identities")
        XCTAssertEqual(reopenedViewModel.liveActivitySegments.map(\.kind), [.reasoning, .tools])
        XCTAssertEqual(reopenedViewModel.liveToolCalls.count, 1)
        XCTAssertEqual(reopenedViewModel.liveToolCalls.first?.name, "read_file")
        XCTAssertEqual(reopenedViewModel.liveToolCalls.first?.isCompleted, true)
        XCTAssertEqual(reopenedViewModel.messages.compactMap(\.role), ["user", "assistant"])
        XCTAssertEqual(reopenedViewModel.messages.last?.content, "Once Raj reached the river. ")

        reopenedStreamClient.emit(.token("The snare broke."))

        XCTAssertEqual(
            reopenedViewModel.messages.compactMap(\.content),
            ["Tell me a tiger story", "Once Raj reached the river. The snare broke."]
        )
        XCTAssertEqual(reopenedViewModel.messages.filter { $0.role == "assistant" }.count, 1)
    }

    @MainActor
    func testComposerConfigurationUsesSessionProfileDefaultBeforeSending() async throws {
        let openRouterModel = "deepseek/deepseek-chat-v3-0324:free"
        let streamClient = SpySSEStreamingClient()
        let requestPaths = LockedStrings()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(model: nil, modelProvider: nil, profile: "work"),
            handler: routes([
                "/api/profiles": jsonReply("""
                {
                  "active": "default",
                  "profiles": [
                    {"name": "default", "model": "gpt-5.4", "provider": "openai", "is_default": true},
                    {"name": "work", "model": "\(openRouterModel)", "provider": "openrouter"}
                  ]
                }
                """),
                "/api/profile/switch": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["name"] as? String, "work")
                    return apiTestJSONResponse("""
                    {
                      "active": "work",
                      "default_model": "\(openRouterModel)",
                      "default_workspace": "/tmp/workspace",
                      "profiles": [
                        {"name": "default", "model": "gpt-5.4", "provider": "openai", "is_default": true},
                        {"name": "work", "model": "\(openRouterModel)", "provider": "openrouter", "is_active": true}
                      ]
                    }
                    """, for: request)
                },
                "/api/models": jsonReply("""
                {
                  "default_model": "\(openRouterModel)",
                  "active_provider": "openrouter",
                  "groups": [
                    {
                      "name": "OpenRouter",
                      "provider_id": "openrouter",
                      "models": [
                        {"id": "\(openRouterModel)", "name": "DeepSeek Chat v3 Free"}
                      ]
                    }
                  ]
                }
                """),
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
                "/api/workspaces": jsonReply(#"{"workspaces": [{"path": "/tmp/workspace"}], "last": "/tmp/workspace"}"#),
                "/api/commands": jsonReply(#"{"commands": []}"#),
                "/api/chat/start": chatStarted(stream: "stream-profile") { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    XCTAssertEqual(body["model"] as? String, openRouterModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openrouter")
                    XCTAssertEqual(body["profile"] as? String, "work")
                    XCTAssertNil(body["explicit_model_pick"])
                },
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        await viewModel.loadComposerConfiguration()
        XCTAssertEqual(viewModel.selectedModelID, openRouterModel)
        XCTAssertEqual(viewModel.selectedProfileTitle, "work")

        let didStart = await viewModel.sendMessage("Use the profile default")

        XCTAssertTrue(didStart)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
        XCTAssertTrue(requestPaths.values.contains("/api/profile/switch"))
    }

    @MainActor
    func testSessionModelOverrideSurvivesProfileDefaultLoad() async throws {
        let openRouterDefault = "deepseek/deepseek-chat-v3-0324:free"
        let sessionModel = "@openai:gpt-5.5"
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(model: sessionModel, modelProvider: "openai", profile: "work"),
            handler: routes([
                "/api/profiles": jsonReply("""
                {
                  "active": "work",
                  "profiles": [
                    {"name": "work", "model": "\(openRouterDefault)", "provider": "openrouter", "is_active": true}
                  ]
                }
                """),
                "/api/models": jsonReply("""
                {
                  "default_model": "\(openRouterDefault)",
                  "active_provider": "openrouter",
                  "groups": [
                    {
                      "name": "OpenRouter",
                      "provider_id": "openrouter",
                      "models": [
                        {"id": "\(openRouterDefault)", "name": "DeepSeek Chat v3 Free"}
                      ]
                    },
                    {
                      "name": "OpenAI",
                      "provider_id": "openai",
                      "models": [
                        {"id": "\(sessionModel)", "name": "GPT 5.5"}
                      ]
                    }
                  ]
                }
                """),
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
                "/api/workspaces": jsonReply(#"{"workspaces": [{"path": "/tmp/workspace"}], "last": "/tmp/workspace"}"#),
                "/api/commands": jsonReply(#"{"commands": []}"#),
                "/api/chat/start": chatStarted(stream: "stream-override") { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["model"] as? String, sessionModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openai")
                    XCTAssertEqual(body["profile"] as? String, "work")
                    XCTAssertNil(body["explicit_model_pick"])
                },
                "/api/default-model": { request in
                    XCTFail("Session-scoped chat model overrides must not save profile defaults.")
                    throw URLError(.badURL)
                },
            ])
        )

        await viewModel.loadComposerConfiguration()
        XCTAssertEqual(viewModel.selectedModelID, sessionModel)

        let didStart = await viewModel.sendMessage("Keep the session override")

        XCTAssertTrue(didStart)
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testComposerConfigurationReloadDoesNotOverwriteConcurrentWorkspaceSelection() async throws {
        let initialWorkspace = "/tmp/workspace"
        let selectedWorkspace = "/tmp/selected-workspace"
        let firstProfilesStarted = expectation(description: "first profiles request started")
        let releaseFirstProfiles = DispatchSemaphore(value: 0)
        let profileRequests = LockedCounter()
        var didReleaseFirstProfiles = false
        func releaseProfilesIfNeeded() {
            guard !didReleaseFirstProfiles else { return }
            didReleaseFirstProfiles = true
            releaseFirstProfiles.signal()
        }

        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work"),
            handler: routes([
                "/api/profiles": { request in
                    let requestCount = profileRequests.increment()
                    if requestCount == 1 {
                        firstProfilesStarted.fulfill()
                        XCTAssertEqual(releaseFirstProfiles.wait(timeout: .now() + .seconds(5)), .success)
                    }

                    return apiTestJSONResponse("""
                    {
                      "active": "work",
                      "profiles": [
                        {"name": "work", "model": "gpt-5.4", "provider": "openai", "is_active": true}
                      ]
                    }
                    """, for: request)
                },
                "/api/session/update": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    XCTAssertEqual(body["workspace"] as? String, selectedWorkspace)
                    XCTAssertEqual(body["model"] as? String, "gpt-5.4")
                    XCTAssertEqual(body["model_provider"] as? String, "openai")

                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "workspace": "\(selectedWorkspace)",
                        "model": "gpt-5.4",
                        "model_provider": "openai",
                        "profile": "work"
                      }
                    }
                    """, for: request)
                },
                "/api/models": jsonReply("""
                {
                  "default_model": "gpt-5.4",
                  "active_provider": "openai",
                  "groups": [
                    {
                      "name": "OpenAI",
                      "provider_id": "openai",
                      "models": [
                        {"id": "gpt-5.4", "name": "GPT 5.4"}
                      ]
                    }
                  ]
                }
                """),
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
                "/api/workspaces": { request in
                    return apiTestJSONResponse("""
                    {
                      "workspaces": [
                        {"path": "\(initialWorkspace)"},
                        {"path": "\(selectedWorkspace)"}
                      ],
                      "last": "\(initialWorkspace)"
                    }
                    """, for: request)
                },
                "/api/commands": jsonReply(#"{"commands": []}"#),
            ])
        )

        let loadTask = Task { @MainActor in
            await viewModel.loadComposerConfiguration()
        }
        await fulfillment(of: [firstProfilesStarted], timeout: 5)
        defer { releaseProfilesIfNeeded() }

        let selectWorkspaceTask = Task { @MainActor in
            await viewModel.selectWorkspacePath(selectedWorkspace)
        }
        await waitUntil("the picked workspace showed") { viewModel.selectedWorkspacePath == selectedWorkspace }
        releaseProfilesIfNeeded()

        let didSelectWorkspace = await selectWorkspaceTask.value
        await loadTask.value

        XCTAssertTrue(didSelectWorkspace)
        XCTAssertEqual(viewModel.selectedWorkspacePath, selectedWorkspace)
        XCTAssertEqual(viewModel.selectedModelID, "gpt-5.4")
        XCTAssertEqual(viewModel.selectedModelProviderID, "openai")
        XCTAssertEqual(profileRequests.count, 2)
        XCTAssertNil(viewModel.composerConfigurationErrorMessage)
    }

    @MainActor
    func testDraftSettingsRestoreDoesNotOverwriteANewerComposerInteraction() async throws {
        var requestCount = 0
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work")
        ) { request in
            requestCount += 1
            XCTFail("A fenced restore must not call \(request.url?.path ?? "nil").")
            throw URLError(.badURL)
        }
        let expectedGeneration = viewModel.composerConfigurationInteractionGeneration
        viewModel.markComposerConfigurationInteraction()

        await viewModel.restoreDraftSettings(
            ChatDraftSettings(
                modelID: "claude-sonnet-4",
                modelProviderID: "anthropic",
                workspacePath: "/tmp/saved"
            ),
            expectedInteractionGeneration: expectedGeneration
        )

        XCTAssertEqual(viewModel.selectedModelID, "gpt-5.4")
        XCTAssertEqual(viewModel.selectedModelProviderID, "openai")
        XCTAssertEqual(viewModel.selectedWorkspacePath, "/tmp/workspace")
        XCTAssertEqual(requestCount, 0)
    }

    @MainActor
    func testDraftSettingsRestoreStopsWhenSavedProfileSwitchFails() async throws {
        let requestPaths = LockedStrings()
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work")
        ) { request in
            let path = request.url?.path ?? ""
            requestPaths.append(path)
            switch path {
            case "/api/profiles":
                return apiTestJSONResponse("""
                {
                  "active": "work",
                  "profiles": [
                    {"name": "work", "model": "gpt-5.4", "provider": "openai", "is_active": true},
                    {"name": "saved", "model": "claude-sonnet-4", "provider": "anthropic"}
                  ]
                }
                """, for: request)
            case "/api/models":
                return apiTestJSONResponse("""
                {
                  "groups": [
                    {
                      "name": "Anthropic",
                      "provider_id": "anthropic",
                      "models": [{"id": "claude-sonnet-4", "name": "Claude Sonnet 4"}]
                    }
                  ]
                }
                """, for: request)
            case "/api/reasoning":
                return apiTestJSONResponse(#"{"reasoning_effort":"medium","supported_efforts":["medium","high"]}"#, for: request)
            case "/api/workspaces":
                return apiTestJSONResponse(#"{"workspaces":[{"path":"/tmp/workspace"},{"path":"/tmp/saved"}]}"#, for: request)
            case "/api/commands":
                return apiTestJSONResponse(#"{"commands":[]}"#, for: request)
            case "/api/profile/switch":
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 500,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(#"{"error":"profile unavailable"}"#.utf8))
            case "/api/session/update":
                XCTFail("Dependent model or workspace settings must not apply after profile failure.")
                throw URLError(.badURL)
            default:
                XCTFail("Unexpected request path: \(path)")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadComposerConfiguration()
        let expectedGeneration = viewModel.composerConfigurationInteractionGeneration
        await viewModel.restoreDraftSettings(
            ChatDraftSettings(
                modelID: "claude-sonnet-4",
                modelProviderID: "anthropic",
                reasoningEffort: "high",
                profileName: "saved",
                workspacePath: "/tmp/saved"
            ),
            expectedInteractionGeneration: expectedGeneration
        )

        XCTAssertEqual(viewModel.selectedProfileName, "work")
        XCTAssertEqual(viewModel.selectedModelID, "gpt-5.4")
        XCTAssertEqual(viewModel.selectedWorkspacePath, "/tmp/workspace")
        XCTAssertEqual(requestPaths.values.last, "/api/profile/switch")
        XCTAssertFalse(requestPaths.values.contains("/api/session/update"))
    }

    @MainActor
    func testSelectingComposerModelUpdatesOnlyTheSessionAndCarriesProviderOnSend() async throws {
        let openRouterModel = "deepseek/deepseek-chat-v3-0324:free"
        let defaults = try makeEphemeralUserDefaults()
        let streamClient = SpySSEStreamingClient()
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: nil, profile: "work"),
            userDefaults: defaults,
            handler: routes([
                "/api/session/update": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    XCTAssertEqual(body["workspace"] as? String, "/tmp/workspace")
                    XCTAssertEqual(body["model"] as? String, openRouterModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openrouter")
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "workspace": "/tmp/workspace",
                        "model": "\(openRouterModel)",
                        "model_provider": "openrouter",
                        "profile": "work"
                      }
                    }
                    """, for: request)
                },
                "/api/chat/start": chatStarted(stream: "stream-selected") { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["model"] as? String, openRouterModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openrouter")
                    XCTAssertEqual(body["profile"] as? String, "work")
                    XCTAssertEqual(body["explicit_model_pick"] as? Bool, true)
                },
                "/api/default-model": { request in
                    XCTFail("Composer model selection must not save profile defaults.")
                    throw URLError(.badURL)
                },
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        await viewModel.selectComposerModel(ModelCatalogOption(
            id: openRouterModel,
            displayName: "DeepSeek Chat v3 Free",
            providerID: "openrouter"
        ))
        XCTAssertEqual(viewModel.selectedModelID, openRouterModel)
        let recents = ModelRecentsStore(server: URL(string: "https://example.test")!, defaults: defaults)
        XCTAssertEqual(recents.recentKeys.map(\.modelID), [openRouterModel, "gpt-5.4"])

        let didStart = await viewModel.sendMessage("Use the selected OpenRouter model")

        XCTAssertTrue(didStart)
        XCTAssertFalse(requestPaths.contains("/api/default-model"), "A composer pick never saves the Settings default")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testExplicitComposerModelPickSurvivesFailedChatStartUntilStreamStarts() async throws {
        let openRouterModel = "deepseek/deepseek-chat-v3-0324:free"
        var chatStartBodies: [[String: Any]] = []
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: nil, profile: "work"),
            handler: routes([
                "/api/session/update": jsonReply("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "workspace": "/tmp/workspace",
                    "model": "\(openRouterModel)",
                    "model_provider": "openrouter",
                    "profile": "work"
                  }
                }
                """),
                "/api/chat/start": { request in
                    chatStartBodies.append(try XCTUnwrap(apiTestJSONBody(from: request)))
                    if chatStartBodies.count == 1 {
                        return apiTestJSONResponse(#"{"session_id": "session-abc", "error": "No stream yet"}"#, for: request)
                    }

                    return try chatStarted(stream: "stream-second")(request)
                },
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
            ])
        )

        await viewModel.selectComposerModel(ModelCatalogOption(
            id: openRouterModel,
            displayName: "DeepSeek Chat v3 Free",
            providerID: "openrouter"
        ))

        let didStartFirstMessage = await viewModel.sendMessage("Use the explicit model")
        XCTAssertFalse(didStartFirstMessage)
        XCTAssertEqual(chatStartBodies.first?["explicit_model_pick"] as? Bool, true)

        let didStartSecondMessage = await viewModel.sendMessage("Use the same model again")
        XCTAssertTrue(didStartSecondMessage)
        XCTAssertEqual(chatStartBodies.count, 2)
        XCTAssertEqual(chatStartBodies[1]["explicit_model_pick"] as? Bool, true)
    }

    @MainActor
    func testTypedSlashModelSelectionWithoutCatalogMatchMarksNextChatStartExplicit() async throws {
        let typedModel = "gpt-5.4-mini"
        let streamClient = SpySSEStreamingClient()
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(model: "claude-sonnet-4", modelProvider: nil, profile: "work"),
            handler: routes([
                "/api/session/update": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    XCTAssertEqual(body["model"] as? String, typedModel)
                    XCTAssertNil(body["model_provider"])
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "workspace": "/tmp/workspace",
                        "model": "\(typedModel)",
                        "profile": "work"
                      }
                    }
                    """, for: request)
                },
                "/api/chat/start": chatStarted(stream: "stream-slash-model") { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["model"] as? String, typedModel)
                    XCTAssertNil(body["model_provider"])
                    XCTAssertEqual(body["profile"] as? String, "work")
                    XCTAssertEqual(body["explicit_model_pick"] as? Bool, true)
                },
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "model")),
            args: typedModel
        )
        let didStart = await viewModel.sendMessage("Use the typed model")

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertTrue(didStart)
        XCTAssertFalse(requestPaths.contains("/api/default-model"), "A composer pick never saves the Settings default")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testSelectingCustomComposerModelWhenSessionUpdateFailsDoesNotMutateState() async throws {
        let defaults = try makeEphemeralUserDefaults()
        let customModel = "moonshotai/kimi-k2-0905"
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work"),
            userDefaults: defaults,
            handler: routes([
                "/api/session/update": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    XCTAssertEqual(body["model"] as? String, customModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openrouter")

                    let response = HTTPURLResponse(
                        url: try XCTUnwrap(request.url),
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    )
                    return (try XCTUnwrap(response), Data(#"{"error":"model update failed"}"#.utf8))
                },
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        await viewModel.selectComposerModel(ModelCatalogOption(
            id: customModel,
            displayName: customModel,
            providerID: "openrouter"
        ))

        XCTAssertEqual(viewModel.selectedModelID, "gpt-5.4")
        XCTAssertEqual(viewModel.selectedModelProviderID, "openai")
        XCTAssertNotNil(viewModel.composerConfigurationErrorMessage)
        XCTAssertTrue(ModelRecentsStore(server: URL(string: "https://example.test")!, defaults: defaults).recentKeys.isEmpty)
        XCTAssertEqual(requestPaths, ["/api/session/update"])
    }

    @MainActor
    func testSelectingCustomComposerModelWhileStreamingIsBlocked() async throws {
        let streamClient = SpySSEStreamingClient()
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work"),
            handler: routes([
                "/api/chat/start": chatStarted(stream: "stream-active"),
                "/api/session/update": { request in
                    XCTFail("Selecting a composer model while streaming must not call session update.")
                    throw URLError(.badURL)
                },
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        let didStart = await viewModel.sendMessage("Start streaming")
        await viewModel.selectComposerModel(ModelCatalogOption(
            id: "moonshotai/kimi-k2-0905",
            displayName: "moonshotai/kimi-k2-0905",
            providerID: "openrouter"
        ))

        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.selectedModelID, "gpt-5.4")
        XCTAssertEqual(viewModel.selectedModelProviderID, "openai")
        XCTAssertNotNil(viewModel.composerConfigurationErrorMessage)
        XCTAssertEqual(requestPaths, ["/api/chat/start"])
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testSelectingCustomComposerModelSessionUpdateOmittingProviderFallsBackToOptionProvider() async throws {
        let customModel = "moonshotai/kimi-k2-0905"
        var requestPaths: [String] = []
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work"),
            handler: routes([
                "/api/session/update": { request in
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["model"] as? String, customModel)
                    XCTAssertEqual(body["model_provider"] as? String, "openrouter")
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "workspace": "/tmp/workspace",
                        "model": "\(customModel)",
                        "profile": "work"
                      }
                    }
                    """, for: request)
                },
                "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
            ], onRequest: { request in requestPaths.append(request.url?.path ?? "") })
        )

        await viewModel.selectComposerModel(ModelCatalogOption(
            id: customModel,
            displayName: customModel,
            providerID: "openrouter"
        ))

        XCTAssertEqual(viewModel.selectedModelID, customModel)
        XCTAssertEqual(viewModel.selectedModelProviderID, "openrouter")
        XCTAssertNil(viewModel.composerConfigurationErrorMessage)
        XCTAssertEqual(requestPaths, ["/api/session/update", "/api/reasoning"])
    }

    @MainActor
    func testSelectingComposerModelRefreshesEffortGatingAndSnapsUnsupportedEffort() async throws {
        let limitedModel = "o4-mini"
        var reasoningQueries: [[String: String?]] = []
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work")
        ) { request in
            switch request.url?.path {
            case "/api/reasoning" where request.httpMethod == "POST":
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["effort"] as? String, "xhigh")
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                return apiTestJSONResponse(#"{"ok": true, "reasoning_effort": "xhigh"}"#, for: request)
            case "/api/session/update":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "workspace": "/tmp/workspace",
                    "model": "\(limitedModel)",
                    "model_provider": "openai",
                    "profile": "work"
                  }
                }
                """, for: request)
            case "/api/reasoning":
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                reasoningQueries.append(Dictionary(
                    uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value) }
                ))
                return apiTestJSONResponse("""
                {
                  "show_reasoning": true,
                  "reasoning_effort": "high",
                  "supported_efforts": ["low", "medium", "high"],
                  "supports_reasoning_effort": true
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.selectReasoningEffort("xhigh")
        XCTAssertEqual(viewModel.selectedReasoningEffort, "xhigh")

        await viewModel.selectComposerModel(ModelCatalogOption(
            id: limitedModel,
            displayName: limitedModel,
            providerID: "openai"
        ))

        XCTAssertEqual(reasoningQueries.count, 1)
        XCTAssertEqual(reasoningQueries[0]["model"], limitedModel)
        XCTAssertEqual(reasoningQueries[0]["provider"], "openai")
        XCTAssertEqual(viewModel.supportedReasoningEfforts, ["low", "medium", "high"])
        XCTAssertEqual(viewModel.supportsReasoningEffort, true)
        XCTAssertTrue(viewModel.showsReasoningEffortControl)
        XCTAssertEqual(viewModel.selectedReasoningEffort, "high")
    }

    @MainActor
    func testReasoningEffortSlashCommandSendsActiveSessionID() async throws {
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai"),
            handler: routes([
                "/api/reasoning": { request in
                    XCTAssertEqual(request.httpMethod, "POST")
                    let body = try XCTUnwrap(apiTestJSONBody(from: request))
                    XCTAssertEqual(body["effort"] as? String, "high")
                    XCTAssertEqual(body["session_id"] as? String, "session-abc")
                    return apiTestJSONResponse(#"{"ok": true, "reasoning_effort": "high"}"#, for: request)
                },
            ])
        )

        let result = await viewModel.executeSlashCommand(
            try XCTUnwrap(SlashCommandCatalog.command(named: "reasoning")),
            args: "high"
        )

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.selectedReasoningEffort, "high")
        XCTAssertNil(viewModel.composerConfigurationErrorMessage)
    }

    @MainActor
    func testEffortGatingRefreshFailureResetsStaleGatingToFallback() async throws {
        var reasoningCalls = 0
        var sessionModel = "gpt-5.4"
        let viewModel = try makeViewModel(
            sessionSummary: makeSession(model: "gpt-5.4", modelProvider: "openai", profile: "work"),
            handler: routes([
                "/api/session/update": { request in
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "workspace": "/tmp/workspace",
                        "model": "\(sessionModel)",
                        "model_provider": "openai",
                        "profile": "work"
                      }
                    }
                    """, for: request)
                },
                "/api/reasoning": { request in
                    reasoningCalls += 1
                    if reasoningCalls == 1 {
                        return apiTestJSONResponse("""
                        {
                          "show_reasoning": true,
                          "reasoning_effort": "",
                          "supported_efforts": [],
                          "supports_reasoning_effort": false
                        }
                        """, for: request)
                    }
                    throw URLError(.timedOut)
                },
            ])
        )

        sessionModel = "no-effort-model"
        let didSelectFirst = await viewModel.selectComposerModel(ModelCatalogOption(
            id: "no-effort-model",
            displayName: "no-effort-model",
            providerID: "openai"
        ))
        XCTAssertTrue(didSelectFirst)
        XCTAssertEqual(viewModel.supportsReasoningEffort, false)
        XCTAssertFalse(viewModel.showsReasoningEffortControl)

        sessionModel = "flaky-model"
        let didSelect = await viewModel.selectComposerModel(ModelCatalogOption(
            id: "flaky-model",
            displayName: "flaky-model",
            providerID: "openai"
        ))

        XCTAssertTrue(didSelect)
        XCTAssertEqual(viewModel.selectedModelID, "flaky-model")
        XCTAssertNil(viewModel.supportedReasoningEfforts)
        XCTAssertNil(viewModel.supportsReasoningEffort)
        XCTAssertTrue(viewModel.showsReasoningEffortControl)
        XCTAssertNil(viewModel.composerConfigurationErrorMessage)
    }

    @MainActor
    func testSelectedModelTitleRequiresExactProviderCatalogMatch() async throws {
        func makeConfiguredViewModel(
            model: String,
            provider: String?,
            modelsJSON: String
        ) throws -> ChatViewModel {
            try makeViewModel(
                sessionSummary: makeSession(model: model, modelProvider: provider),
                handler: routes([
                    "/api/profiles": jsonReply(#"{"profiles": []}"#),
                    "/api/models": { request in
                        return apiTestJSONResponse(modelsJSON, for: request)
                    },
                    "/api/reasoning": jsonReply(#"{"reasoning_effort": "medium"}"#),
                    "/api/workspaces": jsonReply(#"{"workspaces": []}"#),
                    "/api/commands": jsonReply(#"{"commands": []}"#),
                ])
            )
        }

        let exact = try makeConfiguredViewModel(
            model: "shared/model",
            provider: "openai",
            modelsJSON: """
            {
              "groups": [
                {
                  "name": "OpenAI",
                  "provider_id": "openai",
                  "models": [{"id": "shared/model", "name": "OpenAI Shared"}]
                },
                {
                  "name": "Anthropic",
                  "provider_id": "anthropic",
                  "models": [{"id": "shared/model", "name": "Anthropic Shared"}]
                }
              ]
            }
            """
        )

        await exact.loadComposerConfiguration()
        XCTAssertEqual(exact.selectedModelTitle, "OpenAI Shared")

        let providerMismatch = try makeConfiguredViewModel(
            model: "shared/model",
            provider: "openrouter",
            modelsJSON: """
            {
              "groups": [
                {
                  "name": "OpenAI",
                  "provider_id": "openai",
                  "models": [{"id": "shared/model", "name": "OpenAI Shared"}]
                }
              ]
            }
            """
        )

        await providerMismatch.loadComposerConfiguration()
        XCTAssertEqual(providerMismatch.selectedModelTitle, "model")

        let unknownCustom = try makeConfiguredViewModel(
            model: "vendor/custom-model",
            provider: "openrouter",
            modelsJSON: #"{"groups": []}"#
        )

        await unknownCustom.loadComposerConfiguration()
        XCTAssertEqual(unknownCustom.selectedModelTitle, "custom-model")
    }

    func testDeduplicatedReasoningTextsRemovesIdenticalThinkingBodies() {
        let texts = ChatViewModel.deduplicatedReasoningTexts([
            "  **Reading workout profile**\nChecking the user's profile and workout log.  ",
            "\n**Reading workout profile**\nChecking the user's profile and workout log.\n",
            "Checking a different source.",
            "   "
        ])

        XCTAssertEqual(
            texts,
            [
                "**Reading workout profile**\nChecking the user's profile and workout log.",
                "Checking a different source."
            ]
        )
    }

    @MainActor
    func testCompletedResponseRefreshesGeneratedSessionTitle() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            sessionSummary: makeSession(title: "Untitled Session"),
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/session": { request in
                    let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                    let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                    XCTAssertEqual(query["messages"], "0")
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "title": "Generated Meal Plan"
                      }
                    }
                    """, for: request)
                },
            ])
        )

        XCTAssertEqual(viewModel.displayTitle, "Untitled Session")

        let didStart = await viewModel.sendMessage("Name this chat")
        XCTAssertTrue(didStart)
        streamClient.emit(.done(DoneStreamEvent()))
        streamClient.emit(.streamEnd)
        await waitUntil("the generated title") { viewModel.displayTitle == "Generated Meal Plan" }
    }

    @MainActor
    func testDoneUsageAppliesResponseSpeedToLastAssistantInCompletedToolTurn() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didSend = await viewModel.sendMessage("Run a tool")
        XCTAssertTrue(didSend)
        streamClient.emit(.token("I'll inspect that."))
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role":"user","content":"Run a tool"},
            {"role":"assistant","content":"I'll inspect that."},
            {"role":"tool","content":"Tool output"},
            {"role":"assistant","content":"Finished."}
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(
            usage: ContextWindowSnapshot(
                contextLength: nil,
                thresholdTokens: nil,
                lastPromptTokens: nil,
                inputTokens: nil,
                outputTokens: nil,
                estimatedCost: nil,
                tokensPerSecond: 20.5
            ),
            session: completedSession
        )))

        let assistantMessages = viewModel.messages.filter { $0.role == "assistant" }
        XCTAssertEqual(assistantMessages.count, 2)
        XCTAssertNil(assistantMessages.first?.turnTps)
        XCTAssertEqual(assistantMessages.last?.turnTps, 20.5)
        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
    }

    @MainActor
    func testDoneUsageDoesNotOverwritePreviousAssistantWithoutCurrentStreamingAnchor() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didSend = await viewModel.sendMessage("Run a tool only")
        XCTAssertTrue(didSend)
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role":"user","content":"Earlier question","messageId":"user-previous"},
            {"role":"assistant","content":"Earlier answer","messageId":"assistant-previous"},
            {"role":"user","content":"Run a tool only","messageId":"user-current"}
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(
            usage: ContextWindowSnapshot(
                contextLength: nil,
                thresholdTokens: nil,
                lastPromptTokens: nil,
                inputTokens: nil,
                outputTokens: nil,
                estimatedCost: nil,
                tokensPerSecond: 20.5
            ),
            session: completedSession
        )))

        XCTAssertNil(viewModel.messages.first(where: { $0.messageId == "assistant-previous" })?.turnTps)
        XCTAssertFalse(viewModel.messages.contains(where: { $0.turnTps != nil }))
    }

    @MainActor
    func testCompletedResponseCachesFinalTurnTpsWithoutTranscriptReload() async throws {
        let streamClient = SpySSEStreamingClient()
        let modelContext = try makeContext()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes(["/api/chat/start": chatStarted()]))

        let didSend = await viewModel.sendMessage("Measure this", modelContext: modelContext)
        XCTAssertTrue(didSend)
        streamClient.emit(.token("Measured response."))
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role":"user","content":"Measure this","messageId":"user-current"},
            {"role":"assistant","content":"Measured response.","messageId":"assistant-server"}
          ]
        }
        """)
        streamClient.emit(.done(DoneStreamEvent(
            usage: ContextWindowSnapshot(
                contextLength: nil,
                thresholdTokens: nil,
                lastPromptTokens: nil,
                inputTokens: nil,
                outputTokens: nil,
                estimatedCost: nil,
                tokensPerSecond: 20.5
            ),
            session: completedSession
        )))

        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
        viewModel.cacheCompletedResponse(modelContext: modelContext)

        let cachedMessages = try CacheStore.cachedMessages(
            serverURL: URL(string: "https://example.test")!,
            sessionID: "session-abc",
            in: modelContext
        )
        XCTAssertEqual(
            cachedMessages.first(where: { $0.messageId == "assistant-server" })?.turnTps,
            20.5
        )
    }

    @MainActor
    func testTransportErrorChecksStatusAndFinishesWhenStreamIsInactive() async throws {
        let streamClient = SpySSEStreamingClient()
        let statusChecked = expectation(description: "stream status checked")
        statusChecked.assertForOverFulfill = false
        let reloaded = expectation(description: "messages reloaded")
        reloaded.assertForOverFulfill = false
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/stream/status": { request in
                statusChecked.fulfill()
                return apiTestJSONResponse("""
                {
                  "active": false,
                  "stream_id": "stream-123"
                }
                """, for: request)
            },
            "/api/session": { request in
                reloaded.fulfill()
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {
                        "role": "assistant",
                        "content": "Recovered transcript.",
                        "timestamp": 1770000100,
                        "message_id": "assistant-1"
                      }
                    ]
                  }
                }
                """, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")

        streamClient.emit(.transportError("The network connection was lost."))
        await fulfillment(of: [statusChecked, reloaded], timeout: 5)
        await waitUntil("the recovered transcript") {
            viewModel.activeStreamID == nil && viewModel.messages.map(\.content) == ["Recovered transcript."]
        }
        XCTAssertNil(viewModel.sendErrorMessage)
        XCTAssertEqual(streamClient.stopCount, 2)
    }

    @MainActor
    func testLoadMessagesWithoutPendingStartedAtSeedsRunStartFromLatestUserMessage() async throws {
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "active_stream_id": "stream-123",
                    "messages": [
                      {
                        "role": "user",
                        "content": "Keep working",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      }
                    ]
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(viewModel.activeRunStartedAt, Date(timeIntervalSince1970: 1_770_000_100))
    }

    @MainActor
    func testLoadMessagesDoesNotFailForWebUICreatedSessionDecodeDrift() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "WebUI-created",
                "messages": [
                  {
                    "role": "user",
                    "content": [
                      {"type": "text", "text": "Open this in mobile"}
                    ],
                    "_ts": "1770000000",
                    "message_id": 42
                  },
                  {
                    "role": "assistant",
                    "content": "Loaded",
                    "timestamp": 1770000001,
                    "tool_calls": {"unexpected": "shape"}
                  }
                ],
                "_messages_offset": "8"
              }
            }
            """, for: request)
        }

        await viewModel.loadMessages()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNil(viewModel.lastError)
        XCTAssertFalse(viewModel.isViewingCachedData)
        XCTAssertEqual(viewModel.messages.count, 2)
        XCTAssertEqual(viewModel.messagesOffset, 8)
        XCTAssertEqual(viewModel.messages.first?.messageId, "42")
        XCTAssertTrue(viewModel.messages.first?.content?.contains("Open this in mobile") == true)
    }

    @MainActor
    func testLoadOlderMessagesUsesCurrentOffsetAndPrependsWithoutDuplicates() async throws {
        var requestQueries: [[String: String]] = []
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            requestQueries.append(query)

            switch query["msg_before"] {
            case nil:
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            case "2":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Older question", "timestamp": 1, "message_id": "u-0"},
                      {"role": "assistant", "content": "Older answer", "timestamp": 2, "message_id": "a-1"},
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"}
                    ],
                    "_messages_truncated": false,
                    "_messages_offset": 0
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected query: \(query)")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        let didLoadOlder = await viewModel.loadOlderMessages()

        XCTAssertTrue(didLoadOlder)
        XCTAssertEqual(requestQueries.count, 2)
        XCTAssertNil(requestQueries[0]["msg_before"])
        XCTAssertEqual(requestQueries[1]["msg_before"], "2")
        XCTAssertEqual(requestQueries[1]["msg_limit"], "50")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Older question",
            "Older answer",
            "Recent question",
            "Recent answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertFalse(viewModel.hasOlderMessages)
    }

    @MainActor
    func testLoadOlderMessagesFallbackOffsetUsesMergedTranscriptCount() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })

            switch query["msg_before"] {
            case nil:
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 5, "message_id": "u-4"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 6, "message_id": "a-5"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 4
                  }
                }
                """, for: request)
            case "4":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "message_count": 6,
                    "messages": [
                      {"role": "user", "content": "Middle question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Middle answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected query: \(query)")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        let didLoadOlder = await viewModel.loadOlderMessages()

        XCTAssertTrue(didLoadOlder)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Middle question",
            "Middle answer",
            "Recent question",
            "Recent answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 2)
        XCTAssertTrue(viewModel.hasOlderMessages)
    }

    @MainActor
    func testLoadMessagesPreservesExpandedTranscriptWhenReloadReturnsLatestWindow() async throws {
        var latestLoadCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })

            switch query["msg_before"] {
            case nil:
                latestLoadCount += 1
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            case "2":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Older question", "timestamp": 1, "message_id": "u-0"},
                      {"role": "assistant", "content": "Older answer", "timestamp": 2, "message_id": "a-1"}
                    ],
                    "_messages_truncated": false,
                    "_messages_offset": 0
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected query: \(query)")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        let didLoadOlder = await viewModel.loadOlderMessages()
        await viewModel.loadMessages()

        XCTAssertTrue(didLoadOlder)
        XCTAssertEqual(latestLoadCount, 2)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Older question",
            "Older answer",
            "Recent question",
            "Recent answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertFalse(viewModel.hasOlderMessages)
    }

    @MainActor
    func testCompletedStreamSessionPreservesExpandedTranscriptWhenDoneReturnsLatestWindow() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": { request in
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })

                if query["msg_before"] == "2" {
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "session-abc",
                        "messages": [
                          {"role": "user", "content": "Older question", "timestamp": 1, "message_id": "u-0"},
                          {"role": "assistant", "content": "Older answer", "timestamp": 2, "message_id": "a-1"}
                        ],
                        "_messages_truncated": false,
                        "_messages_offset": 0
                      }
                    }
                    """, for: request)
                }

                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            },
            "/api/chat/start": chatStarted(),
        ]))

        await viewModel.loadMessages()
        let didLoadOlder = await viewModel.loadOlderMessages()
        let didStart = await viewModel.sendMessage("Newest question")
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role": "user", "content": "Recent question", "message_id": "u-2"},
            {"role": "assistant", "content": "Recent answer", "message_id": "a-3"},
            {"role": "user", "content": "Newest question", "message_id": "u-4"},
            {"role": "assistant", "content": "Newest answer", "message_id": "a-5"}
          ],
          "_messages_truncated": true,
          "_messages_offset": 2
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertTrue(didLoadOlder)
        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Older question",
            "Older answer",
            "Recent question",
            "Recent answer",
            "Newest question",
            "Newest answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertFalse(viewModel.hasOlderMessages)
        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
    }

    @MainActor
    func testCompletedStreamSessionKeepsCurrentOffsetWhenDoneReturnsWidenedWindow() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                  {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                ],
                "_messages_truncated": true,
                "_messages_offset": 2
              }
            }
            """),
            "/api/chat/start": chatStarted(),
        ]))

        await viewModel.loadMessages()
        let didStart = await viewModel.sendMessage("Newest question")
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role": "user", "content": "Older question", "message_id": "u-0"},
            {"role": "assistant", "content": "Older answer", "message_id": "a-1"},
            {"role": "user", "content": "Recent question", "message_id": "u-2"},
            {"role": "assistant", "content": "Recent answer", "message_id": "a-3"},
            {"role": "user", "content": "Newest question", "message_id": "u-4"},
            {"role": "assistant", "content": "Newest answer", "message_id": "a-5"}
          ],
          "_messages_truncated": false,
          "_messages_offset": 0
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Recent question",
            "Recent answer",
            "Newest question",
            "Newest answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 2)
        XCTAssertTrue(viewModel.hasOlderMessages)
        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
    }

    @MainActor
    func testCompletedStreamSessionKeepsCurrentOffsetWhenDoneOmitsOffset() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                  {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                ],
                "_messages_truncated": true,
                "_messages_offset": 2
              }
            }
            """),
            "/api/chat/start": chatStarted(),
        ]))

        await viewModel.loadMessages()
        let didStart = await viewModel.sendMessage("Newest question")
        let completedSession = try makeSessionDetail("""
        {
          "session_id": "session-abc",
          "messages": [
            {"role": "user", "content": "Older question", "message_id": "u-0"},
            {"role": "assistant", "content": "Older answer", "message_id": "a-1"},
            {"role": "user", "content": "Recent question", "message_id": "u-2"},
            {"role": "assistant", "content": "Recent answer", "message_id": "a-3"},
            {"role": "user", "content": "Newest question", "message_id": "u-4"},
            {"role": "assistant", "content": "Newest answer", "message_id": "a-5"}
          ]
        }
        """)

        streamClient.emit(.done(DoneStreamEvent(session: completedSession)))

        XCTAssertTrue(didStart)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Recent question",
            "Recent answer",
            "Newest question",
            "Newest answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 2)
        XCTAssertTrue(viewModel.hasOlderMessages)
        XCTAssertFalse(viewModel.responseCompletionNeedsTranscriptRefresh)
    }

    @MainActor
    func testReloadWithoutOverlapStillReplacesTranscript() async throws {
        var sessionRequestCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            sessionRequestCount += 1
            if sessionRequestCount == 1 {
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            }

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "user", "content": "Rewritten question", "timestamp": 5, "message_id": "u-9"},
                  {"role": "assistant", "content": "Rewritten answer", "timestamp": 6, "message_id": "a-10"}
                ],
                "_messages_truncated": false,
                "_messages_offset": 0
              }
            }
            """, for: request)
        }

        await viewModel.loadMessages()
        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Rewritten question",
            "Rewritten answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertFalse(viewModel.hasOlderMessages)
    }

    @MainActor
    func testReloadWithMisalignedOverlapStillReplacesTranscript() async throws {
        var sessionRequestCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            sessionRequestCount += 1
            if sessionRequestCount == 1 {
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                      {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            }

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "assistant", "content": "Compacted context", "timestamp": 2, "message_id": "a-1"},
                  {"role": "user", "content": "Recent question", "timestamp": 3, "message_id": "u-2"},
                  {"role": "assistant", "content": "Recent answer", "timestamp": 4, "message_id": "a-3"}
                ],
                "_messages_truncated": false,
                "_messages_offset": 0
              }
            }
            """, for: request)
        }

        await viewModel.loadMessages()
        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Compacted context",
            "Recent question",
            "Recent answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 0)
        XCTAssertFalse(viewModel.hasOlderMessages)
    }

    @MainActor
    func testReloadUsesExpectedOverlapWhenFallbackMessageIDsRepeat() async throws {
        var sessionRequestCount = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/session")
            sessionRequestCount += 1
            if sessionRequestCount == 1 {
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Repeated question"},
                      {"role": "assistant", "content": "Recent answer", "message_id": "a-3"}
                    ],
                    "_messages_truncated": true,
                    "_messages_offset": 2
                  }
                }
                """, for: request)
            }

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "user", "content": "Repeated question"},
                  {"role": "assistant", "content": "Older answer", "message_id": "a-1"},
                  {"role": "user", "content": "Repeated question"},
                  {"role": "assistant", "content": "Recent answer", "message_id": "a-3"}
                ],
                "_messages_truncated": false,
                "_messages_offset": 0
              }
            }
            """, for: request)
        }

        await viewModel.loadMessages()
        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.messages.compactMap(\.content), [
            "Repeated question",
            "Recent answer"
        ])
        XCTAssertEqual(viewModel.messagesOffset, 2)
        XCTAssertTrue(viewModel.hasOlderMessages)
    }

    @MainActor
    func testSkillShortcutWithoutArgsReturnsLocalSkillInfoWithoutStartingChat() async throws {
        var didRequestSkills = false
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/skills":
                didRequestSkills = true
                return apiTestJSONResponse("""
                {
                  "skills": [
                    {
                      "name": "Spotify",
                      "category": "media",
                      "description": "Control Spotify playback."
                    }
                  ]
                }
                """, for: request)
            case "/api/chat/start":
                XCTFail("Skill shortcut without args should not start chat.")
                throw URLError(.badURL)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let result = await viewModel.executeSkillShortcutCommand(name: "spotify", args: "")

        XCTAssertTrue(didRequestSkills)
        guard case .executed(let message) = result else {
            XCTFail("Expected local skill detail response.")
            return
        }
        let unwrappedMessage = try XCTUnwrap(message)
        XCTAssertTrue(unwrappedMessage.contains("### `/spotify`"))
        XCTAssertTrue(unwrappedMessage.contains("Control Spotify playback."))
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testEditUserMessageTruncatesBeforeMessageThenStartsChatWithEditedText() async throws {
        var requestPaths: [String] = []
        var truncateKeepCount: Int?
        var startedMessage: String?
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "_messages_offset": 10,
                "messages": [
                  {"role": "user", "content": "First question", "timestamp": 1, "message_id": "u-10"},
                  {"role": "assistant", "content": "First answer", "timestamp": 2, "message_id": "a-11"},
                  {"role": "user", "content": "Original question", "timestamp": 3, "message_id": "u-12"},
                  {"role": "assistant", "content": "Original answer", "timestamp": 4, "message_id": "a-13"}
                ]
              }
            }
            """),
            "/api/session/truncate": { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                truncateKeepCount = body["keep_count"] as? Int
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "_messages_offset": 10,
                    "messages": [
                      {"role": "user", "content": "First question", "timestamp": 1, "message_id": "u-10"},
                      {"role": "assistant", "content": "First answer", "timestamp": 2, "message_id": "a-11"}
                    ]
                  }
                }
                """, for: request)
            },
            "/api/chat/start": chatStarted(stream: "stream-edit") { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                startedMessage = body["message"] as? String
            },
        ], onRequest: { request in requestPaths.append(request.url?.path ?? "") }))

        await viewModel.loadMessages()
        let context = try XCTUnwrap(viewModel.actionContext(for: viewModel.messages[2], visibleIndex: 2))
        let didEdit = await viewModel.editMessage(context, newText: "  Edited question  ")

        XCTAssertTrue(didEdit)
        XCTAssertEqual(requestPaths, ["/api/session", "/api/session/truncate", "/api/chat/start"])
        XCTAssertEqual(truncateKeepCount, 12)
        XCTAssertEqual(startedMessage, "Edited question")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["First question", "First answer", "Edited question"])
        XCTAssertEqual(viewModel.activeStreamID, "stream-edit")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testRegenerateAssistantResponseUsesPrecedingUserAndTruncatesAtAssistantIndex() async throws {
        var truncateKeepCount: Int?
        var startedMessage: String?
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "_messages_offset": 5,
                "messages": [
                  {"role": "user", "content": "First question", "timestamp": 1, "message_id": "u-5"},
                  {"role": "assistant", "content": "First answer", "timestamp": 2, "message_id": "a-6"},
                  {"role": "user", "content": "Second question", "timestamp": 3, "message_id": "u-7"},
                  {"role": "assistant", "content": "Second answer", "timestamp": 4, "message_id": "a-8"}
                ]
              }
            }
            """),
            "/api/session/truncate": { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                truncateKeepCount = body["keep_count"] as? Int
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "_messages_offset": 5,
                    "messages": [
                      {"role": "user", "content": "First question", "timestamp": 1, "message_id": "u-5"},
                      {"role": "assistant", "content": "First answer", "timestamp": 2, "message_id": "a-6"},
                      {"role": "user", "content": "Second question", "timestamp": 3, "message_id": "u-7"}
                    ]
                  }
                }
                """, for: request)
            },
            "/api/chat/start": chatStarted(stream: "stream-regen") { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                startedMessage = body["message"] as? String
            },
        ]))

        await viewModel.loadMessages()
        let context = try XCTUnwrap(viewModel.actionContext(for: viewModel.messages[3], visibleIndex: 3))
        let didRegenerate = await viewModel.regenerateAssistantResponse(context)

        XCTAssertTrue(didRegenerate)
        XCTAssertEqual(truncateKeepCount, 8)
        XCTAssertEqual(startedMessage, "Second question")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["First question", "First answer", "Second question"])
        XCTAssertEqual(viewModel.activeStreamID, "stream-regen")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testForkFromMessageUsesKeepCountThroughMessageAndHandlesMissingForkID() async throws {
        var branchBodies: [[String: Any]] = []
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session":
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                if query["session_id"] == "fork-123" {
                    return apiTestJSONResponse("""
                    {
                      "session": {
                        "session_id": "fork-123",
                        "title": "Forked thread"
                      }
                    }
                    """, for: request)
                }

                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "_messages_offset": 4,
                    "messages": [
                      {"role": "user", "content": "Question", "timestamp": 1, "message_id": "u-4"},
                      {"role": "assistant", "content": "Answer", "timestamp": 2, "message_id": "a-5"}
                    ]
                  }
                }
                """, for: request)
            case "/api/session/branch":
                branchBodies.append(try XCTUnwrap(apiTestJSONBody(from: request)))
                if branchBodies.count == 1 {
                    return apiTestJSONResponse("""
                    {
                      "session_id": "fork-123",
                      "parent_session_id": "session-abc"
                    }
                    """, for: request)
                }

                return apiTestJSONResponse("""
                {
                  "error": "Could not fork"
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        let context = try XCTUnwrap(viewModel.actionContext(for: viewModel.messages[1], visibleIndex: 1))
        let forked = await viewModel.forkFromMessage(context)
        let missingID = await viewModel.forkFromMessage(context)

        XCTAssertEqual(branchBodies.count, 2)
        XCTAssertEqual(branchBodies[0]["session_id"] as? String, "session-abc")
        XCTAssertEqual(branchBodies[0]["keep_count"] as? Int, 6)
        XCTAssertEqual(forked?.sessionId, "fork-123")
        XCTAssertNil(missingID)
        XCTAssertEqual(viewModel.messageActionErrorMessage, "Could not fork")
    }

    @MainActor
    func testLoadForkParentOpensTheParentOrSaysItIsGoneWhenDeletedOrOnAnotherProfile() async throws {
        var requestedIDs: [String] = []
        let viewModel = try makeViewModel { request in
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(request.url?.path, "/api/session")
            XCTAssertEqual(query["messages"], "0")
            requestedIDs.append(query["session_id"] ?? "")
            switch query["session_id"] {
            case "parent-1":
                return apiTestJSONResponse("""
                {"session": {"session_id": "parent-1", "title": "Design review"}}
                """, for: request)
            case "other-profile-parent":
                return apiTestJSONResponse("""
                {"error": "Session belongs to a different profile", "code": "session_profile_mismatch", "session_id": "other-profile-parent", "profile": "work"}
                """, for: request, status: 409)
            default:
                return apiTestJSONResponse("""
                {"error": "Session not found"}
                """, for: request, status: 404)
            }
        }

        let parent = await viewModel.loadForkParent(id: "parent-1")
        XCTAssertEqual(parent?.sessionId, "parent-1")
        XCTAssertEqual(parent?.title, "Design review")
        XCTAssertNil(viewModel.messageActionErrorMessage)

        let deleted = await viewModel.loadForkParent(id: "deleted-parent")
        XCTAssertNil(deleted)
        XCTAssertEqual(viewModel.messageActionErrorMessage, "The original chat is no longer on this server.")
        XCTAssertNil(viewModel.lastError)

        let elsewhere = await viewModel.loadForkParent(id: "other-profile-parent")
        XCTAssertNil(elsewhere)
        XCTAssertEqual(viewModel.messageActionErrorMessage, "The original chat is no longer on this server.")
        XCTAssertNil(viewModel.lastError)
        XCTAssertEqual(requestedIDs, ["parent-1", "deleted-parent", "other-profile-parent"])
    }

    @MainActor
    func testClearSlashCommandEmptiesTranscriptTitleAndCacheAfterServerClear() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [
                ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user"),
                ChatMessage(role: "assistant", content: "Cached answer", timestamp: 1_770_000_002, messageId: "cached-assistant")
            ],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        var requestPaths: [String] = []
        let viewModel = try makeViewModel { request in
            requestPaths.append(request.url?.path ?? "")
            switch request.url?.path {
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {"role": "user", "content": "Old question", "timestamp": 1, "message_id": "u-1"}
                    ]
                  }
                }
                """, for: request)
            case "/api/session/clear":
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "session": {
                    "session_id": "session-abc",
                    "title": "Untitled"
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages(modelContext: context)
        XCTAssertFalse(viewModel.messages.isEmpty)

        let result = await viewModel.clearConversationFromSlashCommand(modelContext: context)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(requestPaths, ["/api/session", "/api/session/clear"])
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.displayTitle, "Untitled")
        XCTAssertTrue(try CacheStore.cachedMessages(serverURL: serverURL, sessionID: "session-abc", in: context).isEmpty)
    }

    @MainActor
    func testSendIsRefusedWhileClearIsInFlight() async throws {
        let clearRequestStarted = expectation(description: "clear request reached the server")
        let releaseClearResponse = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session/clear":
                clearRequestStarted.fulfill()
                releaseClearResponse.wait()
                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "session": {"session_id": "session-abc", "title": "Untitled"}
                }
                """, for: request)
            default:
                XCTFail("A send during a clear must not reach \(request.url?.path ?? "unknown path").")
                throw URLError(.badURL)
            }
        }

        let clearTask = Task { await viewModel.clearConversationFromSlashCommand(modelContext: nil) }
        await fulfillment(of: [clearRequestStarted], timeout: 5)

        XCTAssertTrue(viewModel.isClearingConversation)
        let didSend = await viewModel.sendMessage("Sneak this in")
        XCTAssertFalse(didSend)
        XCTAssertNotNil(viewModel.sendErrorMessage)

        let secondClear = await viewModel.clearConversationFromSlashCommand(modelContext: nil)
        assertUnsupported(secondClear)

        releaseClearResponse.signal()
        let result = await clearTask.value

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertFalse(viewModel.isClearingConversation)
    }

    @MainActor
    func testClearSlashCommandLeavesTranscriptIntactOnServerError() async throws {
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {"role": "user", "content": "Old question", "timestamp": 1, "message_id": "u-1"}
                    ]
                  }
                }
                """, for: request)
            case "/api/session/clear":
                return apiTestJSONResponse("""
                {
                  "error": "Session not found"
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        let result = await viewModel.clearConversationFromSlashCommand(modelContext: nil)

        XCTAssertEqual(result, .unsupported(friendlyMessage: "Session not found"))
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Old question"])
        XCTAssertEqual(viewModel.displayTitle, "Planning")
    }

    @MainActor
    func testClearSlashCommandRefusesWhileViewingCachedData() async throws {
        let context = try makeContext()
        let serverURL = try XCTUnwrap(URL(string: "https://example.test"))
        try CacheStore.cacheMessages(
            [ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user")],
            serverURL: serverURL,
            sessionID: "session-abc",
            in: context
        )

        let viewModel = try makeViewModel { request in
            guard request.url?.path == "/api/session" else {
                XCTFail("Clear should not call the server while viewing cached data.")
                throw URLError(.badURL)
            }
            throw URLError(.timedOut)
        }

        await viewModel.loadMessages(modelContext: context)
        XCTAssertTrue(viewModel.isViewingCachedData)

        let result = await viewModel.clearConversationFromSlashCommand(modelContext: context)

        assertUnsupported(result)
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Cached question"])
    }

    @MainActor
    func testClearSlashCommandRefusesForCLISessions() async throws {
        let viewModel = try makeViewModel(
            sessionSummary: SessionSummary(sessionId: "session-abc", title: "Planning", isCliSession: true)
        ) { request in
            XCTFail("Clear should not call the server for a CLI session: \(request.url?.path ?? "nil")")
            throw URLError(.badURL)
        }

        let result = await viewModel.clearConversationFromSlashCommand(modelContext: nil)

        assertUnsupported(result)
    }

    @MainActor
    func testClearSlashCommandIsBlockedWhileStreaming() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session/clear": { request in
                XCTFail("Clear should not call the server while streaming.")
                throw URLError(.badURL)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)

        let result = await viewModel.executeSlashCommand(try XCTUnwrap(SlashCommandCatalog.command(named: "clear")))

        assertUnsupported(result)
    }

    @MainActor
    func testUndoSlashCommandCallsServerThenReloadsMessages() async throws {
        var requestPaths: [String] = []
        let viewModel = try makeViewModel { request in
            requestPaths.append(request.url?.path ?? "")
            switch request.url?.path {
            case "/api/session/undo":
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "removed_count": 2
                }
                """, for: request)
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": [
                      {"role": "user", "content": "Remaining message", "timestamp": 1, "message_id": "u-1"}
                    ]
                  }
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let result = await viewModel.executeSlashCommand(try XCTUnwrap(SlashCommandCatalog.command(named: "undo")))

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(requestPaths, ["/api/session/undo", "/api/session"])
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Remaining message"])
    }

    @MainActor
    func testUndoSlashCommandIsBlockedWhileStreaming() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/session/undo": { request in
                XCTFail("Undo should not call the server while streaming.")
                throw URLError(.badURL)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        let result = await viewModel.executeSlashCommand(try XCTUnwrap(SlashCommandCatalog.command(named: "undo")))

        assertUnsupported(result)
    }

    @MainActor
    func testRetrySlashCommandReloadsTruncatedSessionThenStartsChatWithLastUserText() async throws {
        var requestPaths: [String] = []
        var startedMessage: String?
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/session/retry": { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                XCTAssertEqual(body["session_id"] as? String, "session-abc")
                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "last_user_text": "Summarize the logs",
                  "removed_count": 2
                }
                """, for: request)
            },
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "messages": [
                  {"role": "user", "content": "Earlier message", "timestamp": 1, "message_id": "u-1"}
                ]
              }
            }
            """),
            "/api/chat/start": chatStarted(stream: "stream-retry") { request in
                let body = try XCTUnwrap(apiTestJSONBody(from: request))
                startedMessage = body["message"] as? String
            },
        ], onRequest: { request in requestPaths.append(request.url?.path ?? "") }))

        let result = await viewModel.executeSlashCommand(try XCTUnwrap(SlashCommandCatalog.command(named: "retry")))

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(requestPaths, ["/api/session/retry", "/api/session", "/api/chat/start"])
        XCTAssertEqual(startedMessage, "Summarize the logs")
        XCTAssertEqual(viewModel.messages.compactMap(\.content), ["Earlier message", "Summarize the logs"])
        XCTAssertEqual(viewModel.activeStreamID, "stream-retry")
        XCTAssertEqual(streamClient.startedURLs.count, 1)
    }

    @MainActor
    func testRetrySlashCommandHandlesMissingLastUserTextAndMissingStreamID() async throws {
        var retryCount = 0
        var startCount = 0
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/session/retry":
                retryCount += 1
                if retryCount == 1 {
                    return apiTestJSONResponse("""
                    {
                      "ok": true,
                      "removed_count": 2
                    }
                    """, for: request)
                }

                return apiTestJSONResponse("""
                {
                  "ok": true,
                  "last_user_text": "Try again",
                  "removed_count": 2
                }
                """, for: request)
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "messages": []
                  }
                }
                """, for: request)
            case "/api/chat/start":
                startCount += 1
                return apiTestJSONResponse("""
                {
                  "session_id": "session-abc",
                  "error": "No stream"
                }
                """, for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let retry = try XCTUnwrap(SlashCommandCatalog.command(named: "retry"))
        let missingTextResult = await viewModel.executeSlashCommand(retry)
        let missingStreamResult = await viewModel.executeSlashCommand(retry)

        XCTAssertEqual(
            missingTextResult,
            .unsupported(friendlyMessage: "The server did not return a message to retry.")
        )
        XCTAssertEqual(
            missingStreamResult,
            .unsupported(friendlyMessage: "No stream")
        )
        XCTAssertEqual(startCount, 1)
        XCTAssertNil(viewModel.activeStreamID)
    }

    @MainActor
    func testStreamCompletionDiscardsSteeringConfirmationInsteadOfPersistingIt() async throws {
        let streamClient = SpySSEStreamingClient()
        let dismissalDelay = ManualAsyncDelay()
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            steeringConfirmationDismissDelay: { await dismissalDelay.wait() },
            handler: routes([
                "/api/chat/start": chatStarted(),
                "/api/chat/steer": jsonReply(#"{"accepted":true}"#),
            ])
        )

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        _ = await viewModel.submitStreamingMessage("Steer it", behavior: .steer)
        await dismissalDelay.waitForRegistrationCount(1)
        XCTAssertNotNil(viewModel.steeringConfirmationNotice)

        streamClient.emit(.streamEnd)

        XCTAssertNil(viewModel.steeringConfirmationNotice)
        XCTAssertTrue(viewModel.pinnedLocalNotices.isEmpty)
        XCTAssertFalse(viewModel.messages.contains { $0.content == "Steering hint delivered." })

        await dismissalDelay.resumeNext()
        await drainMainActor()
        XCTAssertNil(viewModel.steeringConfirmationNotice)
    }

    @MainActor
    func testRefusedSteerKeepsRunDraftAndAttachments() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                return Self.notesUploadResponse(for: request)
            },
            "/api/chat/start": chatStarted(),
            "/api/chat/steer": jsonReply(
                #"{"accepted":false,"fallback":"no_cached_agent","stream_id":null}"#),
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await viewModel.submitStreamingMessage("hint", behavior: .steer)

        XCTAssertEqual(result, .notDelivered)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(viewModel.pendingAttachments.map(\.path), ["/tmp/workspace/notes.txt"])
        XCTAssertEqual(viewModel.steerFailureMessage, "Couldn't steer")
        XCTAssertNil(viewModel.sendErrorMessage)

        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.steerFailureMessage)
    }

    @MainActor
    func testSteerNetworkErrorKeepsRunAndLastError() async throws {
        let viewModel = try makeViewModel { request in
            switch request.url?.path {
            case "/api/chat/start":
                return try chatStarted()(request)
            case "/api/chat/steer":
                throw URLError(.notConnectedToInternet)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let result = await viewModel.submitStreamingMessage("hint", behavior: .steer)

        XCTAssertEqual(result, .notDelivered)
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertEqual(
            viewModel.steerFailureMessage,
            "Couldn't steer\nThis device is offline. Connect to the internet, then try again."
        )
        guard case let .network(underlying)? = viewModel.lastError as? APIError else {
            return XCTFail("Expected the steer's network error, got \(String(describing: viewModel.lastError))")
        }
        XCTAssertEqual((underlying as? URLError)?.code, .notConnectedToInternet)
    }

    @MainActor
    func testGatewaySteerQueuedQueuesWithoutStopping() async throws {
        let streamClient = SpySSEStreamingClient()
        let queuedSend = expectation(description: "Queued message starts a new turn")
        var chatStartCount = 0
        var queuedStartBody: [String: Any]?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                return Self.notesUploadResponse(for: request)
            },
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    queuedStartBody = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                    queuedSend.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": jsonReply(
                #"{"accepted":false,"fallback":"gateway_steer_queued","stream_id":"stream-1"}"#),
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await viewModel.submitStreamingMessage("also read this", behavior: .steer)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.queuedMessagesReceipt, "Queued, sends when this run finishes")
        XCTAssertEqual(viewModel.activeStreamID, "stream-1")
        XCTAssertTrue(viewModel.pendingAttachments.isEmpty)

        streamClient.emit(.streamEnd)
        await fulfillment(of: [queuedSend], timeout: 5)

        XCTAssertEqual(
            queuedStartBody?["message"] as? String,
            "also read this\n\n[Attached files: /tmp/workspace/notes.txt]"
        )
        let attachments = queuedStartBody?["attachments"] as? [[String: Any]]
        XCTAssertEqual(attachments?.compactMap { $0["path"] as? String }, ["/tmp/workspace/notes.txt"])
    }

    @MainActor
    func testStreamDeadSteerSendsAsNewMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let newTurn = expectation(description: "Steer text starts a new turn")
        var chatStartCount = 0
        var newTurnMessage: String?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    newTurnMessage = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String
                    newTurn.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": jsonReply(
                #"{"accepted":false,"fallback":"stream_dead","stream_id":null}"#),
            "/api/chat/stream/status": jsonReply(#"{"active":false,"stream_id":"stream-1"}"#),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {"role": "user", "content": "Start a response", "message_id": "user-1"},
                  {"role": "assistant", "content": "Done.", "timestamp": 1770000101, "message_id": "assistant-1"}
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let result = await viewModel.submitStreamingMessage("one more thing", behavior: .steer)
        XCTAssertEqual(result, .executed(message: nil))

        await fulfillment(of: [newTurn], timeout: 5)
        XCTAssertEqual(newTurnMessage, "one more thing")
    }

    @MainActor
    func testRunEndedSteerStaysQueuedWhileServerReportsActive() async throws {
        let streamClient = SpySSEStreamingClient()
        let newTurn = expectation(description: "Steer text starts a new turn after the run")
        var chatStartCount = 0
        var newTurnMessage: String?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    newTurnMessage = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String
                    newTurn.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": jsonReply(
                #"{"accepted":false,"fallback":"not_running","stream_id":null}"#),
            "/api/chat/stream/status": jsonReply(#"{"active":true,"stream_id":"stream-1"}"#),
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let result = await viewModel.submitStreamingMessage("one more thing", behavior: .steer)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.queuedMessagesReceipt, "Queued, sends when this run finishes")
        XCTAssertEqual(viewModel.activeStreamID, "stream-1")
        XCTAssertEqual(chatStartCount, 1)

        streamClient.emit(.streamEnd)
        await fulfillment(of: [newTurn], timeout: 5)
        XCTAssertEqual(newTurnMessage, "one more thing")
    }

    @MainActor
    func testRunEndedSteerWithoutReplyWaitsForTheLiveStream() async throws {
        let streamClient = SpySSEStreamingClient()
        let newTurn = expectation(description: "Steer text starts a new turn after the stream ends")
        var chatStartCount = 0
        var newTurnMessage: String?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    newTurnMessage = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String
                    newTurn.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": jsonReply(
                #"{"accepted":false,"fallback":"stream_dead","stream_id":null}"#),
            "/api/chat/stream/status": jsonReply(#"{"active":false,"stream_id":"stream-1"}"#),
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "messages": [
                  {"role": "user", "content": "Start a response", "message_id": "user-1"}
                ]
              }
            }
            """),
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let result = await viewModel.submitStreamingMessage("one more thing", behavior: .steer)

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.queuedMessagesReceipt, "Queued, sends when this run finishes")
        XCTAssertEqual(viewModel.activeStreamID, "stream-1")
        XCTAssertEqual(chatStartCount, 1)

        streamClient.emit(.streamEnd)
        await fulfillment(of: [newTurn], timeout: 5)
        XCTAssertEqual(newTurnMessage, "one more thing")
    }

    @MainActor
    func testServerQueuedSteerLeavesFilesStagedDuringTheRequest() async throws {
        let streamClient = SpySSEStreamingClient()
        let steerStarted = expectation(description: "Steer request started")
        let releaseSteer = DispatchSemaphore(value: 0)
        let queuedSend = expectation(description: "Queued message starts a new turn")
        var uploadCount = 0
        var chatStartCount = 0
        var queuedStartBody: [String: Any]?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                uploadCount += 1
                if uploadCount == 1 {
                    return Self.notesUploadResponse(for: request)
                }
                return apiTestJSONResponse("""
                {
                  "filename": "later.txt",
                  "path": "/tmp/workspace/later.txt",
                  "size": 5,
                  "mime": "text/plain",
                  "is_image": false
                }
                """, for: request)
            },
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    queuedStartBody = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                    queuedSend.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": { request in
                steerStarted.fulfill()
                XCTAssertEqual(releaseSteer.wait(timeout: .now() + .seconds(5)), .success)
                return apiTestJSONResponse(
                    #"{"accepted":false,"fallback":"gateway_steer_queued","stream_id":"stream-1"}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let steer = Task { @MainActor in
            await viewModel.submitStreamingMessage("also read this", behavior: .steer)
        }
        defer { releaseSteer.signal() }
        await fulfillment(of: [steerStarted], timeout: 2)
        await viewModel.uploadAttachment(data: Data("later".utf8), filename: "later.txt")
        releaseSteer.signal()
        let result = await steer.value

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.queuedMessagesReceipt, "Queued, sends when this run finishes")
        XCTAssertEqual(viewModel.pendingAttachments.map(\.path), ["/tmp/workspace/later.txt"])

        streamClient.emit(.streamEnd)
        await fulfillment(of: [queuedSend], timeout: 5)
        let attachments = queuedStartBody?["attachments"] as? [[String: Any]]
        XCTAssertEqual(attachments?.compactMap { $0["path"] as? String }, ["/tmp/workspace/notes.txt"])
    }

    @MainActor
    func testSteerRefusedAfterRunEndsSendsAsNewMessage() async throws {
        let streamClient = SpySSEStreamingClient()
        let steerStarted = expectation(description: "Steer request started")
        let releaseSteer = DispatchSemaphore(value: 0)
        let newTurn = expectation(description: "Steer text starts a new turn")
        var chatStartCount = 0
        var newTurnMessage: String?
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    let body = try XCTUnwrap(apiTestBodyData(from: request))
                    newTurnMessage = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String
                    newTurn.fulfill()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
            "/api/chat/steer": { request in
                steerStarted.fulfill()
                XCTAssertEqual(releaseSteer.wait(timeout: .now() + .seconds(5)), .success)
                return apiTestJSONResponse(
                    #"{"accepted":false,"fallback":"no_cached_agent","stream_id":null}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let steer = Task { @MainActor in
            await viewModel.submitStreamingMessage("one more thing", behavior: .steer)
        }
        defer { releaseSteer.signal() }
        await fulfillment(of: [steerStarted], timeout: 2)
        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)
        releaseSteer.signal()
        let result = await steer.value

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertNil(viewModel.steerFailureMessage)
        await fulfillment(of: [newTurn], timeout: 5)
        XCTAssertEqual(newTurnMessage, "one more thing")
    }

    @MainActor
    func testSteerNetworkErrorAfterRunEndsShowsSendError() async throws {
        let streamClient = SpySSEStreamingClient()
        let steerStarted = expectation(description: "Steer request started")
        let releaseSteer = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/steer": { request in
                steerStarted.fulfill()
                XCTAssertEqual(releaseSteer.wait(timeout: .now() + .seconds(5)), .success)
                throw URLError(.notConnectedToInternet)
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)

        let steer = Task { @MainActor in
            await viewModel.submitStreamingMessage("hint", behavior: .steer)
        }
        defer { releaseSteer.signal() }
        await fulfillment(of: [steerStarted], timeout: 2)
        streamClient.emit(.streamEnd)
        releaseSteer.signal()
        let result = await steer.value

        XCTAssertEqual(result, .notDelivered)
        XCTAssertNil(viewModel.steerFailureMessage)
        XCTAssertEqual(
            viewModel.sendErrorMessage,
            "This device is offline. Connect to the internet, then try again."
        )
        guard case let .network(underlying)? = viewModel.lastError as? APIError else {
            return XCTFail("Expected the steer's network error, got \(String(describing: viewModel.lastError))")
        }
        XCTAssertEqual((underlying as? URLError)?.code, .notConnectedToInternet)
    }

    @MainActor
    func testAcceptedSteerCarriesAttachmentNote() async throws {
        let attachmentStore = RecordingSendDraftAttachmentStore()
        var steerText: String?
        let viewModel = try makeViewModel(draftAttachmentStore: attachmentStore, handler: routes([
            "/api/upload": { request in
                return Self.notesUploadResponse(for: request)
            },
            "/api/chat/start": chatStarted(),
            "/api/chat/steer": { request in
                let body = try XCTUnwrap(apiTestBodyData(from: request))
                steerText = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["text"] as? String
                return apiTestJSONResponse(
                    #"{"accepted":true,"fallback":null,"stream_id":"stream-123"}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await viewModel.submitStreamingMessage("also read this", behavior: .steer)

        let expectedText = """
        also read this

        [Attached files for this steer: /tmp/workspace/notes.txt]
        Use the file tools/read_file to inspect these documents if needed.
        """
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(steerText, expectedText)
        XCTAssertTrue(viewModel.pendingAttachments.isEmpty)
        let deletedNames = await attachmentStore.deletedNames()
        XCTAssertEqual(deletedNames, ["saved-1-notes.txt"])
        let echo = try XCTUnwrap(viewModel.messages.last)
        XCTAssertTrue(echo.isSteerMessage)
        XCTAssertEqual(echo.content, expectedText)
    }

    private static func notesUploadResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        apiTestJSONResponse("""
        {
          "filename": "notes.txt",
          "path": "/tmp/workspace/notes.txt",
          "size": 5,
          "mime": "text/plain",
          "is_image": false
        }
        """, for: request)
    }

    @MainActor
    func testQueuedSlashMessageFailureDoesNotRetryInTightLoop() async throws {
        let streamClient = SpySSEStreamingClient()
        var startChatAttempts = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": { request in
                startChatAttempts += 1
                if startChatAttempts == 1 || startChatAttempts >= 7 {
                    return try chatStarted()(request)
                }
                return apiTestJSONResponse(
                    #"{"session_id": "session-abc", "error": "server unreachable"}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("first message")
        XCTAssertTrue(didStart)
        XCTAssertNotNil(viewModel.activeStreamID)

        let queueCommand = try XCTUnwrap(SlashCommandCatalog.command(named: "queue"))
        let queued = await viewModel.executeSlashCommand(queueCommand, args: "retry-me")
        XCTAssertEqual(queued, .executed(message: nil))

        let attemptsBeforeDrain = startChatAttempts

        streamClient.emit(.streamEnd)
        XCTAssertNil(viewModel.activeStreamID)

        await waitUntil("the drained send failed") { viewModel.sendErrorMessage != nil }

        let drainedAttempts = startChatAttempts - attemptsBeforeDrain

        XCTAssertEqual(
            drainedAttempts,
            1,
            "A failed queued send should be attempted exactly once, not retried in a loop. "
                + "Observed \(drainedAttempts) drained attempt(s)."
        )
        let status = await viewModel.executeSlashCommand(try XCTUnwrap(SlashCommandCatalog.command(named: "status")))
        guard case let .executed(message) = status, let statusText = message else {
            return XCTFail("Expected /status to return an executed message, got \(status).")
        }
        XCTAssertTrue(
            statusText.contains("Queued messages: 1"),
            "The failed queued message should still be queued. Status was:\n\(statusText)"
        )
    }

    @MainActor
    func testSuccessfulQueuedSendDeletesItsDurableDraftCopy() async throws {
        let streamClient = SpySSEStreamingClient()
        let attachmentStore = RecordingSendDraftAttachmentStore()
        var chatStartCount = 0
        let viewModel = try makeViewModel(
            streamClient: streamClient,
            draftAttachmentStore: attachmentStore,
            handler: routes([
                "/api/upload": jsonReply("""
                {
                  "filename": "notes.txt",
                  "path": "/tmp/workspace/notes.txt",
                  "size": 5,
                  "mime": "text/plain",
                  "is_image": false
                }
                """),
                "/api/chat/start": { request in
                    chatStartCount += 1
                    return apiTestJSONResponse(
                        """
                        {"session_id":"session-abc","stream_id":"stream-\(chatStartCount)"}
                        """,
                        for: request
                    )
                },
            ])
        )

        let didStartFirstMessage = await viewModel.sendMessage("first message")
        XCTAssertTrue(didStartFirstMessage)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        let queueCommand = try XCTUnwrap(SlashCommandCatalog.command(named: "queue"))
        let queued = await viewModel.executeSlashCommand(queueCommand, args: "queued message")
        XCTAssertEqual(queued, .executed(message: nil))

        streamClient.emit(.streamEnd)
        await waitUntil("the queued send started") { viewModel.activeStreamID == "stream-2" }
        let deletedNames = await attachmentStore.deletedNames()

        XCTAssertEqual(deletedNames, ["saved-1-notes.txt"])
    }

    @MainActor
    func testLeavingChatHandsOverQueuedMessagesInOrder() async throws {
        let streamClient = SpySSEStreamingClient()
        var chatStartCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                return Self.notesUploadResponse(for: request)
            },
            "/api/chat/start": { request in
                chatStartCount += 1
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        let first = await viewModel.submitStreamingMessage("first", behavior: .queue)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        let second = await viewModel.submitStreamingMessage("second", behavior: .queue)
        XCTAssertEqual(first, .executed(message: nil))
        XCTAssertEqual(second, .executed(message: nil))
        XCTAssertEqual(viewModel.queuedMessagesReceipt, "Queued, sends when this run finishes")

        let handedOver = viewModel.takeQueuedMessages()

        XCTAssertEqual(handedOver.map(\.text), ["first", "second"])
        XCTAssertEqual(handedOver.map { $0.attachments.map(\.path) }, [[], ["/tmp/workspace/notes.txt"]])
        XCTAssertTrue(viewModel.takeQueuedMessages().isEmpty)
        XCTAssertNil(viewModel.queuedMessagesReceipt)

        let drafts = ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60))
        let key = ChatDraftKey(serverID: "https://example.com", context: .session("session-abc"))
        drafts.setDraft("typed", for: key)
        let parked = drafts.parkQueuedMessages(handedOver, for: key)
        XCTAssertEqual(parked?.text, "first\n\nsecond\n\ntyped")
        XCTAssertEqual(parked?.attachments.map(\.file), ["saved-1-notes.txt"])

        streamClient.emit(.streamEnd)
        await drainMainActor()
        XCTAssertNil(viewModel.activeStreamID)
        XCTAssertFalse(viewModel.messages.contains { $0.content == "first" })
        XCTAssertEqual(chatStartCount, 1)
    }

    @MainActor
    func testReturningToChatDoesNotRestoreQueueReceipt() async throws {
        let streamClient = SpySSEStreamingClient()
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/cancel": jsonReply(#"{"ok":false}"#),
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        streamClient.emit(.token("Partial answer."), lastEventID: "stream-123:3")
        for (message, behavior) in [("queued", StreamingSendBehavior.queue), ("interrupting", .interrupt)] {
            let result = await viewModel.submitStreamingMessage(message, behavior: behavior)
            if case .executed(let notice?) = result {
                viewModel.pinLocalNoticeMessage(notice)
            }
        }
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")

        XCTAssertEqual(viewModel.takeQueuedMessages().map(\.text), ["interrupting", "queued"])
        viewModel.suspendStreamForNavigation()

        let reopened = try makeViewModel(streamClient: SpySSEStreamingClient(), handler: routes([
            "/api/session": jsonReply("""
            {
              "session": {
                "session_id": "session-abc",
                "title": "Planning",
                "active_stream_id": "stream-123",
                "messages": [
                  {"role": "user", "content": "Keep working", "timestamp": 1770000100, "message_id": "user-1"}
                ]
              }
            }
            """),
            "/api/chat/stream/status": jsonReply(#"{"active":true,"stream_id":"stream-123","replay_available":true}"#),
        ]))
        await reopened.loadMessages()
        await reopened.reconnectStreamIfNeeded()

        XCTAssertEqual(reopened.messages.last?.content, "Partial answer.")
        XCTAssertEqual(reopened.pinnedLocalNotices, [])
        XCTAssertNil(reopened.queuedMessagesReceipt)
    }

    @MainActor
    func testInterruptParkedWhileCancelIsInFlightReportsNoQueue() async throws {
        let streamClient = SpySSEStreamingClient()
        let cancelStarted = expectation(description: "Cancel started")
        let releaseCancel = DispatchSemaphore(value: 0)
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/chat/start": chatStarted(),
            "/api/chat/cancel": { request in
                cancelStarted.fulfill()
                releaseCancel.wait()
                return apiTestJSONResponse(#"{"ok":false}"#, for: request)
            },
        ]))

        let didStart = await viewModel.sendMessage("Keep working")
        XCTAssertTrue(didStart)
        let interrupt = Task { await viewModel.submitStreamingMessage("interrupting", behavior: .interrupt) }
        defer { releaseCancel.signal() }
        await fulfillment(of: [cancelStarted], timeout: 2)

        XCTAssertEqual(viewModel.takeQueuedMessages().map(\.text), ["interrupting"])
        releaseCancel.signal()
        let result = await interrupt.value

        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(viewModel.activeStreamID, "stream-123")
        XCTAssertNil(viewModel.queuedMessagesReceipt)
    }

    @MainActor
    func testQueueParkedDuringADrainedSendKeepsItsFilesInTheComposer() async throws {
        let streamClient = SpySSEStreamingClient()
        let drainedSendStarted = expectation(description: "Drained send started")
        let releaseDrainedSend = DispatchSemaphore(value: 0)
        var chatStartCount = 0
        let viewModel = try makeViewModel(streamClient: streamClient, handler: routes([
            "/api/upload": { request in
                return Self.notesUploadResponse(for: request)
            },
            "/api/chat/start": { request in
                chatStartCount += 1
                if chatStartCount == 2 {
                    drainedSendStarted.fulfill()
                    releaseDrainedSend.wait()
                }
                return apiTestJSONResponse(
                    #"{"session_id":"session-abc","stream_id":"stream-\#(chatStartCount)"}"#,
                    for: request
                )
            },
        ]))

        let didStart = await viewModel.sendMessage("Start a response")
        XCTAssertTrue(didStart)
        _ = await viewModel.submitStreamingMessage("first", behavior: .queue)
        await viewModel.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        _ = await viewModel.submitStreamingMessage("second", behavior: .queue)

        streamClient.emit(.streamEnd)
        defer { releaseDrainedSend.signal() }
        await fulfillment(of: [drainedSendStarted], timeout: 2)
        let parked = viewModel.takeQueuedMessages()
        XCTAssertEqual(parked.map(\.text), ["second"])
        viewModel.appendPendingAttachments(parked.flatMap(\.attachments))
        releaseDrainedSend.signal()

        await waitUntil("the drained send started") { viewModel.activeStreamID == "stream-2" }
        await drainMainActor()
        XCTAssertEqual(viewModel.pendingAttachments.map(\.path), ["/tmp/workspace/notes.txt"])
    }

    @MainActor
    private func assertUnsupported(_ result: SlashCommandExecutionResult, file: StaticString = #filePath, line: UInt = #line) {
        guard case .unsupported = result else {
            return XCTFail("Expected a refusal, got \(result)", file: file, line: line)
        }
    }

    private func drainMainActor() async {
        for _ in 0..<3 { await Task.yield() }
        await Task { @MainActor in }.value
    }

    @MainActor
    func testCancellingACallerDoesNotAbortTheSkillLoad() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/skills")
            return apiTestJSONResponse(#"{"skills": [{"name": "handoff"}]}"#, for: request)
        }

        let caller = Task { await viewModel.loadSkillSlashSuggestions() }
        caller.cancel()
        await caller.value

        XCTAssertEqual(viewModel.skillSlashSuggestions.map(\.slashName), ["handoff"])
    }

    @MainActor
    func testAFailedSkillLoadIsRetriedByTheNextCaller() async throws {
        var attempts = 0
        let viewModel = try makeViewModel { request in
            attempts += 1
            guard attempts > 1 else {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            }
            return apiTestJSONResponse(#"{"skills": [{"name": "handoff"}]}"#, for: request)
        }

        await viewModel.loadSkillSlashSuggestions()
        XCTAssertTrue(viewModel.skillSlashSuggestions.isEmpty)

        await viewModel.loadSkillSlashSuggestions()
        XCTAssertEqual(viewModel.skillSlashSuggestions.map(\.slashName), ["handoff"])
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testCancellingACallerDoesNotAbortThePersonalityLoad() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/personalities")
            return apiTestJSONResponse(#"{"personalities": [{"name": "mentor"}]}"#, for: request)
        }

        let caller = Task { await viewModel.loadPersonalitySuggestions() }
        caller.cancel()
        await caller.value

        XCTAssertEqual(viewModel.personalitySuggestions, ["none", "mentor"])
    }

    @MainActor
    func testAFailedPersonalityLoadIsRetriedByTheNextCaller() async throws {
        var attempts = 0
        let viewModel = try makeViewModel { request in
            attempts += 1
            guard attempts > 1 else {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            }
            return apiTestJSONResponse(#"{"personalities": [{"name": "mentor"}]}"#, for: request)
        }

        await viewModel.loadPersonalitySuggestions()
        XCTAssertEqual(viewModel.personalitySuggestions, ["none"])

        await viewModel.loadPersonalitySuggestions()
        XCTAssertEqual(viewModel.personalitySuggestions, ["none", "mentor"])
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testAConcurrentCallerJoinsTheInFlightPersonalityLoad() async throws {
        let requestStarted = XCTestExpectation(description: "personality request started")
        let releaseResponse = DispatchSemaphore(value: 0)
        var attempts = 0
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/personalities")
            attempts += 1
            requestStarted.fulfill()
            _ = releaseResponse.wait(timeout: .now() + 5)
            return apiTestJSONResponse(#"{"personalities": [{"name": "mentor"}]}"#, for: request)
        }

        let first = Task { await viewModel.loadPersonalitySuggestions() }
        await fulfillment(of: [requestStarted], timeout: 5)

        let second = Task { await viewModel.loadPersonalitySuggestions() }
        await Task.yield()
        releaseResponse.signal()

        await first.value
        await second.value

        XCTAssertEqual(viewModel.personalitySuggestions, ["none", "mentor"])
        XCTAssertEqual(attempts, 1)
    }

    @MainActor
    func testOfflineSlashListsWaitForTheReconnect() async throws {
        let context = try makeContext()
        try CacheStore.cacheMessages(
            [ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user")],
            serverURL: try XCTUnwrap(URL(string: "https://example.test")),
            sessionID: "session-abc",
            in: context
        )
        let sessionRequests = LockedCounter()
        let asked = LockedStrings()
        let viewModel = try makeViewModel { request in
            let path = request.url?.path ?? ""
            switch path {
            case "/api/session":
                guard sessionRequests.increment() > 1 else { throw URLError(.timedOut) }
                return apiTestJSONResponse(#"{"session": {"session_id": "session-abc", "messages": []}}"#, for: request)
            case "/api/personalities":
                asked.append(path)
                return apiTestJSONResponse(#"{"personalities": [{"name": "mentor"}]}"#, for: request)
            default:
                asked.append(path)
                return apiTestJSONResponse(#"{"skills": [{"name": "handoff"}]}"#, for: request)
            }
        }

        await viewModel.loadMessages(modelContext: context)
        XCTAssertTrue(viewModel.showsOfflineCache)
        await viewModel.loadPersonalitySuggestions()
        await viewModel.loadSkillSlashSuggestions()

        XCTAssertEqual(asked.values, [])

        await viewModel.loadMessages(modelContext: context)
        XCTAssertFalse(viewModel.showsOfflineCache)
        await viewModel.loadPersonalitySuggestions()
        await viewModel.loadSkillSlashSuggestions()

        XCTAssertEqual(viewModel.personalitySuggestions, ["none", "mentor"])
        XCTAssertEqual(viewModel.skillSlashSuggestions.map(\.slashName), ["handoff"])
    }

    @MainActor
    func testTheFirstSkillCatalogSignalsATranscriptRelayout() async throws {
        let viewModel = try makeViewModel { request in
            XCTAssertEqual(request.url?.path, "/api/skills")
            return apiTestJSONResponse(#"{"skills": [{"name": "handoff"}]}"#, for: request)
        }

        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 0)
        XCTAssertTrue(viewModel.skillChipCatalog.isEmpty)

        await viewModel.loadSkillSlashSuggestions()

        XCTAssertEqual(viewModel.skillChipCatalog.label(forSlug: "handoff"), "handoff")
        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 1)
    }

    private func fileListingJSON(for path: String) -> String? {
        switch path {
        case ".":
            return #"{"path": ".", "entries": [{"name": "a", "path": "a", "type": "dir", "is_dir": true}]}"#
        case "a":
            return #"{"path": "a", "entries": [{"name": "b.md", "path": "a/b.md", "type": "file"}, {"name": "c.md", "path": "a/c.md", "type": "file"}]}"#
        default:
            return nil
        }
    }

    private func listedPath(in request: URLRequest) -> String {
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        return components?.queryItems?.first { $0.name == "path" }?.value ?? "."
    }

    @MainActor
    func testTheAtPanelListsTheSessionsWorkspace() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            XCTAssertEqual(request.url?.path, "/api/list")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "session_id" }?.value, "session-abc")
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }
        XCTAssertTrue(viewModel.offersFilePathSearch)

        await viewModel.searchFilePaths("a/")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertEqual(viewModel.filePathSearch.matches.map(\.path), ["a/b.md", "a/c.md"])
    }

    @MainActor
    func testARestoredDraftReferenceIsConfirmedAgainstTheWorkspace() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            XCTAssertEqual(request.url?.path, "/api/list")
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))

        await viewModel.loadFileChipReferences(draft: "read @a/b.md please")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertTrue(viewModel.fileChipPaths.contains("a/b.md"))
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 1)
    }

    @MainActor
    func testACandidateItsFolderDoesNotHoldIsNeverDrawnAsAChip() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        await viewModel.loadFileChipReferences(draft: "see @a/missing.md now")
        await viewModel.loadFileChipReferences(draft: "see @a/missing.md now")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/missing.md"))
        XCTAssertEqual(viewModel.transcriptRelayoutScrollToken, 0)
    }

    @MainActor
    func testAnOfflineDraftReferenceWaitsForTheReconnect() async throws {
        let context = try makeContext()
        try CacheStore.cacheMessages(
            [ChatMessage(role: "user", content: "Cached question", timestamp: 1_770_000_001, messageId: "cached-user")],
            serverURL: try XCTUnwrap(URL(string: "https://example.test")),
            sessionID: "session-abc",
            in: context
        )
        let sessionRequests = LockedCounter()
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            if request.url?.path == "/api/session" {
                guard sessionRequests.increment() > 1 else { throw URLError(.timedOut) }
                return apiTestJSONResponse(#"{"session": {"session_id": "session-abc", "messages": []}}"#, for: request)
            }
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        await viewModel.loadMessages(modelContext: context)
        XCTAssertTrue(viewModel.showsOfflineCache)
        await viewModel.loadFileChipReferences(draft: "read @a/b.md please")

        XCTAssertEqual(listed.values, [])

        await viewModel.loadMessages(modelContext: context)
        XCTAssertFalse(viewModel.showsOfflineCache)
        await viewModel.loadFileChipReferences(draft: "read @a/b.md please")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    @MainActor
    func testTwoReferencesInOneFolderCostOneListing() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        await viewModel.loadFileChipReferences(draft: "@a/b.md and @a/c.md together")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/c.md"))
    }

    @MainActor
    func testACancelledCallerDoesNotCancelTheConfirmation() async throws {
        let listed = LockedStrings()
        let listingStarted = expectation(description: "listing started")
        let releaseListing = DispatchSemaphore(value: 0)

        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            listed.append(path)
            listingStarted.fulfill()
            releaseListing.wait()
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        let cancelled = Task { await viewModel.loadFileChipReferences(draft: "@a/b.md here") }
        await fulfillment(of: [listingStarted], timeout: 5)
        cancelled.cancel()
        releaseListing.signal()

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    @MainActor
    func testAFailedListingIsRetriedByTheNextCaller() async throws {
        let attempts = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            attempts.append(path)
            if attempts.values.count == 1 {
                return apiTestJSONResponse(#"{"error": "boom"}"#, for: request, status: 500)
            }
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")
        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")

        XCTAssertEqual(attempts.values, ["a", "a"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    @MainActor
    func testASentMessageReferenceIsConfirmedAfterTheTranscriptLoads() async throws {
        let viewModel = try makeViewModel { [self] request in
            switch request.url?.path {
            case "/api/session":
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {
                        "role": "user",
                        "content": "look at @a/b.md",
                        "timestamp": 1770000100,
                        "message_id": "user-1"
                      }
                    ]
                  }
                }
                """, for: request)
            case "/api/list":
                let path = listedPath(in: request)
                return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        await viewModel.loadFileChipReferences(draft: "")

        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    @MainActor
    func testAPickedPathIsNeverRecheckedAgainstTheServer() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        viewModel.recordFileChipReference("a/b.md")
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")

        XCTAssertTrue(listed.values.isEmpty)
    }

    @MainActor
    func testAWorkspaceChangeDropsConfirmedFileChipsAndAsksAgain() async throws {
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            guard request.url?.path == "/api/list" else {
                return apiTestJSONResponse(#"""
                {"session": {"session_id": "session-abc", "workspace": "/tmp/other", "model": "gpt-5.4"}}
                """#, for: request)
            }
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
        }

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")
        viewModel.recordFileChipReference("a/c.md")
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/c.md"))
        let scopeBefore = viewModel.fileChipScopeRevision

        await viewModel.selectWorkspacePath("/tmp/other")

        XCTAssertTrue(viewModel.fileChipPaths.isEmpty)
        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/c.md"))
        XCTAssertGreaterThan(viewModel.fileChipScopeRevision, scopeBefore)

        await viewModel.loadFileChipReferences(draft: "@a/b.md here")

        XCTAssertEqual(listed.values, ["a", "a"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    @MainActor
    func testAWebuiWorkspaceSwitchLeavesAnOpenPanelsQueryAlone() async throws {
        let viewModel = try makeViewModel { request in
            apiTestJSONResponse(#"""
            {"session": {"session_id": "session-abc", "workspace": "/tmp/other", "model": "gpt-5.4"}}
            """#, for: request)
        }
        let panelScope = viewModel.filePathSearch.scopeRevision
        let chipScope = viewModel.fileChipScopeRevision

        await viewModel.selectWorkspacePath("/tmp/other")

        XCTAssertGreaterThan(viewModel.fileChipScopeRevision, chipScope, "the switch still resets")
        XCTAssertEqual(viewModel.filePathSearch.scopeRevision, panelScope)
    }

    @MainActor
    func testAWorkspaceChangeCancelsTheConfirmationPassInFlight() async throws {
        let listed = LockedStrings()
        let listingStarted = expectation(description: "first listing started")
        let releaseListing = DispatchSemaphore(value: 0)

        let viewModel = try makeViewModel { [self] request in
            guard request.url?.path == "/api/list" else {
                return apiTestJSONResponse(#"""
                {"session": {"session_id": "session-abc", "workspace": "/tmp/other", "model": "gpt-5.4"}}
                """#, for: request)
            }

            let path = listedPath(in: request)
            listed.append(path)
            if listed.values.count == 1 {
                listingStarted.fulfill()
                releaseListing.wait()
            }
            return apiTestJSONResponse(
                #"{"path": "\#(path)", "entries": [{"name": "b.md", "path": "\#(path)/b.md", "type": "file"}]}"#,
                for: request
            )
        }

        let draft = "@a/b.md and @e/b.md here"
        let stale = Task { await viewModel.loadFileChipReferences(draft: draft) }
        await fulfillment(of: [listingStarted], timeout: 5)

        await viewModel.selectWorkspacePath("/tmp/other")
        releaseListing.signal()
        await stale.value

        XCTAssertEqual(listed.values, ["a"])
        XCTAssertTrue(viewModel.fileChipPaths.isEmpty)

        await viewModel.loadFileChipReferences(draft: draft)

        XCTAssertEqual(listed.values, ["a", "a", "e"])
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "e/b.md"))
    }

    @MainActor
    func testEveryFolderIsAnsweredBeyondOneBatch() async throws {
        let folders = (0..<25).map { "d\($0)" }
        let listed = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            let path = listedPath(in: request)
            listed.append(path)
            return apiTestJSONResponse(
                #"{"path": "\#(path)", "entries": [{"name": "f.md", "path": "\#(path)/f.md", "type": "file"}]}"#,
                for: request
            )
        }

        let draft = folders.map { "@\($0)/f.md" }.joined(separator: " ") + " done"
        await viewModel.loadFileChipReferences(draft: draft)

        XCTAssertEqual(listed.values, folders)
        for folder in folders {
            XCTAssertTrue(
                viewModel.composerChipCatalog.containsFile(path: "\(folder)/f.md"),
                "\(folder)/f.md was never confirmed"
            )
        }
    }

    @MainActor
    func testReplacingAMiddleUserMessageIsRescanned() async throws {
        let loads = LockedStrings()
        let viewModel = try makeViewModel { [self] request in
            switch request.url?.path {
            case "/api/session":
                loads.append("session")
                let firstUserContent = loads.values.count == 1 ? "hello" : "look at @a/b.md"
                return apiTestJSONResponse("""
                {
                  "session": {
                    "session_id": "session-abc",
                    "title": "Planning",
                    "messages": [
                      {"role": "user", "content": "\(firstUserContent)", "timestamp": 1770000100, "message_id": "user-1"},
                      {"role": "assistant", "content": "sure", "timestamp": 1770000101, "message_id": "assistant-1"},
                      {"role": "user", "content": "thanks", "timestamp": 1770000102, "message_id": "user-2"}
                    ]
                  }
                }
                """, for: request)
            case "/api/list":
                let path = listedPath(in: request)
                return apiTestJSONResponse(try XCTUnwrap(fileListingJSON(for: path)), for: request)
            default:
                XCTFail("Unexpected request path: \(request.url?.path ?? "nil")")
                throw URLError(.badURL)
            }
        }

        await viewModel.loadMessages()
        await viewModel.loadFileChipReferences(draft: "")
        let revisionBefore = viewModel.transcriptRevision
        XCTAssertFalse(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))

        await viewModel.loadMessages()

        XCTAssertEqual(viewModel.messages.count, 3)
        XCTAssertEqual(viewModel.messages.last?.messageId, "user-2")
        XCTAssertGreaterThan(viewModel.transcriptRevision, revisionBefore)

        await viewModel.loadFileChipReferences(draft: "")

        XCTAssertTrue(viewModel.composerChipCatalog.containsFile(path: "a/b.md"))
    }

    private static func ttsUnavailableResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 503,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(#"{"error": "TTS engine unavailable"}"#.utf8))
    }

    private func makeEphemeralUserDefaults() throws -> UserDefaults {
        let suiteName = "HermesMobileTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        return userDefaults
    }

    @MainActor
    private func makeViewModel(
        streamClient: SSEStreamingClient? = nil,
        approvalStreamClient: SSEStreamingClient? = nil,
        clarifyStreamClient: SSEStreamingClient? = nil,
        sessionSummary: SessionSummary? = nil,
        liveActivityManager: (any AgentLiveActivityManaging)? = nil,
        pollingIntervals: ChatPollingIntervals = .standard,
        steeringConfirmationDismissDelay: @escaping @Sendable () async throws -> Void = {
            // test-wait: a factory default no test waits out; tests that dismiss pass their own.
            try await Task.sleep(nanoseconds: 3_000_000_000)
        },
        streamingScrollCoalescingDelayNanoseconds: UInt64 = 16_000_000,
        renderOnDeviceSpeech: @escaping @MainActor (String) async throws -> Data = { _ in SpyOnDeviceSpeech.audio },
        listenSpeedChangeSettleDelay: @escaping @Sendable () async throws -> Void = {
            // test-wait: a factory default no test waits out; tests that settle pass their own.
            try await Task.sleep(nanoseconds: 1_000_000_000)
        },
        listenAudioSession: (any ListenAudioSessionControlling)? = nil,
        listenRemoteControlCenter: (any ListenRemoteControlControlling)? = nil,
        listenAudioPlayerFactory: (@MainActor (Data) throws -> any ListenAudioPlaying)? = nil,
        draftAttachmentStore: any ChatDraftAttachmentStoring = RecordingSendDraftAttachmentStore(),
        draftStore: ChatDraftStore? = nil,
        userDefaults: UserDefaults = .standard,
        serverURL: URL? = nil,
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) throws -> ChatViewModel {
        MockURLProtocol.requestHandler = handler

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let urlSession = URLSession(configuration: configuration)
        let server = try XCTUnwrap(serverURL ?? URL(string: "https://example.test"))
        let client = APIClient(baseURL: server, session: urlSession)
        let summary: SessionSummary
        if let sessionSummary {
            summary = sessionSummary
        } else {
            summary = try makeSession()
        }

        let resolvedStreamClient = streamClient ?? SpySSEStreamingClient()
        let viewModel = ChatViewModel(
            session: summary,
            server: server,
            client: client,
            streamClient: resolvedStreamClient,
            approvalStreamClient: approvalStreamClient ?? SpySSEStreamingClient(),
            clarifyStreamClient: clarifyStreamClient ?? SpySSEStreamingClient(),
            liveActivityManager: liveActivityManager ?? SpyChatLiveActivityManager(),
            pollingIntervals: pollingIntervals,
            steeringConfirmationDismissDelay: steeringConfirmationDismissDelay,
            streamingScrollCoalescingDelayNanoseconds: streamingScrollCoalescingDelayNanoseconds,
            renderOnDeviceSpeech: renderOnDeviceSpeech,
            listenSpeedChangeSettleDelay: listenSpeedChangeSettleDelay,
            listenAudioSession: listenAudioSession ?? SpyListenAudioSession(),
            listenRemoteControlCenter: listenRemoteControlCenter ?? SpyListenRemoteControlCenter(),
            listenAudioPlayerFactory: { source in
                guard let listenAudioPlayerFactory, case .data(let data) = source else {
                    return try ListenAudioPlayer(source: source)
                }
                return try listenAudioPlayerFactory(data)
            },
            draftAttachmentStore: draftAttachmentStore,
            draftStore: draftStore,
            userDefaults: userDefaults
        )

        if let spyStreamClient = resolvedStreamClient as? SpySSEStreamingClient {
            spyStreamClient.flushPendingStreamingContent = { [weak viewModel] in
                viewModel?.flushPendingStreamingContent()
            }
        }

        return viewModel
    }

    private func makeSession(
        title: String = "Planning",
        model: String? = "gpt-5.4",
        modelProvider: String? = nil,
        profile: String? = nil
    ) throws -> SessionSummary {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let modelJSON = model.map { ",\n              \"model\": \"\($0)\"" } ?? ""
        let modelProviderJSON = modelProvider.map { ",\n              \"model_provider\": \"\($0)\"" } ?? ""
        let profileJSON = profile.map { ",\n              \"profile\": \"\($0)\"" } ?? ""
        return try decoder.decode(
            SessionSummary.self,
            from: Data("""
            {
              "session_id": "session-abc",
              "title": "\(title)",
              "workspace": "/tmp/workspace"\(modelJSON)\(modelProviderJSON)\(profileJSON)
            }
            """.utf8)
        )
    }

    private func makeSessionDetail(_ json: String) throws -> SessionDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SessionDetail.self, from: Data(json.utf8))
    }

    private func makeContext() throws -> ModelContext {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: CachedSession.self,
            CachedMessage.self,
            configurations: configuration
        )
        return ModelContext(container)
    }

    private func makeJPEGData(size: CGSize) throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
        }

        return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
    }

    private func maxPixelDimension(in data: Data) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        )
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? NSNumber).intValue
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? NSNumber).intValue
        return max(width, height)
    }
}

@MainActor final class ListenSynthesisTests: XCTestCase {
    private static let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "http://hermes.local:9120")!,
                                                  username: "user", password: "fixture")

    private var engine: HermesConversation?
    private let host = BotSocketHost()

    override func tearDown() {
        engine?.suspend()
        engine = nil
        HermesHostFixture.reset()
        super.tearDown()
    }

    func testOnlyLiveReplyTextPlaysAndEachToolBoundaryDrainsInOrder() async throws {
        let before = SpyReplyPlayer(), after = SpyReplyPlayer()
        var players = [before, after]
        let speech = SpyOnDeviceSpeech()
        var sockets: [BotScriptedSocket] = []
        let tail = (1...16).map { Data([UInt8($0), 0]) }
        let firstAudio = expectation(description: "The first sentence played before the tool started")
        before.onPlay = { firstAudio.fulfill() }
        after.onPlay = { XCTAssertTrue(before.didCompletePlayback) }
        let model = await openHermesChat(speech: speech, target: .canonicalChat(profile: "work"), socket: { _ in
            let socket = BotScriptedSocket(ready: nil)
            let first = sockets.isEmpty
            sockets.append(socket)
            socket.withholdReply = { [weak socket] frame in
                if let text = frame["text"].text {
                    socket?.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
                    socket?.enqueue(.data(Data(text.utf8)))
                } else if frame["done"].flag == true {
                    if first {
                        for packet in tail { socket?.enqueue(.data(packet)) }
                    }
                    socket?.enqueue(.string(#"{"type":"end"}"#))
                }
                return true
            }
            return socket
        }, livePlayer: { players.isEmpty ? SpyReplyPlayer() : players.removeFirst() })
        let engine = try XCTUnwrap(engine)
        model.suspendStreamForBackground()
        host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 3, events: [
            event(1, "message.start"), event(2, "message.delta", "Old."), event(3, "message.complete", "Old.")
        ])))
        await model.reconnectStreamIfNeeded()
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        XCTAssertEqual(model.latestRunOutcome?.ending, .completed)

        engine.wire.onEvent?(event(4, "message.start"))
        engine.wire.onEvent?(event(5, "reasoning.delta", "Thoughts"))
        engine.wire.onEvent?(event(6, "message.interim", "Progress"))
        engine.wire.onEvent?(event(7, "message.delta", "One."))
        engine.wire.onEvent?(event(7, "message.delta", "One."))
        await fulfillment(of: [firstAudio], timeout: 3)
        before.onPlay = nil
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        XCTAssertEqual(model.listeningMessageID, model.streamingAssistantMessageID)
        engine.wire.onEvent?(event(8, "tool.start"))
        engine.wire.onEvent?(event(9, "tool.complete", "Output"))
        engine.wire.onEvent?(event(10, "message.delta", "Two."))
        engine.wire.onEvent?(event(11, "message.complete", "Two."))
        XCTAssertNil(model.completedReply)
        await fulfillment(of: [before.finished], timeout: 3)
        XCTAssertFalse(before.stopped)
        before.completePlayback()
        await fulfillment(of: [after.finished], timeout: 3)
        XCTAssertEqual(before.audio.reduce(Data(), +), tail.reduce(Data("One.".utf8), +))
        XCTAssertEqual(after.audio, [Data("Two.".utf8)])
        XCTAssertEqual(sockets.count, 2)
        XCTAssertEqual(speech.spokenStrings, [])
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        after.completePlayback()
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        XCTAssertNil(model.listeningMessageID)
    }

    private func openChatDuringTool(speech: SpyOnDeviceSpeech, player: SpyReplyPlayer) async throws -> (ChatViewModel, HermesConversation) {
        let model = await openHermesChat(speech: speech, socket: { _ in
            let socket = BotScriptedSocket(ready: nil)
            socket.withholdReply = { [weak socket] frame in
                if frame["done"].flag == true { socket?.enqueue(.string(#"{"type":"fallback"}"#)) }
                return true
            }
            return socket
        }, livePlayer: { player })
        let engine = try XCTUnwrap(engine)
        engine.wire.onEvent?(event(1, "message.start"))
        engine.wire.onEvent?(event(2, "message.delta", "# A short "))
        engine.wire.onEvent?(event(3, "message.delta", "reply."))
        engine.wire.onEvent?(event(4, "tool.start"))
        await fulfillment(of: [player.finished], timeout: 3)
        return (model, engine)
    }

    func testAHostFallbackSpeaksOnceAndAnInterruptionSilencesTheRestOfTheTurn() async throws {
        let speech = SpyOnDeviceSpeech(), player = SpyReplyPlayer()
        let (model, engine) = try await openChatDuringTool(speech: speech, player: player)
        XCTAssertEqual(speech.spokenStrings, ["A short reply."])
        XCTAssertEqual(player.audio, [SpyOnDeviceSpeech.audio])

        for type in [AVAudioSession.InterruptionType.began, .ended] {
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                            userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
        }
        engine.wire.onEvent?(event(5, "message.delta", "Stay quiet."))
        XCTAssertTrue(player.stopped)
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        XCTAssertNil(model.listeningMessageID)
    }

    func testRemovingHeadphonesBetweenStretchesSilencesTheRestOfTheReply() async throws {
        let player = SpyReplyPlayer()
        let (model, engine) = try await openChatDuringTool(speech: SpyOnDeviceSpeech(), player: player)
        player.completePlayback()
        removeHeadphones()
        engine.wire.onEvent?(event(5, "message.delta", "Private result."))
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        XCTAssertNil(model.listeningMessageID)
        engine.wire.onEvent?(event(6, "message.complete", "Private result."))
        XCTAssertEqual(model.latestRunOutcome?.ending, .completed)
        XCTAssertNil(model.completedReply)
    }

    func testStopListeningStaysAvailableDuringAQuietToolUntilTheTurnEnds() async throws {
        let player = SpyReplyPlayer()
        let (model, engine) = try await openChatDuringTool(speech: SpyOnDeviceSpeech(), player: player)
        player.completePlayback()
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        XCTAssertEqual(model.listeningMessageID, try XCTUnwrap(model.streamingAssistantMessageID))
        engine.wire.onEvent?(event(5, "tool.complete"))
        engine.wire.onEvent?(event(6, "message.complete"))
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        XCTAssertNil(model.listeningMessageID)
    }

    func testAReplyWithoutDeltasGetsAnnouncedWhileThePreviousReplyStillPlays() async throws {
        let player = SpyReplyPlayer()
        let (model, engine) = try await openChatDuringTool(speech: SpyOnDeviceSpeech(), player: player)
        let playing = try XCTUnwrap(model.listeningMessageID)
        engine.wire.onEvent?(event(5, "tool.complete"))
        engine.wire.onEvent?(event(6, "message.complete"))
        engine.wire.onEvent?(event(7, "message.start"))
        let nextRun = try XCTUnwrap(model.activeStreamID)
        engine.wire.onEvent?(event(8, "message.complete", "Only at completion."))
        XCTAssertEqual(model.completedReply, .init(streamID: nextRun, text: "Only at completion."))
        XCTAssertEqual(model.listeningMessageID, playing)
        player.completePlayback()
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
    }

    func testAClosedSpeechSocketAfterAudioStopsTheReplyWithoutRepeatingIt() async throws {
        let speech = SpyOnDeviceSpeech(), player = SpyReplyPlayer()
        let socket = BotScriptedSocket(ready: nil)
        socket.withholdReply = { [weak socket] request in
            if request["text"].text != nil {
                socket?.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
                socket?.enqueue(.data(Data([0, 1])))
            }
            return true
        }
        player.onPlay = { socket.cancel() }
        let model = await openHermesChat(speech: speech, socket: { _ in socket }, livePlayer: { player })
        let engine = try XCTUnwrap(engine)
        engine.wire.onEvent?(event(1, "message.start"))
        engine.wire.onEvent?(event(2, "message.delta", "Already spoken."))
        await waitUntil("Playback stopped after losing the speech socket") { model.listenPlaybackPhase == .idle }
        XCTAssertTrue(player.stopped)
        XCTAssertEqual(player.audio, [Data([0, 1])])
        XCTAssertEqual(speech.spokenStrings, [])
        engine.wire.onEvent?(event(3, "message.delta", "More text."))
        XCTAssertNil(model.listeningMessageID)
    }

    func testAnAttachmentTakesPriorityOverAutomaticSpeechInEitherOrder() async throws {
        let player = SpyReplyPlayer()
        let model = await openHermesChat(speech: SpyOnDeviceSpeech(), socket: { _ in
            XCTFail("An attachment already took over")
            return BotScriptedSocket(ready: nil)
        }, livePlayer: { player })
        let engine = try XCTUnwrap(engine)
        let attachment = InlineAudioPlayerModel()
        defer { ChatAudioPlaybackCenter.shared.release(attachment) }
        engine.wire.onEvent?(event(1, "message.start"))
        engine.wire.onEvent?(event(2, "message.delta", "First."))
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        XCTAssertTrue(ChatAudioPlaybackCenter.shared.claim(attachment))
        XCTAssertTrue(player.stopped)
        engine.wire.onEvent?(event(3, "message.complete"))
        engine.wire.onEvent?(event(4, "message.start"))
        engine.wire.onEvent?(event(5, "message.delta", "Second."))
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
    }

    private func removeHeadphones() {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
    }

    func testBackgroundFinishesSpeechButRetiringItsConnectionStopsTheQueuedAudio() async throws {
        let speech = SpyOnDeviceSpeech(), player = SpyReplyPlayer()
        let model = await openHermesChat(speech: speech, socket: { _ in
            let socket = BotScriptedSocket(ready: nil)
            socket.receiveFailure = BotFailure.transport
            return socket
        }, livePlayer: { player })
        let engine = try XCTUnwrap(engine)
        engine.wire.onEvent?(event(1, "message.start"))
        engine.wire.onEvent?(event(2, "message.delta", "Out of range."))
        model.suspendStreamForBackground()
        await fulfillment(of: [player.finished], timeout: 3)
        XCTAssertFalse(engine.isActive)
        XCTAssertEqual(speech.spokenStrings, ["Out of range."])
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        try XCTUnwrap(engine.wire as? BotClient).http.retire()
        XCTAssertTrue(player.stopped)
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
    }

    func testTurningSpeechOffOrLeavingStopsTheReplyBeforeTheSocketOpens() async throws {
        let model = await openHermesChat(speech: SpyOnDeviceSpeech(), socket: { _ in
            XCTFail("Speech was cancelled before opening")
            return BotScriptedSocket(ready: nil)
        }, livePlayer: { SpyReplyPlayer() })
        let engine = try XCTUnwrap(engine)
        engine.wire.onEvent?(event(1, "message.start"))
        engine.wire.onEvent?(event(2, "message.delta", "Start."))
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        model.setReadRepliesAloud(false)
        engine.wire.onEvent?(event(3, "message.delta", "Stay quiet."))
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
        engine.wire.onEvent?(event(4, "message.complete"))
        model.setReadRepliesAloud(true)
        engine.wire.onEvent?(event(5, "message.start"))
        engine.wire.onEvent?(event(6, "message.delta", "Another reply."))
        XCTAssertEqual(model.listenPlaybackPhase, .live)
        model.suspendStreamForNavigation()
        XCTAssertNil(model.listeningMessageID)
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
    }

    private func event(_ sequence: Int, _ type: String, _ text: String = "") -> BotJSON {
        .object(["session_id": .string("runtime"), "seq": .number(Double(sequence)), "type": .string(type),
                 "payload": .object(["text": .string(text)])])
    }

    func testLongHermesListenPlaysTheEntireHostClipEvenWhileChatReconnects() async throws {
        let speech = SpyOnDeviceSpeech()
        let player = SpyListenAudioPlayer()
        let text = String(repeating: "A sample. ", count: 999) + "Final one."
        let socket = BotScriptedSocket(ready: nil)
        socket.withholdReply = { [weak socket] request in
            if request["done"].flag == true {
                socket?.enqueue(.string(#"{"type":"start","sample_rate":22050,"channels":1}"#))
                socket?.enqueue(.data(Data(repeating: 0, count: 22_050)))
                socket?.enqueue(.data(Data(repeating: 1, count: 22_050)))
                socket?.enqueue(.string(#"{"type":"end"}"#))
            }
            return true
        }
        var request: URLRequest?
        var played: ListenAudioPlayer?
        var file: URL?
        let model = await openHermesChat(speech: speech, player: { source in
            if case .file(let clip) = source { file = clip.url }
            played = try ListenAudioPlayer(source: source)
            return player
        }, socket: { request = $0; return socket })
        let engine = try XCTUnwrap(engine)
        engine.disconnect(BotFailure.transport)
        XCTAssertTrue(engine.isReconnecting)
        model.toggleListening(to: try Self.reply(text))
        await model.listenPreparationTask?.value

        let upgrade = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request?.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(upgrade.scheme, "ws")
        XCTAssertEqual(upgrade.host, "hermes.local")
        XCTAssertEqual(upgrade.port, 9120)
        XCTAssertEqual(upgrade.path, "/api/audio/speak-stream")
        XCTAssertEqual(upgrade.queryItems?.first { $0.name == "profile" }?.value, "work")
        XCTAssertEqual(upgrade.queryItems?.first { $0.name == "ticket" }?.value, "ticket")
        XCTAssertEqual(socket.outbound.compactMap { $0["text"].text }.joined(), text)
        let url = try XCTUnwrap(file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try XCTUnwrap(played).duration, 1, accuracy: 0.001)
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(model.listenPlaybackPhase, .playing)
        XCTAssertEqual(speech.spokenStrings, [])
        model.stopListening()
        played = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testHermesListenRendersOnDeviceForMissingOrMalformedHostAudio() async throws {
        for malformedAudio in [false, true] {
            let socket = BotScriptedSocket(ready: nil)
            socket.withholdReply = { [weak socket] request in
                if request["done"].flag == true {
                    if malformedAudio {
                        socket?.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
                        socket?.enqueue(.data(Data([0, 1])))
                        socket?.enqueue(.data(Data([2])))
                        socket?.enqueue(.string(#"{"type":"end"}"#))
                    } else {
                        socket?.enqueue(.string(#"{"type":"fallback"}"#))
                    }
                }
                return true
            }
            let speech = SpyOnDeviceSpeech()
            let model = await openHermesChat(speech: speech, player: { source in
                guard case .data(let data) = source else {
                    XCTFail("A partial host clip reached the player")
                    throw BotFailure.unsupported
                }
                XCTAssertEqual(data, SpyOnDeviceSpeech.audio)
                return SpyListenAudioPlayer()
            }, socket: { _ in socket })
            model.toggleListening(to: try Self.reply("Keep the whole answer."))
            await model.listenPreparationTask?.value
            XCTAssertEqual(speech.spokenStrings, ["Keep the whole answer."])
            XCTAssertEqual(model.listenPlaybackPhase, .playing)
            XCTAssertNil(model.messageActionErrorMessage)
            model.stopListening()
        }
    }

    func testRemovingHeadphonesDuringListenPreparationCancelsTheHostAndDiscardsLateAudio() async throws {
        let speech = SpyOnDeviceSpeech()
        let requested = expectation(description: "Listen text sent")
        let stopped = expectation(description: "Listen cancelled at the host")
        let socket = BotScriptedSocket(ready: nil)
        socket.withholdReply = { request in
            if request["done"].flag == true { requested.fulfill() }
            if request["stop"].flag == true { stopped.fulfill() }
            return true
        }
        let model = await openHermesChat(speech: speech, player: { _ in
            XCTFail("A stopped Listen must not create a player")
            return SpyListenAudioPlayer()
        }, socket: { _ in socket })
        model.toggleListening(to: try Self.reply("Stop me."))
        let pending = model.listenPreparationTask
        await fulfillment(of: [requested], timeout: 3)
        removeHeadphones()
        socket.enqueue(.string(#"{"type":"start","sample_rate":24000,"channels":1}"#))
        socket.enqueue(.data(Data([0, 1])))
        socket.enqueue(.string(#"{"type":"end"}"#))
        await pending?.value
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(speech.spokenStrings, [])
        XCTAssertNil(model.listeningMessageID)
        XCTAssertEqual(model.listenPlaybackPhase, .idle)
    }

    private func openHermesChat(speech: SpyOnDeviceSpeech,
                                target: ConversationTarget = .session(profile: "work", key: "tip"),
                                player: @escaping @MainActor (ListenAudioSource) throws -> any ListenAudioPlaying = { _ in SpyListenAudioPlayer() },
                                socket: @escaping (URLRequest) -> any BotSocket,
                                livePlayer: (@MainActor () -> any HermesSpeechPlaying)? = nil) async -> ChatViewModel {
        host.always("session.resume", .init(result: .object([
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
            "messages": .array([]), "info": .object(["profile_name": .string("work")])
        ])))
        host.always("session.events.since", .init(result: BotFixtureWire.replay(latest: 0)))
        let client = BotClient(http: host.connection(Self.connection), profile: target.profile, speechSocketFactory: socket)
        let engine = HermesConversation(server: URL(string: "https://hermes.example")!, connection: Self.connection,
                                        target: target, wire: client,
                                        // test-wait: a reconnect waits until the test ends; none is expected.
                                        reconnectDelay: { _ in try await Task.sleep(for: .seconds(3600)) })
        self.engine = engine
        let model = ChatViewModel(
            session: SessionSummary(profile: "work"), server: URL(string: "https://hermes.example")!,
            streamingScrollCoalescingDelayNanoseconds: 0, renderOnDeviceSpeech: speech.render,
            listenAudioSession: SpyListenAudioSession(), listenRemoteControlCenter: SpyListenRemoteControlCenter(),
            listenAudioPlayerFactory: player, speechPlayerFactory: livePlayer ?? { SpyReplyPlayer() },
            draftStore: ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60)),
            backend: .hermes(HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true }))
        )
        model.setReadRepliesAloud(livePlayer != nil)
        await model.loadMessages()
        XCTAssertEqual(engine.connectionState, .connected)
        return model
    }

    private static func reply(_ text: String) throws -> MessageActionContext {
        try XCTUnwrap(MessageActionContext(
            message: ChatMessage(role: "assistant", content: text, timestamp: 1_770_000_024, messageId: "reply"),
            visibleIndex: 0,
            messagesOffset: 0
        ))
    }
}

private func pollClock(slept: XCTestExpectation,
                       cancelled: XCTestExpectation? = nil) -> @Sendable (UInt64) async -> Void {
    { _ in
        slept.fulfill()
        await withTaskCancellationHandler {
            // test-wait: a poll sleeps until it is cancelled; the test waits on `slept`/`cancelled`.
            try? await Task.sleep(for: .seconds(3_600))
        } onCancel: { cancelled?.fulfill() }
    }
}

private typealias ServerRoute = (URLRequest) throws -> (HTTPURLResponse, Data)

private func routes(_ table: [String: ServerRoute], onRequest: ((URLRequest) -> Void)? = nil,
                    file: StaticString = #filePath, line: UInt = #line) -> ServerRoute {
    { request in
        onRequest?(request)
        let path = request.url?.path ?? "nil"
        guard let route = table[path] else {
            XCTFail("Unexpected request path: \(path)", file: file, line: line)
            throw URLError(.badURL)
        }
        return try route(request)
    }
}

private func jsonReply(_ json: String, status: Int = 200) -> ServerRoute {
    { apiTestJSONResponse(json, for: $0, status: status) }
}

private func chatStarted(stream: String = "stream-123", session: String = "session-abc",
                         inspect: ((URLRequest) throws -> Void)? = nil) -> ServerRoute {
    { request in
        try inspect?(request)
        return apiTestJSONResponse(#"{"session_id": "\#(session)", "stream_id": "\#(stream)"}"#, for: request)
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func append(_ value: String) {
        lock.lock()
        defer { lock.unlock() }

        stored.append(value)
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }

        return stored
    }
}

private final class LockedCounter {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }

        value += 1
        return value
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }

        return value
    }
}

@MainActor
private final class SpyChatLiveActivityManager: AgentLiveActivityManaging {
    struct End: Equatable {
        let status: AgentRunActivityStatus
        let activity: String
        let errorSummary: String?
    }

    private(set) var ends: [End] = []

    func start(sessionID: String, server: URL, sessionTitle: String, streamID: String?, startedAt: Date) {}

    func update(_ event: AgentLiveActivityEvent) {}

    func markStale() {}

    func end(status: AgentRunActivityStatus, activity: String, errorSummary: String?) {
        ends.append(End(status: status, activity: activity, errorSummary: errorSummary))
    }
}

private final class ListenCallRecorder {
    private(set) var events: [String] = []
    func record(_ event: String) { events.append(event) }
}

@MainActor private final class SpyReplyPlayer: HermesSpeechPlaying {
    private(set) var audio: [Data] = []
    private(set) var stopped = false
    private(set) var didCompletePlayback = false
    var onPlay: (() -> Void)?
    let finished = XCTestExpectation(description: "All audio received")
    private var completion: (@MainActor () -> Void)?

    func enqueue(_ bytes: Data, sampleRate: Int) throws {
        audio.append(bytes)
        onPlay?()
    }

    func playFallback(_ audio: Data) throws {
        self.audio.append(audio)
        onPlay?()
    }

    func finish(_ completion: @escaping @MainActor () -> Void) {
        self.completion = completion
        finished.fulfill()
    }

    func completePlayback() {
        didCompletePlayback = true
        completion?()
    }
    func stop() { stopped = true }
}

@MainActor
private final class SpyOnDeviceSpeech {
    static let audio = Data("on-device speech".utf8)
    private(set) var spokenStrings: [String] = []
    var hold: (@MainActor () async -> Void)?
    private let recorder: ListenCallRecorder?

    init(recorder: ListenCallRecorder? = nil) {
        self.recorder = recorder
    }

    func render(_ text: String) async throws -> Data {
        spokenStrings.append(text)
        recorder?.record("render")
        await hold?()
        try Task.checkCancellation()
        return Self.audio
    }
}

private actor RecordingSendDraftAttachmentStore: ChatDraftAttachmentStoring {
    private var nextFileNumber = 1
    private var deletedFileNames: [String] = []

    func save(data: Data, suggestedFilename: String) async throws -> String {
        let fileName = "saved-\(nextFileNumber)-\(URL(fileURLWithPath: suggestedFilename).lastPathComponent)"
        nextFileNumber += 1
        return fileName
    }

    func data(named fileName: String) async throws -> Data {
        Data()
    }

    func fileURL(named fileName: String) async throws -> URL {
        throw CocoaError(.fileNoSuchFile)
    }

    func delete(named fileName: String) async {
        deletedFileNames.append(fileName)
    }

    func sweep(keepingReferenced fileNames: Set<String>, olderThan maxAge: TimeInterval) async {}

    func deletedNames() -> [String] {
        deletedFileNames
    }
}

@MainActor
private final class SpyListenAudioPlayer: ListenAudioPlaying {
    var onFinish: (@MainActor () -> Void)?
    var playResult = true
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 75
    var rate: Float = 1
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var stopCount = 0
    private(set) var prepareToPlayCount = 0

    func prepareToPlay() {
        prepareToPlayCount += 1
    }

    func play() -> Bool {
        playCount += 1
        return playResult
    }

    func pause() {
        pauseCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func finishPlayback() {
        onFinish?()
    }
}

@MainActor
private final class SpyListenAudioSession: ListenAudioSessionControlling {
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private let recorder: ListenCallRecorder?

    init(recorder: ListenCallRecorder? = nil) {
        self.recorder = recorder
    }

    func activate() {
        activateCount += 1
        recorder?.record("activate")
    }

    func deactivate() {
        deactivateCount += 1
        recorder?.record("deactivate")
    }
}

@MainActor
private final class SpyListenRemoteControlCenter: ListenRemoteControlControlling {
    private(set) var configureCount = 0
    private(set) var clearCount = 0
    private(set) var snapshots: [ListenNowPlayingSnapshot] = []
    private var playHandler: (@MainActor () -> Void)?
    private var pauseHandler: (@MainActor () -> Void)?
    private var togglePlayPauseHandler: (@MainActor () -> Void)?
    private var changePlaybackPositionHandler: (@MainActor (TimeInterval) -> Void)?

    func configure(
        play: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () -> Void,
        togglePlayPause: @escaping @MainActor () -> Void,
        changePlaybackPosition: @escaping @MainActor (TimeInterval) -> Void
    ) {
        configureCount += 1
        playHandler = play
        pauseHandler = pause
        togglePlayPauseHandler = togglePlayPause
        changePlaybackPositionHandler = changePlaybackPosition
    }

    func update(_ snapshot: ListenNowPlayingSnapshot) {
        snapshots.append(snapshot)
    }

    func clear() {
        clearCount += 1
        snapshots.removeAll()
    }

    func firePlay() {
        playHandler?()
    }

    func firePause() {
        pauseHandler?()
    }

    func fireTogglePlayPause() {
        togglePlayPauseHandler?()
    }

    func fireChangePlaybackPosition(_ position: TimeInterval) {
        changePlaybackPositionHandler?(position)
    }
}

@Observable private final class SpySSEStreamingClient: SSEStreamingClient {
    private(set) var startedURLs: [URL] = []
    private(set) var stopCount = 0
    private(set) var lastEventID: String?
    @ObservationIgnored private var onEvent: (@MainActor (SSEEvent) -> Void)?
    @ObservationIgnored var automaticallyFlushPendingStreamingContent = true
    @ObservationIgnored var flushPendingStreamingContent: (() -> Void)?

    func start(url: URL, onEvent: @escaping @MainActor (SSEEvent) -> Void) {
        startedURLs.append(url)
        lastEventID = nil
        self.onEvent = onEvent
    }

    func stop() {
        stopCount += 1
    }

    @MainActor
    func emit(_ event: SSEEvent, lastEventID: String? = nil) {
        self.lastEventID = lastEventID
        onEvent?(event)
        if automaticallyFlushPendingStreamingContent {
            flushPendingStreamingContent?()
        }
    }
}

private actor ManualAsyncDelay {
    private var waiters: [UnsafeContinuation<Void, Never>] = []
    private var registrations = CallCount()

    func wait() async {
        await withUnsafeContinuation { continuation in
            waiters.append(continuation)
            registrations.record()
        }
    }

    func waitForRegistrationCount(_ expectedCount: Int) async {
        await awaitSignal(registrations.expectation(reaching: expectedCount))
    }

    func resumeNext() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume()
    }
}
