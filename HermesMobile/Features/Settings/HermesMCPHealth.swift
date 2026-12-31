import Foundation
import Observation

@MainActor
@Observable
final class HermesMCPHealth {
    enum State: Equatable {
        case loading
        case loaded([HermesMCPServer])
        case failed(String)
        case unsupported
    }

    enum FailedSignIn: Equatable {
        case denied
        case failed(String?)
    }

    enum Test: Equatable {
        case running
        case finished(HermesMCPServer.TestResult)
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var tests: [HermesMCPServer.ID: Test] = [:]
    private(set) var signingIn: HermesMCPServer.ID?
    private(set) var failedSignIns: [HermesMCPServer.ID: FailedSignIn] = [:]
    private var signedIn: Set<HermesMCPServer.ID> = []
    private var foundByTest: Set<HermesMCPServer.ID> = []

    private let http: HermesConnection
    private let server: URL
    private let signIns: HermesMCPSignInMemory
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var currentTests: [HermesMCPServer.ID: UUID] = [:]
    @ObservationIgnored private var signInTask: Task<Void, Never>?

    init(http: HermesConnection, server: URL, signIns: HermesMCPSignInMemory = .shared) {
        self.http = http
        self.server = server
        self.signIns = signIns
    }

    func isSignedIn(_ server: HermesMCPServer) -> Bool { signedIn.contains(server.id) }

    func status(of server: HermesMCPServer) -> HermesMCPServer.Status {
        server.status == .needsSignIn && isSignedIn(server) ? .awaitingReconnect : server.status
    }

    func offersSignIn(_ server: HermesMCPServer) -> Bool {
        status(of: server) == .needsSignIn || (foundByTest.contains(server.id) && isUnchecked(server))
    }

    func appear() async {
        guard signingIn == nil else { return }
        guard case .loaded = state else { return await load() }
        await read(quietly: true)
    }

    func load() async {
        if case .failed = state { state = .loading }
        readSerial += 1
        let serial = readSerial
        do {
            let listed = try await http.profileNames()
            guard serial == readSerial else { return }
            profiles = listed.names
            if profile.map(listed.names.contains) != true { show(listed.initial) }
        } catch {
            if serial == readSerial, !Task.isCancelled { state = .failed(error.localizedDescription) }
            return
        }
        await read()
    }

    func select(_ name: String) async {
        guard name != profile else { return }
        show(name)
        await read()
    }

    func test(_ server: HermesMCPServer) async {
        guard let profile, tests[server.id] != .running else { return }
        tests[server.id] = .running
        let current = UUID()
        currentTests[server.id] = current
        let result: HermesMCPServer.TestResult
        var needsSignIn = false
        do {
            let reply = try await http.once(.mcpServerTest(name: server.name, profile: profile))
            result = .init(reply)
            needsSignIn = reply["ok"].flag != true && reply["oauth_needed"].flag == true
        } catch BotFailure.transport {
            result = .failed(String(localized: "No answer from the host."))
        } catch {
            result = .failed(error.localizedDescription)
        }
        guard currentTests[server.id] == current else { return }
        tests[server.id] = .finished(result)
        guard needsSignIn else { return }
        signIns.forget(target(server, profile: profile))
        signedIn.remove(server.id)
        if isUnchecked(server) { foundByTest.insert(server.id) }
    }

    func signIn(_ server: HermesMCPServer, presenter: HermesBrowserSignIn.Presenter) async {
        guard let profile, signingIn == nil else { return }
        signingIn = server.id
        failedSignIns[server.id] = nil
        tests[server.id] = nil
        currentTests[server.id] = nil
        let flow = HermesMCPSignIn(http: http, server: self.server, name: server.name, profile: profile, memory: signIns)
        let task = Task {
            let outcome = await flow.run(presenter)
            guard !Task.isCancelled else { return }
            signInTask = nil
            signingIn = nil
            switch outcome {
            case .closed: break
            case .denied: failedSignIns[server.id] = .denied
            case .failed(let message): failedSignIns[server.id] = .failed(message)
            case .signedIn:
                signedIn.insert(server.id)
                foundByTest.remove(server.id)
                await read(quietly: true)
            }
        }
        signInTask = task
        await task.value
    }

    func stopSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signingIn = nil
    }

    private func show(_ name: String) {
        stopSignIn()
        profile = name
        state = .loading
        tests = [:]
        currentTests = [:]
        failedSignIns = [:]
        signedIn = []
        foundByTest = []
    }

    private func isUnchecked(_ server: HermesMCPServer) -> Bool {
        server.status == .notChecked || server.status == .notStarted
    }

    private func target(_ server: HermesMCPServer, profile: String) -> HermesMCPSignInMemory.Target {
        .init(http.connection, profile: profile, name: server.name)
    }

    private func read(quietly: Bool = false) async {
        guard let profile else { return }
        readSerial += 1
        let serial = readSerial
        do {
            let reply = try await http.once(.mcpServersStatus(profile: profile))
            guard serial == readSerial, !quietly || signingIn == nil else { return }
            let servers = (reply["servers"].list ?? []).compactMap(HermesMCPServer.init)
            for server in servers where server.status == .connected {
                signIns.forget(target(server, profile: profile))
                failedSignIns[server.id] = nil
                foundByTest.remove(server.id)
            }
            signedIn = Set(servers.filter { signIns.remembers(target($0, profile: profile)) }.map(\.id))
            state = .loaded(servers)
        } catch BotSettingFailure.rejected(-32601, _) where !quietly {
            if serial == readSerial { state = .unsupported }
        } catch {
            if serial == readSerial, !quietly, !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}
