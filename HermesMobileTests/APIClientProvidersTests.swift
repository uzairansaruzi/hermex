import XCTest
@testable import HermesMobile

final class APIClientProvidersTests: APIClientTestCase {
    func testProvidersDecodeMissingUnknownAndMistypedFields() async throws {
        let client = makeClient { request in
            apiTestJSONResponse("""
            {
              "active_provider": "openai-codex",
              "providers": [
                {},
                {
                  "id": "openai-codex", "display_name": "OpenAI Codex", "has_key": true, "key_source": "oauth",
                  "auth_error": "OAuth token expired", "future_field": { "nested": true },
                  "models": [ { "id": "gpt-5.5", "label": "GPT 5.5" }, "glm-4.7" ], "models_total": "5"
                }
              ]
            }
            """, for: request)
        }

        let response = try await client.providers()

        XCTAssertEqual(response.activeProvider, "openai-codex")
        XCTAssertEqual(response.providers, [
            ProviderSummary(id: nil),
            ProviderSummary(id: "openai-codex", displayName: "OpenAI Codex", hasKey: true, keySource: "oauth",
                            authError: "OAuth token expired", models: [
                                ProviderModel(id: "gpt-5.5", label: "GPT 5.5"), ProviderModel(id: "glm-4.7", label: "glm-4.7")
                            ], modelsTotal: 5)
        ])
    }

    func testProvidersDecodingSurvivesUnexpectedProvidersShape() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let response = try decoder.decode(ProvidersResponse.self, from: Data("""
        { "providers": "unexpected", "active_provider": 7 }
        """.utf8))

        XCTAssertNil(response.providers)
        XCTAssertEqual(response.activeProvider, "7")
    }
}
