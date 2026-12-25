import XCTest
@testable import HermesMobile

final class InAppBrowserPolicyTests: XCTestCase {
    func testOnlyWebLinksWithAHostOpenInApp() {
        for link in ["http://example.com", "https://example.com/docs?page=2#setup", "HTTPS://Example.com"] {
            XCTAssertTrue(InAppBrowserPolicy.opensInApp(URL(string: link)!), link)
        }
        for link in ["mailto:someone@example.com", "tel:+15555550100", "sms:+15555550100",
                     "file:///Users/hermes/projects/app/README.md", "slack://open?team=T123", "https:"] {
            XCTAssertFalse(InAppBrowserPolicy.opensInApp(URL(string: link)!), link)
        }
    }
}
