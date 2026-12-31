import AVFoundation
import Speech
import XCTest
import UIKit
@testable import HermesMobile

@MainActor
final class ComposerVoiceInputServerRecordingTests: APIClientTestCase {
    private func makeController(_ recorder: DictationTestRecorder, capture: DictationTestCapture? = nil,
                                mayRecord: @escaping () -> Bool = { true }) -> ComposerVoiceInputController {
        ComposerVoiceInputController(
            speechRecognizerFactory: { _ in nil }, microphonePermission: { true },
            serverRecorder: recorder, liveAudioCapture: capture, mayRecord: mayRecord
        )
    }

    func testTeardownCancelsMicrophoneTapBeforeItsTaskStarts() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = makeClient { _ in
            XCTFail("A gone composer must not upload")
            throw URLError(.cancelled)
        }.dictationTranscriber
        let tap = controller.scheduleToggle(draft: DictationTestDraft("Original") { _ in XCTFail("Stale draft update") })
        controller.stopBeforeSubmittingDraft()
        await tap.value
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(recorder.isRecording)
    }

    func testInterruptedRecordingRetainsClipUntilUnlockedAndTranscribesOnce() async throws {
        let previousIdlePolicy = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = false
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdlePolicy }
        let recorder = DictationTestRecorder()
        var unlocked = true
        let controller = makeController(recorder, mayRecord: { unlocked })
        let updated = expectation(description: "Retained audio updates its draft")
        var drafts: [String] = []
        controller.transcribe = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/transcribe")
            let body = String(data: apiTestBodyData(from: request) ?? Data(), encoding: .utf8) ?? ""
            XCTAssertTrue(body.contains("interrupted-clip"))
            XCTAssertTrue(body.contains(recorder.url.lastPathComponent))
            return apiTestJSONResponse(#"{"ok":true,"transcript":"retained words"}"#, for: request)
        }.dictationTranscriber
        await controller.toggle(draft: DictationTestDraft("Please") {
            drafts.append($0)
            updated.fulfill()
        })
        XCTAssertEqual(controller.state, .serverListening)
        XCTAssertTrue(recorder.isRecording)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        unlocked = false
        controller.suspend()
        controller.suspend()
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(controller.state, .transcribing)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))
        controller.resume()
        XCTAssertEqual(drafts, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))
        unlocked = true
        controller.resume()
        controller.resume()
        await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(drafts, ["Please retained words"])
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
        controller.stopBeforeSubmittingDraft()
    }

    func testLeavingOwningComposerDiscardsSuspendedClipWithoutUpdatingDraft() async throws {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = makeClient { _ in
            XCTFail("A discarded clip must never upload")
            throw URLError(.cancelled)
        }.dictationTranscriber
        var draft = "Original"
        await controller.toggle(draft: DictationTestDraft(draft) { draft = $0 })
        controller.suspend()
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))
        controller.stopBeforeSubmittingDraft()
        controller.resume()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(draft, "Original")
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testOldPermissionReplyCannotStartReplacementRecording() async {
        let previousIdlePolicy = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = false
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdlePolicy }
        let recorder = DictationTestRecorder()
        let firstAsked = expectation(description: "Old permission request")
        let secondAsked = expectation(description: "Replacement permission request")
        var permissions: [CheckedContinuation<Bool, Never>] = []
        let controller = ComposerVoiceInputController(
            speechRecognizerFactory: { _ in nil }, microphonePermission: {
                await withCheckedContinuation {
                    permissions.append($0)
                    if permissions.count == 1 { firstAsked.fulfill() }
                    else { secondAsked.fulfill() }
                }
            }, serverRecorder: recorder, mayRecord: { true }
        )
        controller.transcribe = makeClient { _ in throw URLError(.cancelled) }.dictationTranscriber
        let first = Task { await controller.toggle(draft: DictationTestDraft("Old") { _ in XCTFail("Stale update") }) }
        await fulfillment(of: [firstAsked], timeout: 2)
        controller.suspend()
        let second = Task { await controller.toggle(draft: DictationTestDraft("New") { _ in XCTFail("Not transcribed") }) }
        await fulfillment(of: [secondAsked], timeout: 2)
        XCTAssertEqual(controller.state, .requestingPermission)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "Permission must not hold an awake lease")
        permissions[0].resume(returning: true)
        await first.value
        XCTAssertEqual(controller.state, .requestingPermission)
        XCTAssertEqual(recorder.starts, 0)
        permissions[1].resume(returning: true)
        await second.value
        XCTAssertEqual(controller.state, .serverListening)
        XCTAssertEqual(recorder.starts, 1)
        controller.stopBeforeSubmittingDraft()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }

    func testNewComposerRetiresPreviousOwnersRetainedClip() async {
        let oldRecorder = DictationTestRecorder()
        let old = makeController(oldRecorder)
        let newRecorder = DictationTestRecorder()
        let replacement = makeController(newRecorder)
        let client = makeClient { _ in
            XCTFail("Neither discarded clip should upload")
            throw URLError(.cancelled)
        }
        old.transcribe = client.dictationTranscriber
        replacement.transcribe = client.dictationTranscriber
        await old.toggle(draft: DictationTestDraft("Old") { _ in XCTFail("Old composer must not update") })
        old.suspend()
        await replacement.toggle(draft: DictationTestDraft("New") { _ in XCTFail("Not transcribed") })
        old.resume()
        XCTAssertEqual(old.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldRecorder.url.path))
        XCTAssertEqual(replacement.state, .serverListening)
        XCTAssertTrue(newRecorder.isRecording)
        old.stopBeforeSubmittingDraft()
        XCTAssertTrue(ComposerAudioCaptureState.shared.isCapturing, "Late teardown must not clear the new owner's capture")
        replacement.stopBeforeSubmittingDraft()
        XCTAssertFalse(FileManager.default.fileExists(atPath: newRecorder.url.path))
    }

    func testUnexpectedRecorderFinishReleasesProtectionAndTranscribesOnlyOnce() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = makeClient { request in
            XCTAssertTrue(String(data: apiTestBodyData(from: request) ?? Data(), encoding: .utf8)?.contains("interrupted-clip") == true)
            return apiTestJSONResponse(#"{"transcript":"saved"}"#, for: request)
        }.dictationTranscriber
        let updated = expectation(description: "One final transcript")
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("") { drafts.append($0); updated.fulfill() })
        let finish = recorder.onFinish
        finish?()
        finish?()
        XCTAssertEqual(controller.state, .transcribing)
        XCTAssertFalse(recorder.isRecording)
        await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(drafts, ["saved"])
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testServerTranscriptLandsAfterTheEditorReportsAnEditWithNoVisibleChange() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = { _, _ in TranscribeResponse(ok: true, transcript: "late words", error: nil) }
        let draft = DictationTestDraft("") { _ in }
        await controller.toggle(draft: draft)
        draft.type("")
        await finishRecording(controller)
        XCTAssertEqual(draft.text, "late words")
        XCTAssertNil(controller.errorMessage)
    }

    func testWithoutATranscriberNothingRecordsForTheServer() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        await controller.toggle(draft: DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") })
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertEqual(controller.errorMessage, "Speech-to-text is not available right now.")
    }

    func testServerSilenceLeavesTheDraftAndShowsNoError() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        var uploads: [(Data, String)] = []
        controller.transcribe = { audio, filename in
            uploads.append((audio, filename))
            return TranscribeResponse(ok: true, transcript: "", error: nil)
        }
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("Keep this") { drafts.append($0) })
        await finishRecording(controller)
        XCTAssertEqual(uploads.map(\.0), [Data("interrupted-clip".utf8)])
        XCTAssertEqual(uploads.map(\.1), [recorder.url.lastPathComponent])
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(drafts, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testWebuiEmptyTranscriptStillFails() async throws {
        let transcribe = makeClient { request in
            apiTestJSONResponse(#"{"ok":true,"transcript":"  "}"#, for: request)
        }.dictationTranscriber
        let reply = try await transcribe(Data("clip".utf8), "clip.m4a")
        XCTAssertNil(reply.ok, "An empty webui reply must not read as a Hermes host's silence")
    }

    func testServerOnlyShowsTheHostsReason() async {
        let recorder = DictationTestRecorder()
        let controller = ComposerVoiceInputController(
            speechRecognizerFactory: { _ in nil }, microphonePermission: { true },
            speechAuthorization: { XCTFail("No on-device fallback"); return .denied },
            serverRecorder: recorder, mayRecord: { true })
        controller.transcribe = { _, _ in TranscribeResponse(ok: false, transcript: nil, error: "STT is disabled") }
        await controller.toggle(draft: DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") })
        await finishRecording(controller)
        XCTAssertEqual(controller.failedTake?.reason, "STT is disabled")
        controller.leaveComposer()
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testRetryAfterRepeatedFailureAddsTheSameTakeOnceToTheEditedDraftThroughItsFirstProvider() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        var replies = [
            TranscribeResponse(ok: false, transcript: nil, error: "Offline"),
            TranscribeResponse(ok: false, transcript: nil, error: "Still offline")
        ]
        var uploads: [Data] = []
        let host = HeldTranscriber()
        controller.transcribe = { audio, _ in
            uploads.append(audio)
            return replies.isEmpty ? try await host.reply() : replies.removeFirst()
        }
        var writes: [String] = []
        let draft = DictationTestDraft("Day hikes work.") { writes.append($0) }
        await controller.toggle(draft: draft)
        await finishRecording(controller)
        XCTAssertEqual(controller.failedTake?.reason, "Offline")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))

        controller.transcribe = { _, _ in
            XCTFail("A settings change must not reroute the kept recording")
            return TranscribeResponse(ok: true, transcript: "rerouted", error: nil)
        }
        controller.providerPreference = .onDeviceOnly
        controller.retryFailedTake(draft: draft)
        await waitUntil("Second failure") { controller.failedTake?.reason == "Still offline" }

        controller.retryFailedTake(draft: draft)
        controller.retryFailedTake(draft: draft)
        await fulfillment(of: [host.asked], timeout: 2)
        draft.type("Day hikes work. Keep maps too.")
        draft.selection.range = NSRange(location: (draft.text as NSString).length, length: 0)
        host.answer("Show the last update.")
        await waitUntil("Retry lands") { controller.failedTake == nil }

        XCTAssertEqual(writes, ["Day hikes work. Keep maps too. Show the last update."])
        XCTAssertEqual(uploads, Array(repeating: Data("interrupted-clip".utf8), count: 3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testSendingDiscardingOrLeavingDuringARetryDropsItsLateWords() async {
        let exits: [(end: (ComposerVoiceInputController) -> Void, keepsTake: Bool)] = [
            ({ $0.prepareToSubmitDraft() }, true),
            ({ $0.discardFailedTake() }, false),
            ({ $0.leaveComposer() }, false)
        ]
        for exit in exits {
            let recorder = DictationTestRecorder()
            let controller = makeController(recorder)
            let host = HeldTranscriber()
            var hasFailed = false
            controller.transcribe = { _, _ in
                guard hasFailed else {
                    hasFailed = true
                    return TranscribeResponse(ok: false, transcript: nil, error: "Offline")
                }
                defer { host.returned.fulfill() }
                return try await host.reply()
            }
            let draft = DictationTestDraft("Sent") { _ in XCTFail("Late words must not land") }
            await controller.toggle(draft: draft)
            await finishRecording(controller)
            controller.retryFailedTake(draft: draft)
            await fulfillment(of: [host.asked], timeout: 2)
            exit.end(controller)
            host.answer("late words")
            await fulfillment(of: [host.returned], timeout: 2)
            await Task.yield()
            XCTAssertEqual(controller.failedTake?.isRetrying, exit.keepsTake ? false : nil)
            XCTAssertEqual(controller.failedTake?.reason, exit.keepsTake ? "Offline" : nil)
            XCTAssertEqual(FileManager.default.fileExists(atPath: recorder.url.path), exit.keepsTake)
            controller.leaveComposer()
        }
    }

    func testAWebuiErrorStatusWithoutAReasonKeepsTheTake() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = makeClient { request in
            (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }.dictationTranscriber
        await controller.toggle(draft: DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") })
        await finishRecording(controller)
        XCTAssertNotNil(controller.failedTake)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))
        controller.leaveComposer()
    }

    func testATakeTooLargeForItsOnlyProviderOffersNoRetry() async throws {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder)
        controller.transcribe = { _, _ in
            XCTFail("An oversized take must not upload")
            return TranscribeResponse(ok: true, transcript: "", error: nil)
        }
        await controller.toggle(draft: DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") })
        let file = try FileHandle(forWritingTo: recorder.url)
        try file.truncate(atOffset: UInt64(ComposerVoiceInputController.maximumServerRecordingUploadBytes) + 1)
        try file.close()
        await finishRecording(controller)
        XCTAssertNil(controller.failedTake)
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testARetryNeverUploadsOnceAWebuiProfileSwitchHasStarted() async throws {
        enum SwitchTiming { case whileRecording, pendingAtRetry, beforeRetry }
        for timing in [SwitchTiming.whileRecording, .pendingAtRetry, .beforeRetry] {
            let recorder = DictationTestRecorder()
            let controller = makeController(recorder)
            let switchSent = expectation(description: "Switch sent")
            let switchReply = DispatchSemaphore(value: 0)
            if timing != .pendingAtRetry { switchReply.signal() }
            var uploads = 0
            let client = makeClient { request in
                guard request.url?.path == "/api/transcribe" else {
                    switchSent.fulfill()
                    switchReply.wait()
                    return apiTestJSONResponse(#"{"active":"work"}"#, for: request)
                }
                uploads += 1
                return apiTestJSONResponse(#"{"ok":false,"error":"Offline"}"#, for: request)
            }
            controller.transcribe = client.dictationTranscriber
            let draft = DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") }
            await controller.toggle(draft: draft)
            if timing == .whileRecording { _ = try await client.switchProfile(name: "work") }
            await finishRecording(controller)
            XCTAssertEqual(controller.failedTake?.reason, "Offline")

            let switching = timing == .whileRecording ? nil : Task { try await client.switchProfile(name: "work") }
            await fulfillment(of: [switchSent], timeout: 2)
            if timing == .beforeRetry { _ = try await switching?.value }
            controller.retryFailedTake(draft: draft)
            await waitUntil("Retry refused") { controller.failedTake == nil }
            if timing == .pendingAtRetry { switchReply.signal() }
            _ = try await switching?.value

            XCTAssertEqual(uploads, 1)
            XCTAssertNotNil(controller.errorMessage)
            XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
        }
    }

    func testOnlyACaptureThatStartsReplacesTheFailedTake() async {
        var allowsMicrophone = true
        let recorder = DictationTestRecorder()
        let controller = ComposerVoiceInputController(
            speechRecognizerFactory: { _ in nil }, microphonePermission: { allowsMicrophone },
            serverRecorder: recorder, mayRecord: { true })
        controller.transcribe = { _, _ in TranscribeResponse(ok: false, transcript: nil, error: "Offline") }
        let draft = DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") }
        await controller.toggle(draft: draft)
        await finishRecording(controller)
        let failed = recorder.url

        allowsMicrophone = false
        await controller.toggle(draft: draft)
        XCTAssertNotNil(controller.failedTake)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.path))

        allowsMicrophone = true
        recorder.url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        await controller.toggle(draft: draft)
        XCTAssertNil(controller.failedTake)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.url.path))
        controller.leaveComposer()
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testServerFirstFallsBackOnDeviceAfterTheHostRefuses() async {
        let recorder = DictationTestRecorder()
        var authorizations = 0
        let controller = ComposerVoiceInputController(
            speechRecognizerFactory: { _ in OnDeviceTestRecognizer() },
            supportedLocales: { [.current] },
            microphonePermission: { true },
            speechAuthorization: { authorizations += 1; return .denied },
            serverRecorder: recorder, mayRecord: { true })
        controller.providerPreference = .serverFirst
        controller.transcribe = { _, _ in TranscribeResponse(ok: false, transcript: nil, error: "STT is disabled") }
        await controller.toggle(draft: DictationTestDraft("Draft") { _ in XCTFail("Nothing transcribed") })
        XCTAssertEqual(controller.state, .serverListening)
        await finishRecording(controller)
        XCTAssertEqual(authorizations, 1)
        XCTAssertEqual(controller.deniedPermission, .speechRecognition)
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertEqual(controller.failedTake?.reason, "STT is disabled")
        controller.leaveComposer()
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testStreamedTranscriptLandsOnceWithoutAnUpload() async {
        let recorder = DictationTestRecorder()
        let capture = DictationTestCapture()
        let controller = makeController(recorder, capture: capture)
        controller.transcribe = { _, _ in
            XCTFail("A streamed transcript needs no upload")
            return TranscribeResponse(ok: true, transcript: "uploaded", error: nil)
        }
        controller.transcribeLive = { _ in DictationTestLive(.success(" streamed words ")) }
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("Please") { drafts.append($0) })
        XCTAssertTrue(capture.isCapturing)
        await finishRecording(controller)
        XCTAssertFalse(capture.isCapturing)
        XCTAssertEqual(drafts, ["Please streamed words"])
        XCTAssertNil(controller.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testAFailedOrEmptyStreamUploadsTheRecordingOnce() async {
        let outcomes: [Result<String, Error>] = [.failure(BotFailure.transport), .success("")]
        for outcome in outcomes {
            let recorder = DictationTestRecorder()
            let controller = makeController(recorder, capture: DictationTestCapture())
            var uploads: [Data] = []
            controller.transcribe = { audio, _ in
                uploads.append(audio)
                return TranscribeResponse(ok: true, transcript: "uploaded words", error: nil)
            }
            controller.transcribeLive = { _ in DictationTestLive(outcome) }
            var drafts: [String] = []
            await controller.toggle(draft: DictationTestDraft("") { drafts.append($0) })
            await finishRecording(controller)
            XCTAssertEqual(uploads, [Data("interrupted-clip".utf8)])
            XCTAssertEqual(drafts, ["uploaded words"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
        }
    }

    func testPreviewFollowsTheHostsRevisionsAndOnlyTheFinalTextReachesTheDraft() async {
        let socket = DictationTestSocket()
        socket.onSend = { [weak socket] message in
            if case .string(let text) = message, text.contains("eos") {
                socket?.enqueue(#"{"type":"final","transcript":"Meet at five."}"#)
            }
        }
        let controller = makeController(DictationTestRecorder(), capture: DictationTestCapture())
        controller.transcribe = { _, _ in
            XCTFail("A streamed transcript needs no upload")
            return TranscribeResponse(ok: true, transcript: "uploaded", error: nil)
        }
        controller.transcribeLive = { HermesDictationStream(sampleRate: $0) { _, _ in socket } }
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("Please") { drafts.append($0) })
        socket.enqueue(#"{"type":"partial","text":"meet at four"}"#)
        await waitUntil("First words") { controller.dictationPreview == "meet at four" }
        socket.enqueue(#"{"type":"partial","text":"meet at five"}"#)
        await waitUntil("Revised words") { controller.dictationPreview == "meet at five" }
        XCTAssertEqual(drafts, [])
        await finishRecording(controller)
        XCTAssertNil(controller.dictationPreview)
        XCTAssertEqual(drafts, ["Please Meet at five."])
    }

    func testAPreviewOnlyHostShowsWordsAndUploadsTheRecordingOnce() async {
        let live = DictationTestSocket()
        live.refuseAfterFirstAudio()
        let preview = DictationTestSocket()
        preview.enqueue(#"{"type":"partial","text":"meet at four"}"#)
        let capture = DictationTestCapture()
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder, capture: capture)
        var uploads = 0
        controller.transcribe = { _, _ in
            uploads += 1
            return TranscribeResponse(ok: true, transcript: "Meet at five.", error: nil)
        }
        controller.transcribeLive = { _ in HermesDictationStream(sampleRate: 1) { _, mode in mode == .live ? live : preview } }
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("") { drafts.append($0) })
        let tapStopped = expectation(description: "Microphone tap stopped at the preview limit")
        capture.onStop = { tapStopped.fulfill() }
        let third = Data(repeating: 1, count: HermesDictationStream.previewSeconds * 2 / 3)
        for _ in 0..<4 { capture.deliver?(third) }
        await fulfillment(of: [tapStopped], timeout: 2)
        capture.onStop = nil
        await waitUntil("Preview shows") { controller.dictationPreview == "meet at four" }
        XCTAssertFalse(capture.isCapturing)
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual(controller.state, .serverListening)
        XCTAssertEqual(drafts, [])
        await finishRecording(controller)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(drafts, ["Meet at five."])
    }

    func testADroppedStreamClearsThePreviewAndStillUploads() async {
        let socket = DictationTestSocket()
        let controller = makeController(DictationTestRecorder(), capture: DictationTestCapture())
        controller.transcribe = { _, _ in TranscribeResponse(ok: true, transcript: "uploaded words", error: nil) }
        controller.transcribeLive = { HermesDictationStream(sampleRate: $0) { _, _ in socket } }
        var drafts: [String] = []
        await controller.toggle(draft: DictationTestDraft("") { drafts.append($0) })
        socket.enqueue(#"{"type":"partial","text":"half a thought"}"#)
        await waitUntil("Preview shows") { controller.dictationPreview != nil }
        socket.drop()
        await waitUntil("Preview clears") { controller.dictationPreview == nil }
        XCTAssertEqual(controller.state, .serverListening)
        await finishRecording(controller)
        XCTAssertEqual(drafts, ["uploaded words"])
    }

    func testACancelledRecordingsLateWordsStayOutOfTheNextPreview() async {
        let controller = makeController(DictationTestRecorder(), capture: DictationTestCapture())
        controller.transcribe = { _, _ in TranscribeResponse(ok: true, transcript: "", error: nil) }
        let first = DictationTestLive(nil)
        let second = DictationTestLive(nil)
        var streams = [first, second]
        controller.transcribeLive = { _ in streams.removeFirst() }
        let draft = DictationTestDraft("Original") { _ in XCTFail("A preview must not touch the draft") }
        await controller.toggle(draft: draft)
        first.onPartial?("old words")
        XCTAssertEqual(controller.dictationPreview, "old words")
        controller.cancel()
        XCTAssertNil(controller.dictationPreview)
        await controller.toggle(draft: draft)
        first.onPartial?("late words")
        XCTAssertNil(controller.dictationPreview)
        second.onPartial?("new words")
        XCTAssertEqual(controller.dictationPreview, "new words")
        controller.cancel()
    }

    func testARetiredConnectionsStreamDoesNotUploadThroughAFreshOne() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder, capture: DictationTestCapture())
        controller.transcribe = { _, _ in
            XCTFail("A retired connection's take must not upload")
            return TranscribeResponse(ok: true, transcript: "uploaded", error: nil)
        }
        controller.transcribeLive = { _ in DictationTestLive(.failure(BotFailure.stale)) }
        await controller.toggle(draft: DictationTestDraft("Original") { _ in XCTFail("Nothing lands") })
        await finishRecording(controller)
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testCancellingWhileTheStreamFinishesKeepsTheDraftAndSkipsTheUpload() async {
        let recorder = DictationTestRecorder()
        let controller = makeController(recorder, capture: DictationTestCapture())
        controller.transcribe = { _, _ in
            XCTFail("A cancelled dictation must not upload")
            return TranscribeResponse(ok: true, transcript: "late", error: nil)
        }
        let live = DictationTestLive(nil)
        let finishing = expectation(description: "Waiting on the host's final text")
        live.onFinish = { finishing.fulfill() }
        controller.transcribeLive = { _ in live }
        await controller.toggle(draft: DictationTestDraft("Original") { _ in XCTFail("Cancelled text must not land") })
        controller.stopKeepingTranscript()
        await fulfillment(of: [finishing], timeout: 2)
        controller.cancel()
        XCTAssertTrue(live.isCancelled)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))
    }

    func testLiveAudioBecomesMono16BitPCMAtTheStreamRate() throws {
        let input = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let converter = try ComposerLiveAudioConverter(
            from: input, sampleRate: Double(ComposerVoiceInputController.liveTranscriptionSampleRate))
        var pcm = Data()
        for _ in 0..<10 {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_800))
            buffer.frameLength = 4_800
            for channel in 0..<2 {
                let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
                for frame in 0..<4_800 { samples[frame] = 0.25 }
            }
            pcm.append(try XCTUnwrap(converter.convert(buffer)))
        }
        let samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(Double(samples.count), 24_000, accuracy: 240)
        XCTAssertEqual(Double(samples[samples.count / 2]), 0.25 * 32_767, accuracy: 1_000)
    }

    private func finishRecording(_ controller: ComposerVoiceInputController) async {
        controller.stopKeepingTranscript()
        XCTAssertEqual(controller.state, .transcribing)
        await waitUntil("Transcription settles") { controller.state == .idle }
    }

    func testRecordingLeaseRestoresExistingPolicyAndIgnoresDuplicateExits() {
        var idleDisabled = false
        var orientations: [UIInterfaceOrientationMask?] = []
        let lease = ComposerDictationLease(
            readIdle: { idleDisabled }, writeIdle: { idleDisabled = $0 },
            writeOrientation: { orientations.append($0) }
        )
        lease.acquire(isPhone: true, orientation: .landscapeRight)
        lease.acquire(isPhone: true, orientation: .portrait)
        XCTAssertTrue(idleDisabled)
        XCTAssertEqual(orientations, [.landscapeRight])
        lease.release()
        lease.release()
        XCTAssertFalse(idleDisabled)
        XCTAssertEqual(orientations, [.landscapeRight, nil])
        idleDisabled = true
        lease.acquire(isPhone: true, orientation: .portrait)
        lease.release()
        XCTAssertTrue(idleDisabled, "Release must preserve a preexisting awake policy")
    }

    func testIPadRecordingDoesNotOverrideAdaptivePolicy() {
        var idleDisabled = false
        var orientations: [UIInterfaceOrientationMask?] = []
        let lease = ComposerDictationLease(
            readIdle: { idleDisabled }, writeIdle: { idleDisabled = $0 },
            writeOrientation: { orientations.append($0) }
        )
        lease.acquire(isPhone: false, orientation: .portrait)
        lease.release()
        XCTAssertFalse(idleDisabled)
        XCTAssertEqual(orientations.count, 0)
    }

    func testRecordingOneByteOverUploadBoundarySkipsDataLoadAndServerUpload() {
        var dataLoadCount = 0

        let data = ComposerVoiceInputController.loadServerRecordingForUpload(
            fileSize: ComposerVoiceInputController.maximumServerRecordingUploadBytes + 1,
            dataLoader: {
                dataLoadCount += 1
                return Data("should-not-load".utf8)
            }
        )

        XCTAssertNil(data)
        XCTAssertEqual(dataLoadCount, 0)
    }

    func testServerRecordingSettingsAreAcceptedByTheAACEncoder() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }

        try Self.encodeNoise(seconds: 1, to: url, settings: ComposerVoiceInputController.serverRecordingSettings)

        let written = try AVAudioFile(forReading: url).fileFormat
        XCTAssertEqual(written.sampleRate, ComposerVoiceInputController.serverRecordingSampleRate)
        XCTAssertEqual(written.channelCount, 1)
    }

    private static func encodeNoise(seconds: Int, to url: URL, settings: [String: Any]) throws {
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate) * AVAudioFrameCount(seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) { samples[frame] = Float.random(in: -0.3...0.3) }
        try file.write(from: buffer)
    }
}

private final class OnDeviceTestRecognizer: ComposerSpeechRecognizing {
    let supportsOnDeviceRecognition = true
    func recognitionTask(
        with request: SFSpeechRecognitionRequest,
        resultHandler: @escaping (SFSpeechRecognitionResult?, (any Error)?) -> Void
    ) -> SFSpeechRecognitionTask {
        preconditionFailure("Recognition starts only after speech authorization is granted")
    }
}

@MainActor
private final class DictationTestRecorder: ComposerServerRecording {
    var onFinish: (() -> Void)?
    var url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
    var isRecording = false
    var starts = 0
    func start() throws -> URL {
        starts += 1
        isRecording = true
        try Data("interrupted-clip".utf8).write(to: url)
        return url
    }
    func stop() { isRecording = false }
    var decibels: Float? { nil }
}

@MainActor
private final class DictationTestCapture: ComposerLiveAudioCapturing {
    private(set) var isCapturing = false
    private(set) var deliver: ((Data) -> Void)?
    func start(deliver: @escaping @Sendable (Data) -> Void, lost: @escaping @Sendable () -> Void) throws {
        isCapturing = true
        self.deliver = deliver
    }
    var onStop: (() -> Void)?
    func stop() {
        isCapturing = false
        onStop?()
    }
}

@MainActor
private final class DictationTestLive: ComposerLiveTranscribing {
    var onPartial: ((String) -> Void)?
    var onFailure: (() -> Void)?
    var onAudioLimit: (() -> Void)?
    var onFinish: (() -> Void)?
    private(set) var isCancelled = false
    private let outcome: Result<String, Error>?
    private var held: CheckedContinuation<String, Error>?

    init(_ outcome: Result<String, Error>?) { self.outcome = outcome }

    nonisolated func push(_ pcm: Data) {}
    nonisolated func abandon() {}

    func finish() async throws -> String {
        onFinish?()
        if let outcome { return try outcome.get() }
        return try await withCheckedThrowingContinuation { held = $0 }
    }

    func cancel() {
        isCancelled = true
        held?.resume(throwing: CancellationError())
        held = nil
    }
}

@MainActor
private final class HeldTranscriber {
    let asked = XCTestExpectation(description: "Upload in flight")
    let returned = XCTestExpectation(description: "Late reply delivered")
    private var waiter: CheckedContinuation<TranscribeResponse, Error>?

    func reply() async throws -> TranscribeResponse {
        try await withCheckedThrowingContinuation {
            waiter = $0
            asked.fulfill()
        }
    }

    func answer(_ transcript: String) {
        waiter?.resume(returning: TranscribeResponse(ok: true, transcript: transcript, error: nil))
        waiter = nil
    }
}

@MainActor
private final class DictationTestDraft {
    var text: String
    var selection: ComposerSelection
    private let onWrite: (String) -> Void

    init(_ text: String, onWrite: @escaping (String) -> Void) {
        self.text = text
        selection = ComposerSelection(range: NSRange(location: (text as NSString).length, length: 0))
        self.onWrite = onWrite
    }

    func write(_ update: ComposerVoiceDraftUpdate) {
        text = update.text
        selection = selection.moved(to: update.caret)
        onWrite(update.text)
    }

    func type(_ text: String) {
        self.text = text
        selection.publishGeneration += 1
    }
}

@MainActor
private extension ComposerVoiceInputController {
    func toggle(draft: DictationTestDraft) async {
        await toggle(
            draftState: { ComposerVoiceDraftState(text: draft.text, selection: draft.selection) },
            updateDraft: draft.write
        )
    }

    func retryFailedTake(draft: DictationTestDraft) {
        retryFailedTake(
            draftState: { ComposerVoiceDraftState(text: draft.text, selection: draft.selection) },
            updateDraft: draft.write
        )
    }

    func scheduleToggle(draft: DictationTestDraft) -> Task<Void, Never> {
        scheduleToggle(
            draftState: { ComposerVoiceDraftState(text: draft.text, selection: draft.selection) },
            updateDraft: draft.write
        )
    }
}
