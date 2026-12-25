import XCTest
@testable import HermesMobile

final class ServerSyncedToggleTests: APIClientTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "ServerSyncedToggleTests"
    private let serverA = URL(string: "https://alpha.example.test")!
    private let serverB = URL(string: "https://beta.example.test")!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    @MainActor
    func testAdoptServerValueWinsOverLocalAndPersistsPerServer() {
        defaults.set(true, forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA))
        let model = makeModel(server: serverA)
        XCTAssertTrue(model.isOn)

        model.adopt(false)

        XCTAssertFalse(model.isOn)
        XCTAssertEqual(
            defaults.object(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA)) as? Bool,
            false
        )
    }

    @MainActor
    func testAdoptNilLeavesLocalValueAndKeepsToggleLocalOnly() async {
        defaults.set(false, forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA))
        var writtenValues: [Bool] = []
        let model = makeModel(
            server: serverA,
            writeToServer: { writtenValues.append($0) }
        )

        model.adopt(nil)

        XCTAssertFalse(model.isOn)

        model.set(true)
        await model.pendingWrite?.value

        XCTAssertTrue(model.isOn)
        XCTAssertEqual(writtenValues, [])
        XCTAssertEqual(
            defaults.object(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA)) as? Bool,
            true
        )
    }

    @MainActor
    func testFailedWriteRevertsTheToggleAndSurfacesAnError() async {
        let model = makeModel(
            server: serverA,
            writeToServer: { _ in throw URLError(.notConnectedToInternet) }
        )
        model.adopt(true)

        model.set(false)
        XCTAssertFalse(model.isOn, "Optimistic update applies immediately")

        await model.pendingWrite?.value

        XCTAssertTrue(model.isOn, "Failed write must revert the toggle")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(
            defaults.object(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA)) as? Bool,
            true,
            "The revert must also restore the persisted per-server value"
        )
    }

    @MainActor
    func testRapidReToggleIgnoresTheStaleFailureAndWritesTheFinalValue() async {
        let model = makeModel(
            server: serverA,
            writeToServer: { value in
                if value == false { throw URLError(.timedOut) }
            }
        )
        model.adopt(true)

        model.set(false)
        let staleWrite = model.pendingWrite
        model.set(true)

        await staleWrite?.value
        await model.pendingWrite?.value

        XCTAssertTrue(model.isOn)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(
            defaults.object(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA)) as? Bool,
            true
        )
    }

    @MainActor
    func testRapidReTogglesSerializeWritesAndCoalesceToTheFinalValue() async {
        var writtenValues: [Bool] = []
        var releaseFirstWrite: CheckedContinuation<Void, Never>?
        let firstWriteInFlight = expectation(description: "write 1 is in flight")
        let model = makeModel(
            server: serverA,
            writeToServer: { value in
                writtenValues.append(value)
                if writtenValues.count == 1 {
                    await withCheckedContinuation {
                        releaseFirstWrite = $0
                        firstWriteInFlight.fulfill()
                    }
                }
            }
        )
        model.adopt(true)

        model.set(false)

        await fulfillment(of: [firstWriteInFlight], timeout: 5)

        model.set(true)
        model.set(false)

        await Task.yield()
        XCTAssertEqual(
            writtenValues, [false],
            "No follow-up POST may be sent while the first is still in flight"
        )

        releaseFirstWrite?.resume()
        await model.pendingWrite?.value

        XCTAssertEqual(
            writtenValues, [false, false],
            "The superseded intermediate write must be skipped; only the final value is sent"
        )
        XCTAssertFalse(model.isOn)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(
            defaults.object(forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA)) as? Bool,
            false
        )
    }

    func testShowsCliSessionsFallsBackToLegacyGlobalValueThenDefault() {
        XCTAssertTrue(SessionRowDisplaySettings.showsCliSessions(for: serverA, in: defaults))

        defaults.set(false, forKey: SessionRowDisplaySettings.showCliSessionsKey)
        XCTAssertFalse(SessionRowDisplaySettings.showsCliSessions(for: serverA, in: defaults))

        defaults.set(true, forKey: SessionRowDisplaySettings.showCliSessionsKey(for: serverA))
        XCTAssertTrue(SessionRowDisplaySettings.showsCliSessions(for: serverA, in: defaults))
        XCTAssertFalse(
            SessionRowDisplaySettings.showsCliSessions(for: serverB, in: defaults),
            "Another server still reads the legacy seed until it stores its own value"
        )
    }

    @MainActor
    func testClaudeCodeSettingDefaultsToShownAndKeepsItsOwnKey() {
        XCTAssertTrue(SessionRowDisplaySettings.showsClaudeCodeSessions(for: serverA, in: defaults))

        let settings = WebuiServerSettingsModel(server: serverA, defaults: defaults)
        settings.claudeCodeSessions.set(false)

        XCTAssertFalse(SessionRowDisplaySettings.showsClaudeCodeSessions(for: serverA, in: defaults))
        XCTAssertTrue(SessionRowDisplaySettings.showsClaudeCodeSessions(for: serverB, in: defaults))
        XCTAssertTrue(SessionRowDisplaySettings.showsCliSessions(for: serverA, in: defaults))
        XCTAssertTrue(settings.cliSessions.isOn)
    }

    @MainActor
    func testAFailedLastWriteRevertsToTheValueTheServerStored() async {
        var isOffline = false
        let model = makeModel(
            server: serverA,
            writeToServer: { _ in if isOffline { throw URLError(.notConnectedToInternet) } }
        )
        model.adopt(true)
        model.set(false)
        await model.pendingWrite?.value

        isOffline = true
        model.set(true)
        model.set(false)
        await model.pendingWrite?.value

        XCTAssertFalse(model.isOn)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor
    private func makeModel(
        server: URL,
        writeToServer: @escaping @MainActor (Bool) async throws -> Void = { _ in }
    ) -> ServerSyncedToggle {
        ServerSyncedToggle(
            isOn: SessionRowDisplaySettings.showsCliSessions(for: server, in: defaults),
            key: SessionRowDisplaySettings.showCliSessionsKey(for: server),
            defaults: defaults,
            write: writeToServer
        )
    }
}
