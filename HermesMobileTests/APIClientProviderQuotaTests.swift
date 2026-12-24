import XCTest
@testable import HermesMobile

final class APIClientProviderQuotaTests: APIClientTestCase {
    func testEndpointQueryConstruction() {
        let base = URL(string: "https://example.test")!

        let plain = Endpoint.providerQuota(provider: "anthropic").url(relativeTo: base)
        XCTAssertEqual(plain.path, "/api/provider/quota")
        XCTAssertEqual(plain.query, "provider=anthropic")

        let refreshed = Endpoint.providerQuota(provider: "anthropic", refresh: true).url(relativeTo: base)
        XCTAssertEqual(refreshed.query, "provider=anthropic&refresh=1")
    }

    static let codexPayload = """
    {
      "ok": true, "provider": "openai-codex", "display_name": "OpenAI Codex",
      "supported": true, "status": "available", "label": "Account limits", "quota": null,
      "account_limits": {
        "plan": "Plus", "title": "Account limits", "available": true, "unavailable_reason": null,
        "fetched_at": "2026-09-06T02:56:37.848820Z",
        "windows": [
          {"label": "Session", "used_percent": 0.0, "remaining_percent": 100.0, "reset_at": "2026-09-06T07:55:41Z", "detail": "Best of 1 available credentials"},
          {"label": "Weekly",  "used_percent": 98.0, "remaining_percent": 2.0,  "reset_at": "2026-09-07T02:28:47Z", "detail": null}
        ],
        "details": ["1/1 credentials available", "Plans: Plus"],
        "pool": { "total_credentials": 1, "queried_credentials": 0 }
      },
      "message": "OpenAI Codex account limits loaded."
    }
    """

    static let openRouterPayload = """
    {
      "ok": true, "provider": "openrouter", "display_name": "OpenRouter",
      "supported": true, "status": "available", "label": "OpenRouter credits",
      "quota": {"limit_remaining": 0, "usage": 10.0296785, "limit": 10},
      "message": "OpenRouter quota status loaded."
    }
    """
}
