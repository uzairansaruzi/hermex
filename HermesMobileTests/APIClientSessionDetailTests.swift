import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientSessionDetailTests: APIClientTestCase {
    func testSessionInfersAttachmentsFromAttachedFilesMarkerWhenServerOmitsMetadata() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session")

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "abc123",
                "messages": [
                  {
                    "role": "user",
                    "content": "Analyze these\\n\\n[Attached files: image_1778030812_E9EE.jpg, /Users/hermes/projects/workspace/17mb.csv]",
                    "_ts": 1770000000
                  }
                ]
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "abc123")
        let message = try XCTUnwrap(response.session?.messages?.first)
        let attachments = try XCTUnwrap(message.attachments)

        XCTAssertEqual(attachments.count, 2)
        XCTAssertEqual(attachments[0].name, "image_1778030812_E9EE.jpg")
        XCTAssertEqual(attachments[0].path, "/Users/hermes/projects/workspace/image_1778030812_E9EE.jpg")
        XCTAssertEqual(attachments[0].isImage, true)
        XCTAssertEqual(attachments[1].name, "17mb.csv")
        XCTAssertEqual(attachments[1].path, "/Users/hermes/projects/workspace/17mb.csv")
        XCTAssertEqual(attachments[1].isImage, false)
    }

    func testSessionEnrichesLegacyAttachmentNamesFromAttachedFilesMarkerPaths() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session")

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": "abc123",
                "messages": [
                  {
                    "role": "user",
                    "content": "Review these\\n\\n[Attached files: /Users/hermes/projects/workspace/image_1778032969_13BE.jpg, /Users/hermes/projects/workspace/hermes-agent-slideshow.html]",
                    "_ts": 1770000000,
                    "attachments": [
                      "image_1778032969_13BE.jpg",
                      "hermes-agent-slideshow.html"
                    ]
                  }
                ]
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "abc123")
        let message = try XCTUnwrap(response.session?.messages?.first)
        let attachments = try XCTUnwrap(message.attachments)

        XCTAssertEqual(attachments.count, 2)
        XCTAssertEqual(attachments[0].name, "image_1778032969_13BE.jpg")
        XCTAssertEqual(attachments[0].path, "/Users/hermes/projects/workspace/image_1778032969_13BE.jpg")
        XCTAssertEqual(attachments[0].isImage, true)
        XCTAssertEqual(attachments[1].name, "hermes-agent-slideshow.html")
        XCTAssertEqual(attachments[1].path, "/Users/hermes/projects/workspace/hermes-agent-slideshow.html")
        XCTAssertEqual(attachments[1].isImage, false)
    }

    func testSessionDecodesWebUICreatedSessionWithUnexpectedOptionalFieldTypes() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/session")

            return apiTestJSONResponse("""
            {
              "session": {
                "session_id": 12345,
                "title": 987,
                "message_count": "2",
                "pinned": "false",
                "estimated_cost": "0.12",
                "pending_attachments": {"unexpected": true},
                "messages": [
                  {
                    "role": "user",
                    "content": [
                      {"type": "text", "text": "Hello from rich content"}
                    ],
                    "_ts": "1770000000.5",
                    "message_id": 42,
                    "attachments": [
                      {"filename": "image.png", "path": "/uploads/image.png", "size": "2048", "is_image": "true"},
                      12345
                    ]
                  },
                  {
                    "role": "assistant",
                    "content": "Loaded",
                    "timestamp": 1770000001,
                    "tool_calls": {"unexpected": "shape"},
                    "reasoning": {"text": "not the persisted string"}
                  }
                ],
                "tool_calls": [
                  {
                    "name": "read_file",
                    "snippet": 123,
                    "tid": 456,
                    "assistant_msg_idx": "4",
                    "args": ["unexpected"]
                  },
                  "malformed"
                ],
                "_messages_offset": "4",
                "_messages_truncated": "true"
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "webui-created")
        let session = try XCTUnwrap(response.session)

        XCTAssertEqual(session.sessionId, "12345")
        XCTAssertEqual(session.title, "987")
        XCTAssertEqual(session.messageCount, 2)
        XCTAssertEqual(session.pinned, false)
        XCTAssertEqual(session.estimatedCost ?? -1, 0.12, accuracy: 0.0001)
        XCTAssertNil(session.pendingAttachments)
        XCTAssertEqual(session.messagesOffset, 4)
        XCTAssertEqual(session.messagesTruncated, true)

        let messages = try XCTUnwrap(session.messages)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].role, "user")
        XCTAssertTrue(messages[0].content?.contains("Hello from rich content") == true)
        XCTAssertEqual(messages[0].timestamp, 1_770_000_000.5)
        XCTAssertEqual(messages[0].messageId, "42")
        XCTAssertEqual(messages[0].attachments?.count, 1)
        XCTAssertEqual(messages[0].attachments?.first?.name, "image.png")
        XCTAssertEqual(messages[0].attachments?.first?.size, 2048)
        XCTAssertEqual(messages[0].attachments?.first?.isImage, true)

        XCTAssertEqual(messages[1].content, "Loaded")
        XCTAssertNil(messages[1].toolCalls)
        XCTAssertNil(messages[1].reasoning)

        let toolCall = try XCTUnwrap(session.toolCalls?.first)
        XCTAssertEqual(session.toolCalls?.count, 1)
        XCTAssertEqual(toolCall.name, "read_file")
        XCTAssertEqual(toolCall.snippet, "123")
        XCTAssertEqual(toolCall.tid, "456")
        XCTAssertEqual(toolCall.assistantMsgIdx, 4)
        XCTAssertNil(toolCall.args)
    }

    func testSessionToleratesNumericFieldsOutsideIntRange() async throws {
        let client = makeClient { request in
            apiTestJSONResponse("""
            {
              "session": {
                "session_id": "huge-numbers",
                "message_count": 1e300,
                "input_tokens": -1e300,
                "output_tokens": "1e300",
                "context_length": 9223372036854775808,
                "messages": [
                  {"role": "assistant", "content": "Still standing"}
                ]
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "huge-numbers")
        let session = try XCTUnwrap(response.session)

        XCTAssertNil(session.messageCount)
        XCTAssertNil(session.inputTokens)
        XCTAssertNil(session.outputTokens)
        XCTAssertNil(session.contextLength)
        XCTAssertEqual(session.messages?.first?.content, "Still standing")
    }

    func testSessionToleratesMalformedCompressionAnchorMetadata() async throws {
        let client = makeClient { request in
            apiTestJSONResponse("""
            {
              "session": {
                "session_id": "abc123",
                "compression_anchor_visible_idx": "not-a-number",
                "compression_anchor_message_key": "unexpected-string",
                "compression_anchor_summary": ["unexpected", "array"]
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "abc123")
        let session = try XCTUnwrap(response.session)

        XCTAssertEqual(session.sessionId, "abc123")
        XCTAssertNil(session.compressionAnchorVisibleIdx)
        XCTAssertNil(session.compressionAnchorMessageKey)
        XCTAssertNil(session.compressionAnchorSummary)
    }

    func testSessionDecodesLossyCompressionAnchorFields() async throws {
        let client = makeClient { request in
            apiTestJSONResponse("""
            {
              "session": {
                "session_id": "abc123",
                "compression_anchor_visible_idx": "12",
                "compression_anchor_message_key": {
                  "role": "assistant",
                  "ts": 1770000000.5,
                  "text": "Partial key",
                  "attachments": "3",
                  "unexpected_extra": {"nested": true}
                },
                "compression_anchor_summary": "Summary of the compacted conversation."
              }
            }
            """, for: request)
        }

        let response = try await client.session(id: "abc123")
        let session = try XCTUnwrap(response.session)

        XCTAssertEqual(session.compressionAnchorVisibleIdx, 12)
        XCTAssertEqual(session.compressionAnchorMessageKey?.role, "assistant")
        XCTAssertEqual(session.compressionAnchorMessageKey?.ts, 1_770_000_000.5)
        XCTAssertEqual(session.compressionAnchorMessageKey?.text, "Partial key")
        XCTAssertEqual(session.compressionAnchorMessageKey?.attachments, 3)
        XCTAssertEqual(session.compressionAnchorSummary, "Summary of the compacted conversation.")
    }

    func testPersistedToolCallsMapToLoadedMessageIDsUsingOffset() {
        let messages = [
            ChatMessage(
                role: "user",
                content: "Can you inspect this?",
                timestamp: 1_770_000_000,
                messageId: nil
            ),
            ChatMessage(
                role: "assistant",
                content: "I checked the file.",
                timestamp: 1_770_000_001,
                messageId: nil
            )
        ]
        let persistedToolCalls = [
            PersistedToolCall(
                name: "old_tool",
                snippet: "Outside the loaded tail",
                tid: "old",
                assistantMsgIdx: 8,
                args: nil
            ),
            PersistedToolCall(
                name: "read_file",
                snippet: "let value = 42",
                tid: "call_123",
                assistantMsgIdx: 11,
                args: ["path": .string("/tmp/example.swift")]
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: persistedToolCalls,
            messages: messages,
            messageOffset: 10
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.anchorMessageID, "raw:11")
        XCTAssertEqual(groups.first?.toolCalls.first?.id, "call_123")
        XCTAssertEqual(groups.first?.toolCalls.first?.name, "read_file")
        XCTAssertEqual(groups.first?.toolCalls.first?.preview, "let value = 42")
        XCTAssertEqual(groups.first?.toolCalls.first?.args?["path"], .string("/tmp/example.swift"))
        XCTAssertEqual(groups.first?.toolCalls.first?.isCompleted, true)
    }

    func testPersistedToolCallsGroupPerAssistantTurnAndPreserveToolIDs() {
        let messages = [
            ChatMessage(
                role: "user",
                content: "Inspect the workspace",
                timestamp: 1_770_000_000,
                messageId: "user-a"
            ),
            ChatMessage(
                role: "assistant",
                content: "First answer",
                timestamp: 1_770_000_001,
                messageId: "assistant-a"
            ),
            ChatMessage(
                role: "user",
                content: "Now build it",
                timestamp: 1_770_000_001.5,
                messageId: "user-b"
            ),
            ChatMessage(
                role: "assistant",
                content: "Second answer",
                timestamp: 1_770_000_002,
                messageId: "assistant-b"
            )
        ]
        let persistedToolCalls = [
            PersistedToolCall(
                name: "read_file",
                snippet: "File contents",
                tid: "tool-a1",
                assistantMsgIdx: 1,
                args: nil
            ),
            PersistedToolCall(
                name: "search_files",
                snippet: "Search results",
                tid: "tool-a2",
                assistantMsgIdx: 1,
                args: nil
            ),
            PersistedToolCall(
                name: "terminal",
                snippet: "Build output",
                tid: "tool-b1",
                assistantMsgIdx: 3,
                args: nil
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: persistedToolCalls,
            messages: messages,
            messageOffset: nil
        )

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].id, "persisted-tools-assistant-a")
        XCTAssertEqual(groups[0].activityTitle, "Activity: 2 tools")
        XCTAssertEqual(groups[0].toolCalls.map(\.id), ["tool-a1", "tool-a2"])
        XCTAssertEqual(groups[0].toolCalls.map(\.name), ["read_file", "search_files"])

        XCTAssertEqual(groups[1].id, "persisted-tools-assistant-b")
        XCTAssertEqual(groups[1].activityTitle, "Activity: 1 tool")
        XCTAssertEqual(groups[1].toolCalls.map(\.id), ["tool-b1"])
        XCTAssertEqual(groups[1].toolCalls.first?.name, "terminal")
    }

    func testPersistedToolCallsCoalesceConsecutiveAssistantSegmentsInOneTurn() {
        let messages = [
            ChatMessage(
                role: "user",
                content: "Inspect the workspace",
                timestamp: 1_770_000_000,
                messageId: "user-a"
            ),
            ChatMessage(
                role: "assistant",
                content: "First tool segment",
                timestamp: 1_770_000_001,
                messageId: "assistant-a"
            ),
            ChatMessage(
                role: "assistant",
                content: "Second tool segment",
                timestamp: 1_770_000_002,
                messageId: "assistant-b"
            )
        ]
        let persistedToolCalls = [
            PersistedToolCall(
                name: "skill_view",
                snippet: "xurl",
                tid: "skill-xurl",
                assistantMsgIdx: 1,
                args: ["name": .string("xurl")]
            ),
            PersistedToolCall(
                name: "skill_view",
                snippet: "xitter",
                tid: "skill-xitter",
                assistantMsgIdx: 1,
                args: ["name": .string("xitter")]
            ),
            PersistedToolCall(
                name: "terminal",
                snippet: "xurl not installed",
                tid: "terminal-xurl",
                assistantMsgIdx: 2,
                args: ["command": .string("which xurl")]
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: persistedToolCalls,
            messages: messages,
            messageOffset: nil
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.id, "persisted-tools-assistant-a")
        XCTAssertEqual(groups.first?.anchorMessageID, "assistant-a")
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 3 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.id), ["skill-xurl", "skill-xitter", "terminal-xurl"])
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), ["skill_view", "skill_view", "terminal"])
    }

    func testContentArrayDisplaysTextAndPreservesToolParts() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let message = try decoder.decode(ChatMessage.self, from: Data("""
        {
          "role": "assistant",
          "message_id": "assistant-array",
          "content": [
            {
              "type": "tool_use",
              "id": "toolu-1",
              "name": "search_files",
              "input": { "pattern": "*.md" }
            },
            {
              "type": "text",
              "text": "File search finished."
            }
          ]
        }
        """.utf8))

        XCTAssertEqual(message.content, "File search finished.")
        XCTAssertEqual(message.contentParts?.count, 2)
    }

    func testAnthropicToolUseSnapshotsCoalesceIntoOneTurnActivity() {
        let messages = [
            ChatMessage(
                role: "user",
                content: "Check option 2",
                timestamp: 1_770_000_000,
                messageId: "user-option"
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 1_770_000_001,
                messageId: "assistant-skills",
                contentParts: [
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-skill-xurl"),
                        "name": .string("skill_view"),
                        "input": .object(["name": .string("xurl")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-skill-xitter"),
                        "name": .string("skill_view"),
                        "input": .object(["name": .string("xitter")])
                    ])
                ]
            ),
            ChatMessage(
                role: "user",
                content: nil,
                timestamp: 1_770_000_002,
                messageId: "tool-results",
                contentParts: [
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string("toolu-skill-xurl"),
                        "content": .string("X/Twitter via xurl CLI")
                    ]),
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string("toolu-skill-xitter"),
                        "content": .array([.object(["text": .string("Interact with X/Twitter via x-cli")])])
                    ])
                ]
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 1_770_000_003,
                messageId: "assistant-snapshot",
                contentParts: [
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-skill-xurl"),
                        "name": .string("skill_view"),
                        "input": .object(["name": .string("xurl")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-skill-xitter"),
                        "name": .string("skill_view"),
                        "input": .object(["name": .string("xitter")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-terminal-xurl"),
                        "name": .string("terminal"),
                        "input": .object(["command": .string("which xurl")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-terminal-xcli"),
                        "name": .string("terminal"),
                        "input": .object(["command": .string("which x-cli")])
                    ]),
                    .object([
                        "type": .string("tool_use"),
                        "id": .string("toolu-terminal-version"),
                        "name": .string("terminal"),
                        "input": .object(["command": .string("x --version")])
                    ])
                ]
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: [],
            messages: messages,
            messageOffset: nil
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.anchorMessageID, "assistant-skills")
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 5 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.id), [
            "toolu-skill-xurl",
            "toolu-skill-xitter",
            "toolu-terminal-xurl",
            "toolu-terminal-xcli",
            "toolu-terminal-version"
        ])
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), [
            "skill_view",
            "skill_view",
            "terminal",
            "terminal",
            "terminal"
        ])
        XCTAssertEqual(groups.first?.toolCalls.first?.preview, "X/Twitter via xurl CLI")
        XCTAssertEqual(groups.first?.toolCalls[1].preview, "Interact with X/Twitter via x-cli")
        XCTAssertEqual(groups.first?.toolCalls.last?.args?["command"], .string("x --version"))
    }

    func testPersistedToolCallsPointingAtToolResultRowsAnchorToAssistantTurn() {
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
                ]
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
                content: "Both tools are operational.",
                timestamp: 1_770_000_003,
                messageId: "assistant-final"
            )
        ]
        let persistedToolCalls = [
            PersistedToolCall(
                name: "terminal",
                snippet: "81 entries",
                tid: "toolu-terminal",
                assistantMsgIdx: 1,
                args: ["command": .string("ls -la")]
            ),
            PersistedToolCall(
                name: "search_files",
                snippet: "5 matches",
                tid: "toolu-search",
                assistantMsgIdx: 2,
                args: ["pattern": .string("config.yaml")]
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: persistedToolCalls,
            messages: messages,
            messageOffset: nil
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.anchorMessageID, "assistant-tools")
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.id), ["toolu-terminal", "toolu-search"])
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), ["terminal", "search_files"])
    }

    func testGeneratedLiveFallbackMergesWithCompletedTurnActivity() {
        let messages = [
            ChatMessage(
                role: "user",
                content: "Check option 2",
                timestamp: 1_770_000_000,
                messageId: "user-option"
            ),
            ChatMessage(
                role: "assistant",
                content: nil,
                timestamp: 1_770_000_001,
                messageId: "assistant-skills"
            )
        ]
        let completedGroup = ToolCallGroup(
            id: "persisted-tools-assistant-skills",
            anchorMessageID: "assistant-skills",
            toolCalls: [
                ToolCall(
                    id: "toolu-skill-xurl",
                    name: "skill_view",
                    preview: "X/Twitter via xurl CLI",
                    args: ["name": .string("xurl")],
                    isCompleted: true
                )
            ]
        )
        let liveFallbackGroup = ToolCallGroup(
            id: "completed-live-tools-assistant-skills",
            anchorMessageID: "assistant-skills",
            toolCalls: [
                ToolCall(
                    id: "live-tool-skill-xurl",
                    name: "skill_view",
                    preview: "xurl",
                    args: ["name": .string("xurl")],
                    isCompleted: true
                ),
                ToolCall(
                    name: "terminal",
                    preview: "xurl not installed",
                    args: ["command": .string("which xurl")],
                    isCompleted: true
                )
            ]
        )

        let groups = ToolCallGroup.coalescingByAssistantTurn(
            ToolCallGroup.merging(
                primaryGroups: [completedGroup],
                fallbackGroups: [liveFallbackGroup]
            ),
            messages: messages
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), ["skill_view", "terminal"])
        XCTAssertEqual(groups.first?.toolCalls.first?.id, "toolu-skill-xurl")
        XCTAssertEqual(groups.first?.toolCalls.first?.presentationID, "live-tool-skill-xurl")
        XCTAssertEqual(groups.first?.toolCalls.first?.preview, "X/Twitter via xurl CLI")
        XCTAssertEqual(groups.first?.toolCalls.last?.preview, "xurl not installed")
    }

    func testMergingToolCallsPreservesErrorState() {
        let completedGroup = ToolCallGroup(
            id: "persisted-tools-assistant-tools",
            anchorMessageID: "assistant-tools",
            toolCalls: [
                ToolCall(
                    id: "call-terminal",
                    name: "terminal",
                    preview: "date",
                    args: ["command": .string("date")],
                    isError: false,
                    isCompleted: true
                )
            ]
        )
        let liveFallbackGroup = ToolCallGroup(
            id: "completed-live-tools-assistant-tools",
            anchorMessageID: "assistant-tools",
            toolCalls: [
                ToolCall(
                    id: "call-terminal",
                    name: "terminal",
                    preview: "command failed",
                    args: ["command": .string("date")],
                    isError: true,
                    isCompleted: true
                )
            ]
        )

        let groups = ToolCallGroup.merging(
            primaryGroups: [completedGroup],
            fallbackGroups: [liveFallbackGroup]
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.toolCalls.count, 1)
        XCTAssertEqual(groups.first?.toolCalls.first?.isError, true)
    }

    func testEqualNestedArgumentsBuiltInAnotherOrderMergeIntoOneTool() {
        let options = Dictionary(uniqueKeysWithValues: (0..<12).map { ("key\($0)", JSONValue.number(Double($0))) })
        var reordered = [String: JSONValue](minimumCapacity: 500)
        for (key, value) in options.sorted(by: { $0.key > $1.key }) { reordered[key] = value }
        let group = ToolCallGroup(anchorMessageID: "assistant", toolCalls: [options, reordered].enumerated().map { index, options in
            ToolCall(id: "live-tool-\(index)", name: "search", preview: nil, args: ["options": .object(options)])
        })

        XCTAssertEqual(ToolCallGroup.coalescingByAssistantTurn([group], messages: []).first?.toolCalls.count, 1)
    }

    func testToolCallDisplayFormatterParsesTerminalJSONOutput() {
        let display = ToolCallDisplayFormatter.resultDisplay(
            preview: #"{"output":"line one\nline two\n","exit_code":0,"error":null}"#,
            toolName: "terminal"
        )

        XCTAssertEqual(display?.title, "Result")
        XCTAssertEqual(display?.text, "line one\nline two")
        XCTAssertEqual(display?.isMonospaced, true)
    }

    func testToolCallDisplayFormatterParsesEscapedTerminalJSONOutput() {
        let display = ToolCallDisplayFormatter.resultDisplay(
            preview: #"{\"output\":\"pwd\n\",\"exit_code\":0,\"error\":null}"#,
            toolName: "terminal"
        )

        XCTAssertEqual(display?.text, "pwd")
    }

    func testToolCallDisplayFormatterToleratesOutOfRangeExitCode() {
        let display = ToolCallDisplayFormatter.resultDisplay(
            preview: #"{"output":"done\n","exit_code":1e300,"error":null}"#,
            toolName: "terminal"
        )

        XCTAssertEqual(display?.text, "done")
    }

    func testToolCallDisplayFormatterFallsBackToOriginalPreviewWhenParsingFails() {
        let preview = #"{"output": "unterminated""#

        let display = ToolCallDisplayFormatter.resultDisplay(
            preview: preview,
            toolName: "web_search"
        )

        XCTAssertEqual(display?.text, preview)
        XCTAssertEqual(display?.isMonospaced, false)
    }

    func testToolCallDisplayFormatterPrefersStructuredResultOverTerminalKeysForNonTerminalTools() {
        let display = ToolCallDisplayFormatter.resultDisplay(
            preview: #"{"results":[{"title":"Hermes WebUI","url":"https://example.com","snippet":"Agent UI"}],"exit_code":0,"error":null}"#,
            toolName: "web_search"
        )

        let text = display?.text ?? ""
        XCTAssertTrue(text.contains("title: Hermes WebUI"))
        XCTAssertTrue(text.contains("url: https://example.com"))
        XCTAssertFalse(text.contains("Exit code: 0"))
    }

    func testOpenAIToolRowsWithNilMessageIDsUseRawIndexAnchors() {
        let finalAnswer = "Both tools are operational."
        let messages = [
            ChatMessage(
                role: "user",
                content: "Use terminal and search files",
                timestamp: nil,
                messageId: nil
            ),
            ChatMessage(
                role: "assistant",
                content: "",
                timestamp: nil,
                messageId: nil,
                toolCalls: [
                    .object([
                        "id": .string("functions.terminal:1"),
                        "function": .object([
                            "name": .string("terminal"),
                            "arguments": .string(#"{"command":"ls -la"}"#)
                        ])
                    ])
                ],
                reasoning: "The user wants me to use terminal and search_files. I should run a quick command to show both work."
            ),
            ChatMessage(
                role: "tool",
                content: #"{"success":true,"output":"81 entries"}"#,
                timestamp: nil,
                messageId: nil,
                toolCallId: "functions.terminal:1"
            ),
            ChatMessage(
                role: "assistant",
                content: "",
                timestamp: nil,
                messageId: nil,
                toolCalls: [
                    .object([
                        "id": .string("functions.search_files:2"),
                        "function": .object([
                            "name": .string("search_files"),
                            "arguments": .string(#"{"pattern":"config.yaml"}"#)
                        ])
                    ])
                ],
                reasoning: "Terminal works. Now run search_files to show that works too."
            ),
            ChatMessage(
                role: "tool",
                content: #"{"success":true,"total_count":5}"#,
                timestamp: nil,
                messageId: nil,
                toolCallId: "functions.search_files:2"
            ),
            ChatMessage(
                role: "assistant",
                content: finalAnswer,
                timestamp: nil,
                messageId: nil,
                reasoning: """
                The user wants me to use terminal and search_files. I should run a quick command to show both work.
                Terminal works. Now run search_files to show that works too.
                Both tools worked. I should give a concise summary.

                \(finalAnswer)
                """
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: [],
            messages: messages,
            messageOffset: 4
        )
        let reasoningGroups = ChatViewModel.reasoningDisplayGroups(
            messages: messages,
            messageOffset: 4,
            archivedGroups: []
        )
        let transcriptMessages = ChatViewModel.transcriptMessages(from: messages, messageOffset: 4)

        XCTAssertEqual(transcriptMessages.map(\.anchorID), ["raw:4", "raw:5", "raw:7", "raw:9"])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.anchorMessageID, "raw:5")
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.id), ["functions.terminal:1", "functions.search_files:2"])
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), ["terminal", "search_files"])
        XCTAssertEqual(groups.first?.toolCalls.map(\.preview), [
            #"{"success":true,"output":"81 entries"}"#, #"{"success":true,"total_count":5}"#
        ])
        XCTAssertEqual(reasoningGroups.map(\.anchorMessageID), ["raw:5", "raw:7", "raw:9"])
        XCTAssertEqual(reasoningGroups[0].text, "The user wants me to use terminal and search_files. I should run a quick command to show both work.")
        XCTAssertEqual(reasoningGroups[1].text, "Terminal works. Now run search_files to show that works too.")
        XCTAssertTrue(reasoningGroups[2].text.contains("Both tools worked. I should give a concise summary."))
        XCTAssertFalse(reasoningGroups[2].text.contains(finalAnswer))
    }

    func testReasoningCandidateCacheRederivesOnlyChangedOrUnseenCandidates() {
        var cache = ReasoningCandidateCache()
        var derivedIDs: [String] = []
        func pass(_ candidates: [(id: String, reasoning: String, visibleText: String)]) {
            for candidate in candidates {
                _ = cache.derived(id: candidate.id, reasoning: candidate.reasoning, visibleText: candidate.visibleText) {
                    derivedIDs.append(candidate.id)
                    return ReasoningCandidateCache.Derived(text: candidate.reasoning, dedupeKey: candidate.reasoning)
                }
            }
            cache.finishPass()
        }

        pass([("settled", "Settled thinking", "Settled reply"), ("streaming", "Live thinking", "Part")])
        pass([("settled", "Settled thinking", "Settled reply"), ("streaming", "Live thinking", "Partial")])
        XCTAssertEqual(derivedIDs, ["settled", "streaming", "streaming"])

        pass([("streaming", "Live thinking", "Partial")])
        pass([("settled", "Settled thinking", "Settled reply")])
        XCTAssertEqual(derivedIDs, ["settled", "streaming", "streaming", "settled"])
    }

    func testMemoizedReasoningDisplayGroupsMatchAFreshDerivationAfterAStreamTick() {
        let echo = "The streamed reply paragraph that the reasoning also echoes."
        func transcript(streamingContent: String) -> [ChatMessage] {
            [
                ChatMessage(role: "user", content: "First question", timestamp: nil, messageId: "user-1"),
                ChatMessage(
                    role: "assistant",
                    content: "A settled answer to the first question.",
                    timestamp: nil,
                    messageId: "assistant-1",
                    reasoning: "Work through the first question step by step."
                ),
                ChatMessage(role: "user", content: "Second question", timestamp: nil, messageId: "user-2"),
                ChatMessage(
                    role: "assistant",
                    content: streamingContent,
                    timestamp: nil,
                    messageId: "assistant-2",
                    reasoning: "Plan the second reply carefully.\n\n\(echo)"
                )
            ]
        }
        let archived = [ReasoningGroup(id: "archived-1", anchorMessageID: nil, text: "Archived thinking with no anchor row.")]
        var cache = ReasoningCandidateCache()

        _ = ChatViewModel.reasoningDisplayGroups(
            messages: transcript(streamingContent: "Partial"),
            messageOffset: nil,
            archivedGroups: archived,
            cache: &cache
        )
        let tickMessages = transcript(streamingContent: "Partial\n\n\(echo)")
        let memoized = ChatViewModel.reasoningDisplayGroups(
            messages: tickMessages,
            messageOffset: nil,
            archivedGroups: archived,
            cache: &cache
        )

        XCTAssertEqual(memoized, ChatViewModel.reasoningDisplayGroups(messages: tickMessages, archivedGroups: archived))
        XCTAssertEqual(memoized.map(\.text).last, "Plan the second reply carefully.")
    }

    func testPartialPersistedToolCallsMergeMissingMessageToolCalls() {
        let messages = [
            ChatMessage(
                role: "assistant",
                content: "",
                timestamp: 1_770_000_001,
                messageId: "assistant-tools",
                toolCalls: [
                    .object([
                        "id": .string("call-terminal"),
                        "function": .object([
                            "name": .string("terminal"),
                            "arguments": .string(#"{"command":"date"}"#)
                        ])
                    ]),
                    .object([
                        "id": .string("call-web-search"),
                        "function": .object([
                            "name": .string("web_search"),
                            "arguments": .string(#"{"query":"I/O 2026 search updates"}"#)
                        ])
                    ])
                ]
            )
        ]
        let persistedToolCalls = [
            PersistedToolCall(
                name: "terminal",
                snippet: "Mon May 25 13:07:35 EDT 2026",
                tid: "call-terminal",
                assistantMsgIdx: 0,
                args: ["command": .string("date")]
            )
        ]

        let groups = ToolCallGroup.groups(
            persistedToolCalls: persistedToolCalls,
            messages: messages,
            messageOffset: nil
        )

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.activityTitle, "Activity: 2 tools")
        XCTAssertEqual(groups.first?.toolCalls.map(\.id), ["call-terminal", "call-web-search"])
        XCTAssertEqual(groups.first?.toolCalls.map(\.name), ["terminal", "web_search"])
        XCTAssertEqual(groups.first?.toolCalls.first?.preview, "Mon May 25 13:07:35 EDT 2026")
        XCTAssertEqual(groups.first?.toolCalls.last?.args?["query"], .string("I/O 2026 search updates"))
    }
}
