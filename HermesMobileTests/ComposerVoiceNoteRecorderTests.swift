import AVFoundation
import XCTest
@testable import HermesMobile

final class ComposerVoiceNoteRecorderTests: XCTestCase {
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
}
