import XCTest
@testable import HermesMobile

final class OnboardingFlowTests: XCTestCase {
    func testWebUISetupPromptKeepsItsSafetyRules() {
        let prompt = OnboardingFlowPolicy.webUISetupPrompt

        for rule in [
            "Never enable Funnel",
            "Do not kill an unknown process",
            "Do not run tailscale serve reset",
            "never truncate or replace the file",
            "Do not print the full .env",
            "Do not automate it"
        ] {
            XCTAssertTrue(prompt.contains(rule), "Missing safety rule: \(rule)")
        }
        XCTAssertFalse(prompt.contains("fall back: bind the server to 0.0.0.0"))
    }

    func testHermesSetupPromptKeepsItsSafetyRules() {
        for route in [OnboardingSetupPrompt.tailscale, .wifi, .https] {
            let prompt = route.text
            XCTAssertTrue(prompt.contains("Do not kill an unknown process"))
            XCTAssertTrue(prompt.contains("Never disable sign-in"))
            XCTAssertFalse(prompt.contains("--insecure"))
        }
    }
}
