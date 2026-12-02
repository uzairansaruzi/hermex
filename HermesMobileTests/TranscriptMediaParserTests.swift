import XCTest
@testable import HermesMobile

final class TranscriptMediaParserTests: XCTestCase {
    func testHermesDocumentsReuseNativeFormatsWithoutReclassifyingOtherMedia() {
        let segments = TranscriptMediaParser.segments(
            in: "MEDIA:/host/report.PDF MEDIA:https://cdn.example/report.docx?download=1 "
                + "MEDIA:/host/slides.pptx MEDIA:/host/sheet.xlsx MEDIA:/host/notes.rtf "
                + "MEDIA:/host/photo.png MEDIA:/host/song.mp3 MEDIA:/host/movie.mp4 "
                + "MEDIA:/host/archive.zip MEDIA:https://cdn.example/no-extension?name=report.pdf"
        )
        let references = mediaReferences(in: segments)
        XCTAssertEqual(references.count, 10)
        XCTAssertEqual(references.map(\.isHermesDocumentCandidate),
                       [true, true, true, true, true, false, false, false, false, false])
        XCTAssertEqual(Array(references.suffix(5).map(\.mediaKind)), [.image, .audio, .video, .unsupported, .image])
        XCTAssertEqual(TranscriptMediaParser.segments(in: "[Report](https://cdn.example/report.pdf)"),
                       [.text("[Report](https://cdn.example/report.pdf)")], "ordinary external document links stay links")
    }

    func testParsesLocalPathToken() {
        let segments = TranscriptMediaParser.segments(
            in: "Screenshot: MEDIA:/Users/hermes/.hermes/browser_screenshots/example.png loaded"
        )

        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[0], .text("Screenshot: "))
        XCTAssertEqual(
            segments[1],
            .media(.init(rawReference: "/Users/hermes/.hermes/browser_screenshots/example.png"))
        )
        XCTAssertEqual(segments[2], .text(" loaded"))
    }

    func testParsesHTTPSURLToken() throws {
        let segments = TranscriptMediaParser.segments(
            in: "Generated MEDIA:https://cdn.example.test/output/image.png?variant=small"
        )

        let media = try XCTUnwrap(mediaReferences(in: segments).first)
        XCTAssertEqual(media.rawReference, "https://cdn.example.test/output/image.png?variant=small")
        XCTAssertEqual(media.source, .remoteURL(try XCTUnwrap(URL(string: media.rawReference))))
        XCTAssertTrue(media.isRasterImageCandidate)
    }

    func testKeepsSentencePunctuationOutsideToken() {
        let segments = TranscriptMediaParser.segments(
            in: "Open MEDIA:/tmp/result.png, then MEDIA:/tmp/second.webp."
        )

        XCTAssertEqual(
            segments,
            [
                .text("Open "),
                .media(.init(rawReference: "/tmp/result.png")),
                .text(", then "),
                .media(.init(rawReference: "/tmp/second.webp")),
                .text(".")
            ]
        )
    }

    func testPreviewDirectiveBecomesMediaLikeAMEDIAToken() {
        let segments = TranscriptMediaParser.segments(
            in: "Here it is:\n::preview{file=\"/work/widget.html\" height=\"480\"}\nand ::preview{FILE='charts/a b.htm'}",
            workspaceRoot: "/work"
        )

        XCTAssertEqual(segments, [
            .text("Here it is:\n"),
            .media(.init(rawReference: "/work/widget.html")),
            .text("\nand "),
            .media(.init(rawReference: "/work/charts/a b.htm"))
        ])
        XCTAssertEqual(mediaReferences(in: TranscriptMediaParser.segments(
            in: "MEDIA:/work/build ::preview{file=\"/work/widget.html\"}"
        )).map(\.rawReference), ["/work/build", "/work/widget.html"], "a spaced MEDIA path stops at the directive")
    }

    func testPreviewDirectiveStaysTextWhenUnquotedOrInCode() {
        let markdown = "::preview{file=/work/a.html}\n`example ::preview{file=\"/work/a.html\"}`\n"
            + "std::preview{file=\"/work/a.html\"}"

        XCTAssertEqual(TranscriptMediaParser.segments(in: markdown, workspaceRoot: "/work"), [.text(markdown)])
        XCTAssertEqual(TranscriptMediaParser.segments(in: "::preview{file=\"a.html\"}"),
                       [.text("::preview{file=\"a.html\"}")], "a relative path with no workspace stays text")
    }

    func testStopsAtMarkdownLinkAndParenBoundaries() {
        let segments = TranscriptMediaParser.segments(
            in: "[view](MEDIA:/tmp/result.png) and [MEDIA:/tmp/other.jpg]"
        )

        XCTAssertEqual(
            segments,
            [
                .text("[view]("),
                .media(.init(rawReference: "/tmp/result.png")),
                .text(") and ["),
                .media(.init(rawReference: "/tmp/other.jpg")),
                .text("]")
            ]
        )
    }

    func testKeepsClosingMarkdownEmphasisOutsideToken() {
        let segments = TranscriptMediaParser.segments(
            in: "**MEDIA:/tmp/agyloop-plan.md** and _MEDIA:/tmp/trade_journal.csv_"
        )

        XCTAssertEqual(
            segments,
            [
                .text("**"),
                .media(.init(rawReference: "/tmp/agyloop-plan.md")),
                .text("** and _"),
                .media(.init(rawReference: "/tmp/trade_journal.csv")),
                .text("_")
            ]
        )
    }

    func testKeepsSpacesInsideALocalPathUpToItsExtension() {
        let segments = TranscriptMediaParser.segments(
            in: "See MEDIA:/tmp/Delivery Notes.pdf for later, MEDIA:/tmp/a.png then "
                + "MEDIA:/tmp/build see `example.txt`\nMEDIA:/tmp/build.log See [notes.txt](https://example.com/notes.txt)\n"
                + "MEDIA:/tmp/Quarterly [final].pdf\nMEDIA:/tmp/q report.txtMEDIA:/tmp/c.txt"
        )

        XCTAssertEqual(
            segments,
            [
                .text("See "),
                .media(.init(rawReference: "/tmp/Delivery Notes.pdf")),
                .text(" for later, "),
                .media(.init(rawReference: "/tmp/a.png")),
                .text(" then "),
                .media(.init(rawReference: "/tmp/build")),
                .text(" see `example.txt`\n"),
                .media(.init(rawReference: "/tmp/build.log")),
                .text(" See [notes.txt](https://example.com/notes.txt)\n"),
                .media(.init(rawReference: "/tmp/Quarterly [final].pdf")),
                .text("\n"),
                .media(.init(rawReference: "/tmp/q report.txt")),
                .media(.init(rawReference: "/tmp/c.txt"))
            ]
        )
    }

    func testQuotedMediaPathKeepsItsSpacesAndDropsTheQuotes() {
        let segments = TranscriptMediaParser.segments(in: "MEDIA:\"reports/quarterly report.txt\" is ready")

        XCTAssertEqual(segments, [.media(.init(rawReference: "reports/quarterly report.txt")), .text(" is ready")])
    }

    func testParsesBareFileURLsAtLineStartOrAfterWhitespace() {
        let segments = TranscriptMediaParser.segments(
            in: "file:///tmp/report.csv ready\nImage file:///tmp/chart.png."
        )

        XCTAssertEqual(
            segments,
            [
                .media(.init(rawReference: "/tmp/report.csv")),
                .text(" ready\nImage "),
                .media(.init(rawReference: "/tmp/chart.png")),
                .text(".")
            ]
        )
    }

    func testBareFileURLDecodesPercentEscapedPathComponents() {
        let segments = TranscriptMediaParser.segments(
            in: "Created file:///Users/hermes/workspace/Q3%20report%20%28final%29.csv"
        )

        XCTAssertEqual(
            mediaReferences(in: segments).map(\.rawReference),
            ["/Users/hermes/workspace/Q3 report (final).csv"]
        )
    }

    func testBareFileURLRequiresWhitespaceOrLineStart() {
        let markdown = "prefixfile:///tmp/hidden.txt and [report](file:///tmp/report.csv)"
        let segments = TranscriptMediaParser.segments(in: markdown)

        XCTAssertEqual(segments, [.text(markdown)])
    }

    func testBareFileURLInsideInlineOrFencedCodeStaysLiteral() {
        let markdown = """
        Before `open file:///tmp/inline.csv` after file:///tmp/outside.csv
        ```text
        file:///tmp/fenced.png
        ```
        """

        let segments = TranscriptMediaParser.segments(in: markdown)

        XCTAssertEqual(mediaReferences(in: segments).map(\.rawReference), ["/tmp/outside.csv"])
        let text = textSegments(in: segments).joined()
        XCTAssertTrue(text.contains("file:///tmp/inline.csv"))
        XCTAssertTrue(text.contains("file:///tmp/fenced.png"))
    }

    func testMediaMentionInsideCodeStaysLiteral() {
        let markdown = """
        Before `MEDIA:` and `MEDIA:<path>` then `echo MEDIA:/tmp/inline.png` \
        and `MEDIA:/tmp/leading.png extra` and ``MEDIA:/tmp/double.png`` bare MEDIA:/tmp/outside.png
        ```text
        MEDIA:/tmp/fenced.png
        ```
        """

        let segments = TranscriptMediaParser.segments(in: markdown)

        XCTAssertEqual(mediaReferences(in: segments).map(\.rawReference), ["/tmp/outside.png"])
        XCTAssertEqual(
            textSegments(in: segments).joined(),
            markdown.replacingOccurrences(of: "MEDIA:/tmp/outside.png", with: "")
        )
    }

    func testCodeWrappedMediaTagDeliversFile() {
        let segments = TranscriptMediaParser.segments(
            in: "Report: `MEDIA:/tmp/report.pdf`, chart: `MEDIA:https://cdn.example/chart.png`."
        )

        XCTAssertEqual(
            segments,
            [
                .text("Report: "),
                .media(.init(rawReference: "/tmp/report.pdf")),
                .text(", chart: "),
                .media(.init(rawReference: "https://cdn.example/chart.png")),
                .text(".")
            ]
        )
    }

    func testUnsupportedSVGIsNotRasterImageCandidate() {
        let segments = TranscriptMediaParser.segments(in: "MEDIA:/tmp/vector.svg")
        let media = mediaReferences(in: segments).first

        XCTAssertEqual(media?.rawReference, "/tmp/vector.svg")
        XCTAssertEqual(media?.isRasterImageCandidate, false)
    }

    func testDetectsAudioAndVideoMediaKinds() {
        let references = [
            TranscriptMediaReference(rawReference: "/tmp/output.mp3"),
            TranscriptMediaReference(rawReference: "/tmp/output.m4a"),
            TranscriptMediaReference(rawReference: "/tmp/output.wav"),
            TranscriptMediaReference(rawReference: "/tmp/output.aac"),
            TranscriptMediaReference(rawReference: "/tmp/output.caf"),
            TranscriptMediaReference(rawReference: "https://cdn.example.test/output.mp4?download=1"),
            TranscriptMediaReference(rawReference: "/tmp/output.mov"),
            TranscriptMediaReference(rawReference: "/tmp/output.m4v")
        ]

        XCTAssertEqual(references[0].mediaKind, .audio)
        XCTAssertEqual(references[1].mediaKind, .audio)
        XCTAssertEqual(references[2].mediaKind, .audio)
        XCTAssertEqual(references[3].mediaKind, .audio)
        XCTAssertEqual(references[4].mediaKind, .audio)
        XCTAssertEqual(references[5].mediaKind, .video)
        XCTAssertEqual(references[6].mediaKind, .video)
        XCTAssertEqual(references[7].mediaKind, .video)
    }

    func testParsedGenericFileURLExportKeepsDecodedOriginalNameAndExtension() throws {
        let segments = TranscriptMediaParser.segments(
            in: "file:///tmp/final%20report.csv"
        )
        let reference = try XCTUnwrap(mediaReferences(in: segments).first)
        let data = Data("heading,value".utf8)

        let payload = TranscriptMediaExportSupport.payload(
            for: reference,
            data: data,
            resolvedKind: .data
        )

        XCTAssertEqual(reference.rawReference, "/tmp/final report.csv")
        XCTAssertEqual(payload.filename, "final report.csv")
        XCTAssertEqual(payload.data, data)
    }

    func testExtensionlessUnsupportedFileExportsAsDataNotVideo() {
        let reference = TranscriptMediaReference(rawReference: "/tmp/results")
        let data = "binary".data(using: .utf8)!

        let payload = TranscriptMediaExportSupport.payload(
            for: reference,
            data: data,
            resolvedKind: .data
        )

        XCTAssertEqual(payload.filename, "results.bin")
        XCTAssertEqual(payload.contentType, .data)
        XCTAssertFalse(payload.isImage)
        XCTAssertFalse(payload.isVideo)
    }

    func testExtensionlessRemoteReferenceRemainsImageCandidateButCanFallbackToMedia() throws {
        let remoteURL = try XCTUnwrap(URL(string: "https://cdn.example.test/media/abc123"))
        let reference = TranscriptMediaReference(rawReference: remoteURL.absoluteString)

        XCTAssertEqual(reference.source, .remoteURL(remoteURL))
        XCTAssertEqual(reference.mediaKind, .image)
        XCTAssertTrue(reference.isRasterImageCandidate)
        XCTAssertTrue(reference.isExtensionlessRemoteMediaCandidate)
    }

    func testAttachmentAndMediaCacheKeysNeverCollide() {
        let namespace = "https://one.example.test|session-a"
        let path = "/tmp/result.png"

        let attachmentKey = AttachmentImageCacheKey(namespace: namespace, path: path)
        let mediaKey = TranscriptMediaImageCacheKey(
            namespace: namespace,
            reference: TranscriptMediaReference(rawReference: path)
        )
        XCTAssertNotEqual(attachmentKey.cacheKey, mediaKey.cacheKey)

        let shiftedKey = AttachmentImageCacheKey(namespace: "https://one.example.test", path: "session-a|\(path)")
        XCTAssertNotEqual(attachmentKey.cacheKey, shiftedKey.cacheKey)
    }

    private func mediaReferences(in segments: [TranscriptMediaSegment]) -> [TranscriptMediaReference] {
        segments.compactMap { segment in
            if case let .media(reference) = segment {
                return reference
            }
            return nil
        }
    }

    private func textSegments(in segments: [TranscriptMediaSegment]) -> [String] {
        segments.compactMap { segment in
            if case let .text(text) = segment {
                return text
            }
            return nil
        }
    }

    func testReplyWithoutMediaMarkersIsOneTextSegment() {
        let markdown = String(
            repeating: "Run `echo $HOME` [docs](https://example.test) ! [x] MEDIA file:/tmp\n",
            count: 400
        )

        XCTAssertEqual(TranscriptMediaParser.segments(in: markdown), [.text(markdown)])
    }

    func testTextAroundMediaMergesIntoOneRunPerGap() {
        let before = String(repeating: "Line before the image.\n", count: 200)
        let between = String(repeating: "Line between.\n", count: 200)
        let markdown = before + "MEDIA:/tmp/first.png\n" + between + "MEDIA:/tmp/second.png"

        XCTAssertEqual(
            TranscriptMediaParser.segments(in: markdown),
            [
                .text(before),
                .media(.init(rawReference: "/tmp/first.png")),
                .text("\n" + between),
                .media(.init(rawReference: "/tmp/second.png"))
            ]
        )
    }

    func testSettledSegmentsAreMemoized() {
        TranscriptMediaSegmentCache.removeAll()
        let markdown = "Screenshot: MEDIA:/tmp/cache-680.png done"

        XCTAssertFalse(TranscriptMediaSegmentCache.hasCachedSegments(in: markdown, workspaceRoot: nil))
        let first = TranscriptMediaSegmentCache.segments(in: markdown, workspaceRoot: nil, isStreaming: false)
        XCTAssertTrue(TranscriptMediaSegmentCache.hasCachedSegments(in: markdown, workspaceRoot: nil))

        XCTAssertEqual(first, TranscriptMediaParser.segments(in: markdown))
        XCTAssertEqual(TranscriptMediaSegmentCache.segments(in: markdown, workspaceRoot: nil, isStreaming: false), first)
    }

    func testStreamingSegmentsDoNotPopulateTheCache() {
        TranscriptMediaSegmentCache.removeAll()
        let markdown = "Still streaming MEDIA:/tmp/cache-680.png"

        let segments = TranscriptMediaSegmentCache.segments(in: markdown, workspaceRoot: nil, isStreaming: true)

        XCTAssertEqual(segments, TranscriptMediaParser.segments(in: markdown))
        XCTAssertFalse(TranscriptMediaSegmentCache.hasCachedSegments(in: markdown, workspaceRoot: nil))
    }

    func testWorkspaceRootIsPartOfTheSegmentCacheKey() {
        TranscriptMediaSegmentCache.removeAll()
        let markdown = "![](./shots/login.png)"

        let first = TranscriptMediaSegmentCache.segments(in: markdown, workspaceRoot: "/srv/one", isStreaming: false)
        XCTAssertFalse(TranscriptMediaSegmentCache.hasCachedSegments(in: markdown, workspaceRoot: "/srv/two"))
        let second = TranscriptMediaSegmentCache.segments(in: markdown, workspaceRoot: "/srv/two", isStreaming: false)

        XCTAssertEqual(first, TranscriptMediaParser.segments(in: markdown, workspaceRoot: "/srv/one"))
        XCTAssertEqual(second, TranscriptMediaParser.segments(in: markdown, workspaceRoot: "/srv/two"))
        XCTAssertNotEqual(first, second)
    }
}

final class TranscriptMediaImageLoadPolicyTests: XCTestCase {
    private let remote = TranscriptMediaReference(rawReference: "https://example.com/cat.png")
    private let hosted = TranscriptMediaReference(rawReference: "/tmp/hermes/cat.png")

    func testOnlyAHermesHostedImageWaitsForTheChatToAttach() {
        XCTAssertTrue(TranscriptMediaImageLoadPolicy.waitsForAttach(hosted, hasHermesLoader: true, attachKey: nil))
        XCTAssertFalse(TranscriptMediaImageLoadPolicy.waitsForAttach(remote, hasHermesLoader: true, attachKey: nil),
                       "an outside URL needs no attached chat, so its failure shows Media unavailable at once")
        XCTAssertFalse(TranscriptMediaImageLoadPolicy.waitsForAttach(hosted, hasHermesLoader: true, attachKey: 1))
        XCTAssertFalse(TranscriptMediaImageLoadPolicy.waitsForAttach(hosted, hasHermesLoader: false, attachKey: nil))
    }

    func testAFailedRemoteImageLoadsAgainWhenTheChatAttaches() {
        let key = TranscriptMediaImageCacheKey(namespace: "chat", reference: remote)
        XCTAssertFalse(TranscriptMediaImageLoadPolicy.reusesLoadedImage(hasImage: false, loadedKey: nil, key: key),
                       "a failed load never blocks the next one")
        XCTAssertNotEqual(TranscriptMediaImageLoadID(key: key, attach: nil), TranscriptMediaImageLoadID(key: key, attach: 1),
                          "attaching changes the load id, so the load task runs again")
        XCTAssertNotEqual(TranscriptMediaImageLoadID(key: key, attach: 1), TranscriptMediaImageLoadID(key: key, attach: 2),
                          "and so does every reattach")
        XCTAssertTrue(TranscriptMediaImageLoadPolicy.reusesLoadedImage(hasImage: true, loadedKey: key, key: key),
                      "a picture that loaded is not loaded again")
    }
}
