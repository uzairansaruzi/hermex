import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientConfigurationTests: APIClientTestCase {
    func testReasoningDisplayPrefersStructuredThinkingAndStripsVisibleAnswerEcho() {
        let finalAnswer = """
        **Terminal:** `/Users/hermes` directory listed.

        **Search files:** 5 `config.yaml` matches found.
        """
        let messages = [
            ChatMessage(
                role: "user",
                content: "Use terminal and search files",
                timestamp: 1_770_000_000,
                messageId: "user-tools"
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 1_770_000_001,
                messageId: "assistant-tools",
                contentParts: [
                    .object([
                        "type": .string("thinking"),
                        "text": .string("The user wants me to use terminal and search_files. I should run a quick command.")
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-terminal"),
                        "name": .string("terminal"),
                        "input": .object(["command": .string("ls -la")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-search"),
                        "name": .string("search_files"),
                        "input": .object(["pattern": .string("config.yaml")])
                    ])
                ],
                reasoning: "Terminal works. Now run search_files to show that works too."
            ),
            ChatMessage(
                role: "user",
                content: nil,
                timestamp: 1_770_000_002,
                messageId: "tool-results",
                contentParts: [
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string("toolu-terminal"),
                        "content": .string("81 entries")
                    ]),
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string("toolu-search"),
                        "content": .string("5 matches")
                    ])
                ]
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 1_770_000_003,
                messageId: "assistant-post-tools",
                reasoning: "Terminal works. Now run search_files to show that works too."
            ),
            ChatMessage(
                role: "assistant",
                content: finalAnswer,
                timestamp: 1_770_000_004,
                messageId: "assistant-final",
                reasoning: """
                The user wants me to use terminal and search_files. I should run a quick command.
                Terminal works. Now run search_files to show that works too.
                Both tools worked. I should give a concise summary.

                \(finalAnswer)
                """
            )
        ]

        let reasoningGroups = ChatViewModel.reasoningDisplayGroups(messages: messages, archivedGroups: [])
        let transcriptMessages = ChatViewModel.transcriptMessages(from: messages)

        XCTAssertEqual(reasoningGroups.map(\.anchorMessageID), [
            "assistant-tools",
            "assistant-post-tools",
            "assistant-final"
        ])
        XCTAssertEqual(reasoningGroups[0].text, "The user wants me to use terminal and search_files. I should run a quick command.")
        XCTAssertEqual(reasoningGroups[1].text, "Terminal works. Now run search_files to show that works too.")
        XCTAssertTrue(reasoningGroups[2].text.contains("Both tools worked. I should give a concise summary."))
        XCTAssertFalse(reasoningGroups[2].text.contains("**Terminal:**"))
        XCTAssertFalse(transcriptMessages.contains { $0.message.id == "tool-results" })
    }

    func testSaveDefaultModelSendsTheRowProviderWhenKnown() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/default-model")
            XCTAssertEqual(request.httpMethod, "POST")

            let data = try XCTUnwrap(apiTestBodyData(from: request))
            let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual(body?["model"] as? String, "deepseek/deepseek-chat-v3:free")
            XCTAssertEqual(body?["provider"] as? String, "openrouter")

            return apiTestJSONResponse("""
            {
              "ok": true,
              "model": "deepseek/deepseek-chat-v3:free"
            }
            """, for: request)
        }

        let response = try await client.saveDefaultModel(
            model: "deepseek/deepseek-chat-v3:free",
            provider: "openrouter"
        )

        XCTAssertEqual(response.ok, true)
        XCTAssertEqual(response.model, "deepseek/deepseek-chat-v3:free")
    }

    func testCommandsBuildsExpectedPathAndDecodesTolerantMetadata() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/commands")
            XCTAssertEqual(request.httpMethod, "GET")

            return apiTestJSONResponse("""
            {
              "commands": [
                {
                  "name": "browser",
                  "description": "Use browser tools",
                  "category": "tools",
                  "aliases": ["web"],
                  "args_hint": "query",
                  "subcommands": ["open"],
                  "cli_only": "true",
                  "gateway_only": 0,
                  "future_field": "ignored"
                },
                {
                  "name": "status"
                }
              ]
            }
            """, for: request)
        }

        let response = try await client.commands()

        XCTAssertEqual(response.commands?.count, 2)
        XCTAssertEqual(response.commands?.first?.name, "browser")
        XCTAssertEqual(response.commands?.first?.argsHint, "query")
        XCTAssertEqual(response.commands?.first?.aliases, ["web"])
        XCTAssertEqual(response.commands?.first?.cliOnly, true)
        XCTAssertEqual(response.commands?.last?.description, nil)
    }

    func testReasoningStatusNormalizesSupportedEfforts() throws {
        let json = """
        {
          "reasoning_effort": "low",
          "supported_efforts": [" Low ", "low", "", "HIGH"],
          "supports_reasoning_effort": false
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(ReasoningStatusResponse.self, from: Data(json.utf8))

        XCTAssertEqual(response.normalizedSupportedEfforts, ["low", "high"])
        XCTAssertEqual(response.supportsReasoningEffort, false)
    }

    func testSaveReasoningDisplayBuildsExpectedBodyAndDecodesResponse() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/reasoning")
            XCTAssertEqual(request.httpMethod, "POST")

            let data = try XCTUnwrap(apiTestBodyData(from: request))
            let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual(body?["display"] as? String, "hide")
            XCTAssertNil(body?["effort"])

            return apiTestJSONResponse("""
            {
              "ok": true,
              "show_reasoning": false,
              "reasoning_effort": "medium"
            }
            """, for: request)
        }

        let response = try await client.saveReasoningDisplay("hide")

        XCTAssertEqual(response.ok, true)
        XCTAssertEqual(response.showReasoning, false)
        XCTAssertEqual(response.effectiveEffort, "medium")
    }

    func testSetPersonalityBuildsExpectedBodyAndDecodesResponse() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/personality/set")
            XCTAssertEqual(request.httpMethod, "POST")

            let data = try XCTUnwrap(apiTestBodyData(from: request))
            let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual(body?["session_id"] as? String, "session-abc")
            XCTAssertEqual(body?["name"] as? String, "mentor")
            XCTAssertNil(body?["sessionId"])

            return apiTestJSONResponse("""
            {
              "ok": true,
              "personality": "mentor",
              "prompt": "Be direct."
            }
            """, for: request)
        }

        let response = try await client.setPersonality(sessionID: "session-abc", name: "mentor")

        XCTAssertEqual(response.ok, true)
        XCTAssertEqual(response.personality, "mentor")
        XCTAssertEqual(response.prompt, "Be direct.")
    }

    func testProfilesResponseEffectiveDefaultPrefersActiveNameThenFlags() {
        func profile(_ name: String, isDefault: Bool = false, isActive: Bool = false) -> ProfileSummary {
            ProfileSummary(name: name, path: nil, isDefault: isDefault, isActive: isActive,
                           gatewayRunning: nil, model: nil, provider: nil, hasEnv: nil, skillCount: nil)
        }
        let rows: [(response: ProfilesResponse, name: String, display: String)] = [
            (ProfilesResponse(profiles: [profile("default", isDefault: true, isActive: true), profile("work")], active: " work "), "work", "work"),
            (ProfilesResponse(profiles: [profile("default", isDefault: true), profile("personal", isActive: true)], active: nil), "personal", "personal"),
            (ProfilesResponse(profiles: [profile("work"), profile("default", isDefault: true)], active: ""), "default", "Default")
        ]
        for row in rows {
            XCTAssertEqual(row.response.effectiveDefaultProfileName, row.name)
            XCTAssertEqual(row.response.displayName(for: row.name), row.display)
        }
    }

    func testCreateProfileSendsOptionalFieldsWithSnakeCaseKeys() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/profile/create")

            let data = try XCTUnwrap(apiTestBodyData(from: request))
            let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual(body?["name"] as? String, "research")
            XCTAssertEqual(body?["clone_config"] as? Bool, true)
            XCTAssertEqual(body?["default_model"] as? String, "claude-sonnet-4-5")
            XCTAssertEqual(body?["model_provider"] as? String, "anthropic")
            XCTAssertEqual(body?["base_url"] as? String, "http://localhost:11434")
            XCTAssertEqual(body?["api_key"] as? String, "sk-test")
            XCTAssertEqual(body?.count, 6)

            return apiTestJSONResponse(#"{"ok": true}"#, for: request)
        }

        let response = try await client.createProfile(
            name: "research",
            cloneConfig: true,
            defaultModel: "claude-sonnet-4-5",
            modelProvider: "anthropic",
            baseUrl: "http://localhost:11434",
            apiKey: "sk-test"
        )

        XCTAssertEqual(response.ok, true)
        XCTAssertNil(response.profile)
    }

    func testProfileBaseURLRuleMirrorsUpstream() {
        XCTAssertTrue(ProfileNameRules.isValidBaseURL("http://localhost:11434"))
        XCTAssertTrue(ProfileNameRules.isValidBaseURL("https://api.example.com/v1"))
        XCTAssertFalse(ProfileNameRules.isValidBaseURL("localhost:11434"))
        XCTAssertFalse(ProfileNameRules.isValidBaseURL("ftp://example.com"))
        XCTAssertFalse(ProfileNameRules.isValidBaseURL(""))
    }

    func testCancellationDetection() {
        XCTAssertTrue(CancellationError().isCancellation)
        XCTAssertTrue(URLError(.cancelled).isCancellation)
        XCTAssertTrue(APIError.network(underlying: URLError(.cancelled)).isCancellation)
        XCTAssertFalse(URLError(.timedOut).isCancellation)
        XCTAssertFalse(APIError.unauthorized.isCancellation)
    }

    func testProfilePickerSearchMatchesNameModelAndProvider() {
        let profiles = [
            ProfileSummary(
                name: "default",
                path: nil,
                isDefault: true,
                isActive: true,
                gatewayRunning: nil,
                model: "gpt-5.4",
                provider: "openai",
                hasEnv: nil,
                skillCount: nil
            ),
            ProfileSummary(
                name: "research",
                path: nil,
                isDefault: false,
                isActive: false,
                gatewayRunning: nil,
                model: "claude-opus-5",
                provider: "anthropic",
                hasEnv: nil,
                skillCount: 3
            )
        ]

        func names(_ query: String) -> [String?] {
            DefaultProfilePickerView.filteredProfiles(profiles, query: query).map(\.name)
        }

        XCTAssertEqual(names("Default"), ["default"])
        XCTAssertEqual(names("defau"), ["default"])
        XCTAssertEqual(names("research"), ["research"])
        XCTAssertEqual(names("OPUS"), ["research"])
        XCTAssertEqual(names("anthropic"), ["research"])
        XCTAssertEqual(names("  "), ["default", "research"])
        XCTAssertEqual(names("nonesuch"), [])
    }

    func testProfileNameRulesMirrorUpstreamPattern() {
        XCTAssertTrue(ProfileNameRules.isValid("work"))
        XCTAssertTrue(ProfileNameRules.isValid("a"))
        XCTAssertTrue(ProfileNameRules.isValid("9lives"))
        XCTAssertTrue(ProfileNameRules.isValid("team-2_dev"))
        XCTAssertTrue(ProfileNameRules.isValid(String(repeating: "a", count: 64)))

        XCTAssertFalse(ProfileNameRules.isValid(""))
        XCTAssertFalse(ProfileNameRules.isValid("-lead"))
        XCTAssertFalse(ProfileNameRules.isValid("_x"))
        XCTAssertFalse(ProfileNameRules.isValid("Work"))
        XCTAssertFalse(ProfileNameRules.isValid("a b"))
        XCTAssertFalse(ProfileNameRules.isValid("über"))
        XCTAssertFalse(ProfileNameRules.isValid("name!"))
        XCTAssertFalse(ProfileNameRules.isValid(String(repeating: "a", count: 65)))
    }
}
