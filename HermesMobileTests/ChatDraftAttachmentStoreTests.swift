import Foundation
import XCTest
@testable import HermesMobile

final class ChatDraftAttachmentStoreTests: XCTestCase {
    func testSaveSanitizesSuggestedFilenames() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatDraftAttachmentStore(directoryURL: directory)

        let fileName = try await store.save(
            data: Data("bytes".utf8),
            suggestedFilename: "/tmp/somewhere/notes.txt"
        )

        XCTAssertTrue(fileName.hasSuffix("-notes.txt"))
        XCTAssertEqual(fileName, URL(fileURLWithPath: fileName).lastPathComponent)
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("ChatDrafts/Attachments", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(contents.map(\.lastPathComponent), [fileName])
    }

    func testSaveGeneratesUniqueNamesForCollidingSuggestions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatDraftAttachmentStore(directoryURL: directory)

        let first = try await store.save(data: Data("one".utf8), suggestedFilename: "photo.jpg")
        let second = try await store.save(data: Data("two".utf8), suggestedFilename: "photo.jpg")

        XCTAssertNotEqual(first, second)
        let firstData = try await store.data(named: first)
        let secondData = try await store.data(named: second)
        XCTAssertEqual(firstData, Data("one".utf8))
        XCTAssertEqual(secondData, Data("two".utf8))
    }

    func testFileURLPointsAtTheSavedCopyAndRejectsTraversalNames() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatDraftAttachmentStore(directoryURL: directory)
        let fileName = try await store.save(data: Data("%PDF-1.7".utf8), suggestedFilename: "report.pdf")

        let url = try await store.fileURL(named: fileName)

        XCTAssertEqual(url.lastPathComponent, fileName)
        XCTAssertEqual(try Data(contentsOf: url), Data("%PDF-1.7".utf8))
        await XCTAssertThrowsErrorAsync(try await store.fileURL(named: "../\(fileName)"))
        await XCTAssertThrowsErrorAsync(try await store.fileURL(named: "nested/\(fileName)"))
        await XCTAssertThrowsErrorAsync(try await store.fileURL(named: ".."))
    }

    func testSweepDeletesOnlyUnreferencedFilesOlderThanTheGrace() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatDraftAttachmentStore(directoryURL: directory)
        let referenced = try await store.save(data: Data("keep".utf8), suggestedFilename: "keep.jpg")
        let orphan = try await store.save(data: Data("drop".utf8), suggestedFilename: "drop.jpg")

        await store.sweep(keepingReferenced: [], olderThan: 24 * 60 * 60)
        let survivingOrphan = try await store.data(named: orphan)
        XCTAssertEqual(survivingOrphan, Data("drop".utf8))

        await store.sweep(keepingReferenced: [referenced], olderThan: 0)
        await XCTAssertThrowsErrorAsync(try await store.data(named: orphan))
        let keptData = try await store.data(named: referenced)
        XCTAssertEqual(keptData, Data("keep".utf8))
    }

    func testAMissingFileIsClassifiedUnrecoverable() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatDraftAttachmentStore(directoryURL: directory)
        _ = try await store.save(data: Data("bytes".utf8), suggestedFilename: "photo.jpg")

        do {
            _ = try await store.data(named: "never-written.jpg")
            XCTFail("Expected a read failure for a missing file")
        } catch {
            XCTAssertEqual(ChatDraftAttachmentReadFailure.classify(error), .unrecoverable)
        }
    }

    func testAnUnreadableButPresentFileIsClassifiedTransient() {
        let protectionFailure = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError
        )
        XCTAssertEqual(ChatDraftAttachmentReadFailure.classify(protectionFailure), .transient)

        let ioFailure = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
        XCTAssertEqual(ChatDraftAttachmentReadFailure.classify(ioFailure), .transient)

        XCTAssertEqual(ChatDraftAttachmentReadFailure.classify(CancellationError()), .transient)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatDraftAttachmentStoreTests-\(UUID().uuidString)", isDirectory: true)
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error but succeeded. \(message)", file: file, line: line)
    } catch {
    }
}
