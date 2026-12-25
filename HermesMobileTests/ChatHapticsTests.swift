import XCTest
@testable import HermesMobile

final class ChatHapticsTests: XCTestCase {
    func testStreamingPulseThrottleAllowsOneTickPerInterval() {
        var throttle = AppHaptics.StreamingPulseThrottle()

        XCTAssertTrue(throttle.shouldPulse(at: 10.0), "first token pulses immediately")
        XCTAssertFalse(throttle.shouldPulse(at: 10.1))
        XCTAssertFalse(throttle.shouldPulse(at: 10.31), "just under the 320 ms window stays quiet")
        XCTAssertTrue(throttle.shouldPulse(at: 10.32))
        XCTAssertFalse(throttle.shouldPulse(at: 10.5), "the window restarts from the last pulse, not the last token")

        throttle.reset()
        XCTAssertTrue(throttle.shouldPulse(at: 10.51), "reset makes the next token pulse again")
    }

    @MainActor
    func testStreamingPulseTriggerReArmsPerConnection() {
        let viewModel = ChatViewModel(
            session: SessionSummary(sessionId: "session-1"),
            server: URL(string: "https://example.test")!
        )

        viewModel.streamCoordinatorDidStartConnection(isReplay: false)
        XCTAssertTrue(viewModel.appendAssistantToken("Hello"))
        XCTAssertEqual(viewModel.streamingHapticPulseTrigger, 1)
        XCTAssertTrue(viewModel.appendAssistantToken(" world"))
        XCTAssertEqual(viewModel.streamingHapticPulseTrigger, 1, "second token inside the window stays quiet")

        viewModel.streamCoordinatorDidStartConnection(isReplay: false)
        XCTAssertTrue(viewModel.appendAssistantToken("Again"))
        XCTAssertEqual(viewModel.streamingHapticPulseTrigger, 2, "a new connection re-arms the first pulse")

        viewModel.streamCoordinatorDidStartConnection(isReplay: true)
        XCTAssertTrue(viewModel.appendAssistantToken(" continued"))
        XCTAssertEqual(viewModel.streamingHapticPulseTrigger, 2, "a replay continues the same reply and keeps its window")
    }

    @MainActor
    func testConfigurationNoOpSelectionsDoNotReportSuccess() async {
        let viewModel = ChatViewModel(
            session: SessionSummary(
                sessionId: "session-1",
                workspace: "/tmp/project",
                model: "gpt-5",
                modelProvider: "openai",
                profile: "work"
            ),
            server: URL(string: "https://example.test")!
        )

        let didSelectCurrentModel = await viewModel.selectComposerModel(ModelCatalogOption(
            id: "gpt-5",
            displayName: "GPT-5",
            providerID: "openai"
        ))
        let didSelectCurrentWorkspace = await viewModel.selectWorkspacePath(" /tmp/project ")
        let didSelectCurrentProfile = await viewModel.switchProfile(
            ProfileSummary(
                name: "work",
                path: nil,
                isDefault: nil,
                isActive: true,
                model: nil,
                provider: nil,
                skillCount: nil
            ),
            startNewSession: false
        )

        XCTAssertFalse(didSelectCurrentModel)
        XCTAssertFalse(didSelectCurrentWorkspace)
        XCTAssertNil(didSelectCurrentProfile)
    }
}
