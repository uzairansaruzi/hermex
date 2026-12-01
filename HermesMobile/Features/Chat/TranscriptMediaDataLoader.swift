import Foundation

extension APIClient {
    func transcriptMediaData(
        for reference: TranscriptMediaReference,
        sessionID: String?,
        limit: Int? = nil
    ) async throws -> Data {
        switch reference.source {
        case let .localPath(path):
            guard let sessionID else { throw TranscriptMediaPreviewError.missingSessionID }
            return try await mediaData(sessionID: sessionID, path: path, limit: limit)
        case let .remoteURL(url):
            return try await remoteTranscriptMediaData(from: url, limit: limit)
        }
    }
}
