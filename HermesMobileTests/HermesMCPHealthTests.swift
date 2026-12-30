import XCTest
@testable import HermesMobile

@MainActor final class HermesMCPHealthTests: XCTestCase {
    private let record = BotConnection(id: UUID(), name: "Host", address: URL(string: "https://hermes.example")!,
                                       username: "user", password: "secret")

    func testEachServerShowsTheStateTheHostReports() async {
        let host = host(with: [
            row("files", "connected", ["tools": .number(16), "transport": .string("stdio")]),
            row("calendar", "failed", ["tools": .number(0)]),
            row("design-library", "connecting", ["needs_auth": .bool(true)]),
            row("old-wiki", "disabled", ["needs_auth": .bool(true)]),
            row("backups", "draining"),
            .object(["name": .string("bare")]),
            .object(["status": .string("connected")])
        ])
        let model = HermesMCPHealth(http: host.connection(record), server: record.address)

        await model.load()

        XCTAssertEqual(servers(of: model).map(\.name), ["files", "calendar", "design-library", "old-wiki", "backups", "bare"])
        XCTAssertEqual(servers(of: model).map(\.status),
                       [.connected, .failing, .needsSignIn, .disabled, .other("draining"), .notChecked])
        XCTAssertEqual(servers(of: model).map(\.tools), [16, nil, nil, nil, nil, nil])
    }

    func testATestShowsItsResultAndLeavesTheServersState() async throws {
        let host = host(with: [row("files", "failed"), row("calendar", "failed")])
        let model = HermesMCPHealth(http: host.connection(record), server: record.address)
        await model.load()
        let before = model.state

        host.next("mcp.servers.test", .init(result: passed(tools: 2)))
        await model.test(servers(of: model)[0])
        host.next("mcp.servers.test", .init(result: .object(["ok": .bool(false), "error": .string("No such file"), "tools": .array([])])))
        await model.test(servers(of: model)[1])

        XCTAssertEqual(model.tests, ["files": .finished(.passed(tools: 2)), "calendar": .finished(.failed("No such file"))])
        XCTAssertEqual(model.state, before)
    }

    func testATestEndingAfterAProfileSwitchIsDropped() async {
        let host = host(with: [row("files", "connected")])
        let model = HermesMCPHealth(http: host.connection(record), server: record.address)
        await model.load()
        host.always("mcp.servers.test", .init(result: passed(tools: 2)))
        host.withhold("mcp.servers.test")
        let sent = expectation(description: "the test reached the host")
        host.expect(sent, onNext: "mcp.servers.test")
        let test = Task { await model.test(servers(of: model)[0]) }
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertEqual(model.tests, ["files": .running])

        await model.select("dev")
        host.releaseWithheld("mcp.servers.test")
        await test.value

        XCTAssertEqual(model.tests, [:])
    }

    func testAStatusReadForAnEarlierProfileNeverReplacesTheOneShown() async {
        let host = host(with: [row("files", "connected")])
        let model = HermesMCPHealth(http: host.connection(record), server: record.address)
        await model.load()
        host.withhold("mcp.servers.status")
        let sent = expectation(description: "dev's read reached the host")
        host.expect(sent, onNext: "mcp.servers.status")
        let earlier = Task { await model.select("dev") }
        await fulfillment(of: [sent], timeout: 5)
        host.allow("mcp.servers.status")

        host.next("mcp.servers.status", .init(result: status([row("papers", "failed")])))
        await model.select("default")
        host.releaseWithheld("mcp.servers.status")
        await earlier.value

        XCTAssertEqual(servers(of: model).map(\.name), ["papers"])
    }

    func testAHostWithoutTheMethodIsRememberedForItsConnection() async {
        let host = host(with: [])
        host.always("mcp.servers.status", .init(error: -32601))
        let http = host.connection(record)
        let model = HermesMCPHealth(http: http, server: record.address)

        await model.load()

        XCTAssertEqual(model.state, .unsupported)
        XCTAssertFalse(http.reportsMCPHealth)
    }

    private func servers(of model: HermesMCPHealth) -> [HermesMCPServer] {
        if case .loaded(let servers) = model.state { return servers }
        return []
    }

    private func host(with rows: [BotJSON]) -> BotSocketHost {
        let host = BotSocketHost()
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("default"), "is_default": .bool(true)]), .object(["name": .string("dev")])
        ])])))
        host.always("mcp.servers.status", .init(result: status(rows)))
        return host
    }

    private func status(_ rows: [BotJSON]) -> BotJSON { .object(["servers": .array(rows)]) }

    private func row(_ name: String, _ status: String, _ extra: [String: BotJSON] = [:]) -> BotJSON {
        .object(["name": .string(name), "status": .string(status)].merging(extra) { $1 })
    }

    private func passed(tools: Int) -> BotJSON {
        .object(["ok": .bool(true), "tools": .array((0..<tools).map { .object(["name": .string("tool_\($0)")]) })])
    }
}
