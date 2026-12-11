import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor final class HermesMediaFile {
    let asset: AVURLAsset
    var onRefusal: ((any Error) -> Void)?
    private let loader: HermesRangeLoader
    private let request: URLRequest
    private let http: HermesConnection
    private let owner: @MainActor @Sendable () throws -> Void
    private var operations: [UUID: () -> Void] = [:]
    private var isEnded = false

    init(request: URLRequest, fileExtension: String, http: HermesConnection,
         owner: @escaping @MainActor @Sendable () throws -> Void) {
        let typed = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = typed.isEmpty ? "mp4" : typed
        self.request = request
        self.http = http
        self.owner = owner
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
        var probe = request
        probe.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (http, owner) = (http, owner)
        let ranged = try await run {
            try await http.authorized(probe, deadline: .transfer, validateDispatch: owner) { request, session in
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
                    let detail = [400, 403].contains(response.statusCode) ? await BotArtifactDownload.refusalDetail(bytes) : nil
                    throw BotArtifactDownload.refusal(status: response.statusCode, detail: detail)
                }
            }
        }
        try owner()
        return ranged
    }

    func download(name: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> QuickLookTemporaryFile {
        let (http, owner, request) = (http, owner, request)
        let file = try await run {
            try await http.authorized(request, deadline: .transfer, validateDispatch: owner) { request, session in
                try await HermesFileDownload.file(session: session, request: request, name: name) { fraction in
                    Task { @MainActor in progress(fraction) }
                }
            }
        }
        try owner()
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

    private func run<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard !isEnded else { throw BotFailure.stale }
        let task = Task { try await work() }
        let id = UUID()
        operations[id] = { task.cancel() }
        defer { operations[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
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

final class HermesRangeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "hermex.media-range")
    private let request: URLRequest
    private let http: HermesConnection
    private let owner: @MainActor @Sendable () throws -> Void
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

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let load = Load(loadingRequest, contentType: contentType)
        let id = ObjectIdentifier(loadingRequest)
        let token = UUID()
        var ranged = request
        ranged.setValue(load.rangeHeader, forHTTPHeaderField: "Range")
        let accepted = lock.withLock {
            guard !isClosed else { return false }
            let task = Task { [http, owner, weak self] in
                do {
                    try await http.authorized(ranged, deadline: .transfer, validateDispatch: owner) { request, session in
                        try await load.read(request, on: session)
                    }
                    load.finish(nil)
                } catch {
                    load.finish(error)
                    if !Task.isCancelled, !load.isCancelled, !(error is CancellationError), !(error is URLError) {
                        self?.refuse(error, id: id, token: token)
                    }
                }
                self?.forget(id, token: token)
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
        private let wantsData: Bool

        init(_ request: AVAssetResourceLoadingRequest, contentType: String) {
            self.request = request
            self.contentType = contentType
            if let data = request.dataRequest {
                start = data.requestedOffset
                length = data.requestsAllDataToEndOfResource ? nil : Int64(max(data.requestedLength, 1))
                wantsData = true
            } else {
                start = 0
                length = 2
                wantsData = false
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

        func accept(_ response: HTTPURLResponse) throws -> Int64? {
            guard response.statusCode == 206 else {
                throw response.statusCode == 200
                    ? BotArtifactFailure.unavailable
                    : BotArtifactDownload.refusal(status: response.statusCode, detail: nil)
            }
            let total = try HermesByteRange.total(of: response.value(forHTTPHeaderField: "Content-Range"),
                                                  start: start, length: length)
            if let info = request.contentInformationRequest {
                info.contentType = contentType
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard wantsData else { return nil }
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

    private final class Reader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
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
                let expected = try load.accept(response) ?? 0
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
                    let kept = detail + data.prefix(Self.detailLimit - detail.count)
                    body = .refusal(status: status, detail: kept)
                    return (Data(), kept.count < Self.detailLimit ? nil : .failure(Self.refusal(status, kept)))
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
                case let .refusal(status, detail): .failure(Self.refusal(status, detail))
                case let .media(remaining): remaining > 0 ? .failure(BotArtifactFailure.unavailable) : .success(())
                }
            }
            outcome.finish(completing: error, otherwise: ended)
        }

        private static let detailLimit = 1024

        private static func refusal(_ status: Int, _ detail: Data) -> Error {
            BotArtifactDownload.refusal(status: status, detail: BotArtifactDownload.refusalDetail(detail))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
