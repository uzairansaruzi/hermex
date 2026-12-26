import XCTest
@testable import HermesMobile

final class TranscriptLinkPreviewTests: XCTestCase {
    func testMultipleURLsChooseFirstValidWebURL() throws {
        let url = try XCTUnwrap(
            TranscriptLinkPreviewExtractor.firstWebURL(
                in: "First https://first.example/path, then https://second.example/path."
            )
        )

        XCTAssertEqual(url.absoluteString, "https://first.example/path")
    }

    func testInlineCodeURLsAreIgnored() throws {
        let url = try XCTUnwrap(
            TranscriptLinkPreviewExtractor.firstWebURL(
                in: "Do not preview `https://internal.example/token`; use https://public.example instead."
            )
        )

        XCTAssertEqual(url.absoluteString, "https://public.example")
    }

    func testFencedCodeURLsAreIgnored() throws {
        let markdown = """
        Before
        ```json
        {"url": "https://internal.example/token"}
        ```
        After https://public.example
        """

        let url = try XCTUnwrap(TranscriptLinkPreviewExtractor.firstWebURL(in: markdown))

        XCTAssertEqual(url.absoluteString, "https://public.example")
    }

    func testNonWebSchemesAreIgnored() {
        XCTAssertNil(
            TranscriptLinkPreviewExtractor.firstWebURL(
                in: "Open file:///tmp/report.txt, ssh://server.test, and hermes-agent://session/1."
            )
        )
    }

    func testJSONLogStackTraceAndCodeSnippetURLsAreIgnored() {
        let transcript = """
        {"url": "https://json.example/item"}
        ERROR failed to fetch https://logs.example/error
        at fetchThing (https://stack.example/app.js:10:2)
        let callbackURL = "https://code.example/callback"
        """

        XCTAssertNil(TranscriptLinkPreviewExtractor.firstWebURL(in: transcript))
    }

    func testMarkdownLinkURLIsEligible() throws {
        let url = try XCTUnwrap(
            TranscriptLinkPreviewExtractor.firstWebURL(in: "Open [the docs](https://docs.example/guide).")
        )

        XCTAssertEqual(url.absoluteString, "https://docs.example/guide")
    }

    func testAssistantMessageIsEligibleAfterStreamingCompletes() throws {
        let message = ChatMessage(
            role: "assistant",
            content: "Reference: https://example.com/result",
            timestamp: nil,
            messageId: "assistant-1"
        )

        let url = try XCTUnwrap(TranscriptLinkPreviewEligibility.previewURL(for: message, isStreaming: false))

        XCTAssertEqual(url.absoluteString, "https://example.com/result")
    }

    func testSettledScanIsMemoizedEvenWithoutAURL() {
        TranscriptLinkPreviewEligibility.removeAll()
        let content = "A settled reply with no link in it (#680)"
        let message = ChatMessage(role: "assistant", content: content, timestamp: nil, messageId: "assistant-680")

        XCTAssertFalse(TranscriptLinkPreviewEligibility.hasCachedScan(for: content))
        XCTAssertNil(TranscriptLinkPreviewEligibility.previewURL(for: message, isStreaming: false))
        XCTAssertTrue(TranscriptLinkPreviewEligibility.hasCachedScan(for: content))
        XCTAssertNil(TranscriptLinkPreviewEligibility.previewURL(for: message, isStreaming: false))
    }

    func testStreamingRowDoesNotPopulateTheScanCache() {
        TranscriptLinkPreviewEligibility.removeAll()
        let content = "Partial streaming text https://example.com/partial"
        let message = ChatMessage(role: "assistant", content: content, timestamp: nil, messageId: "assistant-680")

        XCTAssertNil(TranscriptLinkPreviewEligibility.previewURL(for: message, isStreaming: true))
        XCTAssertFalse(TranscriptLinkPreviewEligibility.hasCachedScan(for: content))
    }

    func testPreviewCacheReturnsStoredSnapshotForNormalizedURL() throws {
        let sourceURL = try XCTUnwrap(URL(string: "https://Example.com:443/path#section"))
        let lookupURL = try XCTUnwrap(URL(string: "https://example.com/path"))
        let snapshot = TranscriptLinkPreviewSnapshot(
            title: "Example",
            displayURL: sourceURL,
            imageData: Data([1, 2, 3])
        )

        TranscriptLinkPreviewCache.store(snapshot, for: sourceURL)

        XCTAssertEqual(TranscriptLinkPreviewCache.snapshot(for: lookupURL), snapshot)
    }
}
