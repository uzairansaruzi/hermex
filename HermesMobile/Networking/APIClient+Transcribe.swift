import Foundation
import os

final class WebuiProfileSwitches: Sendable {
    private let counts = OSAllocatedUnfairLock<[URL: Int]>(initialState: [:])

    func record(on server: URL) {
        counts.withLock { $0[server, default: 0] += 1 }
    }

    func count(on server: URL) -> Int {
        counts.withLock { $0[server, default: 0] }
    }
}

extension APIClient {
    static let profileSwitches = WebuiProfileSwitches()

    @MainActor var dictationTranscriber: ComposerTranscriber {
        var switchesAtFirstUpload: Int?
        return { [baseURL] data, filename in
            let switches = Self.profileSwitches.count(on: baseURL)
            guard switchesAtFirstUpload ?? switches == switches else { throw BotFailure.stale }
            switchesAtFirstUpload = switches
            let reply = try await self.transcribeAudio(data: data, filename: filename)
            guard reply.transcript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return reply }
            return TranscribeResponse(ok: nil, transcript: reply.transcript, error: reply.error)
        }
    }

    func transcribeAudio(data: Data, filename: String) async throws -> TranscribeResponse {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.appendMultipart(fileField: "file", filename: filename, data: data, boundary: boundary)
        body.appendMultipartClosingBoundary(boundary)

        let (responseData, httpResponse) = try await sendMultipart(
            endpoint: .transcribe,
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            requireSuccess: false
        )
        if let decoded = try? decode(TranscribeResponse.self, from: responseData) {
            return decoded
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw APIError.http(
                statusCode: httpResponse.statusCode,
                body: String(data: responseData, encoding: .utf8)
            )
        }
        return try decode(TranscribeResponse.self, from: responseData)
    }
}
