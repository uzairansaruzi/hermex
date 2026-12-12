import XCTest
import UIKit
@testable import HermesMobile

@MainActor final class HermesChatAttachmentTests: XCTestCase {
    func testSendUploadsTheImageAndSubmitsItsInstructionLine() async throws {
        let chat = await openChat()
        var upload: (query: String?, body: [String: String]?)?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/chat/image-upload" else { return nil }
            upload = (request.url?.query, apiTestBodyData(from: request).flatMap {
                (try? JSONSerialization.jsonObject(with: $0)) as? [String: String]
            })
            return .json(200, .object(["ok": .bool(true), "path": .string(Self.storedImage),
                                       "name": .string("dashboard_20261004_031500_ab12cd34_photo.jpg"),
                                       "bytes": .number(4), "mime_type": .string("image/jpeg")]))
        }
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)
        let staged = try XCTUnwrap(chat.model.pendingAttachments.first)
        XCTAssertEqual(staged.name, "photo.jpg")
        XCTAssertNil(upload, "staging keeps a local copy only")

        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        let sent = await chat.model.sendMessage("What is this?")
        XCTAssertTrue(sent)
        XCTAssertEqual(upload?.query, "profile=default")
        XCTAssertEqual(upload?.body?["filename"], "photo.jpg")
        XCTAssertTrue(upload?.body?["data_url"]?.hasPrefix("data:image/jpeg;base64,") == true)
        XCTAssertEqual(chat.writes("prompt.submit").map { $0["text"] }, [.string(
            "What is this?\n\n[The user attached an image: dashboard_20261004_031500_ab12cd34_photo.jpg]\n"
                + "[Examine it with the vision_analyze tool using image_url: \(Self.storedImage)]"
        )])
        XCTAssertNil(chat.writes("prompt.submit").first?["attachments"], "a dashboard listener takes no per-prompt images")
        let row = try XCTUnwrap(chat.model.messages.last)
        XCTAssertEqual(row.content, "What is this?")
        XCTAssertEqual(row.attachments, [MessageAttachment(name: "photo.jpg", mime: "image/jpeg", size: staged.size, isImage: true)])
        XCTAssertEqual(chat.model.pendingAttachments, [])
        let copies = await chat.copies.count
        XCTAssertEqual(copies, 0, "the accepted send deletes the local copy")
    }

    func testFileAttachRefTextGoesIntoThePromptVerbatim() async throws {
        let chat = await openChat()
        let ref = "@file:`/home/u/.hermes/attachments/\(Self.uuid)-Q3 report.pdf`"
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "name": .string("\(Self.uuid)-Q3 report.pdf"),
            "path": .string("/home/u/.hermes/attachments/\(Self.uuid)-Q3 report.pdf"),
            "ref_text": .string(ref), "uploaded": .bool(true)
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        await chat.model.uploadAttachment(data: Data("%PDF-1.4 test".utf8), filename: "Q3 report.pdf")
        XCTAssertEqual(chat.writes("file.attach"), [], "staging keeps a local copy only")

        let sent = await chat.model.sendMessage("Summarize it")
        XCTAssertTrue(sent)
        let attach = try XCTUnwrap(chat.writes("file.attach").first)
        XCTAssertEqual(attach["session_id"], .string("runtime"))
        XCTAssertTrue(attach["name"]?.text?.hasSuffix("-Q3 report.pdf") == true)
        XCTAssertTrue(attach["data_url"]?.text?.hasPrefix("data:application/pdf;base64,") == true)
        XCTAssertEqual(chat.writes("prompt.submit").map { $0["text"] }, [.string("Summarize it\n\n" + ref)])
        XCTAssertNil(chat.writes("prompt.submit").first?["title_preview"], "a picked file never titles the session")
        XCTAssertEqual(chat.model.messages.last?.attachments?.map(\.name), ["Q3 report.pdf"])
    }

    func testAnEditedLongPasteTitlesTheSessionOutsideThePrompt() async throws {
        let chat = await openChat(version: HermesCompatibility.titlePreviewVersion)
        let staged = await chat.model.stagePastedText(String(repeating: "a", count: 3_001)).value
        let paste = try XCTUnwrap(staged)
        let editError = await chat.model.saveStagedPaste(paste, text: "Quarterly revenue notes")
        XCTAssertNil(editError)
        let ref = "@file:/home/u/.hermes/attachments/pasted-text.txt"
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/home/u/.hermes/attachments/pasted-text.txt"),
            "ref_text": .string(ref)
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))

        let sent = await chat.model.sendMessage("")

        XCTAssertTrue(sent)
        let submit = try XCTUnwrap(chat.writes("prompt.submit").first)
        XCTAssertEqual(submit["text"]?.text, ref)
        XCTAssertEqual(submit["title_preview"]?.text, "Quarterly revenue notes")
    }

    func testAWindowsHostTakesBothAttachmentsAndItsPhotoChipDownloads() async throws {
        let chat = await openChat()
        let image = #"C:\Users\u\AppData\Local\hermes\images\dashboard_20261004_031500_ab12cd34_photo.jpg"#
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/chat/image-upload"
                ? .json(200, .object(["ok": .bool(true), "path": .string(image)])) : nil
        }
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string(#"C:\Users\u\work\\#(Self.uuid)-notes.txt"#),
            "ref_text": .string("@file:\(Self.uuid)-notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let sent = await chat.model.sendMessage("Compare these")
        XCTAssertTrue(sent)
        let prompt = try XCTUnwrap(chat.writes("prompt.submit").first?["text"]?.text)
        XCTAssertEqual(prompt, "Compare these\n\n"
            + "[The user attached an image: dashboard_20261004_031500_ab12cd34_photo.jpg]\n"
            + "[Examine it with the vision_analyze tool using image_url: \(image)]\n\n"
            + "@file:\(Self.uuid)-notes.txt")

        let rebuilt = await openChat(history: [.object(["id": .number(1), "role": .string("user"),
                                                        "content": .string(prompt), "timestamp": .number(1_790_000_000)])])
        let row = try XCTUnwrap(rebuilt.model.messages.first)
        XCTAssertEqual(row.content, "Compare these")
        XCTAssertEqual(row.attachments?.map(\.name), ["photo.jpg", "notes.txt"])
        XCTAssertEqual(rebuilt.model.lastSentText, "Compare these")
        var download: String?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            download = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?
                .first { $0.name == "path" }?.value
            return .json(200, .string("bytes"))
        }
        let data = await rebuilt.model.attachmentImageData(path: try XCTUnwrap(row.attachments?.first?.path))
        XCTAssertNotNil(data)
        XCTAssertEqual(download, image)
    }

    func testAFailedUploadMarksOnlyTheFailedFileAndKeepsTheDraft() async throws {
        let chat = await openChat()
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/chat/image-upload"
                ? .json(200, .object(["ok": .bool(true), "path": .string(Self.storedImage)])) : nil
        }
        chat.host.always("file.attach", .init(error: 5028))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        await chat.model.uploadAttachment(data: Data("another copy".utf8), filename: "notes.txt")
        let staged = chat.model.pendingAttachments

        let sent = await chat.model.sendMessage("Compare these")
        XCTAssertFalse(sent, "false keeps the draft in the composer")
        XCTAssertEqual(chat.writes("prompt.submit"), [])
        XCTAssertEqual(chat.writes("file.attach").count, 1)
        XCTAssertEqual(chat.model.pendingAttachments, staged)
        XCTAssertEqual(chat.model.messages, [])
        XCTAssertNotNil(chat.model.sendErrorMessage)
        let transfer = try XCTUnwrap(chat.model.attachmentTransfer)
        XCTAssertEqual(staged.map { transfer[$0.id] }, [.done, .failed, .waiting])
        let failed = try XCTUnwrap(staged.dropFirst().first)
        XCTAssertEqual(transfer.failed?.id, failed.id)
        XCTAssertEqual(transfer.failed?.name, failed.name)
        let copies = await chat.copies.count
        XCTAssertEqual(copies, 3)

        chat.model.clearComposerErrors(keepingAttachmentFailure: true)
        XCTAssertNotNil(chat.model.sendErrorMessage)
        chat.model.removePendingAttachment(id: try XCTUnwrap(staged.last).id)
        XCTAssertEqual(chat.model.attachmentTransfer?.failed?.id, failed.id)
        chat.model.removePendingAttachment(id: failed.id)
        XCTAssertNil(chat.model.attachmentTransfer)
        XCTAssertNil(chat.model.sendErrorMessage)
    }

    func testEditingAnUploadedPasteClearsOnlyItsOwnMarkAfterAnotherFileFails() async throws {
        let chat = await openChat()
        for name in ["pasted-text.txt", "notes.txt"] {
            chat.host.next("file.attach", .init(result: .object([
                "attached": .bool(true), "path": .string("/work/\(name)"), "ref_text": .string("@file:\(name)")
            ])))
        }
        chat.host.always("file.attach", .init(error: 5028))
        let staged = await chat.model.stagePastedText("Original text").value
        let paste = try XCTUnwrap(staged)
        for name in ["notes.txt", "details.txt", "list.txt"] {
            await chat.model.uploadAttachment(data: Data(name.utf8), filename: name)
        }
        _ = await chat.model.sendMessage("Compare")
        XCTAssertEqual(chat.model.attachmentTransfer?[paste.id], .done)

        let error = await chat.model.saveStagedPaste(paste, text: "New text")

        XCTAssertNil(error)
        XCTAssertEqual(chat.model.pendingAttachments.first?.id, paste.id)
        XCTAssertEqual(chat.model.pendingAttachments.map { chat.model.attachmentTransfer?[$0.id] }, [nil, .done, .failed, .waiting])
        XCTAssertNotNil(chat.model.sendErrorMessage)
    }

    func testAHiddenFourthUploadStaysIdentifiableAndRetryUploadsTheWholeSet() async throws {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/work/notes.txt"), "ref_text": .string("@file:notes.txt")
        ])))
        for name in ["notes.txt", "list.txt", "details.txt"] {
            await chat.model.uploadAttachment(data: Data(name.utf8), filename: name)
        }
        let staged = await chat.model.uploadAttachment(data: photo, filename: "photo.jpg")
        let fourth = try XCTUnwrap(staged)
        let reached = expectation(description: "Fourth attachment reached the host")
        _ = HermesHostFixture.configuration { $0.url?.path == "/api/chat/image-upload" ? .park : nil }
        HermesHostFixture.onPark = { reached.fulfill() }
        let queue = Task { await chat.model.submitStreamingMessage("Compare", behavior: .queue) }
        await fulfillment(of: [reached], timeout: 5)
        XCTAssertEqual(chat.model.attachmentTransfer?.highlightedFile?.id, fourth.id)
        XCTAssertEqual(chat.model.attachmentTransfer?[fourth.id], .uploading)
        HermesHostFixture.releaseParked(.fail(URLError(.cannotConnectToHost)))
        let result = await queue.value
        XCTAssertEqual(result, .notDelivered)
        XCTAssertEqual(chat.model.attachmentTransfer?.highlightedFile?.name, fourth.name)
        XCTAssertEqual(chat.model.attachmentTransfer?[fourth.id], .failed)
        XCTAssertEqual(chat.writes("prompt.submit"), [])

        _ = HermesHostFixture.configuration { _ in nil }
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("queued")])))
        let retried = await chat.model.submitStreamingMessage("Compare", behavior: .queue)
        XCTAssertEqual(retried, .executed(message: nil))
        XCTAssertEqual(chat.writes("file.attach").count, 6)
        XCTAssertNil(chat.model.attachmentTransfer)
        XCTAssertNil(chat.model.sendErrorMessage)
        XCTAssertTrue(chat.model.pendingAttachments.isEmpty)
    }

    func testCancellingTheUploadSubmitsNothingAndKeepsTheDraft() async {
        let chat = await openChat()
        _ = HermesHostFixture.configuration { request in request.url?.path == "/api/chat/image-upload" ? .park : nil }
        HermesHostFixture.onPark = { Task { @MainActor in chat.model.cancelAttachmentUpload() } }
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)

        let sent = await chat.model.sendMessage("Look")
        XCTAssertFalse(sent)
        XCTAssertFalse(chat.model.isSendingAttachments)
        XCTAssertNil(chat.model.attachmentTransfer)
        XCTAssertEqual(chat.writes("prompt.submit"), [])
        XCTAssertEqual(chat.model.pendingAttachments.map(\.name), ["photo.jpg"])
        XCTAssertEqual(chat.model.messages, [])
        XCTAssertNotNil(chat.model.sendErrorMessage)
    }

    func testALateReadAfterReattachCannotClearANewerUpload() async throws {
        let chat = await openChat()
        let reading = expectation(description: "Reading the old file")
        var resume: CheckedContinuation<Void, Never>?
        let old = HermesChatTurnCoordinator.OutgoingAttachment(
            id: UUID(), name: "old.txt", mime: "text/plain", isImage: false, isClipboardPaste: false
        ) {
            await withCheckedContinuation { resume = $0; reading.fulfill() }
            return Data("old".utf8)
        }
        let first = Task { try await chat.turn.submit("Old", mode: .send, attachments: [old]) }
        await fulfillment(of: [reading], timeout: 5)
        XCTAssertEqual(chat.model.attachmentTransfer?[old.id], .preparing)
        chat.turn.suspendActiveStreamConnection()
        XCTAssertNil(chat.model.attachmentTransfer)
        await chat.turn.activate()

        let staged = await chat.model.uploadAttachment(data: Data("new".utf8), filename: "new.txt")
        let new = try XCTUnwrap(staged)
        let uploading = expectation(description: "Uploading the new file")
        chat.host.always("file.attach", .init(error: 5028))
        chat.host.withhold("file.attach")
        chat.host.expect(uploading, onNext: "file.attach")
        let second = Task { await chat.model.sendMessage("New") }
        await fulfillment(of: [uploading], timeout: 5)
        resume?.resume()
        do {
            _ = try await first.value
            XCTFail("The old attachment was submitted")
        } catch let error as HermesChatTurnCoordinator.NotSent {
            XCTAssertTrue(error.underlying is CancellationError || error.underlying as? BotFailure == .stale)
        }
        XCTAssertTrue(chat.model.isSendingAttachments)
        XCTAssertEqual(chat.model.attachmentTransfer?[new.id], .uploading)
        chat.host.releaseWithheld("file.attach")
        let sent = await second.value
        XCTAssertFalse(sent)
        XCTAssertEqual(chat.model.attachmentTransfer?.failed?.id, new.id)
        XCTAssertEqual(chat.writes("file.attach").count, 1)
        XCTAssertEqual(chat.writes("prompt.submit"), [])
    }

    func testAReplacementSendKeepsItsStatusWhenTheOldUploadCancelsOnTheSameConnection() async throws {
        let chat = await openChat()
        let uploading = expectation(description: "Uploading the original photo")
        _ = HermesHostFixture.configuration { $0.url?.path == "/api/chat/image-upload" ? .park : nil }
        HermesHostFixture.onPark = { uploading.fulfill() }
        let stagedPhoto = await chat.model.uploadAttachment(data: photo, filename: "photo.jpg")
        let original = try XCTUnwrap(stagedPhoto)
        let first = Task { await chat.model.sendMessage("Old") }
        await fulfillment(of: [uploading], timeout: 5)
        let staged = await chat.model.uploadAttachment(data: Data("new".utf8), filename: "new.txt")
        let replacement = try XCTUnwrap(staged)
        let replacing = expectation(description: "Uploading the replacement")
        chat.host.always("file.attach", .init(error: 5028))
        chat.host.withhold("file.attach")
        chat.host.expect(replacing, onNext: "file.attach")
        let second = Task {
            chat.model.cancelAttachmentUpload()
            XCTAssertNotNil(chat.model.removePendingAttachment(id: original.id))
            return await chat.model.sendMessage("New")
        }
        await fulfillment(of: [replacing], timeout: 5)
        let sent = await first.value
        XCTAssertFalse(sent)
        XCTAssertNil(chat.model.sendErrorMessage)
        XCTAssertTrue(chat.model.stagedFilesAreSending)
        XCTAssertTrue(chat.model.isStartingChat)
        XCTAssertEqual(chat.model.attachmentTransfer?[replacement.id], .uploading)
        chat.host.releaseWithheld("file.attach")
        _ = await second.value
        XCTAssertEqual(chat.model.attachmentTransfer?.failed?.id, replacement.id)
        XCTAssertEqual(chat.writes("prompt.submit"), [])
    }

    func testALostAcknowledgmentHoldsSendUntilTheReattachAndNeverResends() async throws {
        let chat = await openChat()
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/home/u/.hermes/attachments/a-notes.txt"),
            "ref_text": .string("@file:/home/u/.hermes/attachments/a-notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("something new")])))
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        let key = try XCTUnwrap(chat.model.hermesDraftKey)
        chat.drafts.setDraft("Read this", for: key)

        let sent = await chat.model.sendMessage("Read this")
        XCTAssertFalse(sent)
        XCTAssertTrue(chat.model.isHermesSubmissionUncertain)
        let again = await chat.model.sendMessage("Read this")
        XCTAssertFalse(again, "Send waits for the reattach")
        XCTAssertEqual(chat.writes("prompt.submit").count, 1)
        XCTAssertEqual(chat.writes("file.attach").count, 1)
        XCTAssertEqual(chat.model.pendingAttachments.map(\.name), ["notes.txt"])
        let copies = await chat.copies.count
        XCTAssertEqual(copies, 1)
        let marked = await chat.drafts.draft(for: key)
        XCTAssertEqual(marked?.botSubmissionUncertain, true)
        XCTAssertEqual(marked?.text, "Read this")
        let staged = try XCTUnwrap(chat.model.pendingAttachments.first)
        let refusedEdit = await chat.model.saveStagedPaste(staged, text: "edited")
        XCTAssertEqual(refusedEdit, StagedPasteText.sendingNotice)

        await chat.turn.activate()
        await chat.model.submissionMarkRelease?.value
        XCTAssertFalse(chat.model.isHermesSubmissionUncertain)
        let allowedEdit = await chat.model.saveStagedPaste(staged, text: "edited")
        XCTAssertNil(allowedEdit)
        let released = await chat.drafts.draft(for: key)
        XCTAssertEqual(released?.botSubmissionUncertain, false)
        XCTAssertEqual(released?.text, "Read this")
        XCTAssertEqual(chat.writes("prompt.submit").count, 1, "reattaching only reads")

        chat.model.suspendStreamForNavigation()
        chat.model.restoreSubmissionMark(true)
        XCTAssertTrue(chat.model.isHermesSubmissionUncertain, "a reopened mark holds Send")
        await chat.model.reconnectStreamIfNeeded()
        XCTAssertFalse(chat.model.isHermesSubmissionUncertain)
    }

    func testQueueCannotResubmitUploadedFilesWhileAwaitingAcknowledgment() async throws {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/work/notes.txt"), "ref_text": .string("@file:notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("queued")])))
        let submitted = expectation(description: "The host received the queued prompt")
        chat.host.withhold("prompt.submit")
        chat.host.expect(submitted, onNext: "prompt.submit")
        let staged = await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        let file = try XCTUnwrap(staged)
        let first = Task { await chat.model.submitStreamingMessage("Compare", behavior: .queue) }
        await fulfillment(of: [submitted], timeout: 5)
        chat.host.allow("prompt.submit")

        XCTAssertEqual(chat.model.attachmentTransfer?[file.id], .done)
        XCTAssertTrue(chat.model.stagedFilesAreSending)
        XCTAssertNil(chat.model.removePendingAttachment(id: file.id))
        let repeatSend = await chat.model.submitStreamingMessage("Compare", behavior: .queue)
        chat.host.releaseWithheld("prompt.submit")
        let result = await first.value

        XCTAssertEqual(repeatSend, .notDelivered)
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.writes("file.attach").count, 1)
        XCTAssertEqual(chat.writes("prompt.submit").count, 1)
        XCTAssertFalse(chat.model.stagedFilesAreSending)
        XCTAssertTrue(chat.model.pendingAttachments.isEmpty)
    }

    func testAQueuedPromptWithFilesShowsChipsWhenItsTurnStarts() async throws {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/home/u/.hermes/attachments/\(Self.uuid)-notes.txt"),
            "ref_text": .string("@file:/home/u/.hermes/attachments/\(Self.uuid)-notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("queued")])))
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await chat.model.submitStreamingMessage("Then this", behavior: .queue)
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.model.pendingAttachments, [])
        chat.receive(event(2, "message.complete", ["status": .string("complete")]))
        chat.receive(event(3, "session.info", ["running": .bool(false)]))
        chat.receive(event(4, "message.start"))
        let row = try XCTUnwrap(chat.model.messages.last)
        XCTAssertEqual(row.content, "Then this")
        XCTAssertEqual(row.attachments?.map(\.name), ["notes.txt"])
    }

    func testAFileOnlyDraftMidRunQueuesItsFile() async throws {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/a/notes.txt"), "ref_text": .string("@file:/a/notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("queued")])))
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await chat.model.submitStreamingMessage("", behavior: .queue)
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.writes("prompt.submit").map { $0["text"] }, [.string("@file:/a/notes.txt")])
        XCTAssertEqual(chat.model.pendingAttachments, [])
    }

    func testStagedFilesDropSteerAndStopAndSendLeavesThemStaged() async {
        let steer = ChatComposerSendButton(isWaitingForStream: true, hasText: true, hasQuotes: false,
                                           defaultBehavior: .steer, stagedFilesDropSteer: true)
        XCTAssertEqual(steer.choices, [.queue, .interrupt])
        XCTAssertEqual(steer.runningBehavior, .queue)
        let interrupt = ChatComposerSendButton(isWaitingForStream: true, hasText: true, hasQuotes: false,
                                               defaultBehavior: .interrupt, stagedFilesDropSteer: true)
        XCTAssertEqual(interrupt.runningBehavior, .interrupt)
        let webui = ChatComposerSendButton(isWaitingForStream: true, hasText: true, hasQuotes: false, defaultBehavior: .steer)
        XCTAssertEqual(webui.choices, [.steer, .queue, .interrupt], "webui steers carry their files (#856)")

        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/a/notes.txt"), "ref_text": .string("@file:/a/notes.txt")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("queued")])))
        chat.host.always("session.redirect", .init(result: .object(["status": .string("redirected")])))
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        _ = await chat.model.submitStreamingMessage("Use these", behavior: .steer)
        XCTAssertEqual(chat.writes("session.steer"), [])
        XCTAssertEqual(chat.writes("prompt.submit").map { $0["text"] }, [.string("Use these\n\n@file:/a/notes.txt")])

        await chat.model.uploadAttachment(data: Data("more".utf8), filename: "more.txt")
        let result = await chat.model.submitStreamingMessage("Stop and look", behavior: .interrupt)
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.writes("session.redirect").map { $0["text"] }, [.string("Stop and look")])
        XCTAssertEqual(chat.writes("file.attach").count, 1, "Stop and send uploads nothing")
        XCTAssertEqual(chat.model.pendingAttachments.map(\.name), ["more.txt"])
    }

    func testInterruptCommandMidRunStopsAndSends() async {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        chat.host.always("session.redirect", .init(result: .object(["status": .string("redirected")])))
        await chat.model.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")

        let result = await chat.model.runHermesSlashCommand("/interrupt Stop and look")
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.writes("session.redirect").map { $0["text"] }, [.string("Stop and look")])
        XCTAssertEqual(chat.writes("prompt.submit"), [])
        XCTAssertEqual(chat.model.pendingAttachments.map(\.name), ["notes.txt"])
    }

    func testStagingStopsAtEightFiles() async {
        let chat = await openChat()
        for index in 1...9 {
            await chat.model.uploadAttachment(data: Data("note \(index)".utf8), filename: "note\(index).txt")
        }
        XCTAssertEqual(chat.model.pendingAttachments.count, 8)
        XCTAssertEqual(chat.model.uploadAttachmentErrorMessage, "Use up to 8 attachments, 25 MB each and 50 MB total.")
    }

    func testOverlappingImportsShareTheTotalLimit() async {
        let chat = await openChat()
        let file = Data(repeating: 0x61, count: 20 * 1024 * 1024)
        let imports = ["a.txt", "b.txt", "c.txt"].map { name in
            Task { await chat.model.uploadAttachment(data: file, filename: name) }
        }
        var staged = 0
        for task in imports { if await task.value != nil { staged += 1 } }
        XCTAssertEqual(staged, 2)
        XCTAssertEqual(chat.model.pendingAttachments.count, 2)
        XCTAssertEqual(chat.model.uploadAttachmentErrorMessage, "Use up to 8 attachments, 25 MB each and 50 MB total.")
    }

    func testRapidPastesStageDistinctFiles() async throws {
        let chat = await openChat()
        let logs = [String(repeating: "a", count: 3_001), String(repeating: "b", count: 3_001)]

        let pastes = logs.map { chat.model.stagePastedText($0) }
        for paste in pastes { _ = await paste.value }

        let staged = chat.model.pendingAttachments
        XCTAssertEqual(Set(staged.map(\.name)), ["pasted-text.txt", "pasted-text-2.txt"])
        var bytes: Set<Data> = []
        for attachment in staged {
            bytes.insert(try await chat.copies.data(named: try XCTUnwrap(attachment.draftFileName)))
        }
        XCTAssertEqual(bytes, Set(logs.map { Data($0.utf8) }))
    }

    func testAPasteCancelledMidSaveLeavesNothingBehind() async throws {
        let copies = PausingCopies()
        let coordinator = ChatAttachmentCoordinator(
            client: APIClient(baseURL: URL(string: "https://hermes.example")!), draftAttachmentStore: copies,
            draftStore: ChatDraftStore(persistence: BotMemoryDrafts(), attachmentStore: copies, debounceDuration: .seconds(60)),
            uploadsOnSend: true
        )
        let saving = expectation(description: "The paste's copy is being written")
        await copies.onSave { saving.fulfill() }

        let paste = coordinator.stagePastedText(String(repeating: "a", count: 3_001))
        await fulfillment(of: [saving], timeout: 5)
        coordinator.cancelPastedTextStaging()
        await copies.resume()
        _ = await paste.value

        XCTAssertEqual(coordinator.pendingAttachments, [])
        XCTAssertFalse(coordinator.isUploadingAttachment)
        let copiesLeft = await copies.count
        XCTAssertEqual(copiesLeft, 0)
    }

    func testASavedEditReplacesThePasteAndSurvivesAReopen() async throws {
        let copies = BotAttachmentCopies()
        let saved = BotMemoryDrafts()
        let key = ChatDraftKey.newChat(server: URL(string: "https://hermes.example")!)
        let drafts = ChatDraftStore(persistence: saved, attachmentStore: copies, debounceDuration: .seconds(60))
        let coordinator = pasteCoordinator(copies: copies, drafts: drafts)
        coordinator.protectDraft(key)
        await coordinator.uploadAttachment(data: Data("notes".utf8), filename: "notes.txt")
        _ = await coordinator.stagePastedText(String(repeating: "a", count: 3_001)).value
        let staged = coordinator.pendingAttachments
        drafts.setAttachments(staged.map(ChatDraftAttachment.init(pending:)), for: key)
        let paste = staged[1]

        let failure = await coordinator.replaceStagedPaste(paste, with: "trimmed")

        XCTAssertNil(failure)
        let edited = coordinator.pendingAttachments[1]
        XCTAssertEqual(coordinator.pendingAttachments.map(\.name), ["notes.txt", "pasted-text.txt"])
        XCTAssertEqual(edited.id, paste.id)
        XCTAssertEqual(edited.size, 7)
        XCTAssertFalse(coordinator.isUploadingAttachment)
        let copiesLeft = await copies.count
        XCTAssertEqual(copiesLeft, 2, "The old copy goes")
        let outgoing = try await coordinator.outgoingAttachments([edited])[0].data()
        XCTAssertEqual(outgoing, Data("trimmed".utf8))

        let reopened = ChatDraftStore(persistence: saved, attachmentStore: copies, debounceDuration: .seconds(60))
        let records = await reopened.draft(for: key)?.attachments
        XCTAssertEqual(records?.map(\.file), coordinator.pendingAttachments.map(\.draftFileName))
    }

    func testAnEditThatCantBeSavedKeepsTheOriginal() async throws {
        let copies = BotAttachmentCopies()
        let saved = FailingDrafts()
        let key = ChatDraftKey.newChat(server: URL(string: "https://hermes.example")!)
        let drafts = ChatDraftStore(persistence: saved, attachmentStore: copies, debounceDuration: .seconds(60))
        let coordinator = pasteCoordinator(copies: copies, drafts: drafts)
        coordinator.protectDraft(key)
        let original = String(repeating: "a", count: 3_001)
        let stage = await coordinator.stagePastedText(original).value
        let paste = try XCTUnwrap(stage)
        drafts.setAttachments([ChatDraftAttachment(pending: paste)], for: key)
        try await drafts.flush()

        await saved.setFails(true)
        let failure = await coordinator.replaceStagedPaste(paste, with: "trimmed")

        XCTAssertEqual(failure, "Your original text is unchanged. Try again shortly.")
        XCTAssertEqual(coordinator.pendingAttachments, [paste])
        let bytes = try await copies.data(named: try XCTUnwrap(paste.draftFileName))
        XCTAssertEqual(bytes, Data(original.utf8))
        let record = await drafts.draft(for: key)?.attachments.first
        XCTAssertEqual(record?.file, paste.draftFileName)
        XCTAssertEqual(record?.isClipboardPaste, true)

        await saved.setFails(false)
        let retry = await coordinator.replaceStagedPaste(paste, with: "trimmed")
        XCTAssertNil(retry)
        XCTAssertEqual(coordinator.pendingAttachments.first?.size, 7)
    }

    func testATileRemovedWhileItsEditSavesStaysGone() async throws {
        let copies = PausingCopies()
        await copies.resume()
        let coordinator = pasteCoordinator(
            copies: copies,
            drafts: ChatDraftStore(persistence: BotMemoryDrafts(), attachmentStore: copies, debounceDuration: .seconds(60))
        )
        let stage = await coordinator.stagePastedText(String(repeating: "a", count: 3_001)).value
        let paste = try XCTUnwrap(stage)
        await copies.pause()
        let saving = expectation(description: "The edit's copy is being written")
        await copies.onSave { saving.fulfill() }

        let save = Task { await coordinator.replaceStagedPaste(paste, with: "trimmed") }
        await fulfillment(of: [saving], timeout: 5)
        let old = try XCTUnwrap(paste.draftFileName)
        coordinator.removePendingAttachment(id: paste.id)
        let delete = Task { await coordinator.deleteDraftCopy(named: old, attachmentID: paste.id) }
        await copies.resume()
        let failure = await save.value
        await delete.value

        XCTAssertEqual(failure, "This attachment is no longer in the message.")
        XCTAssertEqual(coordinator.pendingAttachments, [])
        let copiesLeft = await copies.count
        XCTAssertEqual(copiesLeft, 0)
    }

    func testASendInFlightRefusesEditsAndRemovalOfAWaitingFile() async throws {
        let chat = await openChat()
        _ = HermesHostFixture.configuration { request in request.url?.path == "/api/chat/image-upload" ? .park : nil }
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)
        let stage = await chat.model.stagePastedText(String(repeating: "a", count: 3_001)).value
        let paste = try XCTUnwrap(stage)
        var refusal: String?
        let refused = expectation(description: "The edit was refused")
        HermesHostFixture.onPark = {
            Task { @MainActor in
                refusal = await chat.model.saveStagedPaste(paste, text: "trimmed")
                XCTAssertNil(chat.model.removePendingAttachment(id: paste.id))
                refused.fulfill()
                chat.model.cancelAttachmentUpload()
            }
        }

        _ = await chat.model.sendMessage("Look")
        await fulfillment(of: [refused], timeout: 5)

        XCTAssertEqual(refusal, StagedPasteText.sendingNotice)
        XCTAssertEqual(chat.model.pendingAttachments.last, paste)
        let bytes = try await chat.copies.data(named: try XCTUnwrap(paste.draftFileName))
        XCTAssertEqual(bytes.count, 3_001)
    }

    func testTheTotalLimitCountsAnEditInPlaceOfTheTextItReplaces() async throws {
        let chat = await openChat()
        let megabyte = 1024 * 1024
        let stage = await chat.model.stagePastedText(String(repeating: "a", count: 10 * megabyte)).value
        let paste = try XCTUnwrap(stage)
        await chat.model.uploadAttachment(data: Data(repeating: 0x61, count: 25 * megabyte), filename: "a.txt")
        await chat.model.uploadAttachment(data: Data(repeating: 0x61, count: 14 * megabyte), filename: "b.txt")

        let tooLong = await chat.model.saveStagedPaste(paste, text: String(repeating: "a", count: 12 * megabyte))
        XCTAssertEqual(tooLong, "Use up to 8 attachments, 25 MB each and 50 MB total.")
        XCTAssertEqual(chat.model.pendingAttachments.first, paste)

        let fits = await chat.model.saveStagedPaste(paste, text: String(repeating: "a", count: 11 * megabyte))
        XCTAssertNil(fits)
        XCTAssertEqual(chat.model.pendingAttachments.first?.size, 11 * megabyte)
    }

    func testAStagedPasteReadsAsWholeTextOrItsStartOrNothing() throws {
        let short = try XCTUnwrap(StagedPasteText(data: Data("héllo\r\n".utf8)))
        XCTAssertEqual(short.text, "héllo\r\n")
        XCTAssertTrue(short.isWhole)

        let padding = String(repeating: "a", count: StagedPasteText.editableBytes - 1)
        let long = try XCTUnwrap(StagedPasteText(data: Data((padding + "é" + "tail").utf8)))
        XCTAssertEqual(long.text, padding)
        XCTAssertFalse(long.isWhole)
        XCTAssertEqual(long.totalBytes, StagedPasteText.editableBytes + 5)

        XCTAssertNil(StagedPasteText(data: Data([0x61, 0xFF, 0x62])))
    }

    func testOnlyALocalPasteOpensTheEditor() {
        func attachment(name: String = "pasted-text-2.txt", path: String = "") -> PendingAttachment {
            PendingAttachment(name: name, path: path, mime: "text/plain", isImage: false, draftFileName: "copy")
        }
        XCTAssertTrue(ComposerLargePaste.isStagedPaste(attachment()))
        XCTAssertFalse(ComposerLargePaste.isStagedPaste(attachment(path: "/uploads/pasted-text-2.txt")))
        XCTAssertFalse(ComposerLargePaste.isStagedPaste(attachment(name: "notes.txt")))
    }

    private func pasteCoordinator(copies: any ChatDraftAttachmentStoring, drafts: ChatDraftStore) -> ChatAttachmentCoordinator {
        ChatAttachmentCoordinator(
            client: APIClient(baseURL: URL(string: "https://hermes.example")!), draftAttachmentStore: copies,
            draftStore: drafts, uploadsOnSend: true
        )
    }

    func testTheHermesReferenceRuleReadsOnlyWholeReferenceBlocks() {
        let typed = "See @file:src/app.swift line 3\n\n--- not a footer"
        XCTAssertEqual(MessageAttachment.hermesReferences(in: typed).text, typed)
        XCTAssertEqual(MessageAttachment.hermesReferences(in: typed).attachments, [])

        let merged = "First\n\n@file:'/h/a b.md'\n\nSecond\n\n@file:`/h/\(Self.uuid)-c (1).csv`"
        let shown = MessageAttachment.hermesReferences(in: merged)
        XCTAssertEqual(shown.text, "First\n\nSecond")
        XCTAssertEqual(shown.attachments.map(\.name), ["a b.md", "c (1).csv"])

        let expanded = "Only files\n\n@file:\"/h/x y.txt\"\n\n--- Attached Context ---\n\n📄 @file:\"/h/x y.txt\"\nsecret text"
        XCTAssertEqual(MessageAttachment.hermesReferences(in: expanded).text, "Only files")
        XCTAssertEqual(MessageAttachment.hermesReferences(in: expanded).attachments.map(\.name), ["x y.txt"])

        let warned = "Read @folder:src\n\n--- Context Warnings ---\n- @folder:src: path is outside the allowed workspace"
        XCTAssertEqual(MessageAttachment.hermesReferences(in: warned).text, "Read @folder:src", "a footer with no @file: goes too")
    }

    func testTheTranscriptShowsChipsAndNoHostPathsAfterARebuild() async throws {
        let quoted = "@file:`/home/u/.hermes/attachments/\(Self.uuid)-Q3 report.pdf`"
        let stored = "Compare these\n\n"
            + "[The user attached an image: dashboard_20261004_031500_ab12cd34_photo.jpg]\n"
            + "[Examine it with the vision_analyze tool using image_url: \(Self.storedImage)]\n\n"
            + "@file:/home/u/.hermes/attachments/\(Self.uuid)-notes.txt\n\n"
            + quoted + "\n\n"
            + "--- Context Warnings ---\n- \(quoted): path is outside the allowed workspace"
        let chat = await openChat(history: [
            .object(["id": .number(1), "role": .string("user"), "content": .string(stored), "timestamp": .number(1_790_000_000)]),
            .object(["id": .number(2), "role": .string("assistant"), "content": .string("Both look fine."),
                     "timestamp": .number(1_790_000_010)])
        ])
        let row = try XCTUnwrap(chat.model.messages.first)
        XCTAssertEqual(row.content, "Compare these")
        XCTAssertEqual(row.attachments?.map(\.name), ["photo.jpg", "notes.txt", "Q3 report.pdf"])
        XCTAssertEqual(row.attachments?.map(\.isImage), [true, false, false])
        XCTAssertEqual(row.attachments?.map(\.path), [Self.storedImage,
                                                      "/home/u/.hermes/attachments/\(Self.uuid)-notes.txt",
                                                      "/home/u/.hermes/attachments/\(Self.uuid)-Q3 report.pdf"])
        XCTAssertFalse(chat.model.messages.contains { $0.content?.contains("/home/u") == true })
        XCTAssertEqual(chat.model.lastSentText, "Compare these")
    }

    func testAPathlessPreviewShowsTheLocalCopy() async throws {
        let chat = await openChat()
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)
        let staged = try XCTUnwrap(chat.model.pendingAttachments.first)
        let preview = ChatAttachmentPreviewViewModel(session: SessionSummary(profile: "default"),
                                                     server: URL(string: "https://hermes.example")!,
                                                     item: ChatAttachmentPreviewItem(pending: staged))
        await preview.load()
        guard case .image(let image)? = preview.preview else {
            return XCTFail("Expected the local image, got \(String(describing: preview.preview)) \(preview.errorMessage ?? "")")
        }
        XCTAssertEqual(image.data, staged.thumbnailData)
        XCTAssertNil(preview.errorMessage)
    }

    func testAThumbnailDownloadsThroughTheSessionsProfileAndStoredKey() async throws {
        let chat = await openChat()
        var query: [URLQueryItem]?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            return .json(200, .string("bytes"))
        }
        let data = await chat.model.attachmentImageData(path: Self.storedImage)
        XCTAssertNotNil(data)
        XCTAssertEqual(query, [URLQueryItem(name: "path", value: Self.storedImage),
                               URLQueryItem(name: "profile", value: "default"),
                               URLQueryItem(name: "session_id", value: "tip")])
    }

    func testADownloadThatOutlivesItsAttachIsDropped() async throws {
        let chat = await openChat()
        _ = HermesHostFixture.configuration { request in request.url?.path == "/api/fs/download" ? .park : nil }
        let attempt = chat.turn.engine.generation
        HermesHostFixture.onPark = {
            Task { @MainActor in
                chat.turn.recoverAfterLostAnswer()
                HermesHostFixture.releaseParked(.json(200, .string("bytes")))
            }
        }
        do {
            _ = try await chat.model.hermesAttachmentData(path: Self.storedImage)
            XCTFail("a result from an older attach is dropped")
        } catch {}
        XCTAssertNotEqual(chat.turn.engine.generation, attempt)
    }

    func testInlineAudioLoadedWhileDetachedPlaysOnceTheChatAttaches() async throws {
        let chat = await openChat()
        let path = "/home/u/.hermes/attachments/\(Self.uuid)-memo.wav"
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/fs/download" ? .body(200, TranscriptMediaPreviewViewModelTests.wavData()) : nil
        }
        let player = InlineAudioPlayerModel()
        let load = { await chat.model.attachmentRawData(path: path) }
        chat.turn.engine.suspend()

        XCTAssertNil(chat.model.attachmentLoadKey)
        await player.loadIfNeeded(key: chat.model.attachmentLoadKey, using: load)
        XCTAssertEqual(player.phase, .idle)

        await chat.turn.activate()
        await player.loadIfNeeded(key: chat.model.attachmentLoadKey, using: load)
        await player.loadIfNeeded(key: chat.model.attachmentLoadKey, using: load)

        XCTAssertEqual(player.phase, .ready)
        XCTAssertEqual(HermesHostFixture.requests.filter { $0.url?.path == "/api/fs/download" }.count, 1)
    }

    func testABubblesInlinePlayerKeepsADetachedChatsNilLoadKey() {
        func player(loadKey: Int?) -> InlineAudioPlayerView {
            let attachment = MessageAttachment(name: "memo.wav", path: "/home/u/.hermes/attachments/memo.wav")
            return MessageBubbleView(
                message: ChatMessage(role: "user", content: "Listen", timestamp: nil, messageId: "m"),
                attachmentAudio: AttachmentAudioSource(load: { _ in nil }, isHost: true, loadKey: loadKey),
                transcriptMediaCacheNamespace: "ns"
            ).inlineAudioPlayer(for: attachment, localData: nil)
        }

        XCTAssertNil(player(loadKey: nil).loadKey)
        XCTAssertEqual(player(loadKey: 3).loadKey, 3)
    }

    func testATranscriptRowRerendersWhenOnlyTheAudioLoadKeyChanges() {
        func row(loadKey: Int?) -> ChatTranscriptMessageBlock {
            ChatTranscriptMessageBlock(
                transcriptMessage: TranscriptMessage(
                    loadedIndex: 0, renderID: "r", anchorID: "a",
                    message: ChatMessage(role: "assistant", content: "Here", timestamp: nil, messageId: "m")
                ),
                transcriptSpacing: 8, showsThinkingAndToolCards: true, foldState: nil, isTerminalReply: true,
                onToggleTurnFold: { _ in }, reasoningGroups: [], toolCallGroups: [], liveReasoningText: "",
                reasoningAnchorMessageID: nil, liveReasoningStreamID: nil, liveToolCalls: [],
                isReplayingLiveToolCalls: false, toolCallAnchorMessageID: nil, streamingAssistantMessageID: nil,
                liveTokensPerSecond: nil, localAttachmentPreviews: nil, listeningMessageID: nil,
                isViewingCachedData: false, hasActiveStream: false, isRegeneratingMessage: false,
                isEditingMessage: false, isForkingMessage: false, loadAttachmentImage: { _ in nil },
                attachmentAudio: AttachmentAudioSource(load: { _ in nil }, isHost: true, loadKey: loadKey),
                loadTranscriptMediaImage: { _ in nil }, loadTranscriptMediaData: { _ in nil },
                transcriptMediaCacheNamespace: "ns", actionContext: { _, _ in nil },
                shouldRenderMessageRow: { _ in true }, onPreviewAttachment: { _, _ in },
                onPreviewTranscriptMedia: { _, _ in }, onAskHermex: { _ in }, onToggleListening: { _ in },
                onRegenerate: { _ in }, onEdit: { _ in }, onFork: { _ in }, onCopy: { _ in }
            )
        }

        XCTAssertEqual(row(loadKey: 3), row(loadKey: 3))
        XCTAssertNotEqual(row(loadKey: nil), row(loadKey: 3))
        XCTAssertNotEqual(row(loadKey: 3), row(loadKey: 4))
    }

    func testAHermesAudioChipPlaysInlineOnlyFromItsHostPath() async throws {
        let chat = await openChat()
        chat.host.always("file.attach", .init(result: .object([
            "attached": .bool(true), "path": .string("/home/u/.hermes/attachments/\(Self.uuid)-memo.m4a"),
            "ref_text": .string("@file:/home/u/.hermes/attachments/\(Self.uuid)-memo.m4a")
        ])))
        chat.host.always("prompt.submit", .init(result: .object(["status": .string("streaming")])))
        await chat.model.uploadAttachment(data: Data("audio".utf8), filename: "memo.m4a")
        let sent = await chat.model.sendMessage("Listen")
        XCTAssertTrue(sent)
        let optimistic = try XCTUnwrap(chat.model.messages.last?.attachments?.first)
        XCTAssertNil(optimistic.path)
        let hermes = AttachmentAudioSource(load: { _ in nil }, isHost: true)
        let webui = AttachmentAudioSource(load: { _ in nil }, isHost: false)

        XCTAssertFalse(hermes.playsInline(optimistic))
        XCTAssertTrue(hermes.playsInline(MessageAttachment(name: "memo.m4a", path: "/home/u/.hermes/attachments/memo.m4a")))
        XCTAssertTrue(webui.playsInline(MessageAttachment(name: "memo.m4a")))
        XCTAssertFalse(hermes.playsInline(MessageAttachment(name: "notes.txt", path: "/home/u/notes.txt")))
    }

    func testAHermesAudioPlayerOpensTheChipsPreview() throws {
        let chip = MessageAttachment(name: "memo.m4a", path: "/home/u/.hermes/attachments/memo.m4a", mime: "audio/mp4")
        var opened: [(MessageAttachment, Data?)] = []
        let onPreview: (MessageAttachment, Data?) -> Void = { opened.append(($0, $1)) }
        let hermes = AttachmentAudioSource(load: { _ in nil }, isHost: true)
        let webui = AttachmentAudioSource(load: { _ in nil }, isHost: false)

        let open = try XCTUnwrap(hermes.openAction(for: chip, localData: Data("local".utf8), onPreview: onPreview))
        open()

        XCTAssertEqual(opened.map(\.0), [chip])
        XCTAssertEqual(opened.map(\.1), [Data("local".utf8)])
        XCTAssertNil(webui.openAction(for: chip, localData: nil, onPreview: onPreview))
        XCTAssertNil(hermes.openAction(for: chip, localData: nil, onPreview: nil))
    }

    func testTheThumbnailNamespaceSeparatesConnectionsAndProfiles() {
        let other = BotConnection(id: UUID(), name: "Mac", address: Self.connection.address,
                                  username: "user", password: "fixture")
        func namespace(_ connection: BotConnection, _ profile: String) -> String {
            let engine = HermesConversation(server: URL(string: "https://hermes.example")!, connection: connection,
                                            target: .session(profile: profile, key: "tip"),
                                            wire: BotClient(http: BotSocketHost().connection(connection)))
            return HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true }).attachmentCacheNamespace
        }
        let base = namespace(Self.connection, "default")
        XCTAssertEqual(base, namespace(Self.connection, "default"))
        XCTAssertNotEqual(base, namespace(other, "default"))
        XCTAssertNotEqual(base, namespace(Self.connection, "work"))
    }

    func testTheWorkspaceFollowsSessionInfoAndReadsOnTheChatsConnection() async throws {
        let chat = await openChat()
        XCTAssertNil(chat.model.hermesWorkspace, "no session.info has named a folder")

        chat.receive(event(1, "session.info", ["cwd": .string("/work/app"), "terminal_backend": .string("local")]))
        XCTAssertEqual(chat.model.hermesWorkspace, HermesWorkspaceContext(
            server: URL(string: "https://hermes.example")!, profile: "default", storedKey: "tip",
            cwd: "/work/app", terminalBackend: "local"))

        chat.receive(event(2, "session.info", ["cwd": .string("/work/moved"), "terminal_backend": .string("docker")]))
        XCTAssertEqual(chat.model.hermesWorkspace?.cwd, "/work/moved")
        XCTAssertEqual(chat.model.hermesWorkspace?.isLocal, false)

        var query: [URLQueryItem]?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            return .json(200, .string("bytes"))
        }
        _ = try await XCTUnwrap(chat.model.hermesWorkspaceFiles).rawFileData(path: "out/report.pdf")
        XCTAssertEqual(query, [URLQueryItem(name: "path", value: "/work/moved/out/report.pdf"),
                               URLQueryItem(name: "profile", value: "default")])
    }

    func testARelativeImageLoadsFromTheChatsFolder() async throws {
        let chat = await openChat()
        XCTAssertEqual(chat.model.transcriptWorkspaceRoot(listedFolder: "/work/listed"), "/work/listed")
        chat.receive(event(1, "session.info", ["cwd": .string("/work/app"), "terminal_backend": .string("local")]))
        var query: [URLQueryItem]?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            return .json(200, .string("png"))
        }

        let segments = TranscriptMediaParser.segments(
            in: "![chart](out/chart.png)", workspaceRoot: chat.model.transcriptWorkspaceRoot(listedFolder: "/work/listed"),
            resolvesBarePaths: true)
        guard case let .media(reference)? = segments.first else { return XCTFail("no inline image: \(segments)") }
        _ = try? await chat.model.transcriptMediaThumbnail(for: reference)

        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "/work/app/out/chart.png")
        XCTAssertEqual(query?.first { $0.name == "session_id" }?.value, "tip")
    }

    func testGitWritesWaitForTheTurnAndStopAtAFolderMove() async throws {
        let chat = await openChat()
        chat.receive(event(1, "session.info", ["cwd": .string("/work/app"), "terminal_backend": .string("local")]))
        let git = try XCTUnwrap(chat.model.hermesWorkspaceGit)
        _ = HermesHostFixture.configuration { HermesGitHost.repositoryReply($0, root: "/work/app") }
        var refusals: [String] = []

        chat.receive(event(2, "message.start"))
        do { _ = try await git.push() } catch { refusals.append(error.localizedDescription) }
        chat.receive(event(3, "message.complete", ["status": .string("complete")]))
        chat.receive(event(4, "session.info", ["cwd": .string("/work/moved"), "terminal_backend": .string("local")]))
        do { _ = try await git.push() } catch { refusals.append(error.localizedDescription) }

        XCTAssertEqual(refusals, [String(localized: "Wait for the active response to finish before changing this repository."),
                                  BotFailure.stale.localizedDescription])
        XCTAssertEqual(HermesHostFixture.requests.filter { $0.url?.path.hasPrefix("/api/git/") == true }, [])
    }

    func testAComposerFolderMoveLeavesTheOldFolderBehind() async throws {
        let chat = await openChat()
        chat.receive(event(1, "session.info", ["cwd": .string("/work/app"), "terminal_backend": .string("local")]))
        chat.model.recordFileChipReference("picked.md")
        let git = try XCTUnwrap(chat.model.hermesWorkspaceGit)
        _ = HermesHostFixture.configuration { HermesGitHost.repositoryReply($0, root: "/work/app") }
        chat.host.always("session.workspace.move", .init(result: .object(["cwd": .string("/work/moved")])))

        let moved = await chat.model.confirmHermesFolderMove("/work/moved")

        XCTAssertTrue(moved)
        XCTAssertEqual(chat.model.hermesWorkspace?.cwd, "/work/moved")
        XCTAssertEqual(chat.model.fileChipPaths, [])
        do {
            _ = try await git.push()
            XCTFail("a client for the old folder pushed")
        } catch {
            XCTAssertEqual(error.localizedDescription, BotFailure.stale.localizedDescription)
        }
        XCTAssertEqual(HermesHostFixture.requests.filter { $0.url?.path.hasPrefix("/api/git/") == true }, [])

        chat.model.recordFileChipReference("new.md")
        chat.receive(event(2, "session.info", ["cwd": .string("/work/moved"), "terminal_backend": .string("local")]))
        XCTAssertEqual(chat.model.fileChipPaths, ["new.md"], "an echo of the folder already moved to drops nothing")
    }

    func testInlineTranscriptMediaDownloadsFromTheHost() async throws {
        let chat = await openChat()
        var query: [URLQueryItem]?
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/fs/download" else { return nil }
            query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            return .json(200, .string("audio"))
        }

        let data = await chat.model.transcriptMediaData(for: TranscriptMediaReference(rawReference: "/tmp/report.wav"))

        XCTAssertEqual(data, Data(#""audio""#.utf8))
        XCTAssertEqual(query, [URLQueryItem(name: "path", value: "/tmp/report.wav"),
                               URLQueryItem(name: "profile", value: "default"),
                               URLQueryItem(name: "session_id", value: "tip")])
        XCTAssertFalse(HermesHostFixture.requests.contains { $0.url?.path == "/api/media" })
    }

    func testInlineTranscriptMediaFileExportHasNoPreviewCap() async throws {
        let cap = 4 * 1024
        let chat = await openChat(previewLimit: cap)
        let large = String(repeating: "a", count: cap)
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/fs/download" ? .json(200, .string(large)) : nil
        }

        let export = await chat.model.transcriptMediaData(for: TranscriptMediaReference(rawReference: "/tmp/archive.zip"))
        let thumbnail = try? await chat.model.transcriptMediaThumbnail(for: TranscriptMediaReference(rawReference: "/tmp/huge.png"))

        XCTAssertEqual(export?.count, cap + 2, "the cap and the JSON string's quotes")
        XCTAssertNil(thumbnail)
        let downloads = HermesHostFixture.requests.filter { $0.url?.path == "/api/fs/download" }
        XCTAssertEqual(downloads.first.flatMap { $0.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } },
                       [URLQueryItem(name: "path", value: "/tmp/archive.zip"), URLQueryItem(name: "profile", value: "default"),
                        URLQueryItem(name: "session_id", value: "tip")])
        XCTAssertEqual(downloads.count, 2)
    }

    func testHermesVideoPosterRespectsPreviewCapWhileFullDataStillLoads() async throws {
        let clip = try await TranscriptVideoPosterTests.videoData(frames: 3) { _ in (0, 255, 0) }
        let reference = TranscriptMediaReference(rawReference: "/tmp/clip.mp4")

        let capped = await openChat(previewLimit: clip.count - 1)
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/fs/download" ? .body(200, clip) : nil
        }
        let rejectedPoster = try? await capped.model.transcriptMediaThumbnail(for: reference)
        let fullData = await capped.model.transcriptMediaData(for: reference)
        XCTAssertNil(rejectedPoster)
        XCTAssertEqual(fullData, clip)

        let allowed = await openChat(previewLimit: clip.count)
        _ = HermesHostFixture.configuration { request in
            request.url?.path == "/api/fs/download" ? .body(200, clip) : nil
        }
        let poster = try? await allowed.model.transcriptMediaThumbnail(for: reference)
        XCTAssertNotNil(poster.flatMap(UIImage.init(data:)))
    }

    func testACanonicalSendCarriesItsPhotoAsAnAttachment() async throws {
        let chat = await openChat(canonical: true)
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/chat/image-upload" else { return nil }
            return .json(200, .object(["ok": .bool(true), "path": .string(Self.storedImage), "mime_type": .string("image/jpeg")]))
        }
        chat.host.always("prompt.submit", .init(result: Self.receipt("a1")))
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)

        let sent = await chat.model.sendMessage("What is this?")
        XCTAssertTrue(sent)
        let params = try XCTUnwrap(chat.writes("prompt.submit").first)
        XCTAssertEqual(params["text"], .string("What is this?"))
        XCTAssertEqual(params["attachments"], .array([.object(["path": .string(Self.storedImage), "mime": .string("image/jpeg")])]))
    }

    func testAQueuedCanonicalPhotoKeepsItsChipIntoItsTurn() async throws {
        let chat = await openChat(canonical: true)
        chat.receive(event(1, "message.start", runtime: "tip", admission: "a1"))
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/chat/image-upload" else { return nil }
            return .json(200, .object(["ok": .bool(true), "path": .string(Self.storedImage)]))
        }
        chat.host.always("prompt.submit", .init(result: Self.receipt("a2")))
        await chat.model.uploadAttachment(data: photo, filename: "photo.jpg", previewData: photo)

        let result = await chat.model.submitStreamingMessage("", behavior: .queue)
        XCTAssertEqual(result, .executed(message: nil))
        XCTAssertEqual(chat.writes("prompt.submit").first?["attachments"],
                       .array([.object(["path": .string(Self.storedImage), "mime": .string("image/jpeg")])]),
                       "a reply without `mime_type` takes the type the phone encoded")
        chat.receive(event(2, "session.info", ["pending": .array([
            .object(["admission_id": .string("a2"), "status": .string("queued"), "text": .string("")])
        ])], runtime: "tip", admission: "a1"))
        XCTAssertEqual(chat.model.queuedPromptMessages.map { $0.attachments?.map(\.name) }, [["photo.jpg"]])

        chat.receive(event(3, "message.complete", ["status": .string("complete")], runtime: "tip", admission: "a1"))
        chat.receive(event(4, "session.info", ["running": .bool(false)], runtime: "tip", admission: "a1"))
        chat.receive(event(5, "message.start", runtime: "tip", admission: "a2"))
        XCTAssertEqual(chat.model.queuedPromptMessages, [])
        let rows = chat.model.messages.filter { $0.role == "user" }
        XCTAssertEqual(rows.map { $0.attachments?.map(\.path) }, [[Self.storedImage]])
    }

    func testTheHostsImageNotesShowAsChips() async throws {
        let saved = "/home/u/.hermes/cache/documents/native-inputs/3fd6e6be/dashboard_20261111_194223_195f8b19_"
        let windows = #"C:\Users\u\.hermes\cache\documents\native-inputs\3fd6e6be\dashboard_20261111_194229_ad25ea0b_scan.png"#
        let stored = [
            "What is this?\n\n[Image attached at: \(saved)photo.png]\n[screenshot]",
            "What do you see in this image?\n\n[Image attached at: \(saved)a.png]\n[Image attached at: \(windows)]\n[screenshot]\n[screenshot]",
            "Read @file:/h/notes.txt\n\n--- Context Warnings ---\n- @file:/h/notes.txt: path is outside the allowed workspace\n\n"
                + "[Image attached at: \(saved)b.png]\n[screenshot]",
            "[The user sent an image~ Here's what I can see:\nA red square.]\n"
                + "[If you need a closer look, use vision_analyze with image_url: \(saved)c.png ~]\n\nDescribe it"
        ]
        let chat = await openChat(history: stored.enumerated().flatMap { index, content in [
            BotJSON.object(["id": .number(Double(index * 2 + 1)), "role": .string("user"), "content": .string(content),
                            "timestamp": .number(1_790_000_000 + Double(index * 20))]),
            .object(["id": .number(Double(index * 2 + 2)), "role": .string("assistant"), "content": .string("Seen."),
                     "timestamp": .number(1_790_000_010 + Double(index * 20))])
        ] })
        let rows = chat.model.messages.filter { $0.role == "user" }
        XCTAssertEqual(rows.map(\.content), ["What is this?", "", "Read @file:/h/notes.txt", "Describe it"])
        XCTAssertEqual(rows.map { $0.attachments?.map(\.name) }, [["photo.png"], ["a.png", "scan.png"], ["b.png"], ["c.png"]])
        XCTAssertEqual(rows.map { $0.attachments?.map(\.path) },
                       [[saved + "photo.png"], [saved + "a.png", windows], [saved + "b.png"], [saved + "c.png"]])
        XCTAssertEqual(chat.model.lastSentText, "Describe it")
    }

    func testTranscriptThumbnailStopsWhenHermesCacheNamespaceChanges() async throws {
        let chat = await openChat()
        let reference = try XCTUnwrap(TranscriptMediaReference(rawReference: Self.storedImage))
        let staleNamespace = "hermes|\(Self.connection.id.uuidString)|default|replaced-session"
        do {
            _ = try await chat.model.transcriptMediaThumbnail(for: reference, expectedHermesNamespace: staleNamespace)
            XCTFail("Expected CancellationError when cache namespace no longer matches")
        } catch is CancellationError {
        }
    }

    private static let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "http://hermes.local:9120")!,
                                                  username: "user", password: "fixture")
    private static let uuid = "0F6A3C1E-8D2B-4F7A-9C3D-5E6F7A8B9C0D"
    private static let storedImage = "/home/u/.hermes/images/dashboard_20261004_031500_ab12cd34_photo.jpg"

    private var photo: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }

    private struct Chat {
        let model: ChatViewModel
        let turn: HermesChatTurnCoordinator
        let host: BotSocketHost
        let drafts: ChatDraftStore
        let copies: BotAttachmentCopies
        let client: BotClient

        @MainActor func receive(_ frame: BotJSON) { client.onEvent?(frame) }

        func writes(_ method: String) -> [[String: BotJSON]] {
            host.requests.filter { $0["method"].text == method }.compactMap { $0["params"].fields }
        }
    }

    private func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:], runtime: String = "runtime",
                       admission: String? = nil) -> BotJSON {
        var frame: [String: BotJSON] = ["session_id": .string(runtime), "seq": .number(Double(seq)), "type": .string(type),
                                        "payload": .object(payload)]
        frame["admission_id"] = admission.map { .string($0) }
        return .object(frame)
    }

    private static func receipt(_ admission: String) -> BotJSON {
        .object(["admission_id": .string(admission), "sequence": .number(1), "status": .string("queued")])
    }

    private func openChat(history: [BotJSON] = [], previewLimit: Int = BotArtifactBuffer.maximumBytes,
                          canonical: Bool = false, version: String? = nil) async -> Chat {
        addTeardownBlock { HermesHostFixture.reset() }
        let host = BotSocketHost()
        host.always("session.resume", .init(result: canonical ? .object([
            "session_id": .string("tip"), "stored_session_id": .string("tip"), "replay_epoch": .string("epoch"),
            "subscription_id": .string("sub-1"), "revision": .number(2), "execution_generation": .number(1),
            "running": .bool(false), "messages": .array([]), "pending": .array([]), "prompts": .array([]),
            "info": .object(["profile_name": .string("default")])
        ]) : .object([
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
            "messages": .array([]), "info": .object(["profile_name": .string("default")])
        ])))
        host.always("session.events.since", .init(result: BotFixtureWire.replay(latest: 0)))
        let copies = BotAttachmentCopies()
        let drafts = ChatDraftStore(persistence: BotMemoryDrafts(), attachmentStore: copies, debounceDuration: .seconds(60))
        let client = BotClient(http: host.connection(Self.connection, canonical: canonical))
        _ = HermesHostFixture.configuration { request in
            switch request.url?.path {
            case "/api/sessions/tip/messages": return .json(200, .object(["messages": .array(history)]))
            case "/api/status":
                guard let version else { return nil }
                return .json(200, .object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]),
                                           "version": .string(version), "install_id": .string("fixture-install")]))
            default: return nil
            }
        }
        let engine = HermesConversation(server: URL(string: "https://hermes.example")!, connection: Self.connection,
                                        target: .session(profile: "default", key: "tip"), wire: client)
        let turn = HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true }, previewLimit: previewLimit)
        let model = ChatViewModel(
            session: SessionSummary(profile: "default"), server: URL(string: "https://hermes.example")!,
            streamingScrollCoalescingDelayNanoseconds: 0,
            draftAttachmentStore: copies, draftStore: drafts, backend: .hermes(turn)
        )
        await model.loadMessages()
        XCTAssertEqual(engine.connectionState, .connected)
        return Chat(model: model, turn: turn, host: host, drafts: drafts, copies: copies, client: client)
    }
}

private actor FailingDrafts: ChatDraftPersisting {
    private var values: [ChatDraftKey: ChatDraft] = [:]
    private var fails = false
    func setFails(_ fails: Bool) { self.fails = fails }
    func load() -> [ChatDraftKey: ChatDraft] { values }
    func write(_ drafts: [ChatDraftKey: ChatDraft]) throws {
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        values = drafts
    }
}
