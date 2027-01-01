import XCTest
@testable import HermesMobile

@MainActor final class HermesDefaultModelTests: XCTestCase {
    private let server = URL(string: "https://hermes.example")!
    private let preferences = UserDefaults.ephemeral()

    override func setUp() {
        super.setUp()
        HermesProfilePreference.save("work", for: server, in: preferences)
    }

    override func tearDown() async throws {
        HermesHostFixture.reset()
    }

    func testPickingAModelPinsItOnTheSessionsSidesProfile() async {
        let (page, wire) = makePage()
        await page.load()
        XCTAssertEqual(page.profile, "work")
        XCTAssertEqual(page.current?.id, "work-model")

        let saved = await page.save(ModelCatalogOption(id: "new-model", displayName: "new-model", providerID: "openai"), owner: page.serial)

        XCTAssertTrue(saved)
        XCTAssertEqual(page.current?.id, "new-model")
        let params = wire.configures.last
        XCTAssertEqual(params?["name"], .string("work"))
        XCTAssertEqual(params?["model"], .string("new-model"))
        XCTAssertEqual(params?["provider"], .string("openai"))
    }

    func testAnExpensiveModelWritesOnlyAfterContinue() async {
        let (page, wire) = makePage()
        await page.load()
        let guarded = ModelCatalogOption(id: "guarded", displayName: "guarded", providerID: "openai")

        let first = await page.save(guarded, owner: page.serial)
        XCTAssertFalse(first)
        XCTAssertEqual(page.confirmation?.message, "Costs more")
        page.decline()
        XCTAssertEqual(page.current?.id, "work-model", "Cancel leaves the old model")

        let confirmed = await page.save(guarded, owner: page.serial, confirmed: true)
        XCTAssertTrue(confirmed)
        XCTAssertEqual(page.current?.id, "guarded")
        XCTAssertEqual(wire.configures.last?["confirm_expensive_model"], .bool(true))
    }

    func testAnotherProfileShowsItsModelAndLeavesTheSessionsPick() async {
        let (page, _) = makePage()
        await page.load()

        await page.select("research")

        XCTAssertEqual(page.current?.id, "research-model")
        XCTAssertEqual(preferences.string(forKey: HermesProfilePreference.key(for: server)), "work")
    }

    func testTheLiveModelListReplacesTheCachedOne() async {
        let (page, _) = makePage()
        await page.load()

        XCTAssertEqual(page.modelGroups.flatMap(\.models).map(\.id), ["live-model"])
    }

    func testLeavingThePageWhileItReconnectsSendsNoWrite() async {
        let (page, wire) = makePage()
        await page.load()
        wire.onDisconnect?(BotFailure.transport)
        let connecting = expectation(description: "reconnecting")
        wire.parked = ("connect", { connecting.fulfill() })

        let save = Task { await page.save(ModelCatalogOption(id: "new-model", displayName: "new-model", providerID: "openai"), owner: page.serial) }
        await fulfillment(of: [connecting])
        page.close()
        wire.release()
        let saved = await save.value

        XCTAssertFalse(saved)
        XCTAssertTrue(wire.configures.isEmpty)
    }

    func testASaveDuringAReloadIsRefusedSoTheOlderReadCannotHideIt() async {
        let (page, wire) = makePage()
        await page.load()
        let reading = expectation(description: "reading Profiles")
        wire.parked = ("profiles.list", { reading.fulfill() })

        let reload = Task { await page.load() }
        await fulfillment(of: [reading])
        let saved = await page.save(ModelCatalogOption(id: "new-model", displayName: "new-model", providerID: "openai"), owner: page.serial)
        wire.release()
        await reload.value

        XCTAssertFalse(saved)
        XCTAssertTrue(wire.configures.isEmpty)
    }

    func testAPickWhoseSaveStartsAfterThePageClosedSendsNoWrite() async {
        let (page, wire) = makePage()
        await page.load()

        let owner = page.serial
        page.close()
        let saved = await page.save(ModelCatalogOption(id: "new-model", displayName: "new-model", providerID: "openai"), owner: owner)

        XCTAssertFalse(saved)
        XCTAssertTrue(wire.configures.isEmpty)
    }

    func testModelListsThatBothFailShowALoadError() async {
        let (page, wire) = makePage()
        wire.failsModelOptions = true

        await page.load()

        guard case .failed = page.state else { return XCTFail("Expected a load error, got \(page.state)") }
    }

    func testReorderingFallbacksReturnsEveryEntryAsTheHostSavedIt() async {
        let host = RoutingHost(["fallback_providers": .array([Self.plain, Self.manual])])
        let routes = await loadedRoutes(host)

        routes.beginEditing()
        routes.move(from: [1], to: 0)
        await routes.finishEditing(owner: routes.serial)

        XCTAssertEqual(host.saved("work")["fallback_providers"], .array([Self.manual, Self.plain]))
        XCTAssertEqual(routes.fallbacks.map(\.model), ["trail-mapper", "primary-spare"])
        XCTAssertNil(routes.fallbackProblem)

        let sameNames = ModelCatalogOption(id: "trail-mapper", displayName: "trail-mapper", providerID: "custom")
        for _ in 1...2 { await routes.add(sameNames, owner: routes.serial) }
        let added = BotJSON.object(["provider": .string("custom"), "model": .string("trail-mapper")])
        XCTAssertEqual(host.saved("work")["fallback_providers"], .array([Self.manual, Self.plain, added]))
    }

    func testAListChangedElsewhereIsShownInsteadOfOverwritten() async {
        let host = RoutingHost(["fallback_providers": .array([Self.plain, Self.manual])])
        let routes = await loadedRoutes(host)
        routes.beginEditing()
        routes.remove(at: [0])
        host.change { $0["fallback_providers"] = .array([Self.manual, Self.plain]) }

        await routes.finishEditing(owner: routes.serial)

        XCTAssertEqual(host.saved("work")["fallback_providers"], .array([Self.manual, Self.plain]))
        XCTAssertEqual(routes.fallbacks.map(\.model), ["trail-mapper", "primary-spare"])
        XCTAssertNotNil(routes.fallbackProblem)
        XCTAssertFalse(routes.canRetry)
    }

    func testAnAcceptedSaveTheHostDroppedIsNotShownAsSaved() async {
        let host = RoutingHost(["fallback_providers": .array([Self.plain, Self.manual])])
        host.dropsWrites = true
        let routes = await loadedRoutes(host)
        routes.beginEditing()
        routes.remove(at: [0])

        await routes.finishEditing(owner: routes.serial)

        XCTAssertEqual(routes.fallbacks.map(\.model), ["primary-spare", "trail-mapper"])
        XCTAssertNotNil(routes.fallbackProblem)
        host.dropsWrites = false
        await routes.retry(owner: routes.serial)
        XCTAssertEqual(routes.fallbacks.map(\.model), ["trail-mapper"])
        XCTAssertNil(routes.fallbackProblem)
    }

    func testDelegatedChoicesStayApartOnTheHost() async {
        let host = RoutingHost(["delegation": .object(["max_iterations": .number(9), "future_field": .string("kept")])])
        let routes = await loadedRoutes(host)

        await routes.save(.delegatedModel(id: "small", provider: "openai"), owner: routes.serial)
        XCTAssertEqual(routes.routing?.delegation.model, "small")
        await routes.save(.inheritDelegatedModel, owner: routes.serial)
        XCTAssertEqual(routes.routing?.delegation.isSeparate, false)
        await routes.save(.delegatedFallbacks(off: true), owner: routes.serial)
        XCTAssertEqual(host.saved("work")["delegation"]?["fallback_providers"], .array([]))
        await routes.save(.delegatedFallbacks(off: false), owner: routes.serial)
        XCTAssertEqual(host.saved("work")["delegation"]?["fallback_providers"], .null)

        XCTAssertNil(routes.delegationProblem)
        XCTAssertEqual(host.saved("work")["delegation"]?["max_iterations"], .number(9))
        XCTAssertEqual(host.saved("work")["delegation"]?["future_field"], .string("kept"))
    }

    func testSettingsHermexCannotReturnSafelyAreReadOnly() {
        func entry(_ key: String, _ value: BotJSON) -> [String: BotJSON] {
            ["fallback_providers": .array([.object(["provider": .string("x"), "model": .string("y")].merging([key: value]) { $1 })])]
        }
        let locked: [[String: BotJSON]] = [
            entry("api_key", .string("literal")), entry("note", .string("«redacted:ab…yz»")), entry("note", .string("sk-…")),
            entry("note", .string("Bearer ab...wxyz")), entry("extra_headers", .object(["X-Custom": .string("literal")])),
            entry("base_url", .string("https://user:pass@demo.invalid")), entry("model", .string("https://user:pass@demo.invalid")),
            entry("model", .string("${DEMO_MODEL}")), entry("model", .null),
            ["fallback_model": .object(["provider": .string("x"), "model": .string("y")])]
        ]
        for config in locked {
            XCTAssertFalse(HermesModelRouting(saved: config, effective: RoutingHost.effective(config)).canEditFallbacks)
        }
        let plain = ["fallback_providers": BotJSON.array([Self.plain])]
        let pinned = RoutingHost.effective(["fallback_providers": .array([Self.manual])])
        XCTAssertFalse(HermesModelRouting(saved: plain, effective: pinned).canEditFallbacks)
        func running(_ key: String, _ value: String) -> HermesModelRouting {
            func config(_ row: BotJSON) -> [String: BotJSON] {
                let list = ["fallback_providers": BotJSON.array([row])]
                return list.merging(["delegation": .object(list)]) { $1 }
            }
            let row = BotJSON.object((Self.manual.fields ?? [:]).merging([key: .string(value)]) { $1 })
            return HermesModelRouting(saved: config(Self.manual), effective: RoutingHost.effective(config(row)))
        }
        let moved = running("base_url", "https://pinned.invalid/v1"), expandedKey = running("api_key", "opaque-value")
        XCTAssertFalse(moved.canEditFallbacks || moved.canEditDelegation)
        XCTAssertFalse(String(reflecting: moved).contains("pinned.invalid"))
        XCTAssertTrue(expandedKey.canEditFallbacks && expandedKey.canEditDelegation)
        XCTAssertFalse(String(reflecting: expandedKey).contains("opaque-value"))
        let complete = plain.merging(["delegation": .object([:]), "toolsets": .array([])]) { $1 }
        let nested = complete.merging(["delegation": .object(["max_iterations": .number(9)])]) { $1 }
        XCTAssertTrue(HermesModelRouting(saved: complete, effective: nested).canEditFallbacks)
        let changed = complete.merging(["toolsets": .array([.string("web")])]) { $1 }
        XCTAssertFalse(HermesModelRouting(saved: complete, effective: changed).canEditFallbacks)
        let expanded = RoutingHost.effective(plain)
        XCTAssertFalse(HermesModelRouting(saved: expanded, effective: expanded).canEditFallbacks)
        for delegation in Self.lockedDelegations {
            let config = ["delegation": delegation]
            XCTAssertFalse(HermesModelRouting(saved: config, effective: RoutingHost.effective(config)).canEditDelegation)
        }
    }

    func testANameThatMayHoldACredentialIsNeverShown() {
        let key = "gsk_Abcdefghijklmnop1234", expanded = "opaque-value"
        func config(_ name: String) -> [String: BotJSON] {
            let row = ["provider": BotJSON.string("x"), "model": .string(name)]
            return ["fallback_providers": .array([.object(row)]),
                    "delegation": .object(row.merging(["fallback_providers": .array([.object(row)])]) { $1 })]
        }
        for (saved, active) in [("${DEMO_MODEL}", expanded), ("pinned-by-an-administrator", expanded), (key, key)] {
            let routing = HermesModelRouting(saved: config(saved), effective: RoutingHost.effective(config(active)))
            XCTAssertFalse(String(reflecting: routing).contains(active))
            XCTAssertFalse(routing.canEditFallbacks || routing.canEditDelegation)
        }
    }

    func testAPickMadeForAnotherProfileIsNotSavedAfterThatProfileLoads() async {
        let host = RoutingHost(["fallback_providers": .array([Self.plain])], other: ["fallback_providers": .array([Self.manual])])
        let routes = await loadedRoutes(host)
        let stale = routes.serial
        let work = host.saved("work"), research = host.saved("research")

        await routes.load(owner: routes.begin("research"))
        await routes.add(ModelCatalogOption(id: "late", displayName: "late", providerID: "openai"), owner: stale)
        await routes.save(.delegatedFallbacks(off: true), owner: stale)
        routes.beginEditing()
        routes.remove(at: [0])
        await routes.finishEditing(owner: stale)

        XCTAssertTrue(routes.isEditing)
        XCTAssertEqual(routes.fallbacks, [])
        XCTAssertEqual(host.saved("work"), work)
        XCTAssertEqual(host.saved("research"), research)

        routes.close()
        await routes.finishEditing(owner: routes.serial)
        XCTAssertEqual(host.saved("research"), research)
    }

    func testChangingProfileBeforeASaveIsSentWritesToNeither() async {
        let host = RoutingHost(["fallback_providers": .array([Self.plain])], other: ["fallback_providers": .array([Self.manual])])
        let routes = await loadedRoutes(host)
        let work = host.saved("work"), research = host.saved("research")
        let reading = expectation(description: "reading before the write")
        reading.expectedFulfillmentCount = 2
        HermesHostFixture.onPark = { reading.fulfill() }
        host.parks = true

        let save = Task { await routes.save(.delegatedFallbacks(off: true), owner: routes.serial) }
        await fulfillment(of: [reading])
        host.parks = false
        _ = routes.begin("work")
        XCTAssertTrue(routes.isBusy, "The first save still blocks another one after coming back")
        await routes.load(owner: routes.begin("research"))
        HermesHostFixture.releaseParked(.json(200, .object([:])))
        await save.value

        XCTAssertEqual(host.saved("work"), work)
        XCTAssertEqual(host.saved("research"), research)
        XCTAssertEqual(routes.fallbacks.map(\.model), ["trail-mapper"])
        XCTAssertNil(routes.delegationProblem)
    }

    private static let lockedDelegations: [BotJSON] = [
        .string("unreadable"), .array([]), .object(["model": .object(["name": .string("x")])]),
        .object(["backend": .string("model_map")]), .object(["profile": .string("research")]),
        .object(["fallback_providers": .array([.string("loose")])]),
        .object(["request_overrides": .object(["extra_headers": .object(["X-Custom": .string("${DEMO_KEY}")])])]), .object(["base_url": .string("https://demo.invalid")])
    ]
    private static let plain = BotJSON.object(["provider": .string("openai"), "model": .string("primary-spare")])
    private static let manual = BotJSON.object(["provider": .string("custom"), "model": .string("trail-mapper"),
                                                "base_url": .string("https://demo.invalid/v1"), "api_key": .string("${DEMO_KEY}"),
                                                "future_field": .object(["enabled": .bool(true)])])

    private func loadedRoutes(_ host: RoutingHost) async -> HermesModelRoutes {
        let http = HermesConnection(connection: connection, configuration: HermesHostFixture.configuration(host.reply(to:)))
        let routes = HermesModelRoutes(client: HermesModelRoutingClient(http: http))
        await routes.load(owner: routes.begin("work"))
        return routes
    }

    private var connection: BotConnection {
        BotConnection(id: UUID(), name: "Mac", address: server, username: "u", password: "p", hermesVersion: nil)
    }

    private func makePage() -> (HermesDefaultModel, DefaultModelWire) {
        let wire = DefaultModelWire()
        let http = HermesConnection(connection: connection, configuration: HermesHostFixture.configuration(RoutingHost([:]).reply(to:)))
        return (HermesDefaultModel(connection: connection, server: server, preferences: preferences, http: http,
                                   makeWire: { _ in wire }), wire)
    }
}

@MainActor private final class DefaultModelWire: BotTestWire {
    private(set) var configures: [[String: BotJSON]] = []
    var parked: (method: String, reached: () -> Void)?
    var failsModelOptions = false

    override func connect() async throws { await wait(at: "connect") }

    private func wait(at method: String) async {
        guard let parked, parked.method == method else { return }
        self.parked = nil
        await hold(reached: parked.reached)
    }

    override func currentProfile() async throws -> String { "default" }

    override func call(_ call: HermesCall, validateDispatch: (() throws -> Void)?) async throws -> BotJSON {
        let params = try call.params()
        await wait(at: call.method)
        switch call.method {
        case "profiles.list":
            return .object(["profiles": .array(["default", "work", "research"].map { .object(["name": .string($0)]) })])
        case "profiles.describe":
            let name = params["name"]?.text ?? ""
            return .object(["name": .string(name),
                            "model": .object(["default": .string("\(name)-model"), "provider": .string("openai")])])
        case "model.options":
            if failsModelOptions { throw BotFailure.unsupported }
            let model = params["refresh"] == .bool(true) ? "live-model" : "cached-model"
            return .object(["providers": .array([.object(["slug": .string("openai"), "name": .string("OpenAI"),
                                                          "models": .array([.string(model)])])])])
        case "profiles.configure":
            try validateDispatch?()
            configures.append(params)
            if params["model"] == .string("guarded"), params["confirm_expensive_model"] != .bool(true) {
                return .object(["ok": .bool(true), "applied": .object([:]),
                                "confirm_required": .bool(true), "confirm_message": .string("Costs more")])
            }
            return .object(["ok": .bool(true), "applied": .object(["model": .bool(true)])])
        default: throw BotFailure.unsupported
        }
    }
}

private final class RoutingHost: @unchecked Sendable {
    private let lock = NSLock()
    private var configs: [String: [String: BotJSON]]
    private var drops = false
    private var holds = false

    init(_ work: [String: BotJSON], other: [String: BotJSON] = [:]) { configs = ["work": work, "research": other] }

    var dropsWrites: Bool {
        get { lock.withLock { drops } }
        set { lock.withLock { drops = newValue } }
    }
    var parks: Bool {
        get { lock.withLock { holds } }
        set { lock.withLock { holds = newValue } }
    }

    func saved(_ profile: String) -> [String: BotJSON] { lock.withLock { configs[profile] ?? [:] } }

    func change(_ edit: (inout [String: BotJSON]) -> Void) { lock.withLock { edit(&configs["work", default: [:]]) } }

    static func effective(_ saved: [String: BotJSON]) -> [String: BotJSON] {
        saved.merging(["fallback_providers": .array([]), "delegation": .object([:]), "toolsets": .array([])]) { value, _ in value }
    }

    func reply(to request: URLRequest) -> HermesHostFixture.Reply? {
        guard let url = request.url, url.path == "/api/config" else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let profile = query.first(where: { $0.name == "profile" })?.value else { return nil }
        return lock.withLock {
            if holds { return .park }
            let config = configs[profile] ?? [:]
            guard request.httpMethod == "PUT" else {
                let isSavedRead = query.contains { $0.name == "include_defaults" && $0.value == "false" }
                return .json(200, .object(isSavedRead ? config : Self.effective(config)))
            }
            let body = apiTestBodyData(from: request).flatMap { try? JSONDecoder().decode(BotJSON.self, from: $0) }
            if !drops {
                configs[profile] = config.merging(body?["config"].fields ?? [:]) { old, new in
                    guard let old = old.fields, let new = new.fields else { return new }
                    return .object(old.merging(new) { $1 })
                }
            }
            return .json(200, .object(["ok": .bool(true)]))
        }
    }
}
