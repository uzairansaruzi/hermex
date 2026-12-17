import AVFoundation
import XCTest
@testable import HermesMobile

final class ComposerVoiceNoteRecorderTests: XCTestCase {
    func testGenerateFilenameIsM4AVoiceNote() {
        let uuid = UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789")!
        let name = VoiceNoteFilename.generate(uuid: uuid)

        XCTAssertTrue(name.hasPrefix("voice-note-"))
        XCTAssertTrue(name.hasSuffix(".m4a"))
        XCTAssertEqual(name, "voice-note-abcdef01.m4a")
        XCTAssertTrue(VoiceNoteFilename.isVoiceNote(name))
    }

    func testIsVoiceNoteRejectsOtherFiles() {
        XCTAssertFalse(VoiceNoteFilename.isVoiceNote("photo.jpg"))
        XCTAssertFalse(VoiceNoteFilename.isVoiceNote("voice-note-123.wav"))
        XCTAssertFalse(VoiceNoteFilename.isVoiceNote("note.m4a"))
    }

    @MainActor
    func testCancelledPermissionRequestCannotEndTheNextVoiceNote() async {
        let first = expectation(description: "First request")
        let second = expectation(description: "New request")
        var replies: [CheckedContinuation<Bool, Never>] = []
        let recorder = ComposerVoiceNoteRecorder(permissionRequester: {
            await withCheckedContinuation {
                replies.append($0)
                (replies.count == 1 ? first : second).fulfill()
            }
        })

        let original = Task { await recorder.begin() }
        await fulfillment(of: [first], timeout: 2)
        recorder.cancel()
        let retry = Task { await recorder.begin() }
        await fulfillment(of: [second], timeout: 2)

        replies[0].resume(returning: false)
        await original.value
        XCTAssertTrue(recorder.isRequestingPermission)
        XCTAssertNil(recorder.errorMessage)

        replies[1].resume(returning: false)
        await retry.value
        XCTAssertTrue(recorder.microphoneDenied)
        recorder.dismissError()
        XCTAssertNil(recorder.errorMessage)
        XCTAssertFalse(recorder.microphoneDenied)
    }

    func testCancelArmsOnlyWhenSlidUpPastThreshold() {
        let threshold = ComposerVoiceNoteGesture.cancelTranslationThreshold

        XCTAssertFalse(ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: 0))
        XCTAssertFalse(ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: -10))
        XCTAssertFalse(ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: 200))
        XCTAssertTrue(ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: -threshold))
        XCTAssertTrue(ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: -200))
    }
}
