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

    enum Test: Equatable {
        case running
        case finished(HermesMCPServer.TestResult)
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var tests: [HermesMCPServer.ID: Test] = [:]

    private let http: HermesConnection
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var selectionSerial = 0

    init(http: HermesConnection) { self.http = http }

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
        let selection = selectionSerial
        let result: HermesMCPServer.TestResult
        do {
            result = .init(try await http.once(.mcpServerTest(name: server.name, profile: profile)))
        } catch BotFailure.transport {
            result = .failed(String(localized: "The connection dropped before the host answered."))
        } catch {
            result = .failed(error.localizedDescription)
        }
        guard selection == selectionSerial else { return }
        tests[server.id] = .finished(result)
    }

    private func show(_ name: String) {
        selectionSerial += 1
        profile = name
        state = .loading
        tests = [:]
    }

    private func read() async {
        guard let profile else { return }
        readSerial += 1
        let serial = readSerial
        do {
            let reply = try await http.once(.mcpServersStatus(profile: profile))
            guard serial == readSerial else { return }
            state = .loaded((reply["servers"].list ?? []).compactMap(HermesMCPServer.init))
        } catch BotSettingFailure.rejected(-32601, _) {
            if serial == readSerial { state = .unsupported }
        } catch {
            if serial == readSerial, !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}
