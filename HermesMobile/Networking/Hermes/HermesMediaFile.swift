import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor final class HermesMediaFile {
    let asset: AVURLAsset
    var onRefusal: ((any Error) -> Void)?
    private let loader: HermesRangeLoader
    private var operations: [UUID: () -> Void] = [:]
    private var isEnded = false

    init(request: URLRequest, fileExtension: String, http: HermesConnection,
         owner: @escaping @MainActor @Sendable () throws -> Void) {
        let typed = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = typed.isEmpty ? "mp4" : typed
        loader = HermesRangeLoader(request: request, http: http, owner: owner,
                                   contentType: UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier)
        asset = AVURLAsset(url: URL(string: "hermex-media://\(UUID().uuidString)/media.\(ext)")!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        loader.onRefusal { [weak self] error in
            Task { @MainActor in self?.onRefusal?(error) }
        }
    }

    deinit { loader.cancelAll() }

    func servesRanges() async throws -> Bool {
        try await run(range: "bytes=0-1") { request, session in
            let (bytes, response) = try await session.bytes(for: request, delegate: BotArtifactRedirectGuard())
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw BotArtifactFailure.unavailable }
            switch response.statusCode {
            case 206:
                _ = try HermesByteRange.total(of: response.value(forHTTPHeaderField: "Content-Range"), start: 0, length: 2)
                return true
            case 200:
                return false
            default:
                throw await BotArtifactDownload.refusal(status: response.statusCode, bytes: bytes)
            }
        }
    }

    func download(name: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> QuickLookTemporaryFile {
        let file = try await run { request, session in
            try await HermesFileDownload.file(session: session, request: request, name: name) { fraction in
                Task { @MainActor in progress(fraction) }
            }
        }
        let size = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw BotArtifactFailure.unavailable }
        return file
    }

    func stopStreaming() { loader.cancelAll() }

    func end() {
        isEnded = true
        let running = operations.values
        operations.removeAll()
        running.forEach { $0() }
        loader.cancelAll()
        onRefusal?(BotFailure.stale)
    }

    private func run<Value: Sendable>(range: String? = nil,
                                      _ work: @escaping @Sendable (URLRequest, URLSession) async throws -> Value) async throws -> Value {
        guard !isEnded else { throw BotFailure.stale }
        let task = Task { [loader] in try await loader.authorized(range: range, work) }
        let id = UUID()
        operations[id] = { task.cancel() }
        defer { operations[id] = nil }
        do {
            let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try loader.owner()
            return value
        } catch {
            throw isEnded ? BotFailure.stale : error
        }
    }
}

enum HermesByteRange {
    static func total(of contentRange: String?, start: Int64, length: Int64?) throws -> Int64 {
        let parts = contentRange?.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1) ?? []
        let span = parts.count == 2 && parts[0].lowercased() == "bytes" ? parts[1].split(separator: "/", maxSplits: 1) : []
        let bounds = span.first?.split(separator: "-", maxSplits: 1) ?? []
        guard span.count == 2, bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]),
              let total = Int64(span[1]), first == start, first <= last, last < total,
              last >= (length.map { min(start + $0, total) } ?? total) - 1
        else { throw BotArtifactFailure.unavailable }
        return total
    }
}

private final class HermesRangeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "hermex.media-range")
    private let request: URLRequest
    private let http: HermesConnection
    let owner: @MainActor @Sendable () throws -> Void
    private let contentType: String
    private let lock = NSLock()
    private var loads: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]
    private var isClosed = false
    private var refusal: (@Sendable (any Error) -> Void)?

    init(request: URLRequest, http: HermesConnection, owner: @escaping @MainActor @Sendable () throws -> Void,
         contentType: String) {
        self.request = request
        self.http = http
        self.owner = owner
        self.contentType = contentType
    }

    func authorized<Value: Sendable>(range: String?,
                                     _ work: @Sendable (URLRequest, URLSession) async throws -> Value) async throws -> Value {
        var request = request
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        return try await http.authorized(request, deadline: .transfer, validateDispatch: owner, work)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let load = Load(loadingRequest, contentType: contentType)
        let id = ObjectIdentifier(loadingRequest)
        let token = UUID()
        let accepted = lock.withLock {
            guard !isClosed else { return false }
            let task = Task { [weak self] in
                guard let self else { return load.finish(CancellationError()) }
                defer { forget(id, token: token) }
                do {
                    try await authorized(range: load.rangeHeader) { try await load.read($0, on: $1) }
                    load.finish(nil)
                } catch {
                    load.finish(error)
                    if !Task.isCancelled, !load.isCancelled, !(error is CancellationError), !(error is URLError) {
                        refuse(error, id: id, token: token)
                    }
                }
            }
            loads[id] = (token, task)
            return true
        }
        if !accepted { load.finish(CancellationError()) }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.withLock { loads.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.task.cancel()
    }

    func cancelAll() {
        let running = lock.withLock {
            isClosed = true
            defer { loads.removeAll() }
            return loads.values.map(\.task)
        }
        running.forEach { $0.cancel() }
    }

    func onRefusal(_ report: @escaping @Sendable (any Error) -> Void) {
        lock.withLock { refusal = report }
    }

    private func refuse(_ error: any Error, id: ObjectIdentifier, token: UUID) {
        lock.withLock { !isClosed && loads[id]?.token == token ? refusal : nil }?(error)
    }

    private func forget(_ id: ObjectIdentifier, token: UUID) {
        lock.withLock {
            if loads[id]?.token == token { loads[id] = nil }
        }
    }

    private final class Load: @unchecked Sendable {
        private let request: AVAssetResourceLoadingRequest
        private let contentType: String
        private let start: Int64
        private let length: Int64?

        init(_ request: AVAssetResourceLoadingRequest, contentType: String) {
            self.request = request
            self.contentType = contentType
            if let data = request.dataRequest {
                start = data.requestedOffset
                length = data.requestsAllDataToEndOfResource ? nil : Int64(max(data.requestedLength, 1))
            } else {
                start = 0
                length = 2
            }
        }

        var rangeHeader: String {
            length.map { "bytes=\(start)-\(start + $0 - 1)" } ?? "bytes=\(start)-"
        }

        func read(_ urlRequest: URLRequest, on session: URLSession) async throws {
            let task = session.dataTask(with: urlRequest)
            let reader = Reader(load: self)
            task.delegate = reader
            try await reader.outcome.wait(for: task)
        }

        func accept(_ response: HTTPURLResponse) throws -> Int64 {
            guard response.statusCode == 206 else { throw BotArtifactDownload.refusal(status: response.statusCode) }
            let total = try HermesByteRange.total(of: response.value(forHTTPHeaderField: "Content-Range"),
                                                  start: start, length: length)
            if let info = request.contentInformationRequest {
                info.contentType = contentType
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard request.dataRequest != nil else { return 0 }
            return (length.map { min(start + $0, total) } ?? total) - start
        }

        var isCancelled: Bool { request.isCancelled }

        func respond(_ data: Data) {
            guard !request.isCancelled else { return }
            request.dataRequest?.respond(with: data)
        }

        func finish(_ error: Error?) {
            guard !request.isCancelled, !request.isFinished else { return }
            if let error { request.finishLoading(with: error) } else { request.finishLoading() }
        }
    }

    private final class Reader: BotArtifactRedirectGuard, URLSessionDataDelegate, @unchecked Sendable {
        private enum Body {
            case media(remaining: Int64)
            case refusal(status: Int, detail: Data)
        }

        let outcome = HermesTaskOutcome<Void>()
        private let load: Load
        private let lock = NSLock()
        private var body = Body.media(remaining: 0)

        init(load: Load) { self.load = load }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard let response = response as? HTTPURLResponse else { throw BotArtifactFailure.unavailable }
                if [400, 403].contains(response.statusCode) {
                    lock.withLock { body = .refusal(status: response.statusCode, detail: Data()) }
                    return completionHandler(.allow)
                }
                let expected = try load.accept(response)
                lock.withLock { body = .media(remaining: expected) }
                if expected == 0 { outcome.finish(.success(())) }
                completionHandler(expected > 0 ? .allow : .cancel)
            } catch {
                outcome.finish(.failure(error))
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let (slice, ended) = lock.withLock { () -> (Data, Result<Void, Error>?) in
                switch body {
                case let .refusal(status, detail):
                    let kept = detail + data.prefix(BotArtifactDownload.detailLimit - detail.count)
                    body = .refusal(status: status, detail: kept)
                    guard kept.count == BotArtifactDownload.detailLimit else { return (Data(), nil) }
                    return (Data(), .failure(BotArtifactDownload.refusal(status: status, body: kept)))
                case let .media(remaining):
                    let slice = data.prefix(Int(min(remaining, Int64(data.count))))
                    body = .media(remaining: remaining - Int64(slice.count))
                    return (Data(slice), remaining == Int64(slice.count) ? .success(()) : nil)
                }
            }
            if !slice.isEmpty { load.respond(slice) }
            if let ended {
                outcome.finish(ended)
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let ended: Result<Void, Error> = lock.withLock {
                switch body {
                case let .refusal(status, detail): .failure(BotArtifactDownload.refusal(status: status, body: detail))
                case let .media(remaining): remaining > 0 ? .failure(BotArtifactFailure.unavailable) : .success(())
                }
            }
            outcome.finish(completing: error, otherwise: ended)
        }
    }
}
