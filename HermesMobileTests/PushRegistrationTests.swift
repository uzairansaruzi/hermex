import XCTest
import UserNotifications
@testable import HermesMobile

@MainActor
final class PushRegistrationTests: XCTestCase {
    private let serverA = URL(string: "https://a.example.com")!
    private let serverB = URL(string: "https://b.example.com")!
    private let relay = URL(string: "https://relay.example.com")!
    private let installA = String(repeating: "a", count: 64)
    private let installB = String(repeating: "b", count: 64)

    func testLocalCompletionSuppressionFollowsServerPairingAndDisable() async throws {
        let harness = Harness()
        harness.deliverTokenOnRegister("ab12")
        try await harness.registrar.enable(harness.pairing(install: installA), for: serverA)
        let scheduler = CompletionScheduler()
        func schedule(_ server: URL, _ outcome: ResponseCompletionOutcome = .completed) async -> Bool {
            await ResponseCompletionNotificationService.scheduleRunEndedIfAllowed(
                outcome, sessionID: "same-id", title: "Chat", server: server,
                preferenceEnabled: true, sceneIsActive: false,
                isPushPaired: { harness.registrar.pairing(for: $0) != nil }, scheduler: scheduler)
        }
        let paired = await schedule(serverA)
        let pairedFailure = await schedule(serverA, .failed)
        let unpaired = await schedule(serverB)
        XCTAssertFalse(paired)
        XCTAssertFalse(pairedFailure, "The relay alerts for a paired server's failed runs too")
        XCTAssertTrue(unpaired)
        try await harness.registrar.disable(for: serverA)
        let disabled = await schedule(serverA)
        XCTAssertTrue(disabled)
        XCTAssertEqual(scheduler.count, 2)
    }

    func testForgetWipesTheKeysEvenWhenTheRelayCannotBeReached() async throws {
        let harness = Harness()
        harness.deliverTokenOnRegister(String(repeating: "ab", count: 32))
        try await harness.registrar.enable(harness.pairing(install: installA), for: serverA)
        harness.relay.deleteError = PushRelayError.transport

        await harness.registrar.forget(for: serverA)

        XCTAssertNil(try harness.store.pairing(for: serverA),
                     "A removed connection may not leave credentials behind")
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 1,
                       "The last pairing gone means this phone stops minting tokens")
    }

    func testOlderPairingsAndPartialPreferencesKeepRelayDefaults() throws {
        let original = Harness().pairing(install: installA, registeredToken: "abcd")
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PushPairing.self, from: encoded)
        XCTAssertNil(decoded.preferences)
        XCTAssertEqual(decoded.effectivePreferences, PushPreferences())
        let partial = try JSONDecoder().decode(PushPreferences.self, from: Data(#"{"previews":false,"future":true}"#.utf8))
        XCTAssertEqual(partial, PushPreferences(previews: false))
        XCTAssertTrue(partial.presenceSuppression, "Only the app enforces it, so it defaults on unlike the relay")
    }

    func testPreferencesPersistForOnlyTheirServerAndSurviveRefreshAndRotation() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.store.pairings[serverB] = harness.pairing(install: installB, registeredToken: "abcd")
        let choices = PushPreferences(replies: false, muteSubagents: false, previews: false)
        try await harness.registrar.updatePreferences(choices, for: serverA, expectedPairing: original)
        let stored = try XCTUnwrap(harness.store.pairings[serverA])
        XCTAssertEqual(try JSONDecoder().decode(PushPairing.self, from: JSONEncoder().encode(stored)).effectivePreferences, choices)
        XCTAssertEqual(harness.store.pairings[serverB]?.effectivePreferences, PushPreferences())
        harness.registrar.refreshOnLaunch()
        await harness.deliverToken("abcd")
        await harness.deliverToken("1234")
        XCTAssertTrue(harness.relay.registrations.filter { $0.installKey == installA }.allSatisfy { $0.preferences == choices })
        XCTAssertTrue(harness.relay.registrations.filter { $0.installKey == installB }.allSatisfy { $0.preferences == PushPreferences() })
        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "1234")
    }

    func testPreferenceFailureKeepsTheConfirmedValuesAndCanRetry() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.relay.registerError = PushRelayError.transport
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original),
            PushRegistrarError.preferencesUnconfirmed)
        XCTAssertEqual(harness.store.pairings[serverA]?.effectivePreferences, original.effectivePreferences)
        XCTAssertEqual(harness.store.pairings[serverA]?.preferencesNeedSync, true)
        harness.relay.registerError = nil
        try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original)
        XCTAssertEqual(harness.store.pairings[serverA]?.effectivePreferences.previews, false)
    }

    func testPreferenceKeychainFailureRestoresRelayChoices() async {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.store.failedSaveAttempts = [2]
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original),
            PushRelayError.transport)
        XCTAssertEqual(harness.store.pairings[serverA], original)
        XCTAssertEqual(harness.relay.registrations.map(\.preferences), [PushPreferences(previews: false), PushPreferences()])
    }

    func testUnavailableKeychainStopsPreferencesBeforeChangingTheRelay() async {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.store.saveError = PushRelayError.transport
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original),
            PushRelayError.transport)
        XCTAssertTrue(harness.relay.registrations.isEmpty)
        XCTAssertEqual(harness.store.pairings[serverA], original)
    }

    func testFailedCommitAndRollbackStayUnconfirmedAcrossRelaunchUntilRefresh() async throws {
        let harness = Harness()
        var original = harness.pairing(install: installA, registeredToken: "abcd")
        original.preferences = PushPreferences(previews: false)
        harness.store.pairings[serverA] = original
        harness.store.failedSaveAttempts = [2]
        harness.relay.failedRegisterAttempts = [2]
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: true), for: serverA, expectedPairing: original),
            PushRegistrarError.preferencesUnconfirmed)
        let pending = try XCTUnwrap(harness.store.pairings[serverA])
        XCTAssertEqual(pending.effectivePreferences.previews, false)
        XCTAssertEqual(pending.preferencesNeedSync, true)
        XCTAssertEqual(harness.relay.registrations.map(\.preferences.previews), [true])
        harness.store.pairings[serverA] = try JSONDecoder().decode(PushPairing.self, from: JSONEncoder().encode(pending))
        let relaunched = PushRegistrar(store: harness.store, relay: harness.relay,
            remoteNotifications: harness.remoteNotifications, authorization: harness.authorization,
            identity: PushBuildIdentity(bundleID: "com.uzairansar.hermesmobile", environment: .sandbox))
        harness.relay.registerError = PushRelayError.transport
        relaunched.refreshOnLaunch()
        relaunched.didRegisterForRemoteNotifications(deviceToken: Data(hex: "abcd"))
        await relaunched.finishPendingRegistrations()
        XCTAssertEqual(harness.store.pairings[serverA]?.preferencesNeedSync, true)
        harness.relay.registerError = nil
        relaunched.refreshOnLaunch()
        relaunched.didRegisterForRemoteNotifications(deviceToken: Data(hex: "abcd"))
        await relaunched.finishPendingRegistrations()
        XCTAssertNil(harness.store.pairings[serverA]?.preferencesNeedSync)
        XCTAssertEqual(harness.store.pairings[serverA]?.effectivePreferences.previews, false)
        XCTAssertEqual(harness.relay.registrations.last?.preferences.previews, false)
    }

    func testRePairingDuringAPreferenceSaveCannotRestoreTheOldPairing() async {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        let replacement = harness.pairing(install: installB, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.relay.duringRegister = { [serverA] in harness.store.pairings[serverA] = replacement }
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original),
            PushRegistrarError.pairingChanged)
        XCTAssertEqual(harness.store.pairings[serverA], replacement)
        XCTAssertEqual(harness.relay.deletions, [.init(token: "abcd", installKey: installA)])
    }

    func testDisableDuringAPreferenceSaveRunsAfterIt() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        var disabling: Task<Void, any Error>?
        harness.relay.duringRegister = { [serverA] in
            disabling = Task { try await harness.registrar.disable(for: serverA) }
        }
        try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original)
        try await disabling?.value
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.relay.deletions, [.init(token: "abcd", installKey: installA)])
    }

    func testRemovingASharedEntryDuringItsPreferenceSaveKeepsTheOtherEntrysDevice() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        harness.store.pairings[serverB] = original
        var removing: Task<Void, Never>?
        harness.relay.duringRegister = { [serverA] in removing = Task { await harness.registrar.forget(for: serverA) } }
        try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original)
        await removing?.value
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB], original)
        XCTAssertEqual(harness.relay.deletions, [])
    }

    func testOldSettingsCannotChangeAReplacementPairing() async {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = harness.pairing(install: installB, registeredToken: "abcd")
        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original),
            PushRegistrarError.pairingChanged)
        XCTAssertTrue(harness.relay.registrations.isEmpty)
    }

    func testRefreshQueuedDuringPreferenceSaveUsesConfirmedChoices() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        let entered = expectation(description: "preference request entered")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringRegister = {
            await withCheckedContinuation { release = $0; entered.fulfill() }
        }
        let saving = Task { try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original) }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(harness.store.pairings[serverA]?.effectivePreferences, original.effectivePreferences,
                       "Never claim success before the relay accepts")
        XCTAssertEqual(harness.store.pairings[serverA]?.preferencesNeedSync, true)
        harness.registrar.refreshOnLaunch()
        harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "1234"))
        release?.resume()
        try await saving.value
        await harness.registrar.finishPendingRegistrations()
        XCTAssertEqual(harness.relay.registrations.map(\.preferences.previews), [false, false])
        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "1234")
        XCTAssertEqual(harness.store.pairings[serverA]?.effectivePreferences.previews, false)
    }

    func testPreferenceSaveQueuedDuringRefreshUsesRotatedToken() async throws {
        let harness = Harness()
        let original = harness.pairing(install: installA, registeredToken: "abcd")
        harness.store.pairings[serverA] = original
        let entered = expectation(description: "refresh request entered")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringRegister = {
            await withCheckedContinuation { release = $0; entered.fulfill() }
        }
        harness.registrar.refreshOnLaunch()
        harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "1234"))
        await fulfillment(of: [entered], timeout: 2)
        let saving = Task { try await harness.registrar.updatePreferences(PushPreferences(previews: false), for: serverA, expectedPairing: original) }
        release?.resume()
        try await saving.value
        XCTAssertEqual(harness.relay.registrations.map(\.token), ["1234", "1234"])
        XCTAssertEqual(harness.relay.registrations.map(\.preferences.previews), [true, false])
        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "1234")
    }

    func testPreferenceChangeDoesNotRetireALiveActivity() async {
        let wire = ActivityRelaySpy()
        var keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "activity")
        keys.preferences = PushPreferences(previews: false)
        XCTAssertTrue(registrar.isRegistered("a"))
        await registrar.refresh()
        XCTAssertEqual(wire.calls.map(\.action), ["put:activity"])
    }

    func testEnvironmentFollowsTheSignedEntitlementNotTheBundleSuffix() {
        let branchProduction = TestBundle(
            values: ["HermesAPSEnvironment": "production", "CFBundleIdentifier": "com.uzairansar.hermesmobile.branch"]
        )
        XCTAssertEqual(PushEnvironment.current(bundle: branchProduction), .production)

        let branchDevelopment = TestBundle(values: ["HermesAPSEnvironment": "development"])
        XCTAssertEqual(PushEnvironment.current(bundle: branchDevelopment), .sandbox)
    }

    func testUnknownEntitlementValueYieldsNoEnvironment() {
        XCTAssertNil(PushEnvironment(entitlementValue: "sandbox"))
        XCTAssertNil(PushEnvironment.current(bundle: TestBundle(values: [:])))
    }

    func testBuiltAppDeclaresBothTheEntitlementMirrorAndTheAccessGroup() {
        let appBundle = Bundle.main
        XCTAssertNotNil(PushEnvironment.current(bundle: appBundle),
                        "HermesAPSEnvironment must mirror the aps-environment entitlement")
        let group = appBundle.object(forInfoDictionaryKey: "HermesKeychainAccessGroup") as? String
        XCTAssertEqual(group?.isEmpty, false,
                       "HermesKeychainAccessGroup must name the group the extension shares")
    }

    func testEnableRegistersAtTheRelayAndStoresTheToken() async throws {
        let harness = Harness()
        harness.deliverTokenOnRegister("0A1b")

        try await harness.registrar.enable(harness.pairing(install: installA), for: serverA)

        XCTAssertEqual(harness.relay.registrations.count, 1)
        let registration = try XCTUnwrap(harness.relay.registrations.first)
        XCTAssertEqual(registration.token, "0a1b")
        XCTAssertEqual(registration.installKey, installA)
        XCTAssertEqual(registration.environment, .sandbox)
        XCTAssertEqual(registration.bundleID, "com.uzairansar.hermesmobile")
        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "0a1b")
    }

    func testEnablingAgainPublishesTheOpenInboxForTheNewPairing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let harness = Harness(avatarDirectory: directory)
        let store = BotConnectionStore(keychain: InMemoryKeychainStore())
        try store.save(BotConnection(id: UUID(), name: "Bot", address: serverA, username: "u", password: "p"), server: serverA)
        let wire = BotInboxFixtureWire(roster: [.object(["name": .string("research")])])
        let inbox = BotInbox(server: serverA, store: store, avatarStore: BotAvatarStore(),
                             rosterCache: BotRosterCache(directory: directory.appendingPathComponent("roster")),
                             makeWire: { _ in wire })
        await inbox.open()
        defer { inbox.close() }
        harness.avatars.publish(inbox)
        harness.deliverTokenOnRegister("0a1b")
        let pairing = harness.pairing(install: installA)
        func enable() async throws -> OpenedPush {
            try await harness.registrar.enable(pairing, for: serverA)
            let generation = try XCTUnwrap(harness.store.pairings[serverA]?.notificationGeneration)
            return OpenedPush(preview: PushPreview(profile: "research", botName: "Research"), source: "bot",
                              pairings: [.init(server: serverA.absoluteString, generation: generation)])
        }
        let first = try await enable()
        XCTAssertNotNil(PushSender(first, avatars: directory))
        try await harness.registrar.disable(for: serverA)
        XCTAssertNil(PushSender(first, avatars: directory))
        let second = try await enable()
        XCTAssertNil(PushSender(first, avatars: directory))
        XCTAssertNotNil(PushSender(second, avatars: directory))
    }

    func testEnableWithoutPermissionNeverAsksForATokenOrStoresAnything() async {
        let harness = Harness()
        harness.authorization.granted = false

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.enable(harness.pairing(install: installA), for: serverA),
            PushRegistrarError.permissionDenied
        )
        XCTAssertEqual(harness.remoteNotifications.registerCount, 0)
        XCTAssertTrue(harness.store.pairings.isEmpty)
        XCTAssertTrue(harness.relay.registrations.isEmpty)
    }

    func testEnableStoresNothingWhenTheRelayRejectsTheDevice() async {
        let harness = Harness()
        harness.deliverTokenOnRegister("0a1b")
        harness.relay.registerError = PushRelayError.http(statusCode: 409)

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.enable(harness.pairing(install: installA), for: serverA),
            PushRelayError.http(statusCode: 409)
        )
        XCTAssertTrue(harness.store.pairings.isEmpty)
    }

    func testEnableRejectsAMalformedInstallKeyBeforeTouchingTheRelay() async {
        let harness = Harness()
        harness.deliverTokenOnRegister("0a1b")

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.enable(harness.pairing(install: "not-hex"), for: serverA),
            PushRegistrarError.malformedPairing
        )
        XCTAssertTrue(harness.relay.registrations.isEmpty)
        XCTAssertEqual(harness.remoteNotifications.registerCount, 0)
    }

    func testLaunchRefreshAsksForNoTokenWithoutAPairing() {
        let harness = Harness()
        harness.registrar.refreshOnLaunch()
        XCTAssertEqual(harness.remoteNotifications.registerCount, 0)
    }

    func testLaunchAssignsAnAvatarGenerationOnlyToOlderPairings() throws {
        let harness = Harness()
        let legacy = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverA] = legacy
        harness.registrar.refreshOnLaunch()
        let first = try XCTUnwrap(harness.store.pairings[serverA]?.notificationGeneration)
        harness.registrar.refreshOnLaunch()
        XCTAssertEqual(harness.store.pairings[serverA]?.notificationGeneration, first)
        harness.store.pairings[serverA] = legacy
        harness.registrar.refreshOnLaunch()
        let afterRollback = try XCTUnwrap(harness.store.pairings[serverA]?.notificationGeneration)
        XCTAssertNotEqual(afterRollback, first)
    }

    func testLaunchRefreshReregistersEveryPairedServer() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = harness.pairing(install: installB, registeredToken: "0a1b")

        harness.registrar.refreshOnLaunch()
        XCTAssertEqual(harness.remoteNotifications.registerCount, 1)
        await harness.deliverToken("0a1b")

        XCTAssertEqual(Set(harness.relay.registrations.map(\.installKey)), [installA, installB])
        XCTAssertTrue(harness.relay.deletions.isEmpty)
    }

    func testRotatedTokenIsRegisteredEverywhereAndTheOldOneIsDeleted() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0dd0")
        harness.store.pairings[serverB] = harness.pairing(install: installB, registeredToken: "0dd0")

        await harness.deliverToken("0dd0")
        harness.relay.reset()
        await harness.deliverToken("5ee5")

        XCTAssertEqual(Set(harness.relay.registrations.map(\.token)), ["5ee5"])
        XCTAssertEqual(Set(harness.relay.registrations.map(\.installKey)), [installA, installB])
        XCTAssertEqual(Set(harness.relay.deletions.map(\.token)), ["0dd0"])
        XCTAssertEqual(Set(harness.relay.deletions.map(\.installKey)), [installA, installB])
        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "5ee5")
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "5ee5")
    }

    func testAFailedReregistrationLeavesThePairingIntact() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0dd0")
        await harness.deliverToken("0dd0")
        harness.relay.registerError = PushRelayError.transport

        await harness.deliverToken("5ee5")

        XCTAssertEqual(harness.store.pairings[serverA]?.registeredToken, "0dd0")
        XCTAssertNotNil(harness.store.pairings[serverA])
    }

    func testDisableRemovesTheDeviceAtTheRelayThenWipesTheKeys() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")

        try await harness.registrar.disable(for: serverA)

        XCTAssertEqual(harness.relay.deletions.map(\.installKey), [installA])
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 1)
    }

    func testDisableKeepsTheKeysWhenTheRelayCallFails() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.relay.deleteError = PushRelayError.transport

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.disable(for: serverA),
            PushRelayError.transport
        )
        XCTAssertNotNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)
    }

    func testDisablingOneServerKeepsTheOtherRegistered() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = harness.pairing(install: installB, registeredToken: "0a1b")

        try await harness.registrar.disable(for: serverA)

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.installKey, installB)
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)
    }

    func testForgetKeepsARelayDeviceAnotherEntryForTheHostShares() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0a1b")

        await harness.registrar.forget(for: serverA)

        XCTAssertEqual(harness.relay.deletions, [])
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.installKey, installA)
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)

        await harness.registrar.forget(for: serverB)

        XCTAssertEqual(harness.relay.deletions, [.init(token: "0a1b", installKey: installA)])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 1)
    }

    func testDisableKeepsARelayDeviceAnotherEntryForTheHostShares() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0a1b")

        try await harness.registrar.disable(for: serverA)

        XCTAssertEqual(harness.relay.deletions, [])
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.installKey, installA)

        try await harness.registrar.disable(for: serverB)

        XCTAssertEqual(harness.relay.deletions, [.init(token: "0a1b", installKey: installA)])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 1)
    }

    func testAnInstallAtAnotherRelaySharesNoDevice() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = PushPairing(relayURL: URL(string: "https://other-relay.example.com")!,
                                                      installKey: installA, previewKey: "preview", registeredToken: "0a1b")

        await harness.registrar.forget(for: serverA)

        XCTAssertEqual(harness.relay.deletions, [.init(token: "0a1b", installKey: installA)])
    }

    func testDisableDuringALaunchRefreshIsNotUndone() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0dd0")
        var disabling: Task<Void, Never>?
        harness.relay.duringRegister = { [registrar = harness.registrar, serverA] in
            disabling = Task { try? await registrar.disable(for: serverA) }
        }

        harness.registrar.refreshOnLaunch()
        await harness.deliverToken("5ee5")
        await disabling?.value

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["0dd0", "5ee5"])
    }

    func testRemovingASharedEntryDuringALaunchRefreshKeepsTheOtherEntrysDevice() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0dd0")
        var removing: Task<Void, Never>?
        harness.relay.duringRegister = { [registrar = harness.registrar, serverA, serverB, installA] in
            harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "5ee5")
            removing = Task { await registrar.forget(for: serverA) }
        }

        harness.registrar.refreshOnLaunch()
        await harness.deliverToken("5ee5")
        await removing?.value

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "5ee5")
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["0dd0"])
    }

    func testRemovingASharedEntryWaitsForTheOtherEntrysRefresh() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0dd0")
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0dd0")
        let held = expectation(description: "second entry's registration in flight")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringRegister = {
            harness.relay.duringRegister = { await withCheckedContinuation { release = $0; held.fulfill() } }
        }

        harness.registrar.refreshOnLaunch()
        harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "5ee5"))
        await fulfillment(of: [held], timeout: 2)
        let removed = harness.store.pairings[serverA]?.registeredToken == "5ee5" ? serverA : serverB
        let kept = removed == serverA ? serverB : serverA
        let forgetting = Task { await harness.registrar.forget(for: removed) }
        release?.resume()
        await forgetting.value

        XCTAssertNil(harness.store.pairings[removed])
        XCTAssertEqual(harness.store.pairings[kept]?.registeredToken, "5ee5")
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["0dd0", "0dd0"],
                       "Only the replaced token goes; the one the kept entry now holds stays")
    }

    func testRemovingASharedEntryWaitsForTheOtherEntrysEnable() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.deliverTokenOnRegister("0a1b")
        let held = expectation(description: "second entry's registration in flight")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringRegister = { await withCheckedContinuation { release = $0; held.fulfill() } }

        let enabling = Task { try await harness.registrar.enable(harness.pairing(install: installA), for: serverB) }
        await fulfillment(of: [held], timeout: 2)
        let started = expectation(description: "removal started")
        let forgetting = Task { started.fulfill(); await harness.registrar.forget(for: serverA) }
        await fulfillment(of: [started], timeout: 2)
        release?.resume()
        try await enabling.value
        await forgetting.value

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "0a1b")
        XCTAssertEqual(harness.relay.deletions, [], "The device the enabled entry holds stays registered")
    }

    func testRemovingTheLastPairingKeepsAPNsForAnEnableQueuedBehindIt() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        let held = expectation(description: "last pairing's relay delete in flight")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringDelete = { await withCheckedContinuation { release = $0; held.fulfill() } }
        let disabling = Task { try await harness.registrar.disable(for: serverA) }
        await fulfillment(of: [held], timeout: 2)

        let captured = expectation(description: "enable captured the token")
        harness.remoteNotifications.onRegister = {
            harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "0c0d"))
            captured.fulfill()
        }
        let enabling = Task { try await harness.registrar.enable(harness.pairing(install: installB), for: serverB) }
        await fulfillment(of: [captured], timeout: 2)
        release?.resume()
        try await disabling.value
        try await enabling.value

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "0c0d")
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)
    }

    func testFailedQueuedEnableAfterLastRemovalUnregistersAPNs() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        let held = expectation(description: "last pairing's relay delete in flight")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringDelete = { await withCheckedContinuation { release = $0; held.fulfill() } }
        let disabling = Task { try await harness.registrar.disable(for: serverA) }
        await fulfillment(of: [held], timeout: 2)

        let captured = expectation(description: "enable captured the token")
        harness.remoteNotifications.onRegister = {
            harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "0c0d"))
            captured.fulfill()
        }
        harness.relay.registerError = PushRelayError.transport
        let enabling = Task { try await harness.registrar.enable(harness.pairing(install: installB), for: serverB) }
        await fulfillment(of: [captured], timeout: 2)
        release?.resume()
        try await disabling.value
        do {
            try await enabling.value
            XCTFail("Expected queued enable to fail")
        } catch {}

        XCTAssertTrue(harness.store.pairings.isEmpty)
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 1)
    }

    func testRemovingAnUnpairedEntryDoesNotWaitForAnotherServersRefresh() async {
        let harness = Harness()
        harness.store.pairings[serverB] = harness.pairing(install: installB, registeredToken: "0dd0")
        let held = expectation(description: "other server's registration in flight")
        var release: CheckedContinuation<Void, Never>?
        harness.relay.duringRegister = { await withCheckedContinuation { release = $0; held.fulfill() } }
        harness.registrar.refreshOnLaunch()
        harness.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: "5ee5"))
        await fulfillment(of: [held], timeout: 2)

        let removed = expectation(description: "unpaired server removed")
        let forgetting = Task { await harness.registrar.forget(for: serverA); removed.fulfill() }
        await fulfillment(of: [removed], timeout: 2)
        release?.resume()
        await forgetting.value
        await harness.registrar.finishPendingRegistrations()

        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "5ee5")
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["0dd0"])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)
    }

    func testAnEntryOnTheOldTokenDoesNotKeepTheNewOneRegistered() async {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "5ee5")
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0dd0")

        await harness.registrar.forget(for: serverA)
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["5ee5"])

        await harness.registrar.forget(for: serverB)
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["5ee5", "0dd0"])
    }

    func testAnUnreadablePairingListLeavesTheSharedDeviceAlone() async {
        struct KeychainFailure: Error, Equatable {}
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.store.allPairingsError = KeychainFailure()

        await harness.registrar.forget(for: serverA)

        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.relay.deletions, [])
        XCTAssertEqual(harness.remoteNotifications.unregisterCount, 0)

        await XCTAssertThrowsErrorAsync(try await harness.registrar.disable(for: serverB), KeychainFailure())
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "0a1b")
        XCTAssertEqual(harness.relay.deletions, [])
    }

    func testEnableRollbackKeepsADeviceAnotherEntryForTheHostUses() async {
        struct KeychainFailure: Error, Equatable {}
        let harness = Harness()
        harness.store.pairings[serverB] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.deliverTokenOnRegister("0a1b")
        harness.store.saveError = KeychainFailure()

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.enable(harness.pairing(install: installA), for: serverA),
            KeychainFailure()
        )
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.relay.deletions, [])
    }

    func testAnEntryStillPairingSharesTheHostWithTheOneTurningOff() async throws {
        let harness = Harness()
        harness.store.pairings[serverA] = harness.pairing(install: installA, registeredToken: "0a1b")
        harness.deliverTokenOnRegister("0a1b")
        var sharedWhileRegistering: Bool?
        harness.relay.duringRegister = {
            sharedWhileRegistering = try? harness.registrar.sharesRegistration(for: self.serverA)
        }

        try await harness.registrar.enable(harness.pairing(install: installA), for: serverB)
        try await harness.registrar.disable(for: serverA)

        XCTAssertEqual(sharedWhileRegistering, true, "A disable then would have turned the host plugin off")
        XCTAssertEqual(harness.store.pairings[serverB]?.registeredToken, "0a1b")
        XCTAssertEqual(harness.store.pairings[serverB]?.effectivePreferences.replies, true)
        XCTAssertNil(harness.store.pairings[serverA])
        XCTAssertEqual(harness.relay.deletions, [], "The device the new entry holds stays registered")
        XCTAssertFalse(try harness.registrar.sharesRegistration(for: serverB), "Nothing is in flight once it is saved")
    }

    func testEnableUndoesTheRelayRegistrationWhenTheKeychainWriteFails() async {
        struct KeychainFailure: Error, Equatable {}
        let harness = Harness()
        harness.deliverTokenOnRegister("0a1b")
        harness.store.saveError = KeychainFailure()

        await XCTAssertThrowsErrorAsync(
            try await harness.registrar.enable(harness.pairing(install: installA), for: serverA),
            KeychainFailure()
        )
        XCTAssertTrue(harness.store.pairings.isEmpty)
        XCTAssertEqual(harness.relay.deletions.map(\.token), ["0a1b"])
    }

    func testRelayRegistrationSendsTheStrictBodyToTheInstallsPath() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = PushRelayClient(session: URLSession(configuration: configuration))
        let recorded = RecordedRequest()
        MockURLProtocol.requestHandler = { request in
            recorded.store(request)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }

        var pairing = PushPairing(relayURL: relay, installKey: installA, previewKey: "k")
        pairing.preferences = PushPreferences(replies: false, muteSubagents: false, previews: false)
        try await client.registerDevice(
            token: "0a1b",
            identity: PushBuildIdentity(bundleID: "com.uzairansar.hermesmobile", environment: .sandbox),
            pairing: pairing
        )

        let request = try XCTUnwrap(recorded.request)
        XCTAssertEqual(request.url?.absoluteString, "https://relay.example.com/installs/\(installA)/devices")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(recorded.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["device_token", "bundle_id", "environment", "prefs"])
        XCTAssertEqual(json["device_token"] as? String, "0a1b")
        XCTAssertEqual(json["bundle_id"] as? String, "com.uzairansar.hermesmobile")
        XCTAssertEqual(json["environment"] as? String, "sandbox")
        XCTAssertEqual(json["prefs"] as? [String: Bool],
                       ["replies": false, "mute_subagents": false, "previews": false, "presence_suppression": true])
    }

    func testRelayDeleteAddressesTheDeviceTokenAndSurfacesTheStatus() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = PushRelayClient(session: URLSession(configuration: configuration))
        let recorded = RecordedRequest()
        MockURLProtocol.requestHandler = { request in
            recorded.store(request)
            return (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockURLProtocol.requestHandler = nil }

        let pairing = PushPairing(relayURL: relay, installKey: installA, previewKey: "k")
        await XCTAssertThrowsErrorAsync(
            try await client.deleteDevice(token: "0a1b", pairing: pairing),
            PushRelayError.http(statusCode: 503)
        )
        XCTAssertEqual(recorded.request?.url?.absoluteString,
                       "https://relay.example.com/installs/\(installA)/devices/0a1b")
        XCTAssertEqual(recorded.request?.httpMethod, "DELETE")
    }

    func testRelayTestNotificationSendsOneStrictReplyEventPerCall() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = PushRelayClient(session: URLSession(configuration: configuration))
        let recorded = RecordedRequest()
        MockURLProtocol.requestHandler = { request in
            recorded.store(request)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"result":"accepted"}"#.utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }
        let pairing = PushPairing(relayURL: relay, installKey: installA,
                                  previewKey: Data(repeating: 7, count: 32).base64EncodedString())
        let hex32 = try NSRegularExpression(pattern: "^[a-f0-9]{32}$")
        func matches32Hex(_ value: Any?) -> Bool {
            guard let value = value as? String else { return false }
            return hex32.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }

        var events: [[String: Any]] = []
        for _ in 0..<2 {
            let before = Int(Date().timeIntervalSince1970)
            let outcome = await client.sendTestNotification(pairing: pairing)
            let after = Int(Date().timeIntervalSince1970)
            XCTAssertEqual(outcome, .delivered)
            let request = try XCTUnwrap(recorded.request)
            XCTAssertEqual(request.url?.absoluteString, "https://relay.example.com/installs/\(installA)/notify")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorded.body)) as? [String: Any])
            XCTAssertEqual(Set(json.keys), ["v", "event_id", "thread_id", "session_id", "source", "is_subagent",
                                            "sent_at", "kind", "collapse_id", "sealed"])
            XCTAssertEqual(json["v"] as? Int, 1)
            XCTAssertEqual(json["kind"] as? String, "reply")
            XCTAssertEqual(json["source"] as? String, "other", "A test tap only opens the app")
            XCTAssertEqual(json["session_id"] as? String, "hermex-test")
            XCTAssertEqual(json["is_subagent"] as? Bool, false)
            let sentAt = try XCTUnwrap(json["sent_at"] as? Int)
            XCTAssertTrue((before...after).contains(sentAt), "sent_at is unix seconds")
            for key in ["event_id", "thread_id", "collapse_id"] {
                XCTAssertTrue(matches32Hex(json[key]), "\(key) is 32 lowercase hex")
            }
            let sealed = try XCTUnwrap(json["sealed"] as? String)
            let keys = PushPreviewKeys(installKey: installA, previewKey: pairing.previewKey)
            XCTAssertEqual(PushPreview.open(sealed: sealed, keys: keys)?.title, "Hermex test notification")
            events.append(json)
        }
        XCTAssertNotEqual(events[0]["event_id"] as? String, events[1]["event_id"] as? String,
                          "A second test must never be deduplicated as the first")
        XCTAssertEqual(events[0]["thread_id"] as? String, events[1]["thread_id"] as? String)
        XCTAssertEqual(events[0]["collapse_id"] as? String, events[1]["collapse_id"] as? String,
                       "A second test banner replaces the first")
    }

    func testRelayTestNotificationReportsEachAnswerWithoutRetrying() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = PushRelayClient(session: URLSession(configuration: configuration))
        let pairing = PushPairing(relayURL: relay, installKey: installA,
                                  previewKey: Data(repeating: 7, count: 32).base64EncodedString())
        defer { MockURLProtocol.requestHandler = nil }
        let answers: [(status: Int, body: String, expected: PushRelayTestOutcome)] = [
            (200, #"{"result":"accepted"}"#, .delivered),
            (200, #"{"result":"deduplicated"}"#, .delivered),
            (503, #"{"result":"apns_rejected"}"#, .rejected(statusCode: 503, result: "apns_rejected")),
            (429, #"{"result":"event_limit"}"#, .rejected(statusCode: 429, result: "event_limit")),
            (429, "error code: 1027", .rejected(statusCode: 429, result: nil))
        ]
        for answer in answers {
            var requests = 0
            MockURLProtocol.requestHandler = { request in
                requests += 1
                return (HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!,
                        Data(answer.body.utf8))
            }
            let outcome = await client.sendTestNotification(pairing: pairing)
            XCTAssertEqual(outcome, answer.expected, answer.body)
            XCTAssertEqual(requests, 1, "One tap is one request: \(answer.body)")
        }

        var attempts = 0
        MockURLProtocol.requestHandler = { _ in
            attempts += 1
            throw URLError(.notConnectedToInternet)
        }
        let offline = await client.sendTestNotification(pairing: pairing)
        XCTAssertEqual(offline, .unreachable)
        XCTAssertEqual(attempts, 1)

        attempts = 0
        let malformed = PushPairing(relayURL: relay, installKey: "abc", previewKey: pairing.previewKey)
        let refused = await client.sendTestNotification(pairing: malformed)
        XCTAssertEqual(refused, .unusablePairing)
        XCTAssertEqual(attempts, 0, "A key the relay would refuse is never sent")
    }

    func testActivityRelayUsesOneEncodedSessionSegmentAndExactBody() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = PushRelayClient(session: URLSession(configuration: configuration))
        let recorded = RecordedRequest()
        MockURLProtocol.requestHandler = { request in
            recorded.store(request)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockURLProtocol.requestHandler = nil }
        let pairing = PushPairing(relayURL: relay, installKey: installA, previewKey: "k")
        try await client.registerActivity(token: "aabb", sessionID: "session/a%? #", deviceToken: "ccdd", pairing: pairing)
        XCTAssertEqual(recorded.request?.httpMethod, "PUT")
        XCTAssertTrue(recorded.request?.url?.absoluteString.hasSuffix("/activities/session%2Fa%25%3F%20%23") == true)
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(recorded.body))
        XCTAssertEqual(body, ["activity_token": "aabb"])
        let url = recorded.request?.url
        try await client.deleteActivity(sessionID: "session/a%? #", deviceToken: "ccdd", pairing: pairing)
        XCTAssertEqual(recorded.request?.httpMethod, "DELETE")
        XCTAssertEqual(recorded.request?.url, url)
    }

    func testActivityTokenRotationAndServersStayScoped() async {
        let wire = ActivityRelaySpy()
        let a = PushPairing(relayURL: relay, installKey: installA, previewKey: "a", registeredToken: "device-a")
        let b = PushPairing(relayURL: relay, installKey: installB, previewKey: "b", registeredToken: "device-b")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { [serverA] in $0 == serverA ? a : b })
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "first")
        await registrar.register(owner: "b", server: serverB, sessionID: "runtime", token: "other")
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "rotated")
        await registrar.retire(owner: "a")
        XCTAssertEqual(wire.calls.map(\.action), ["put:first", "put:other", "delete", "put:rotated", "delete"])
        XCTAssertEqual(wire.calls.map(\.install), [installA, installB, installA, installA, installA])
        XCTAssertFalse(registrar.isRegistered("a"))
        XCTAssertTrue(registrar.isRegistered("b"))
    }

    func testUnpairedAndFailedRegistrationNeverClaimBackgroundFreshness() async {
        let wire = ActivityRelaySpy()
        var keys: PushPairing?
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "token")
        XCTAssertTrue(wire.calls.isEmpty)
        XCTAssertFalse(registrar.isRegistered("a"))
        keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        wire.failure = true
        await registrar.refresh()
        XCTAssertFalse(registrar.isRegistered("a"))
        wire.failure = false
        await registrar.refresh()
        XCTAssertTrue(registrar.isRegistered("a"))
        keys = nil
        XCTAssertFalse(registrar.isRegistered("a"))
        await registrar.refresh()
        XCTAssertEqual(wire.calls.last?.action, "delete")
    }

    func testHandoffWaitsForAnActivityTokenThatArrivesLater() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "token")
        let registered = await handoff.value
        XCTAssertTrue(registered)
    }

    func testHandoffReportsARegistrationTheRelayRejected() async {
        let wire = ActivityRelaySpy()
        wire.failure = true
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "token")
        let registered = await handoff.value
        XCTAssertFalse(registered)
    }

    func testHandoffWaitsForAPutAlreadyInFlight() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let entered = expectation(description: "PUT entered")
        var release: CheckedContinuation<Void, Never>?
        wire.hold = {
            await withCheckedContinuation { continuation in
                release = continuation
                entered.fulfill()
            }
        }
        let register = Task { await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "token") }
        await fulfillment(of: [entered], timeout: 2)
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        release?.resume()
        await register.value
        let registered = await handoff.value
        XCTAssertTrue(registered)
    }

    func testHandoffFollowsATokenRotatedDuringThePut() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let entered = expectation(description: "first PUT entered")
        var release: CheckedContinuation<Void, Never>?
        wire.hold = {
            await withCheckedContinuation { continuation in
                release = continuation
                entered.fulfill()
            }
        }
        let first = Task { await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "old") }
        await fulfillment(of: [entered], timeout: 2)
        wire.hold = nil
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        let rotated = Task { await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "new") }
        await Task.yield()
        release?.resume()
        await first.value
        await rotated.value
        let registered = await handoff.value
        XCTAssertTrue(registered)
        XCTAssertEqual(wire.calls.last?.action, "put:new")
    }

    func testCancellingAHandoffEndsItsWaitAtOnce() async {
        let registrar = PushActivityRegistrar(relay: ActivityRelaySpy(), pairing: { _ in nil })
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        handoff.cancel()
        let registered = await handoff.value
        XCTAssertFalse(registered)
    }

    func testRetiringAnActivityEndsItsHandoffWait() async {
        let registrar = PushActivityRegistrar(relay: ActivityRelaySpy(), pairing: { _ in nil })
        let handoff = Task { await registrar.awaitRegistration("a", limit: .seconds(30)) }
        await Task.yield()
        await registrar.retire(owner: "a")
        let registered = await handoff.value
        XCTAssertFalse(registered)
    }

    func testRetiringDuringPutDeletesBeforeTheReplacementRegisters() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let entered = expectation(description: "first PUT entered")
        var release: CheckedContinuation<Void, Never>?
        wire.hold = {
            await withCheckedContinuation { continuation in
                release = continuation
                entered.fulfill()
            }
        }
        let first = Task { await registrar.register(owner: "old", server: serverA, sessionID: "runtime", token: "old") }
        await fulfillment(of: [entered], timeout: 2)
        let retiring = expectation(description: "retirement queued")
        let retire = Task {
            retiring.fulfill()
            await registrar.retire(owner: "old")
        }
        await fulfillment(of: [retiring], timeout: 2)
        wire.hold = nil
        let replacement = Task { await registrar.register(owner: "new", server: serverA, sessionID: "runtime", token: "new") }
        release?.resume()
        await first.value
        await retire.value
        await replacement.value
        XCTAssertEqual(wire.calls.map(\.action), ["put:old", "delete", "put:new"])
        XCTAssertFalse(registrar.isRegistered("old"))
        XCTAssertTrue(registrar.isRegistered("new"))
    }

    func testDeviceRefreshRepublishesActivitiesAndForgetCannotReviveThem() async {
        let wire = ActivityRelaySpy()
        var keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "old-device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "activity")
        keys.registeredToken = "new-device"
        await registrar.refresh(republish: true)
        XCTAssertEqual(wire.calls.map(\.action), ["put:activity", "delete", "put:activity"])
        wire.failure = true
        await registrar.refresh(republish: true)
        XCTAssertFalse(registrar.isRegistered("a"))
        wire.failure = false
        await registrar.refresh()
        XCTAssertTrue(registrar.isRegistered("a"))
        await registrar.forget(server: serverA)
        let count = wire.calls.count
        await registrar.refresh(republish: true)
        XCTAssertEqual(wire.calls.count, count)
        XCTAssertFalse(registrar.isRegistered("a"))
    }

    func testFailedRetirementBlocksReplacementUntilCleanupSucceeds() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "old", server: serverA, sessionID: "runtime", token: "old")
        wire.failure = true
        await registrar.retire(owner: "old")
        await registrar.register(owner: "new", server: serverA, sessionID: "runtime", token: "new")
        XCTAssertFalse(wire.calls.contains { $0.action == "put:new" })
        wire.failure = false
        await registrar.refresh()
        XCTAssertEqual(wire.calls.last?.action, "put:new")
        XCTAssertTrue(registrar.isRegistered("new"))
    }

    func testRelaunchedActivityCanDeleteItsRegistrationWithoutSeeingAToken() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.retire(owner: "persisted", server: serverA, sessionID: "runtime")
        XCTAssertEqual(wire.calls.map(\.action), ["delete"])
    }

    func testAnActivityMovedToANewKeyRetiresItsOldRoute() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "tip", token: "token")
        await registrar.register(owner: "a", server: serverA, sessionID: "tip-2", token: "token")
        XCTAssertEqual(wire.calls.map(\.action), ["put:token", "delete", "put:token"])
        XCTAssertEqual(wire.calls.map(\.session), ["tip", "tip", "tip-2"])
        XCTAssertTrue(registrar.isRegistered("a"))
    }

    func testARelaunchedActivityRetiresTheRouteItsKeyMovedTo() async throws {
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let attributes = AgentRunActivityAttributes(sessionID: "hermes:default:root", sessionTitle: "Run",
                                                    streamID: "1000.0", startedAt: .now, server: serverA,
                                                    pushSessionID: "tip")
        func relaunchAfterAMove() throws -> (AgentLiveActivityManager, ActivityRelaySpy, PushActivityRegistrar, LiveActivityPushKeys) {
            let pushKeys = LiveActivityPushKeys(defaults: try XCTUnwrap(UserDefaults(suiteName: "PushRegistrationTests-\(UUID())")))
            let before = AgentLiveActivityManager(pushKeys: pushKeys)
            before.startSession(sessionID: "hermes:default:root", server: serverA, destinationURL: nil, pushSessionID: "tip",
                                sessionTitle: "Run", turn: "1000.0", startedAt: .now)
            before.movePushSession(to: "tip-2")
            let wire = ActivityRelaySpy()
            let registrar = PushActivityRegistrar(relay: wire, pairing: { [serverA] in $0 == serverA ? keys : nil })
            return (AgentLiveActivityManager(pushKeys: pushKeys, pushRegistrar: registrar), wire, registrar, pushKeys)
        }

        let (relaunched, wire, _, pushKeys) = try relaunchAfterAMove()
        var ended: [LeftoverLiveActivityAction] = []
        await relaunched.settle([relaunched.leftover(id: "persisted", attributes: attributes, isFinished: false)],
                                checking: AgentLiveActivityManager.HermesRunCheck(server: serverA) { _ in [] }, isFinished: { _ in false },
                                adopt: { _ in false }, end: { ended.append($1) })
        XCTAssertEqual(ended, [.endComplete])
        XCTAssertEqual(wire.calls.map(\.action), ["delete"])
        XCTAssertEqual(wire.calls.map(\.session), ["tip-2"])
        XCTAssertEqual(pushKeys.pushTarget(for: attributes)?.sessionID, "tip")

        let (finished, newerWire, registrar, _) = try relaunchAfterAMove()
        await registrar.register(owner: "newer", server: serverA, sessionID: "tip-2", token: "token")
        await finished.settle([finished.leftover(id: "persisted", attributes: attributes, isFinished: true)],
                              checking: nil, isFinished: { _ in true }, adopt: { _ in false }, end: { _, _ in XCTFail("already ended") })
        XCTAssertEqual(newerWire.calls.map(\.action), ["put:token"])
        XCTAssertTrue(registrar.isRegistered("newer"))
    }

    func testColdLaunchLeavesAnActivityAChatTookOverDuringTheHostRead() async throws {
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let pushKeys = LiveActivityPushKeys(defaults: try XCTUnwrap(UserDefaults(suiteName: "PushRegistrationTests-\(UUID())")))
        let wire = ActivityRelaySpy()
        let manager = AgentLiveActivityManager(pushKeys: pushKeys,
                                               pushRegistrar: PushActivityRegistrar(relay: wire, pairing: { [serverA] in $0 == serverA ? keys : nil }))
        let attributes = AgentRunActivityAttributes(sessionID: "hermes:default:root", sessionTitle: "Run",
                                                    streamID: "1000.0", startedAt: .now, server: serverA,
                                                    pushSessionID: "tip")
        let leftover = manager.leftover(id: "persisted", attributes: attributes, isFinished: false)
        let reading = expectation(description: "host read")
        var release: CheckedContinuation<Set<String>?, Never>?
        let check = AgentLiveActivityManager.HermesRunCheck(server: serverA) { _ in
            await withCheckedContinuation { continuation in
                release = continuation
                reading.fulfill()
            }
        }
        let settling = Task { () -> [LeftoverLiveActivityAction] in
            var ended: [LeftoverLiveActivityAction] = []
            await manager.settle([leftover], checking: check, isFinished: { _ in false }, adopt: { _ in false },
                                 end: { ended.append($1) })
            return ended
        }
        await fulfillment(of: [reading], timeout: 2)
        manager.startSession(sessionID: "hermes:default:root", server: serverA, destinationURL: nil, pushSessionID: "tip",
                             sessionTitle: "Run", turn: "1000.0", startedAt: .now)
        manager.movePushSession(to: "tip-2")
        release?.resume(returning: [])
        let ended = await settling.value
        XCTAssertEqual(ended, [])
        XCTAssertEqual(wire.calls.map(\.action), [])
        XCTAssertEqual(pushKeys.pushTarget(for: attributes)?.sessionID, "tip-2")
    }

    func testColdLaunchKeepsAnActivityAChatTookOverDuringItsRetirement() async throws {
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let pushKeys = LiveActivityPushKeys(defaults: try XCTUnwrap(UserDefaults(suiteName: "PushRegistrationTests-\(UUID())")))
        let wire = ActivityRelaySpy()
        let manager = AgentLiveActivityManager(pushKeys: pushKeys,
                                               pushRegistrar: PushActivityRegistrar(relay: wire, pairing: { [serverA] in $0 == serverA ? keys : nil }))
        let attributes = AgentRunActivityAttributes(sessionID: "hermes:default:root", sessionTitle: "Run",
                                                    streamID: "1000.0", startedAt: .now, server: serverA,
                                                    pushSessionID: "tip")
        let leftover = manager.leftover(id: "persisted", attributes: attributes, isFinished: false)
        wire.deleteHold = { @MainActor [weak manager, serverA] in
            manager?.startSession(sessionID: "hermes:default:root", server: serverA, destinationURL: nil, pushSessionID: "tip",
                                 sessionTitle: "Run", turn: "1000.0", startedAt: .now)
        }
        var ended: [LeftoverLiveActivityAction] = []
        var reclaimed: [String] = []
        await manager.settle([leftover], checking: AgentLiveActivityManager.HermesRunCheck(server: serverA) { _ in [] }, isFinished: { _ in false },
                             adopt: { _ in false }, end: { ended.append($1) }, reclaimed: { reclaimed.append($0.id) })
        XCTAssertEqual(ended, [])
        XCTAssertEqual(reclaimed, ["persisted"])
        XCTAssertEqual(pushKeys.pushTarget(for: attributes)?.sessionID, "tip", "the chat's key stays recorded")
    }

    func testRelaunchedActivityCleanupSparesARegistrationInFlightForTheSameSession() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let entered = expectation(description: "PUT entered")
        var release: CheckedContinuation<Void, Never>?
        wire.hold = {
            await withCheckedContinuation { continuation in
                release = continuation
                entered.fulfill()
            }
        }
        let register = Task { await registrar.register(owner: "new", server: serverA, sessionID: "runtime", token: "token") }
        await fulfillment(of: [entered], timeout: 2)
        let retire = Task { await registrar.retire(owner: "persisted", server: serverA, sessionID: "runtime") }
        await Task.yield()
        release?.resume()
        await register.value
        await retire.value
        XCTAssertEqual(wire.calls.map(\.action), ["put:token"])
        XCTAssertTrue(registrar.isRegistered("new"))
    }

    func testRelaunchedActivityCleanupDeletesTheRouteWhenTheReplacementFails() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        let entered = expectation(description: "PUT entered")
        var release: CheckedContinuation<Void, Never>?
        wire.hold = {
            await withCheckedContinuation { continuation in
                release = continuation
                entered.fulfill()
            }
        }
        wire.failure = true
        let register = Task { await registrar.register(owner: "new", server: serverA, sessionID: "runtime", token: "token") }
        await fulfillment(of: [entered], timeout: 2)
        let retire = Task { await registrar.retire(owner: "persisted", server: serverA, sessionID: "runtime") }
        await Task.yield()
        release?.resume()
        await register.value
        await retire.value
        XCTAssertEqual(wire.calls.map(\.action), ["put:token", "delete"])
        XCTAssertFalse(registrar.isRegistered("new"))
    }

    func testRemovingASharedEntryKeepsTheOtherEntrysActivityRoute() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "tip", token: "a")
        await registrar.register(owner: "a", server: serverA, sessionID: "tip-2", token: "a")
        wire.failure = true
        await registrar.retire(owner: "a")
        wire.failure = false
        await registrar.register(owner: "b", server: serverB, sessionID: "tip-2", token: "b")
        await registrar.forget(server: serverA)
        XCTAssertEqual(wire.calls.map(\.action), ["put:a", "delete", "put:a", "delete", "delete", "put:b"])
        XCTAssertEqual(wire.calls.map(\.session), ["tip", "tip", "tip-2", "tip-2", "tip-2", "tip-2"])
        XCTAssertTrue(registrar.isRegistered("b"))
    }

    func testCleanupOnASharedEntrySparesTheRouteTheOtherEntryReplaced() async {
        let wire = ActivityRelaySpy()
        let keys = PushPairing(relayURL: relay, installKey: installA, previewKey: "k", registeredToken: "device")
        let registrar = PushActivityRegistrar(relay: wire, pairing: { _ in keys })
        await registrar.register(owner: "a", server: serverA, sessionID: "runtime", token: "a")
        await registrar.register(owner: "b", server: serverB, sessionID: "runtime", token: "b")
        await registrar.retire(owner: "a")
        await registrar.retire(owner: "persisted", server: serverA, sessionID: "runtime")
        await registrar.forget(server: serverA)
        XCTAssertEqual(wire.calls.map(\.action), ["put:a", "put:b"])
        XCTAssertTrue(registrar.isRegistered("b"))
    }

    func testPairingsRoundTripPerServerInTheSharedAccessGroup() throws {
        let store = try XCTUnwrap(KeychainPushPairingStore(), "the app build must declare a Keychain access group")
        addTeardownBlock { [serverA, serverB] in
            await MainActor.run {
                try? store.remove(for: serverA)
                try? store.remove(for: serverB)
            }
        }
        do {
            try store.save(PushPairing(relayURL: relay, installKey: installA, previewKey: "keyA"), for: serverA)
        } catch {
            throw XCTSkip("Keychain access groups need a signed build: \(error)")
        }
        try store.save(PushPairing(relayURL: relay, installKey: installB, previewKey: "keyB"), for: serverB)

        XCTAssertEqual(try store.pairing(for: serverA)?.installKey, installA)
        XCTAssertEqual(try store.pairing(for: serverB)?.previewKey, "keyB")
        let all = try store.allPairings()
        XCTAssertEqual(all[serverA]?.installKey, installA)
        XCTAssertEqual(all[serverB]?.installKey, installB)

        try store.remove(for: serverA)
        XCTAssertNil(try store.pairing(for: serverA))
        XCTAssertEqual(try store.pairing(for: serverB)?.installKey, installB)
    }

    func testScopedKeysRoundTripThroughTheServerURL() {
        let key = KeychainPushPairingStore.key(for: serverA)
        XCTAssertEqual(KeychainPushPairingStore.scope(fromKey: key), serverA.absoluteString)
        XCTAssertNil(KeychainPushPairingStore.scope(fromKey: "custom_headers::https://a.example.com"))
    }
}

@MainActor
private final class Harness {
    let store = InMemoryPushPairingStore()
    let relay = RecordingPushRelay()
    let remoteNotifications = RecordingRemoteNotifications()
    let authorization = StubNotificationAuthorization()
    let registrar: PushRegistrar

    let avatars: PushAvatarPublisher

    init(avatarDirectory: URL? = nil) {
        avatars = PushAvatarPublisher(directory: avatarDirectory, forgetDonations: { _ in }) { [store] server in
            guard let generation = store.pairings[server]?.notificationGeneration else { return nil }
            return .init(server: server.absoluteString, generation: generation)
        }
        registrar = PushRegistrar(
            store: store,
            relay: relay,
            remoteNotifications: remoteNotifications,
            authorization: authorization,
            identity: PushBuildIdentity(bundleID: "com.uzairansar.hermesmobile", environment: .sandbox),
            avatars: avatars
        )
    }

    func pairing(install: String, registeredToken: String? = nil) -> PushPairing {
        PushPairing(
            relayURL: URL(string: "https://relay.example.com")!,
            installKey: install,
            previewKey: "preview",
            registeredToken: registeredToken
        )
    }

    func deliverTokenOnRegister(_ hex: String) {
        remoteNotifications.onRegister = { [weak self] in
            Task { @MainActor in self?.registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: hex)) }
        }
    }

    func deliverToken(_ hex: String) async {
        registrar.didRegisterForRemoteNotifications(deviceToken: Data(hex: hex))
        await registrar.finishPendingRegistrations()
    }
}

@MainActor
private final class InMemoryPushPairingStore: PushPairingStoring {
    var pairings: [URL: PushPairing] = [:]
    var saveError: (any Error)?
    var failedSaveAttempts: Set<Int> = []
    private var saveAttempts = 0

    func pairing(for server: URL) throws -> PushPairing? { pairings[server] }
    func save(_ pairing: PushPairing, for server: URL) throws {
        saveAttempts += 1
        if failedSaveAttempts.contains(saveAttempts) { throw PushRelayError.transport }
        if let saveError { throw saveError }
        pairings[server] = pairing
    }
    func remove(for server: URL) throws { pairings[server] = nil }
    var allPairingsError: (any Error)?
    func allPairings() throws -> [URL: PushPairing] {
        if let allPairingsError { throw allPairingsError }
        return pairings
    }
}

@MainActor
private final class RecordingPushRelay: PushRelayRegistering {
    struct Registration: Equatable {
        let token: String
        let installKey: String
        let environment: PushEnvironment
        let bundleID: String
        let preferences: PushPreferences
    }

    struct Deletion: Equatable {
        let token: String
        let installKey: String
    }

    private(set) var registrations: [Registration] = []
    private(set) var deletions: [Deletion] = []
    var registerError: (any Error)?
    var failedRegisterAttempts: Set<Int> = []
    private var registerAttempts = 0
    var deleteError: (any Error)?

    func reset() {
        registrations = []
        deletions = []
    }

    var duringRegister: (() async -> Void)?

    func registerDevice(token: String, identity: PushBuildIdentity, pairing: PushPairing) async throws {
        registerAttempts += 1
        if failedRegisterAttempts.contains(registerAttempts) { throw PushRelayError.transport }
        if let duringRegister {
            self.duringRegister = nil
            await duringRegister()
        }
        if let registerError { throw registerError }
        registrations.append(Registration(token: token, installKey: pairing.installKey,
                                          environment: identity.environment, bundleID: identity.bundleID,
                                          preferences: pairing.effectivePreferences))
    }

    var duringDelete: (() async -> Void)?

    func deleteDevice(token: String, pairing: PushPairing) async throws {
        if let duringDelete {
            self.duringDelete = nil
            await duringDelete()
        }
        if let deleteError { throw deleteError }
        deletions.append(Deletion(token: token, installKey: pairing.installKey))
    }


}

@MainActor
private final class RecordingRemoteNotifications: RemoteNotificationRegistering {
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    var onRegister: (() -> Void)?

    func registerForRemoteNotifications() {
        registerCount += 1
        onRegister?()
    }

    func unregisterForRemoteNotifications() {
        unregisterCount += 1
    }
}

private struct StubNotificationAuthorization: ResponseCompletionNotificationScheduling {
    final class Box: @unchecked Sendable { var granted = true }
    private let box = Box()
    var granted: Bool {
        get { box.granted }
        nonmutating set { box.granted = newValue }
    }

    func authorizationStatus() async -> UNAuthorizationStatus { granted ? .authorized : .denied }
    func requestAuthorization() async -> Bool { granted }
    func schedule(_ request: ResponseCompletionNotificationRequest) async {}
}

private final class TestBundle: Bundle, @unchecked Sendable {
    private let values: [String: String]

    init(values: [String: String]) {
        self.values = values
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func object(forInfoDictionaryKey key: String) -> Any? { values[key] }
    override var bundleIdentifier: String? { values["CFBundleIdentifier"] ?? "com.uzairansar.hermesmobile" }
}

private final class RecordedRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: URLRequest?
    private var recordedBody: Data?

    func store(_ request: URLRequest) {
        let body = apiTestBodyData(from: request)
        lock.withLock {
            recorded = request
            recordedBody = body
        }
    }

    var request: URLRequest? { lock.withLock { recorded } }
    var body: Data? { lock.withLock { recordedBody } }
}

private extension Data {
    init(hex: String) {
        precondition(hex.count.isMultiple(of: 2), "device token fixtures are whole bytes")
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex), index < hex.endIndex {
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                preconditionFailure("device token fixtures are hex")
            }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

private func XCTAssertThrowsErrorAsync<T, E: Error & Equatable>(
    _ expression: @autoclosure () async throws -> T,
    _ expected: E,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("expected \(expected), got \(error)", file: file, line: line)
    }
}

@MainActor private final class ActivityRelaySpy: PushActivityRelaying {
    struct Call { let action: String; let install: String; let session: String }
    var calls: [Call] = []
    var hold: (() async -> Void)?
    var deleteHold: (() async -> Void)?
    var failure = false
    func registerActivity(token: String, sessionID: String, deviceToken: String, pairing: PushPairing) async throws {
        calls.append(Call(action: "put:" + token, install: pairing.installKey, session: sessionID))
        await hold?()
        if failure { throw PushRelayError.transport }
    }
    func deleteActivity(sessionID: String, deviceToken: String, pairing: PushPairing) async throws {
        calls.append(Call(action: "delete", install: pairing.installKey, session: sessionID))
        await deleteHold?()
        if failure { throw PushRelayError.transport }
    }
}

private final class CompletionScheduler: ResponseCompletionNotificationScheduling {
    var count = 0
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization() async -> Bool { true }
    func schedule(_ request: ResponseCompletionNotificationRequest) async { count += 1 }
}
