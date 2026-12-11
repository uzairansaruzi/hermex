import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor final class HermesMediaFile {
    let asset: AVURLAsset
    private let loader: HermesRangeLoader
    private let request: URLRequest
    private let http: HermesConnection

    init(request: URLRequest, fileExtension: String, http: HermesConnection) {
        let typed = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = typed.isEmpty ? "mp4" : typed
        self.request = request
        self.http = http
        loader = HermesRangeLoader(request: request, http: http,
                                   contentType: UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier)
        asset = AVURLAsset(url: URL(string: "hermex-media://\(UUID().uuidString)/media.\(ext)")!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    }

    deinit { loader.cancelAll() }

    func download(name: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> QuickLookTemporaryFile {
        try await http.authorized(request, deadline: .transfer) { request, session in
            try await HermesFileDownload.file(session: session, request: request, name: name) { fraction in
                Task { @MainActor in progress(fraction) }
            }
        }
    }

    func cancel() { loader.cancelAll() }
}

struct HermesByteWindow: Equatable {
    let skip: Int64
    let total: Int64
    let isRanged: Bool

    init(status: Int, contentRange: String?, contentLength: Int64, requestedStart: Int64) throws {
        switch status {
        case 206:
            guard let contentRange, let total = Self.total(contentRange, startingAt: requestedStart) else {
                throw BotArtifactFailure.unavailable
            }
            self.init(skip: 0, total: total, isRanged: true)
        case 200:
            guard contentLength > requestedStart else { throw BotArtifactFailure.unavailable }
            self.init(skip: requestedStart, total: contentLength, isRanged: false)
        default:
            throw BotArtifactDownload.refusal(status: status, detail: nil)
        }
    }

    private init(skip: Int64, total: Int64, isRanged: Bool) {
        self.skip = skip
        self.total = total
        self.isRanged = isRanged
    }

    private static func total(_ header: String, startingAt start: Int64) -> Int64? {
        let parts = header.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { return nil }
        let span = parts[1].split(separator: "/", maxSplits: 1)
        guard span.count == 2, let first = span[0].split(separator: "-").first.flatMap({ Int64($0) }),
              first == start, let total = Int64(span[1]), total > start else { return nil }
        return total
    }
}

final class HermesRangeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "hermex.media-range")
    private let request: URLRequest
    private let http: HermesConnection
    private let contentType: String
    private let lock = NSLock()
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(request: URLRequest, http: HermesConnection, contentType: String) {
        self.request = request
        self.http = http
        self.contentType = contentType
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let load = Load(loadingRequest)
        let id = ObjectIdentifier(loadingRequest)
        var ranged = request
        ranged.setValue(load.rangeHeader, forHTTPHeaderField: "Range")
        let task = Task { [http, contentType, weak self] in
            do {
                try await http.authorized(ranged, deadline: .transfer) { request, session in
                    try await Self.serve(load, request: request, session: session, contentType: contentType)
                }
                load.finish(nil)
            } catch {
                load.finish(error)
            }
            self?.forget(id)
        }
        lock.withLock { loads[id] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.withLock { loads.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
    }

    func cancelAll() {
        let running = lock.withLock {
            defer { loads.removeAll() }
            return Array(loads.values)
        }
        running.forEach { $0.cancel() }
    }

    private func forget(_ id: ObjectIdentifier) {
        lock.withLock { _ = loads.removeValue(forKey: id) }
    }

    private static func serve(_ load: Load, request: URLRequest, session: URLSession, contentType: String) async throws {
        let (bytes, response) = try await session.bytes(for: request, delegate: BotArtifactRedirectGuard())
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw BotArtifactFailure.unavailable }
        let window = try HermesByteWindow(status: response.statusCode,
                                          contentRange: response.value(forHTTPHeaderField: "Content-Range"),
                                          contentLength: response.expectedContentLength, requestedStart: load.start)
        load.describe(window, contentType: contentType)
        guard var remaining = load.byteCount(of: window) else { return }
        var skip = window.skip
        let chunkSize = 64 * 1024
        var chunk = Data()
        chunk.reserveCapacity(chunkSize)
        for try await byte in bytes {
            if skip > 0 { skip -= 1; continue }
            chunk.append(byte)
            guard chunk.count == chunkSize || Int64(chunk.count) == remaining else { continue }
            try Task.checkCancellation()
            load.respond(chunk)
            remaining -= Int64(chunk.count)
            chunk.removeAll(keepingCapacity: true)
            if remaining == 0 { return }
        }
        try Task.checkCancellation()
        if !chunk.isEmpty { load.respond(chunk) }
    }

    private final class Load: @unchecked Sendable {
        private let request: AVAssetResourceLoadingRequest
        let start: Int64
        private let length: Int64?
        private let toEnd: Bool

        init(_ request: AVAssetResourceLoadingRequest) {
            self.request = request
            if let data = request.dataRequest {
                start = data.requestedOffset
                length = Int64(data.requestedLength)
                toEnd = data.requestsAllDataToEndOfResource
            } else {
                start = 0
                length = nil
                toEnd = false
            }
        }

        var rangeHeader: String {
            guard let length else { return "bytes=0-1" }
            return toEnd ? "bytes=\(start)-" : "bytes=\(start)-\(start + max(length, 1) - 1)"
        }

        func byteCount(of window: HermesByteWindow) -> Int64? {
            guard let length else { return nil }
            let end = toEnd ? window.total : min(window.total, start + length)
            return max(0, end - start)
        }

        func describe(_ window: HermesByteWindow, contentType: String) {
            guard let info = request.contentInformationRequest else { return }
            info.contentType = contentType
            info.contentLength = window.total
            info.isByteRangeAccessSupported = window.isRanged
        }

        func respond(_ data: Data) {
            guard !request.isCancelled else { return }
            request.dataRequest?.respond(with: data)
        }

        func finish(_ error: Error?) {
            guard !request.isCancelled, !request.isFinished else { return }
            if let error { request.finishLoading(with: error) } else { request.finishLoading() }
        }
    }
}
