import XCTest
import AVFoundation
import ImageIO
import SwiftData
import UIKit
import UniformTypeIdentifiers
@testable import HermesMobile

final class APIClientChatEndpointTests: APIClientTestCase {
    func testStartChatIncludesProviderAndProfileContext() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/chat/start")
            XCTAssertEqual(request.httpMethod, "POST")

            let body = try XCTUnwrap(apiTestJSONBody(from: request))
            XCTAssertEqual(body["session_id"] as? String, "session-openrouter")
            XCTAssertEqual(body["message"] as? String, "Use the selected profile model")
            XCTAssertEqual(body["workspace"] as? String, "/tmp/workspace")
            XCTAssertEqual(body["model"] as? String, "deepseek/deepseek-chat-v3-0324:free")
            XCTAssertEqual(body["model_provider"] as? String, "openrouter")
            XCTAssertEqual(body["profile"] as? String, "work")
            XCTAssertNil(body["modelProvider"])
            XCTAssertNil(body["explicit_model_pick"])

            return apiTestJSONResponse("""
            {
              "stream_id": "stream-openrouter",
              "session_id": "session-openrouter"
            }
            """, for: request)
        }

        let response = try await client.startChat(
            sessionID: "session-openrouter",
            message: "Use the selected profile model",
            workspace: "/tmp/workspace",
            model: "deepseek/deepseek-chat-v3-0324:free",
            modelProvider: "openrouter",
            profile: "work"
        )

        XCTAssertEqual(response.streamId, "stream-openrouter")
        XCTAssertEqual(response.sessionId, "session-openrouter")
    }

    func testPendingAttachmentBuildsBrowserCompatibleChatMessageText() {
        let html = PendingAttachment(
            name: "sample.html",
            path: "/tmp/workspace/sample.html",
            mime: "text/html",
            size: 42,
            isImage: false,
            thumbnailData: nil
        )
        let image = PendingAttachment(
            name: "image.jpg",
            path: "/tmp/workspace/image.jpg",
            mime: "image/jpeg",
            size: 100,
            isImage: true,
            thumbnailData: Data()
        )

        let message = PendingAttachment.chatMessageText(
            draft: "Analyze these files",
            attachments: [html, image]
        )

        XCTAssertEqual(
            message,
            "Analyze these files\n\n[Attached files: /tmp/workspace/sample.html, /tmp/workspace/image.jpg]"
        )
    }

    func testChatAttachmentPreviewItemInfersImageMessageAttachment() {
        let item = ChatAttachmentPreviewItem(
            message: MessageAttachment(
                name: nil,
                path: "/tmp/workspace/photo.PNG",
                mime: nil,
                size: 128,
                isImage: nil
            ),
            localData: Data([0x01])
        )

        XCTAssertEqual(item.displayName, "photo.PNG")
        XCTAssertEqual(item.displayPath, "/tmp/workspace/photo.PNG")
        XCTAssertTrue(item.inferredIsImage)
        XCTAssertNil(item.binaryPreview)
    }

    func testChatAttachmentPreviewItemUsesPendingFileMetadata() {
        let item = ChatAttachmentPreviewItem(
            pending: PendingAttachment(
                name: "report.pdf",
                path: "/tmp/workspace/report.pdf",
                mime: "application/pdf",
                size: 2_048,
                isImage: false,
                thumbnailData: nil
            )
        )

        XCTAssertEqual(item.displayName, "report.pdf")
        XCTAssertEqual(item.displayPath, "/tmp/workspace/report.pdf")
        XCTAssertFalse(item.inferredIsImage)
        XCTAssertEqual(item.binaryPreview, .quickLook)
    }

    func testChatStreamURLUsesEndpointReplayQueryItems() {
        let client = makeClient { _ in
            throw URLError(.badURL)
        }
        let base = URL(string: "https://example.test")!

        XCTAssertEqual(
            client.chatStreamURL(streamID: "stream-123", replayAfterSeq: 4),
            Endpoint.chatStream(streamID: "stream-123", replayAfterSeq: 4).url(relativeTo: base)
        )
        XCTAssertEqual(
            client.chatStreamURL(streamID: "stream-123"),
            Endpoint.chatStream(streamID: "stream-123").url(relativeTo: base)
        )
    }
}
