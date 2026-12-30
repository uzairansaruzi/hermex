import XCTest
@testable import HermesMobile

@MainActor
final class AuthManagerStateTests: XCTestCase {
    private struct PreconditionFailure: Error {}

    private static let sessionExpiredMessage = "Your session expired. Sign in again."

    nonisolated override func setUp() {
        super.setUp()
        Self.clearSharedCookies()
    }

    nonisolated override func tearDown() {
        Self.clearSharedCookies()
        super.tearDown()
    }

    private nonisolated static func clearSharedCookies() {
        HTTPCookieStorage.shared.cookies?.forEach {
            HTTPCookieStorage.shared.deleteCookie($0)
        }
    }

    func testRemovalCompletesWhenServerLogoutFails() async throws {
        let keychain = InMemoryKeychainStore()
        let client = MockAuthAPIClient(
            authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false),
            logoutBehavior: .fail(APIError.network(underlying: URLError(.notConnectedToInternet)))
        )
        let manager = try await makeLoggedInManager(
            keychain: keychain,
            serverURLString: "https://example.test",
            client: client
        )

        await manager.removeServer(try XCTUnwrap(manager.activeServer))

        XCTAssertEqual(manager.state, .unconfigured)
        XCTAssertNil(keychain.savedValues[.serverURL])
        XCTAssertEqual(client.logoutCallCount, 1)
    }

    func testRemovalCompletesWhenServerLogoutHangs() async throws {
        let keychain = InMemoryKeychainStore()
        let client = MockAuthAPIClient(
            authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false),
            logoutBehavior: .hang
        )
        let manager = try await makeLoggedInManager(
            keychain: keychain,
            serverURLString: "https://example.test",
            client: client,
            logoutTimeout: .milliseconds(50)
        )

        await manager.removeServer(try XCTUnwrap(manager.activeServer))

        XCTAssertEqual(manager.state, .unconfigured)
        XCTAssertNil(keychain.savedValues[.serverURL])
        XCTAssertEqual(client.logoutCallCount, 1)
    }

    func testRemovalClearsOnlyTheActiveServersCookies() async throws {
        let keychain = InMemoryKeychainStore()
        let serverA = try XCTUnwrap(URL(string: "https://a.test"))
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))
        let manager = try await makeLoggedInManager(keychain: keychain, serverURLString: "https://a.test")
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverA, value: "a-cookie"))
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverB, value: "b-cookie"))

        await manager.removeServer(try XCTUnwrap(manager.activeServer))

        XCTAssertTrue(HTTPCookieStorage.shared.cookies(for: serverA)?.isEmpty ?? true)
        XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: serverB)?.map(\.value), ["b-cookie"])
    }

    func testAnExpiredSessionSignsOutOnlyItsOwnServer() async throws {
        let keychain = InMemoryKeychainStore()
        let serverA = try XCTUnwrap(URL(string: "https://a.test"))
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))
        let manager = try await makeLoggedInManager(keychain: keychain, serverURLString: "https://a.test")
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverA, value: "a-cookie"))
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverB, value: "b-cookie"))

        manager.webuiSessionExpired(server: serverB)
        XCTAssertEqual(manager.state, .loggedIn(server: serverA))
        XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: serverB)?.map(\.value), ["b-cookie"])

        manager.webuiSessionExpired(server: serverA)

        XCTAssertEqual(manager.state, .loggedOut(server: serverA))
        XCTAssertEqual(keychain.savedValues[.serverURL], serverA.absoluteString)
        XCTAssertEqual(manager.lastErrorMessage, Self.sessionExpiredMessage)
        XCTAssertTrue(HTTPCookieStorage.shared.cookies(for: serverA)?.isEmpty ?? true)
        XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: serverB)?.map(\.value), ["b-cookie"])
    }

    func testRemovalLeavesOtherServerHeadersAndRegistryIntact() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory()
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))
        registry.activate(url: serverB)
        let bHeaders = try XCTUnwrap([CustomHeader(name: "X-B", value: "b-token")].encodedForStorage())
        try keychain.save(bHeaders, forKey: .customHeaders, scope: "https://b.test")

        let client = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false))
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { _, _ in client },
            headerStore: CustomHeaderStore(),
            serverRegistry: registry
        )
        await manager.configure(
            serverURLString: "https://a.test",
            password: "",
            customHeaders: [CustomHeader(name: "X-A", value: "a-token")]
        )
        XCTAssertNotNil(keychain.scopedValue(.customHeaders, scope: "https://a.test"))

        await manager.removeServer(try XCTUnwrap(manager.activeServer))

        XCTAssertNil(keychain.scopedValue(.customHeaders, scope: "https://a.test"))
        XCTAssertNotNil(keychain.scopedValue(.customHeaders, scope: "https://b.test"))
        XCTAssertEqual(registry.servers.map(\.id), ["https://b.test"])
    }

    func testSwitchActiveServerMakesItActiveAndOptimisticallyLoggedIn() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let (manager, _, bAccount) = try await makeTwoServerManager(keychain: keychain, registry: registry)
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))

        manager.switchActiveServer(to: bAccount)

        XCTAssertEqual(manager.state, .loggedIn(server: serverB))
        XCTAssertEqual(keychain.savedValues[.serverURL], "https://b.test")
        XCTAssertEqual(registry.activeServerID, "https://b.test")
        XCTAssertEqual(manager.activeServerID, "https://b.test")
    }

    func testRemoveActiveServerAutoSwitchesToRemaining() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let (manager, aAccount, _) = try await makeTwoServerManager(keychain: keychain, registry: registry)
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))

        await manager.removeServer(aAccount)

        XCTAssertEqual(manager.state, .loggedIn(server: serverB))
        XCTAssertEqual(registry.servers.map(\.id), ["https://b.test"])
        XCTAssertEqual(keychain.savedValues[.serverURL], "https://b.test")
    }

    func testRemoveNonActiveServerClearsOnlyItsCookiesAndKeepsTheActiveOne() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let (manager, _, bAccount) = try await makeTwoServerManager(keychain: keychain, registry: registry)
        let serverA = try XCTUnwrap(URL(string: "https://a.test"))
        let serverB = try XCTUnwrap(URL(string: "https://b.test"))
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverA, value: "a-cookie"))
        HTTPCookieStorage.shared.setCookie(try makeSessionCookie(for: serverB, value: "b-cookie"))

        await manager.removeServer(bAccount)

        XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: serverA)?.map(\.value), ["a-cookie"])
        XCTAssertTrue(HTTPCookieStorage.shared.cookies(for: serverB)?.isEmpty ?? true)
        XCTAssertEqual(manager.state, .loggedIn(server: serverA))
        XCTAssertEqual(registry.servers.map(\.id), ["https://a.test"])
        XCTAssertEqual(keychain.savedValues[.serverURL], "https://a.test")
    }

    func testServerAndBotCredentialChangesRetireTheSharedBotConnectionAtOnce() async throws {
        let serverA = try XCTUnwrap(URL(string: "https://a.test"))
        let saved = BotConnection(id: UUID(), name: "Host", address: try XCTUnwrap(URL(string: "https://hermes.example")),
                                  username: "u", password: "p", headers: [CustomHeader(name: "X-Access", value: "token")])
        var renamed = saved
        renamed.name = "Renamed"
        renamed.installID = String(repeating: "a", count: 32)
        var rotated = saved
        rotated.password = "rotated"
        var reheadered = saved
        reheadered.headers = [CustomHeader(name: "X-Access", value: "rotated")]
        var headerless = saved
        headerless.headers = nil
        let changes: [(String, Bool, (AuthManager, ServerAccount, ServerAccount, BotConnectionStore) async throws -> Void)] = [
            ("server switch", true, { manager, _, b, _ in manager.switchActiveServer(to: b) }),
            ("server removal", true, { manager, a, _, _ in await manager.removeServer(a) }),
            ("replaced credentials", true, { _, _, _, store in try store.save(rotated, server: serverA) }),
            ("removed credentials", true, { _, _, _, store in try store.remove(server: serverA) }),
            ("changed headers", true, { _, _, _, store in try store.save(reheadered, server: serverA) }),
            ("removed headers", true, { _, _, _, store in try store.save(headerless, server: serverA) }),
            ("rename and install id backfill, same headers", false, { _, _, _, store in try store.save(renamed, server: serverA) })
        ]
        for (change, retires, apply) in changes {
            let keychain = InMemoryKeychainStore()
            let (manager, aAccount, bAccount) = try await makeTwoServerManager(keychain: keychain,
                                                                               registry: ServerRegistry.inMemory(keychain: keychain))
            let store = BotConnectionStore(keychain: keychain)
            try store.save(saved, server: serverA)
            let shared = HermesConnections.shared.connection(for: saved, server: serverA)
            try await apply(manager, aAccount, bAccount, store)
            XCTAssertEqual(shared.isRetired, retires, change)
        }
    }

    func testServerRemovalClearsOnlyItsUnreadMarks() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let (manager, aAccount, bAccount) = try await makeTwoServerManager(keychain: keychain, registry: registry)
        let first = try XCTUnwrap(URL(string: "https://a.test"))
        let second = try XCTUnwrap(URL(string: "https://b.test"))
        let store = SessionUnreadStore()
        defer {
            store.remove(for: first)
            store.remove(for: second)
        }
        store.save(["same": 100], for: first)
        store.save(["same": 200], for: second)

        await manager.removeServer(aAccount)
        XCTAssertTrue(store.load(for: first).isEmpty)
        XCTAssertEqual(store.load(for: second), ["same": 200])

        await manager.removeServer(bAccount)
        XCTAssertTrue(store.load(for: second).isEmpty)
    }

    func testServerRemovalClearsOnlyItsModelLists() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let (manager, _, bAccount) = try await makeTwoServerManager(keychain: keychain, registry: registry)
        let first = try XCTUnwrap(URL(string: "https://a.test"))
        let second = try XCTUnwrap(URL(string: "https://b.test"))
        let option = ModelCatalogOption(id: "gpt", displayName: "GPT", providerID: "openai")
        defer {
            for server in [first, second] {
                ModelFavoritesStore.remove(for: server)
                ModelRecentsStore.remove(for: server)
                ModelPresetStore.remove(for: server)
            }
        }
        for server in [first, second] {
            ModelFavoritesStore(server: server).toggleFavorite(for: option)
            ModelRecentsStore(server: server).recordRecent(option)
            ModelPresetStore(server: server).record(effort: "high", for: option.favoriteKey)
        }

        await manager.removeServer(bAccount)

        XCTAssertEqual(ModelFavoritesStore(server: second).favoriteKeys, [])
        XCTAssertEqual(ModelRecentsStore(server: second).recentKeys, [])
        XCTAssertNil(ModelPresetStore(server: second).preset(for: option.favoriteKey))
        XCTAssertEqual(ModelFavoritesStore(server: first).favoriteKeys, [option.favoriteKey])
        XCTAssertEqual(ModelRecentsStore(server: first).recentKeys, [option.favoriteKey])
        XCTAssertEqual(ModelPresetStore(server: first).preset(for: option.favoriteKey)?.effort, "high")
    }

    func testServerRemovalClearsOnlyItsPreferencesCacheAndDrafts() async throws {
        let removed = try XCTUnwrap(URL(string: "https://h.test"))
        let kept = try ["https://h.test:8443", "https://h.test/hermes"].map { try XCTUnwrap(URL(string: $0)) }
        for active in [true, false] {
            let keychain = InMemoryKeychainStore()
            let registry = ServerRegistry.inMemory(keychain: keychain)
            let preferences = UserDefaults.ephemeral()
            for server in kept { registry.activate(url: server, kind: .hermes) }
            let account = registry.activate(url: removed, kind: .hermes)
            let current = active ? removed : kept[0]
            registry.setActive(id: current.absoluteString)
            try keychain.save(current.absoluteString, forKey: .serverURL)
            let manager = AuthManager(keychain: keychain, serverRegistry: registry, preferences: preferences,
                                      forgetPush: { _ in })
            var cleared: [URL] = []
            manager.clearCache = { cleared.append($0) }
            func keys(_ server: URL) -> [String] {
                [KanbanBoardPreference.key(for: server), SessionNavigationPersistence.key(for: server),
                 SessionRowDisplaySettings.showCliSessionsKey(for: server),
                 SessionRowDisplaySettings.showClaudeCodeSessionsKey(for: server)]
            }
            func folders(_ server: URL) -> FileTreeExpansionStore {
                FileTreeExpansionStore(scope: "\(server.absoluteString)|hermes|default|s1|/w", defaults: preferences)
            }
            for server in kept + [removed] {
                keys(server).forEach { preferences.set("x", forKey: $0) }
                folders(server).save(["docs"])
                ChatDraftStore.shared.setDraft("unsent", for: .session(server: server, sessionID: "s1"))
            }

            await manager.removeServer(account)

            XCTAssertEqual(cleared, [removed])
            XCTAssertEqual(keys(removed).filter { preferences.object(forKey: $0) != nil }, [])
            XCTAssertNil(folders(removed).load())
            let gone = await ChatDraftStore.shared.draft(for: .session(server: removed, sessionID: "s1"))
            XCTAssertNil(gone)
            for server in kept {
                XCTAssertEqual(keys(server).filter { preferences.object(forKey: $0) == nil }, [])
                XCTAssertEqual(folders(server).load(), ["docs"])
                let draft = await ChatDraftStore.shared.draft(for: .session(server: server, sessionID: "s1"))
                XCTAssertEqual(draft?.text, "unsent")
                await ChatDraftStore.shared.discardDrafts(for: server)
            }
        }
    }

    func testAddServerRejectsAnAlreadyConfiguredURL() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { _, _ in MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false)) },
            serverRegistry: registry
        )
        await manager.configure(serverURLString: "https://a.test", password: "")

        let outcome = await manager.addServer(serverURLString: "https://a.test", password: "")

        XCTAssertEqual(outcome, .failed(serverAnswered: false))
        XCTAssertEqual(manager.lastErrorMessage, "This server is already configured.")
        XCTAssertEqual(manager.servers.map(\.id), ["https://a.test"])
        XCTAssertEqual(manager.state, .loggedIn(server: try XCTUnwrap(URL(string: "https://a.test"))))
    }

    func testAddServerFailureKeepsActiveServerAndItsHeaders() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let clientA = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false))
        let clientB = MockAuthAPIClient(
            authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false),
            loginResponse: LoginResponse(ok: false)
        )
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { url, _ in url.absoluteString.contains("a.test") ? clientA : clientB },
            headerStore: CustomHeaderStore(),
            serverRegistry: registry
        )
        await manager.configure(
            serverURLString: "https://a.test",
            password: "secret",
            customHeaders: [CustomHeader(name: "X-A", value: "a-token")]
        )
        XCTAssertEqual(manager.state, .loggedIn(server: try XCTUnwrap(URL(string: "https://a.test"))))

        let outcome = await manager.addServer(
            serverURLString: "https://b.test",
            password: "wrong",
            customHeaders: [CustomHeader(name: "X-B", value: "b-token")]
        )

        XCTAssertEqual(outcome, .failed(serverAnswered: true))
        XCTAssertEqual(manager.state, .loggedIn(server: try XCTUnwrap(URL(string: "https://a.test"))))
        XCTAssertEqual(manager.servers.map(\.id), ["https://a.test"])
        XCTAssertEqual(manager.currentCustomHeaders.map(\.name), ["X-A"])
        XCTAssertEqual(manager.currentCustomHeaders.map(\.value), ["a-token"])
    }

    private func makeTwoServerManager(
        keychain: InMemoryKeychainStore,
        registry: ServerRegistry
    ) async throws -> (AuthManager, ServerAccount, ServerAccount) {
        registry.activate(url: try XCTUnwrap(URL(string: "https://b.test")))
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { _, _ in MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false)) },
            serverRegistry: registry
        )
        await manager.configure(serverURLString: "https://a.test", password: "")

        guard case .loggedIn = manager.state else {
            XCTFail("Expected loggedIn after configure, got \(manager.state)")
            throw PreconditionFailure()
        }

        let aAccount = try XCTUnwrap(registry.servers.first { $0.id == "https://a.test" })
        let bAccount = try XCTUnwrap(registry.servers.first { $0.id == "https://b.test" })
        return (manager, aAccount, bAccount)
    }

    private let hermesServer = URL(string: "https://hermes.example")!
    private let webuiServer = URL(string: "https://a.test")!

    func testAddingOrSwitchingServersHandsBackTheDepartingServersScreens() async throws {
        let manager = try await makeHermesManager()
        var handedBack: [URL] = []
        manager.handBackScreenHolds = { handedBack.append($0) }
        let next = URL(string: "https://next.test")!
        XCTAssertTrue(manager.addHermesServer(BotConnection(id: UUID(), name: "Next", address: next, username: "me",
                                                            password: "secret", hermesVersion: "0.21.5")))
        XCTAssertEqual(handedBack, [hermesServer])

        let account = try XCTUnwrap(manager.servers.first { $0.id == hermesServer.absoluteString })
        manager.switchActiveServer(to: account)
        XCTAssertEqual(handedBack, [hermesServer, next])
    }

    private func hermesRecord(password: String = "secret") -> BotConnection {
        BotConnection(id: UUID(), name: "Studio", address: hermesServer, username: "me", password: password,
                      hermesVersion: "0.21.5")
    }

    private func makeHermesManager(
        keychain: InMemoryKeychainStore = InMemoryKeychainStore(),
        registry: ServerRegistry? = nil,
        connections: HermesConnections? = nil,
        headerStore: CustomHeaderStore = CustomHeaderStore(),
        preferences: UserDefaults = .ephemeral(),
        forgetPush: @escaping @MainActor (URL) async -> Void = { _ in }
    ) async throws -> AuthManager {
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { _, _ in MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false)) },
            headerStore: headerStore,
            serverRegistry: registry ?? ServerRegistry.inMemory(keychain: keychain),
            hermesConnections: connections ?? HermesConnections(),
            preferences: preferences,
            forgetPush: forgetPush
        )
        await manager.configure(
            serverURLString: webuiServer.absoluteString, password: "",
            customHeaders: [CustomHeader(name: "X-Webui", value: "token")]
        )
        guard manager.addHermesServer(hermesRecord()) else {
            XCTFail("Expected the Hermes server to be added: \(manager.lastErrorMessage ?? "gate off")")
            throw PreconditionFailure()
        }
        return manager
    }

    func testAHermesServerCannotTakeAnAddressAlreadyInTheRegistry() async throws {
        let manager = try await makeHermesManager()

        for address in [webuiServer, hermesServer] {
            let duplicate = BotConnection(id: UUID(), name: "Again", address: address, username: "me", password: "secret")
            XCTAssertFalse(manager.addHermesServer(duplicate), address.absoluteString)
            XCTAssertEqual(manager.lastErrorMessage, "This server is already configured.")
        }
        XCTAssertEqual(manager.servers.map(\.id), [webuiServer.absoluteString, hermesServer.absoluteString])

        await manager.configure(serverURLString: hermesServer.absoluteString, password: "")
        XCTAssertEqual(manager.kind(of: hermesServer), .hermes)
        XCTAssertEqual(manager.lastErrorMessage, "This server is already configured.")
    }

    func testAHermesServerRestoresSignedInOnlyWhileItsRecordExists() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        _ = try await makeHermesManager(keychain: keychain, registry: registry)

        let relaunched = AuthManager(keychain: keychain, headerStore: CustomHeaderStore(), serverRegistry: registry,
                                     hermesConnections: HermesConnections())
        XCTAssertEqual(relaunched.state, .loggedIn(server: hermesServer))

        try BotConnectionStore(keychain: keychain).remove(server: hermesServer)
        let withoutRecord = AuthManager(keychain: keychain, headerStore: CustomHeaderStore(), serverRegistry: registry,
                                        hermesConnections: HermesConnections())
        XCTAssertEqual(withoutRecord.state, .loggedOut(server: hermesServer))
    }

    func testOnlyAHermesServersRefusedLoginSignsItOut() async throws {
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { request in
            request.url?.path == "/auth/password-login" ? .json(401, .object(["error": .string("invalid_credentials")])) : nil
        } })
        let keychain = InMemoryKeychainStore()
        let manager = try await makeHermesManager(keychain: keychain, connections: connections)
        let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))

        do { try await connections.connection(for: saved, server: hermesServer).signIn(); XCTFail("The login was refused") } catch {}

        XCTAssertEqual(manager.state, .loggedOut(server: hermesServer))
        XCTAssertEqual(manager.lastErrorMessage, "Hermes didn't accept the username or password.")
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 1)

        try BotConnectionStore(keychain: keychain).save(hermesRecord(password: "changed"), server: hermesServer)
        manager.hermesSignInSaved(server: hermesServer)
        XCTAssertEqual(manager.state, .loggedIn(server: hermesServer))
        XCTAssertNil(manager.lastErrorMessage)

        let webui = try XCTUnwrap(manager.servers.first { $0.id == webuiServer.absoluteString })
        manager.switchActiveServer(to: webui)
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "secret")
        do { try await connections.connection(for: side, server: webuiServer).signIn(); XCTFail("The login was refused") } catch {}
        XCTAssertEqual(manager.state, .loggedIn(server: webuiServer))
    }

    func testASignInRecordsTheGatewayAndReleaseOnlyOnTheHermesServer() async throws {
        var statuses = 0
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/status" else { return nil }
            statuses += 1
            guard statuses == 1 else { return nil }
            return .json(200, .object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]),
                                       "version": .string("0.21.6")]))
        } })
        let keychain = InMemoryKeychainStore()
        let manager = try await makeHermesManager(keychain: keychain, connections: connections)
        let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))

        try await connections.connection(for: saved, server: hermesServer).signIn()
        XCTAssertEqual(manager.activeServer?.hermesGateway, .webapp)
        XCTAssertEqual(manager.activeServer?.serverVersion, "0.21.6")
        XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: hermesServer)?.hermesVersion, "0.21.6")

        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "secret")
        try await connections.connection(for: side, server: webuiServer).signIn()
        let webui = try XCTUnwrap(manager.servers.first { $0.id == webuiServer.absoluteString })
        XCTAssertNil(webui.hermesGateway)
        XCTAssertNil(webui.serverVersion)
    }

    func testAReconnectRecordsAnUpgradedReleaseWithoutSigningInAgain() async throws {
        var release: String? = "0.21.6"
        var install = "install"
        let connections = HermesConnections(configuration: { HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/status" else { return nil }
            var status: [String: BotJSON] = ["auth_required": .bool(true), "auth_providers": .array([.string("basic")]),
                                             "install_id": .string(install)]
            if let release { status["version"] = .string(release) }
            return .json(200, .object(status))
        } })
        let keychain = InMemoryKeychainStore()
        let manager = try await makeHermesManager(keychain: keychain, connections: connections)
        let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))
        let http = connections.connection(for: saved, server: hermesServer)
        try await http.signIn()

        for reported in ["0.21.7", nil] {
            HermesHostFixture.script { release = reported }
            http.noteSocketDropped()
            try await http.signIn()
            XCTAssertEqual(manager.activeServer?.serverVersion, "0.21.7")
            XCTAssertEqual(http.serverVersion, "0.21.7")
        }

        HermesHostFixture.script { release = "0.21.8"; install = "replacement" }
        http.noteSocketDropped()
        await XCTAssertThrowsErrorAsync(try await http.signIn(), BotFailure.differentHost)
        XCTAssertEqual(manager.activeServer?.serverVersion, "0.21.7")
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 1)
    }

    func testWebuiAndHermesSignOutsStayWithTheirOwnServer() async throws {
        let manager = try await makeHermesManager()

        manager.webuiSessionExpired(server: webuiServer)
        manager.webuiSessionExpired(server: hermesServer)
        XCTAssertEqual(manager.state, .loggedIn(server: hermesServer))
        XCTAssertNil(manager.lastErrorMessage)

        let webui = try XCTUnwrap(manager.servers.first { $0.id == webuiServer.absoluteString })
        manager.switchActiveServer(to: webui)
        manager.hermesSignInRejected(server: hermesServer)
        XCTAssertEqual(manager.state, .loggedIn(server: webuiServer))
        manager.webuiSessionExpired(server: webuiServer)
        XCTAssertEqual(manager.state, .loggedOut(server: webuiServer))
    }

    func testSigningOutOfAHermesServerDeletesOnlyItsSignInAndShowsItsForm() async throws {
        let keychain = InMemoryKeychainStore()
        let preferences = UserDefaults.ephemeral()
        var forgottenPush: [URL] = []
        let manager = try await makeHermesManager(keychain: keychain, preferences: preferences,
                                                  forgetPush: { forgottenPush.append($0) })
        HermesProfilePreference.save("work", for: hermesServer, in: preferences)
        HermesProfilePreference.save("work", for: webuiServer, in: preferences)
        HermesProfilePreference.saveLastListed("work", for: hermesServer, in: preferences)
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "secret")
        try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
        let cookies = HTTPCookieStorage.shared
        cookies.setCookie(try makeSessionCookie(for: webuiServer))

        try keychain.save("{}", forKey: .deviceAccess, scope: hermesServer.absoluteString)
        try keychain.save("{}", forKey: .deviceAccess, scope: webuiServer.absoluteString)
        await manager.signOut()
        XCTAssertNil(keychain.scopedValue(.deviceAccess, scope: hermesServer.absoluteString))
        XCTAssertNotNil(keychain.scopedValue(.deviceAccess, scope: webuiServer.absoluteString))

        XCTAssertEqual(manager.state, .loggedOut(server: hermesServer))
        XCTAssertEqual(manager.servers.map(\.id), [webuiServer.absoluteString, hermesServer.absoluteString])
        XCTAssertNil(try BotConnectionStore(keychain: keychain).load(server: hermesServer))
        XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: webuiServer), side)
        XCTAssertEqual(cookies.cookies(for: webuiServer)?.count, 1)
        XCTAssertNil(preferences.string(forKey: HermesProfilePreference.key(for: hermesServer)),
                     "the remembered Profile goes with the sign-in (#1015)")
        XCTAssertNil(HermesProfilePreference.lastListed(for: hermesServer, in: preferences))
        XCTAssertEqual(preferences.string(forKey: HermesProfilePreference.key(for: webuiServer)), "work")
        XCTAssertEqual(forgottenPush, [hermesServer], "this iPhone stops getting the host's pushes")
    }

    func testSignOutAndRemovalLeaveNoCachedBotRoster() async throws {
        let removeActive: (AuthManager) async -> Void = { manager in
            guard let active = manager.activeServer else { return }
            await manager.removeServer(active)
        }
        let paths: [(String, URL, (AuthManager) async -> Void)] = [
            ("Hermes sign-out", hermesServer, { await $0.signOut() }),
            ("Hermes removal", hermesServer, removeActive),
            ("webui removal", webuiServer, removeActive)
        ]
        for (path, server, leave) in paths {
            let keychain = InMemoryKeychainStore()
            var scope: BotRosterCache.Scope?
            let manager = try await makeHermesManager(keychain: keychain, forgetPush: { _ in
                guard let scope else { return }
                await BotRosterCache.shared.save([.object(["name": .string("late")])], scope: scope, readAt: .now)
            })
            let store = BotConnectionStore(keychain: keychain)
            if server == webuiServer {
                try store.save(BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "secret"),
                               server: webuiServer)
                manager.switchActiveServer(to: try XCTUnwrap(manager.servers.first { $0.id == webuiServer.absoluteString }))
            }
            scope = .init(server: server, connectionID: try XCTUnwrap(store.load(server: server)).id)

            await leave(manager)

            let left = await BotRosterCache.shared.load(try XCTUnwrap(scope))
            XCTAssertNil(left, path)
        }
    }

    func testRemovingAHermesServerDeletesOnlyItsRecord() async throws {
        let keychain = InMemoryKeychainStore()
        let preferences = UserDefaults.ephemeral()
        var forgottenPush: [URL] = []
        let manager = try await makeHermesManager(keychain: keychain, preferences: preferences,
                                                  forgetPush: { forgottenPush.append($0) })
        let sameHost = BotConnection(id: UUID(), name: "Same host", address: URL(string: "https://a.test:9119")!,
                                     username: "me", password: "secret")
        XCTAssertTrue(manager.addHermesServer(sameHost))
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "secret")
        try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
        let cookies = HTTPCookieStorage.shared
        cookies.setCookie(try makeSessionCookie(for: webuiServer))
        let account = try XCTUnwrap(manager.activeServer)
        let unread = BotUnreadStore(defaults: preferences), rooms = BotRoomOrganizeStore(defaults: preferences)
        let sections = BotSectionOrderStore(defaults: preferences)
        for (connection, server) in [(sameHost, sameHost.address), (side, webuiServer)] {
            unread.save(["work": 1], connectionID: connection.id)
            rooms.save(.init(pinned: ["room"]), connectionID: connection.id)
            sections.save(["section"], server: server, connectionID: connection.id)
        }

        await manager.removeServer(account)

        XCTAssertEqual(unread.load(connectionID: sameHost.id), [:])
        XCTAssertEqual(rooms.load(connectionID: sameHost.id), .init())
        XCTAssertEqual(sections.load(server: sameHost.address, connectionID: sameHost.id), [])
        XCTAssertEqual(unread.load(connectionID: side.id), ["work": 1])
        XCTAssertEqual(rooms.load(connectionID: side.id), .init(pinned: ["room"]))
        XCTAssertEqual(sections.load(server: webuiServer, connectionID: side.id), ["section"])
        XCTAssertEqual(forgottenPush, [sameHost.address])

        XCTAssertEqual(manager.servers.map(\.id), [webuiServer.absoluteString, hermesServer.absoluteString])
        XCTAssertEqual(manager.state, .loggedIn(server: webuiServer), "The next server in the registry opens")
        XCTAssertNil(try BotConnectionStore(keychain: keychain).load(server: URL(string: "https://a.test:9119")!))
        XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: webuiServer), side)
        XCTAssertNotNil(try BotConnectionStore(keychain: keychain).load(server: hermesServer))
        XCTAssertEqual(cookies.cookies(for: webuiServer)?.count, 1)
        XCTAssertEqual(manager.currentCustomHeaders.map(\.name), ["X-Webui"])
    }

    func testSwitchingAwayFromAHermesServerRetiresItsConnectionAndRestoresWebuiHeaders() async throws {
        let connections = HermesConnections()
        let headers = CustomHeaderStore()
        let keychain = InMemoryKeychainStore()
        let manager = try await makeHermesManager(keychain: keychain, connections: connections, headerStore: headers)
        let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))
        let live = connections.connection(for: saved, server: hermesServer)

        manager.switchActiveServer(to: try XCTUnwrap(manager.servers.first { $0.kind == .webui }))

        XCTAssertTrue(live.isRetired)
        XCTAssertEqual(headers.snapshot().map(\.name), ["X-Webui"])

        manager.switchActiveServer(to: try XCTUnwrap(manager.servers.first { $0.kind == .hermes }))
        XCTAssertEqual(manager.state, .loggedIn(server: hermesServer))
        XCTAssertTrue(headers.snapshot().isEmpty)
    }

    private func makeFormManager(keychain: InMemoryKeychainStore, headerStore: CustomHeaderStore = CustomHeaderStore()) -> AuthManager {
        let webui = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false))
        return AuthManager(keychain: keychain, clientFactory: { _, _ in webui },
                           headerStore: headerStore, serverRegistry: ServerRegistry.inMemory(keychain: keychain),
                           hermesConnections: HermesConnections(), preferences: .ephemeral())
    }

    private func makeForm(entry: OnboardingViewModel.Entry, moveSource: OnboardingViewModel.MoveSource? = nil,
                          socket: @escaping () -> BotScriptedSocket = { BotScriptedSocket() },
                          host script: @escaping (URLRequest) -> HermesHostFixture.Reply? = { _ in nil }) -> OnboardingViewModel {
        OnboardingViewModel(entry: entry, moveSource: moveSource, hermesConfiguration: { HermesHostFixture.configuration(script) },
                            hermesGateway: .init(socketFactory: { _ in socket() }))
    }

    func testWebuiSignInAgainKeepsSavedCredentialsWithTheirServer() async throws {
        let serverA = try XCTUnwrap(URL(string: "https://a.test"))
        let clientA = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false))
        let clientB = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false),
                                        loginResponse: LoginResponse(ok: false))
        var sent: [(server: String, headers: [String])] = []
        let keychain = InMemoryKeychainStore()
        let manager = AuthManager(keychain: keychain, clientFactory: { url, headers in
            sent.append((url.absoluteString, headers.map(\.value)))
            return url == serverA ? clientA : clientB
        }, headerStore: CustomHeaderStore(), serverRegistry: ServerRegistry.inMemory(keychain: keychain),
           hermesConnections: HermesConnections(), preferences: .ephemeral())
        await manager.configure(serverURLString: serverA.absoluteString, password: "a-pw",
                                customHeaders: [CustomHeader(name: "X-A", value: "a-token")])
        manager.webuiSessionExpired(server: serverA)
        let form = OnboardingViewModel(savedServer: serverA, savedHeaders: manager.savedCustomHeaders(for: serverA),
                                       hermesConfiguration: { HermesHostFixture.configuration { _ in .json(404, .object([:])) } })
        form.password = "a-pw"

        form.serverURLString = "https://b.test"
        XCTAssertFalse(form.showsPasswordField)
        form.customHeaders[0].name = "x-a"
        await form.connect(authManager: manager)
        form.password = "b-pw"
        await form.connect(authManager: manager)

        XCTAssertEqual(clientB.loginPasswords, ["b-pw"])
        XCTAssertFalse(sent.contains { $0.server == "https://b.test" && $0.headers.contains("a-token") })
        XCTAssertEqual(manager.state, .loggedOut(server: serverA))
        XCTAssertEqual(manager.currentCustomHeaders.map(\.value), ["a-token"])
        XCTAssertEqual(manager.savedCustomHeaders(for: serverA).map(\.value), ["a-token"])

        form.serverURLString = serverA.absoluteString
        form.password = "a-pw"
        await form.connect(authManager: manager)

        XCTAssertEqual(manager.state, .loggedIn(server: serverA))
        XCTAssertEqual(sent.last?.headers, ["a-token"])
    }

    func testTheConnectFormAddsAHermesServerFromOnboardingAndFromAddServer() async throws {
        for entry in [OnboardingViewModel.Entry.onboarding, .addServer] {
            HermesHostFixture.reset()
            let keychain = InMemoryKeychainStore()
            let headers = CustomHeaderStore()
            let manager = makeFormManager(keychain: keychain, headerStore: headers)
            let form = makeForm(entry: entry)
            if entry == .addServer {
                await manager.configure(serverURLString: webuiServer.absoluteString, password: "",
                                        customHeaders: [CustomHeader(name: "X-Webui", value: "token")])
            }
            form.serverURLString = "hermes.example"
            let found = await form.connect(authManager: manager)
            XCTAssertNil(found, "\(entry): the first Connect only finds the dashboard")
            form.username = " me "
            form.password = "secret"

            let added = await form.connect(authManager: manager)

            XCTAssertEqual(added, hermesServer, "\(entry)")
            XCTAssertEqual(manager.state, .loggedIn(server: hermesServer), "\(entry)")
            XCTAssertEqual(manager.kind(of: hermesServer), .hermes, "\(entry)")
            XCTAssertEqual(manager.activeServer?.serverVersion, "0.21.5", "\(entry)")
            let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer), "\(entry)")
            XCTAssertEqual(saved.username, "me", "\(entry)")
            XCTAssertEqual(saved.password, "secret", "\(entry)")
            XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 1, "\(entry): one sign-in")
            XCTAssertTrue(headers.snapshot().isEmpty, "\(entry): the webui's headers never go to a Hermes server")
        }
    }

    func testAddServerSavesNothingAfterAFailedLiveCheck() async throws {
        let keychain = InMemoryKeychainStore()
        let manager = makeFormManager(keychain: keychain)
        await manager.configure(serverURLString: webuiServer.absoluteString, password: "")
        let form = makeForm(entry: .addServer, socket: { BotScriptedSocket(ready: #"{"session_authority":true}"#) })
        form.serverURLString = "hermes.example"
        _ = await form.connect(authManager: manager)
        form.username = "me"
        form.password = "secret"

        let added = await form.connect(authManager: manager)

        XCTAssertNil(added)
        XCTAssertEqual(form.errorMessage, BotConnectionAdvice.message(for: BotFailure.unsupported, address: hermesServer))
        XCTAssertFalse(manager.servers.contains { $0.id == hermesServer.absoluteString }, "No server is saved")
        XCTAssertNil(try BotConnectionStore(keychain: keychain).load(server: hermesServer))
    }

    func testTheFormOpenedFromAMoveAddsTheHermesServerWithoutSwitching() async throws {
        let keychain = InMemoryKeychainStore()
        let manager = makeFormManager(keychain: keychain)
        await manager.configure(serverURLString: webuiServer.absoluteString, password: "")
        let webuiHeaders = [CustomHeader(name: "CF-Access-Client-Id", value: "id.access"),
                            CustomHeader(name: "CF-Access-Client-Secret", value: "secret.access")]
        let form = makeForm(entry: .addServer, moveSource: .init(name: "Home", headers: webuiHeaders))
        XCTAssertTrue(form.offersMoveSourceHeaders)
        XCTAssertTrue(form.customHeaders.isEmpty, "Never filled in on its own")

        form.useMoveSourceHeaders()

        XCTAssertEqual(form.customHeaders.map { [$0.name, $0.value] },
                       [["CF-Access-Client-Id", "id.access"], ["CF-Access-Client-Secret", "secret.access"]])
        XCTAssertFalse(form.offersMoveSourceHeaders, "The row goes once used")
        XCTAssertEqual(form.serverURLString, "", "The address stays blank")
        form.serverURLString = "hermes.example"
        let found = await form.connect(authManager: manager)
        XCTAssertNil(found, "The first Connect only finds the dashboard")
        form.username = "me"
        form.password = "secret"

        let added = await form.connect(authManager: manager)

        XCTAssertEqual(added, hermesServer)
        XCTAssertEqual(manager.state, .loggedIn(server: webuiServer), "The move's sheet stays on the webui server")
        XCTAssertEqual(manager.kind(of: hermesServer), .hermes)
        XCTAssertNil(manager.moveOffer, "The move goes on by itself")
        let saved = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))
        XCTAssertEqual(saved.headers?.map(\.value), ["id.access", "secret.access"])
        let login = HermesHostFixture.requests.first { $0.url?.path == "/auth/password-login" }
        XCTAssertEqual(login?.value(forHTTPHeaderField: "CF-Access-Client-Secret"), "secret.access")

        HermesHostFixture.reset()
        let webuiForm = makeForm(entry: .addServer, moveSource: .init(name: "Home", headers: [])) {
            $0.url?.path == "/api/status" ? .json(404, .object([:])) : nil
        }
        XCTAssertFalse(webuiForm.offersMoveSourceHeaders, "No headers, no row")
        webuiForm.serverURLString = "webui.example:8787"
        let refused = await webuiForm.connect(authManager: manager)
        XCTAssertNil(refused)
        XCTAssertNotNil(webuiForm.errorMessage, "Only a Hermes dashboard can be a destination")
        XCTAssertEqual(manager.servers.count, 2)
    }

    func testASavedSignInIsOfferedOnlyAtExactlyTheSameAddress() async throws {
        let status = BotJSON.object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]),
                                     "auth_flows": .array([.string("native_pkce")]),
                                     "version": .string("0.21.5"), "install_id": .string("install-1")])
        let keychain = InMemoryKeychainStore()
        let manager = makeFormManager(keychain: keychain)
        await manager.configure(serverURLString: webuiServer.absoluteString, password: "")
        let webui = try XCTUnwrap(manager.activeServer)
        manager.updateServerIdentity(webui, displayName: "Studio Mac", initials: "SM", headerLogoColorHex: webui.headerLogoColorHex)
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "saved",
                                 installID: "install-1", headers: [CustomHeader(name: "CF-Access-Client-Id", value: "id.access")])
        try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
        func form() -> OnboardingViewModel {
            makeForm(entry: .addServer) { $0.url?.path == "/api/status" ? .json(200, status) : nil }
        }

        let elsewhere = form()
        elsewhere.serverURLString = "https://other.example"
        await elsewhere.connect(authManager: manager)
        XCTAssertEqual(elsewhere.detectedKind, .hermes)
        XCTAssertTrue(elsewhere.savedSignIns.isEmpty, "The same install id at another address is never offered")

        let same = form()
        same.serverURLString = "HERMES.example/"
        await same.connect(authManager: manager)
        XCTAssertEqual(same.savedSignIns.map(\.serverName), ["Studio Mac"])
        same.useSavedSignIn(try XCTUnwrap(same.savedSignIns.first))
        XCTAssertEqual(same.username, "me")
        XCTAssertEqual(same.password, "saved")
        XCTAssertEqual(same.customHeaders, side.headers)
        XCTAssertTrue(same.showsHermesSignIn, "Filling in the saved headers keeps the dashboard found")
        XCTAssertTrue(same.offersSignInChoice, "Filling in the saved headers keeps the Password | Browser picker")

        let added = await same.connect(authManager: manager)

        XCTAssertEqual(added, hermesServer)
        let copy = try XCTUnwrap(BotConnectionStore(keychain: keychain).load(server: hermesServer))
        XCTAssertNotEqual(copy.id, side.id, "The new server's record gets its own UUID")
        XCTAssertEqual(copy.password, "saved")
        XCTAssertEqual(copy.headers, side.headers)
        XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: webuiServer), side,
                       "The webui server's side connection is untouched")
        let login = try XCTUnwrap(HermesHostFixture.requests.first { $0.url?.path == "/auth/password-login" })
        XCTAssertEqual(login.value(forHTTPHeaderField: "CF-Access-Client-Id"), "id.access")
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 1)
    }

    func testADashboardAtASavedWebuiAddressReplacesItOnlyAfterItsSignInSucceeds() async throws {
        for entry in [OnboardingViewModel.Entry.onboarding, .addServer] {
            HermesHostFixture.reset()
            let keychain = InMemoryKeychainStore()
            let headers = CustomHeaderStore()
            let manager = makeFormManager(keychain: keychain, headerStore: headers)
            await manager.configure(serverURLString: hermesServer.absoluteString, password: "",
                                    customHeaders: [CustomHeader(name: "X-Webui", value: "token")])
            let webui = try XCTUnwrap(manager.activeServer)
            manager.updateServerIdentity(webui, displayName: "Studio Mac", initials: "SM", headerLogoColorHex: "#34C759")
            if entry == .onboarding { manager.webuiSessionExpired(server: hermesServer) }
            var refusesSignIn = true
            let form = makeForm(entry: entry) { request in
                request.url?.path == "/auth/password-login" && refusesSignIn
                    ? .json(401, .object(["error": .string("invalid_credentials")])) : nil
            }
            form.serverURLString = "hermes.example"
            await form.connect(authManager: manager)
            form.username = "me"
            form.password = "secret"

            let offered = await form.connect(authManager: manager)
            XCTAssertNil(offered, "\(entry)")
            XCTAssertTrue(form.offersWebuiReplace, "\(entry)")
            XCTAssertEqual(form.errorMessage, "A webui server is saved at this address.", "\(entry)")
            XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 0, "\(entry): no sign-in before Replace")

            let refused = await form.connect(authManager: manager, replacingWebuiServer: true)
            XCTAssertNil(refused, "\(entry)")
            XCTAssertEqual(form.errorMessage, "Hermes didn't accept the username or password.", "\(entry)")
            XCTAssertEqual(manager.servers.map(\.kind), [.webui], "\(entry): a refused sign-in keeps the webui server")
            XCTAssertNil(try BotConnectionStore(keychain: keychain).load(server: hermesServer), "\(entry)")

            refusesSignIn = false
            let replaced = await form.connect(authManager: manager, replacingWebuiServer: true)

            XCTAssertEqual(replaced, hermesServer, "\(entry)")
            XCTAssertEqual(manager.state, .loggedIn(server: hermesServer), "\(entry)")
            XCTAssertEqual(manager.servers.map(\.kind), [.hermes], "\(entry)")
            XCTAssertEqual(manager.activeServer?.displayName, "Studio Mac", "\(entry)")
            XCTAssertEqual(manager.activeServer?.headerLogoColorHex, "#34C759", "\(entry)")
            XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: hermesServer)?.username, "me", "\(entry)")
            XCTAssertTrue(headers.snapshot().isEmpty, "\(entry): the webui's headers never go to a Hermes server")
            XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 2, "\(entry)")
        }
    }

    func testReplacingAServerWhoseRemovalIsStillRunningKeepsTheNewServer() async throws {
        let keychain = InMemoryKeychainStore()
        let registry = ServerRegistry.inMemory(keychain: keychain)
        let account = registry.activate(url: hermesServer)
        try keychain.save(hermesServer.absoluteString, forKey: .serverURL)
        let record = hermesRecord()
        var replace: (@MainActor () async -> Bool)?
        var replacing: Task<Bool, Never>?
        var teardowns = 0
        let manager = AuthManager(keychain: keychain, clientFactory: { _, _ in
            MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: false))
        }, serverRegistry: registry, preferences: .ephemeral(), forgetPush: { _ in
            teardowns += 1
            guard teardowns == 1, let replace else { return }
            await withCheckedContinuation { started in
                replacing = Task { @MainActor in
                    started.resume()
                    return await replace()
                }
            }
        })
        replace = { [weak manager] in await manager?.replaceWebuiServer(with: record) ?? false }

        await manager.removeServer(account)
        let replaced = await replacing?.value

        XCTAssertEqual(replaced, true)
        XCTAssertEqual(teardowns, 1)
        XCTAssertEqual(manager.servers.map(\.kind), [.hermes])
        XCTAssertEqual(manager.state, .loggedIn(server: hermesServer))
        XCTAssertNotNil(try BotConnectionStore(keychain: keychain).load(server: hermesServer))
    }

    func testASavedHermesServerIsNeverReplaced() async throws {
        let keychain = InMemoryKeychainStore()
        let manager = try await makeHermesManager(keychain: keychain)
        let form = makeForm(entry: .addServer)
        form.serverURLString = "hermes.example"
        await form.connect(authManager: manager)
        form.username = "me"
        form.password = "other"

        for replacing in [false, true] {
            let added = await form.connect(authManager: manager, replacingWebuiServer: replacing)
            XCTAssertNil(added)
            XCTAssertFalse(form.offersWebuiReplace)
            XCTAssertEqual(form.errorMessage, "This server is already configured.")
        }
        let replaced = await manager.replaceWebuiServer(with: hermesRecord(password: "other"))
        XCTAssertFalse(replaced)
        XCTAssertEqual(manager.lastErrorMessage, "This server is already configured.")
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 0)
        XCTAssertEqual(manager.servers.map(\.kind), [.webui, .hermes])
        XCTAssertEqual(try BotConnectionStore(keychain: keychain).load(server: hermesServer)?.password, "secret")
    }

    func testOnboardingOpensASavedHermesServer() async throws {
        for isSignedIn in [true, false] {
            HermesHostFixture.reset()
            let keychain = InMemoryKeychainStore()
            let manager = try await makeHermesManager(keychain: keychain)
            let store = BotConnectionStore(keychain: keychain)
            let saved = try XCTUnwrap(store.load(server: hermesServer))
            if !isSignedIn { try store.remove(server: hermesServer) }
            manager.switchActiveServer(to: try XCTUnwrap(manager.servers.first { $0.kind == .webui }))
            manager.webuiSessionExpired(server: webuiServer)
            XCTAssertEqual(manager.state, .loggedOut(server: webuiServer))
            let form = makeForm(entry: .onboarding)
            form.serverURLString = "HERMES.example/"

            await form.connect(authManager: manager)

            XCTAssertNil(form.errorMessage, "signed in: \(isSignedIn)")
            XCTAssertEqual(manager.state, isSignedIn ? .loggedIn(server: hermesServer) : .loggedOut(server: hermesServer))
            XCTAssertEqual(manager.servers.map(\.kind), [.webui, .hermes])
            XCTAssertEqual(try store.load(server: hermesServer), isSignedIn ? saved : nil)
            XCTAssertTrue(HermesHostFixture.requests.isEmpty, "signed in: \(isSignedIn)")
        }
    }

    func testASavedPasswordLeavesTheFormWhenTheAddressChanges() async throws {
        let rows: [(saved: String, typed: String, edited: String)] = [
            ("https://hermes.example", "hermes.example", "other.example"),
            ("http://hermes.local:9119", "hermes.local:9119", "https://hermes.local:9119")
        ]
        for row in rows {
            HermesHostFixture.reset()
            let keychain = InMemoryKeychainStore()
            let manager = makeFormManager(keychain: keychain)
            await manager.configure(serverURLString: webuiServer.absoluteString, password: "")
            let side = BotConnection(id: UUID(), name: "Side", address: URL(string: row.saved)!, username: "me", password: "saved",
                                     headers: [CustomHeader(name: "CF-Access-Client-Secret", value: "secret.access")])
            try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
            let form = makeForm(entry: .addServer)
            form.serverURLString = row.typed
            await form.connect(authManager: manager)
            form.useSavedSignIn(try XCTUnwrap(form.savedSignIns.first, row.typed))
            form.customHeaders[0].name = "X-Renamed"

            form.serverURLString = row.edited

            XCTAssertEqual(form.password, "", "\(row.edited): a saved password only goes to the address it was saved for")
            XCTAssertEqual(form.username, "", row.edited)
            XCTAssertTrue(form.customHeaders.isEmpty, "\(row.edited): so does its Access secret, renamed or not")
            XCTAssertNil(form.reusedSignIn, row.edited)
            XCTAssertNil(form.detectedKind, row.edited)
        }
    }

    func testAReusedSignInStillChecksTheSavedInstallBeforeThePassword() async throws {
        let status = BotJSON.object(["auth_required": .bool(true), "auth_providers": .array([.string("basic")]),
                                     "version": .string("0.21.5"), "install_id": .string("another-install")])
        let keychain = InMemoryKeychainStore()
        let manager = makeFormManager(keychain: keychain)
        let form = makeForm(entry: .addServer) { $0.url?.path == "/api/status" ? .json(200, status) : nil }
        await manager.configure(serverURLString: webuiServer.absoluteString, password: "")
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "saved",
                                 installID: "install-1")
        try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
        form.serverURLString = "hermes.example"
        await form.connect(authManager: manager)
        form.useSavedSignIn(try XCTUnwrap(form.savedSignIns.first))

        let added = await form.connect(authManager: manager)

        XCTAssertNil(added)
        XCTAssertEqual(form.errorMessage, "The Hermes host at this address reports a different identity than the one you connected to. Check the address in the Hermes connection.")
        XCTAssertEqual(HermesHostFixture.count("/auth/password-login"), 0)
        XCTAssertEqual(manager.servers.map(\.id), [webuiServer.absoluteString])
    }

    func testASavedSignInNeverGoesDownTheWebuiPath() async throws {
        let keychain = InMemoryKeychainStore()
        let preferences = UserDefaults.ephemeral()
        let webui = MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false))
        let manager = AuthManager(keychain: keychain, clientFactory: { _, _ in webui },
                                  headerStore: CustomHeaderStore(), serverRegistry: ServerRegistry.inMemory(keychain: keychain),
                                  hermesConnections: HermesConnections(), preferences: preferences)
        await manager.configure(serverURLString: webuiServer.absoluteString, password: "webui-pw")
        let side = BotConnection(id: UUID(), name: "Side", address: hermesServer, username: "me", password: "saved",
                                 headers: [CustomHeader(name: "CF-Access-Client-Secret", value: "secret.access")])
        try BotConnectionStore(keychain: keychain).save(side, server: webuiServer)
        var statusReads = 0
        let form = makeForm(entry: .addServer) { request in
            guard request.url?.path == "/api/status" else { return nil }
            statusReads += 1
            return statusReads == 1 ? nil : .json(404, .object([:]))
        }
        form.serverURLString = "hermes.example"
        await form.connect(authManager: manager)
        form.useSavedSignIn(try XCTUnwrap(form.savedSignIns.first))
        form.customHeaders.append(CustomHeader(name: "X-Extra", value: "1"))
        let webuiLogins = webui.loginPasswords

        let added = await form.connect(authManager: manager)

        XCTAssertNil(added)
        XCTAssertEqual(webui.loginPasswords, webuiLogins, "The saved Hermes password never reaches the webui")
        XCTAssertTrue(form.showsPasswordField, "The webui asks for its own password")
        XCTAssertEqual(form.password, "")
        XCTAssertEqual(form.customHeaders.map(\.name), ["X-Extra"], "Nor does its Access secret")
        XCTAssertNil(form.reusedSignIn)
    }

    private func makeLoggedInManager(
        keychain: InMemoryKeychainStore,
        serverURLString: String,
        client providedClient: MockAuthAPIClient? = nil,
        logoutTimeout: Duration = .seconds(5)
    ) async throws -> AuthManager {
        let client = providedClient
            ?? MockAuthAPIClient(authStatus: AuthStatusResponse(authEnabled: true, loggedIn: false))
        let manager = AuthManager(
            keychain: keychain,
            clientFactory: { _, _ in client },
            logoutTimeout: logoutTimeout,
            serverRegistry: ServerRegistry.inMemory()
        )

        await manager.configure(serverURLString: serverURLString, password: "secret")

        guard case .loggedIn = manager.state else {
            XCTFail("Expected loggedIn state after configure, got \(manager.state)")
            throw PreconditionFailure()
        }

        return manager
    }

    private func makeSessionCookie(for server: URL, value: String = "stale-session-token") throws -> HTTPCookie {
        try XCTUnwrap(
            HTTPCookie(properties: [
                .domain: try XCTUnwrap(server.host),
                .path: "/",
                .name: "hermes_session",
                .value: value,
            ])
        )
    }
}
