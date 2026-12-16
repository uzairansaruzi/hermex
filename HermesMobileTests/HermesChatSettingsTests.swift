import XCTest
import Observation
@testable import HermesMobile

@MainActor final class HermesChatSettingsTests: XCTestCase {
    func testCatalogSkipsUnauthenticatedProvidersAndUnavailableModels() {
        let catalog = HermesModelCatalog(Self.catalog)
        XCTAssertEqual(catalog.groups.map(\.id), ["anthropic", "nous"])
        XCTAssertEqual(catalog.groups.map { $0.models.map(\.id) }, [["claude-sonnet", "claude-opus"], ["hermes-4-70b"]],
                       "openrouter has no credential; hermes-4-405b is paid on a free tier")
        XCTAssertEqual(catalog.active, ModelCatalogOption(id: "claude-sonnet", displayName: "claude-sonnet",
                                                          providerID: "anthropic"))
        let opus = ModelCatalogOption(id: "claude-opus", displayName: "claude-opus", providerID: "anthropic")
        XCTAssertEqual(catalog.capabilities[opus.favoriteKey]?["fast"].flag, true)
    }

    func testCatalogMarksModelsTheBreakerHasBenched() {
        let catalog = HermesModelCatalog(.object(["providers": .array([
            .object(["slug": .string("gpud"), "name": .string("llmbox 3090 (gpud)"),
                     "models": .array([.string("claude-sub/sonnet-5.5"), .string("claude-sub/opus-5.5")]),
                     "breaker": .object(["models": .object([
                        "claude-sub/sonnet-5.5": .object([
                            "opened_at": .string("2026-12-16T15:00:00+00:00"),
                            "backoff_until": .string("2026-12-16T15:05:00+00:00"),
                        ]),
                     ])]),
                     ]),
        ])]))
        let models = catalog.groups.first?.models ?? []
        XCTAssertEqual(models.map(\.rateLimited), [true, false])
    }

    func testTheModelChipListsTheSessionsCatalog() async {
        let chat = await openChat()
        XCTAssertEqual(chat.model.composerModelGroups.map(\.id), ["anthropic", "nous"])
        XCTAssertEqual(chat.model.selectedModelID, "claude-sonnet")
        XCTAssertEqual(chat.model.selectedModelProviderID, "anthropic")
        XCTAssertEqual(chat.model.selectedModelTitle, "claude-sonnet")
        XCTAssertEqual(chat.writes("model.options"), [["session_id": .string("runtime"), "profile": .string("work")]])
    }

    func testAPickSendsOneSessionScopedConfigSet() async {
        let chat = await openChat()
        chat.host.always("config.set", .init(result: Self.modelReply()))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        let picked = await chat.model.selectComposerModel(Self.opus)
        XCTAssertTrue(picked)
        XCTAssertEqual(chat.writes("config.set"), [[
            "session_id": .string("runtime"), "profile": .string("work"), "scope": .string("session"),
            "key": .string("model"), "value": .string("claude-opus --provider anthropic --session"),
            "confirm_expensive_model": .bool(false)
        ]])
        XCTAssertEqual(chat.model.selectedModelID, "claude-opus")
        assertNeverWritesHostDefaults(chat)
    }

    func testAnAcceptedSwitchReachesRecentOnceAfterACatalogReadFails() async {
        let chat = await openChat()
        let recents = ModelRecentsStore(server: Self.server)
        chat.host.next("config.set", .init(result: Self.modelReply()))
        chat.host.next("model.options", .init(error: 5000, message: "catalog unavailable"))

        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertTrue(recents.recentKeys.isEmpty)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await chat.turn.settings.controls.reload()
        XCTAssertNil(chat.turn.settings.controls.errorMessage)
        XCTAssertEqual(recents.recentKeys, [Self.opus.favoriteKey, Self.sonnet.favoriteKey])

        recents.removeRecent(for: Self.opus)
        await chat.turn.settings.controls.reload()
        XCTAssertEqual(recents.recentKeys, [Self.sonnet.favoriteKey])
    }

    func testWithoutModelReportsRecoveryKeepsTheNewEffortInTheSessionOnly() async {
        let chat = await switchWithCatalogOutage(fast: false)
        let presets = ModelPresetStore(server: Self.server)

        chat.host.next("config.set", .init(result: Self.effortReply("low")))
        _ = await chat.model.selectReasoningEffort("low")

        chat.host.always("config.set", .init(result: Self.fastReply("fast")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await chat.turn.settings.controls.reload()
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").filter { $0["key"] == .string("reasoning") }.map { $0["value"] }, [.string("low")])
        XCTAssertEqual(chat.turn.settings.controls.effort, "low")
        XCTAssertEqual(chat.model.composerFastMode, true)
        XCTAssertNil(presets.preset(for: Self.sonnet.favoriteKey))
        XCTAssertEqual(presets.preset(for: Self.opus.favoriteKey), ModelPreset(effort: "high", fast: true))
        XCTAssertEqual(ModelRecentsStore(server: Self.server).recentKeys.first, Self.opus.favoriteKey)
    }

    func testAnotherClientsRoundTripDoesNotMoveSettingsToAnUnverifiedModel() async {
        let chat = await switchWithCatalogOutage(fast: true)
        chat.host.always("model.options", .init(error: 5000, message: "catalog unavailable"))
        chat.receive(event(2, "session.info", ["model": .string("claude-sonnet"), "fast": .bool(true),
                                               "reasoning_effort": .string("medium")]))
        await waitUntil("Sonnet") { chat.turn.settings.controls.effort == "medium" }
        chat.host.next("config.set", .init(result: Self.effortReply("low")))
        chat.host.next("config.set", .init(result: Self.fastReply("normal")))
        let effortChanged = await chat.model.selectReasoningEffort("low")
        let fastChanged = await chat.model.selectFastMode(false)
        XCTAssertTrue(effortChanged && fastChanged)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        chat.receive(event(3, "session.info", ["model": .string("claude-opus"), "fast": .bool(true)]))
        await waitUntil("Opus") { chat.model.selectedModelID == Self.opus.id }
        await chat.turn.settings.presetApplication?.value
        let presets = ModelPresetStore(server: Self.server)
        XCTAssertEqual(presets.preset(for: Self.opus.favoriteKey), ModelPreset(effort: "high", fast: true))
        XCTAssertNil(presets.preset(for: Self.sonnet.favoriteKey))
    }

    func testFastEditAfterAFailedConflictRefreshIsSavedForTheVerifiedModel() async {
        let chat = await switchWithCatalogOutage(fast: true)
        let refresh = expectation(description: "Checking the model reported by the other client")
        chat.host.expect(refresh, onNext: "model.options")
        chat.host.next("model.options", .init(error: 5000, message: "catalog unavailable"))
        chat.receive(event(2, "session.info", ["model": .string("hermes-4-70b"), "provider": .string("nous"),
                                               "fast": .bool(true)]))
        await fulfillment(of: [refresh], timeout: 5)
        await waitUntil("Fast available") { chat.model.composerMayChangeFastMode }

        chat.host.always("model.options", .init(result: Self.catalog(active: "hermes-4-70b", provider: "nous")))
        chat.host.next("config.set", .init(result: Self.fastReply("normal")))
        _ = await chat.model.selectFastMode(false)

        let presets = ModelPresetStore(server: Self.server)
        XCTAssertEqual(chat.model.selectedModelID, "hermes-4-70b")
        XCTAssertEqual(presets.preset(for: ModelFavoriteKey(modelID: "hermes-4-70b", providerID: "nous"))?.fast, false)
        XCTAssertEqual(presets.preset(for: Self.opus.favoriteKey)?.fast, true)
        XCTAssertNil(presets.preset(for: Self.sonnet.favoriteKey))
    }

    func testCatalogRecoveryWhileTurningOffFastStillRestoresTheSavedEffort() async {
        let chat = await switchWithCatalogOutage(fast: true)
        let change = await turnOffFastWithReplyHeld(chat)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await chat.turn.settings.controls.reload()
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        chat.host.allow("config.set")
        chat.host.releaseWithheld("config.set")
        _ = await change.value
        await chat.turn.settings.presetApplication?.value

        XCTAssertEqual(chat.model.composerFastMode, false)
        XCTAssertEqual(chat.turn.settings.controls.effort, "high")
        XCTAssertEqual(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey),
                       ModelPreset(effort: "high", fast: true))
    }

    func testAFastReplyLeavesAnOverlappingCatalogReadAbleToConfirmTheSwitch() async {
        let chat = await switchWithCatalogOutage(fast: true)
        let change = await turnOffFastWithReplyHeld(chat)
        let reading = expectation(description: "Opening All models")
        chat.host.withhold("model.options")
        chat.host.expect(reading, onNext: "model.options")
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        let catalog = Task { await chat.model.refreshModelCatalogForPickerOpen() }
        await fulfillment(of: [reading], timeout: 5)

        chat.host.allow("config.set")
        chat.host.releaseWithheld("config.set")
        _ = await change.value
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        chat.host.allow("model.options")
        chat.host.releaseWithheld("model.options")
        await catalog.value
        await chat.turn.settings.presetApplication?.value

        XCTAssertEqual(chat.model.selectedModelID, "claude-opus")
        XCTAssertEqual(ModelRecentsStore(server: Self.server).recentKeys.first, Self.opus.favoriteKey)
        XCTAssertEqual(chat.turn.settings.controls.effort, "high")
    }

    func testAnExpensiveModelAsksFirst() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.next("config.set", .init(result: Self.modelReply(confirm: true)))

        let picked = await chat.model.selectComposerModel(Self.opus)
        XCTAssertFalse(picked)
        XCTAssertEqual(controls.confirmation?.message, "Opus costs about 5x more.")
        controls.cancelConfirmation()
        XCTAssertEqual(chat.writes("config.set").count, 1, "cancel sends nothing")

        chat.host.next("config.set", .init(result: Self.modelReply(confirm: true)))
        _ = await chat.model.selectComposerModel(Self.opus)
        chat.host.next("config.set", .init(result: Self.modelReply()))
        await controls.confirm()
        XCTAssertEqual(chat.writes("config.set").map { $0["confirm_expensive_model"] },
                       [.bool(false), .bool(false), .bool(true)])
        XCTAssertNil(controls.errorMessage)
    }

    func testACanonicalExpensiveModelConfirmsWithExactlyTheHostsToken() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        func asks(_ token: String) -> BotSocketHost.Reply {
            .init(result: .object(["session_id": .string("tip"), "operation": .string("model"),
                                   "status": .string("confirmation_required"), "confirm_required": .bool(true),
                                   "confirm": .string(token), "confirm_message": .string("Opus costs about 5x more.")]))
        }
        chat.host.next("session.mutate", asks("t1"))
        chat.host.next("session.mutate", asks("t2"))
        chat.host.next("session.mutate", .init(result: try settingsFixture("model")["result"]))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        func tapChangeModel() async throws {
            let shown = try XCTUnwrap(controls.confirmation)
            controls.cancelConfirmation()
            await controls.confirm(shown)
        }
        let picked = await chat.model.selectComposerModel(Self.opus)
        XCTAssertFalse(picked)
        XCTAssertEqual(controls.confirmation?.message, "Opus costs about 5x more.")
        try await tapChangeModel()
        XCTAssertTrue(ModelRecentsStore(server: Self.server).recentKeys.isEmpty)
        XCTAssertNotNil(controls.confirmation, "a stale token is asked about again")
        try await tapChangeModel()
        XCTAssertNil(controls.confirmation)

        let edits = chat.writes("session.mutate")
        XCTAssertEqual(edits.map { $0["operation"] }, Array(repeating: .string("model"), count: 3))
        XCTAssertEqual(edits.map { $0["payload"]?["confirm"] }, [.null, .string("t1"), .string("t2")])
        XCTAssertEqual(edits.first?["payload"]?["model"], .string("claude-opus"))
        XCTAssertEqual(edits.first?["expected_generation"], .number(1))
        XCTAssertEqual(chat.writes("config.set"), [], "the host refuses config.set model")
        XCTAssertEqual(chat.model.selectedModelID, "claude-opus")
        XCTAssertEqual(ModelRecentsStore(server: Self.server).recentKeys, [Self.opus.favoriteKey, Self.sonnet.favoriteKey])
    }

    func testADeferredCanonicalPickAsksAtTheTurnsEndAndConfirmsWithItsToken() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.next("session.mutate", .init(result: .object(["session_id": .string("tip"), "operation": .string("model"),
                                                                "status": .string("deferred"), "revision": .number(2)])))
        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertEqual(chat.model.composerConfigurationNotice, "Switches to Opus after this response.")
        XCTAssertNil(controls.confirmation)

        chat.turn.settings.disconnect()
        chat.receive(.object(["session_id": .string("tip"), "seq": .number(1), "type": .string("session.info"),
                              "payload": .object(["running": .bool(false), "model": .string("claude-sonnet")])]))
        chat.receive(.object(["session_id": .string("tip"), "seq": .number(2), "type": .string("session.updated"),
                              "payload": .object(["status": .string("confirmation_required"), "confirm_required": .bool(true),
                                                  "confirm": .string("t9"), "confirm_message": .string("Opus costs about 5x more."),
                                                  "payload": .object(["model": .string("claude-opus"), "provider": .string("anthropic")])])]))
        XCTAssertNil(controls.confirmation)
        await chat.turn.settings.connect(runtime: "tip", attempt: chat.turn.engine.generation)
        let shown = try XCTUnwrap(controls.confirmation)
        XCTAssertEqual(shown.message, "Opus costs about 5x more.")
        chat.host.next("session.mutate", .init(result: try settingsFixture("model")["result"]))
        controls.cancelConfirmation()
        await controls.confirm(shown)
        XCTAssertEqual(chat.writes("session.mutate").last?["payload"]?["confirm"], .string("t9"))
    }

    func testARefusedCanonicalModelEditKeepsTheModelAndTheNextPickCarriesTheNewFences() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.next("session.mutate", .init(error: 4001, message: "revision_conflict", data: .object([
            "reason": .string("revision_conflict"), "revision": .number(5), "execution_generation": .number(3)
        ])))
        let refused = await chat.model.selectComposerModel(Self.opus)
        XCTAssertFalse(refused)
        XCTAssertEqual(controls.errorMessage, "This chat changed on the server. Reopen it and try again.")
        XCTAssertNotEqual(chat.model.selectedModelID, "claude-opus")
        XCTAssertEqual(chat.writes("session.mutate").count, 1, "nothing was resent")

        chat.host.next("session.mutate", .init(result: try settingsFixture("model")["result"]))
        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertEqual(chat.writes("session.mutate").last?["expected_revision"], .number(5))
        XCTAssertEqual(chat.writes("session.mutate").last?["expected_generation"], .number(3))
    }

    func testAModelPickAfterAThinkingChangeCarriesTheFencesTheHostAnnounced() async throws {
        let chat = await openChat(canonical: true)
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectReasoningEffort("high")
        chat.receive(Self.frame(1, "session.updated", ["operation": .string("reasoning"), "effort": .string("high"),
                                                       "revision": .number(3), "execution_generation": .number(2)]))

        chat.host.next("session.mutate", .init(result: try settingsFixture("model")["result"]))
        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertEqual(chat.writes("session.mutate").last?["expected_revision"], .number(3))
        XCTAssertEqual(chat.writes("session.mutate").last?["expected_generation"], .number(2))
    }

    func testACanonicalFastToggleSendsNoScope() async throws {
        let chat = await openChat(canonical: true)
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await chat.turn.settings.controls.reload()
        chat.receive(.object(["session_id": .string("tip"), "seq": .number(1), "type": .string("session.info"),
                              "payload": .object(["fast": .bool(true)])]))
        await waitUntil("fast") { chat.model.composerFastMode == true }
        chat.host.always("config.set", .init(result: try settingsFixture("fast_normal")["result"]))

        let off = await chat.model.selectFastMode(false)
        XCTAssertTrue(off)
        XCTAssertEqual(chat.model.composerFastMode, false)
        XCTAssertEqual(chat.writes("config.set").first?["key"], .string("fast"))
        XCTAssertNil(chat.writes("config.set").first?["scope"])
        assertNeverWritesHostDefaults(chat)
    }

    func testADeferredPickShowsUntilTheResponseEnds() async {
        let chat = await openChat()
        chat.host.always("config.set", .init(result: Self.modelReply(deferred: true)))

        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertEqual(chat.model.selectedModelID, "claude-opus")
        XCTAssertEqual(chat.model.composerConfigurationNotice, "Switches to Opus after this response.")

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        chat.receive(event(1, "session.info", ["running": .bool(false), "model": .string("claude-opus")]))
        await waitUntil("applied") { chat.model.composerConfigurationNotice == nil }
        XCTAssertEqual(chat.model.selectedModelID, "claude-opus")
    }

    func testSlashModelUsesTheSamePick() async {
        let chat = await openChat()
        chat.host.always("config.set", .init(result: Self.modelReply()))

        let unknown = await chat.model.executeSlashCommand(Self.command("model"), args: "gpt-x")
        XCTAssertEqual(unknown, .unsupported(friendlyMessage: "This host doesn't offer a model named gpt-x."))
        XCTAssertEqual(chat.writes("config.set"), [])

        let switched = await chat.model.executeSlashCommand(Self.command("model"), args: "opus")
        XCTAssertEqual(switched, .executed(message: nil))
        XCTAssertEqual(chat.writes("config.set").map { $0["value"] },
                       [.string("claude-opus --provider anthropic --session")])
    }

    func testTheEffortLadderFollowsTheModelsCapabilities() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        XCTAssertTrue(chat.model.showsReasoningEffortControl)
        XCTAssertEqual(chat.model.composerSupportedReasoningEfforts, HermesModelCatalog.effortLevels)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await controls.reload()
        XCTAssertTrue(chat.model.showsReasoningEffortControl)
        XCTAssertEqual(chat.model.composerSupportedReasoningEfforts,
                       ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"])

        chat.host.always("model.options", .init(result: Self.catalog(active: "hermes-4-70b", provider: "nous")))
        await controls.reload()
        XCTAssertFalse(chat.model.showsReasoningEffortControl)
    }

    func testAnEffortPickSendsOneSessionScopedConfigSet() async {
        let chat = await openChat()
        chat.host.always("config.set", .init(result: Self.effortReply("high")))

        let picked = await chat.model.selectReasoningEffort("high")
        XCTAssertTrue(picked)
        XCTAssertEqual(chat.writes("config.set"), [[
            "session_id": .string("runtime"), "profile": .string("work"), "scope": .string("session"),
            "key": .string("reasoning"), "value": .string("high")
        ]])
        XCTAssertEqual(chat.model.composerReasoningEffort, "high")
        let methods = chat.host.requests.compactMap { $0["method"].text }
        XCTAssertLessThan(methods.firstIndex(of: "session.create") ?? .max, methods.firstIndex(of: "config.set") ?? -1)
        XCTAssertFalse(methods.contains("prompt.submit"))
        let again = await chat.model.selectReasoningEffort("high")
        XCTAssertFalse(again, "the same level is not resent")

        chat.turn.settings.disconnect()
        let offline = await chat.model.selectReasoningEffort("low")
        XCTAssertFalse(offline)
        XCTAssertEqual(chat.writes("config.set").count, 1)
        assertNeverWritesHostDefaults(chat)
    }

    func testFoldingBackToCompactKeepsTheSessionWithItsChosenEffortUntilExit() async {
        let chat = await openChat()
        let continuity = ChatContinuity()
        let split = UUID(), compact = UUID()
        continuity.viewAppeared(split, model: chat.model) { _, _ in }
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        let picked = await chat.model.selectReasoningEffort("high")
        XCTAssertTrue(picked)

        _ = continuity.viewDisappeared(split)
        continuity.viewAppeared(compact, model: chat.model) { _, _ in }
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertFalse(chat.model.isActiveStreamConnectionSuspended)
        XCTAssertEqual(chat.model.composerReasoningEffort, "high")

        _ = continuity.viewDisappeared(compact)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertTrue(chat.model.isActiveStreamConnectionSuspended)
    }

    func testTheChipShowsTheLevelTheHostSent() async {
        let chat = await openChat()
        chat.receive(event(1, "session.info", ["reasoning_effort": .string("xhigh"),
                                               "reasoning_effort_wire": .string("high")]))
        await waitUntil("info") { chat.model.composerReasoningEffort == "xhigh" }
        XCTAssertEqual(chat.model.composerSentReasoningEffort, "high")

        chat.receive(event(2, "session.info", ["reasoning_effort": .string("high"),
                                               "reasoning_effort_wire": .string("high")]))
        await waitUntil("matching") { chat.model.composerReasoningEffort == "high" }
        XCTAssertNil(chat.model.composerSentReasoningEffort)

        chat.receive(event(3, "session.info", ["reasoning_effort": .string("ultra"),
                                               "reasoning_effort_wire": .string("")]))
        await waitUntil("unreported") { chat.model.composerReasoningEffort == "ultra" }
        XCTAssertNil(chat.model.composerSentReasoningEffort)

        chat.receive(event(4, "session.info", ["reasoning_effort": .string("ultra"),
                                               "reasoning_effort_wire": .string("max")]))
        await waitUntil("lowered") { chat.model.composerSentReasoningEffort == "max" }
        chat.host.always("config.set", .init(result: Self.modelReply()))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertNil(chat.model.composerSentReasoningEffort)
    }

    func testSlashReasoningSetsALevelAndRefusesDisplayWords() async {
        let chat = await openChat()
        chat.host.always("config.set", .init(result: Self.effortReply("max")))

        for word in ["show", "hide", "off"] {
            let refused = await chat.model.executeSlashCommand(Self.command("reasoning"), args: word)
            XCTAssertEqual(refused, .unsupported(friendlyMessage:
                "On a Hermes host, /reasoning \(word) changes display settings for every client, so Hermex doesn't send it."))
        }
        let usage = await chat.model.executeSlashCommand(Self.command("reasoning"), args: "")
        XCTAssertEqual(usage, .unsupported(friendlyMessage: "Usage: /reasoning none|minimal|low|medium|high|xhigh|max|ultra"))
        XCTAssertEqual(chat.writes("config.set"), [])

        let set = await chat.model.executeSlashCommand(Self.command("reasoning"), args: "MAX")
        XCTAssertEqual(set, .executed(message: nil))
        XCTAssertEqual(chat.writes("config.set").map { $0["value"] }, [.string("max")])
        XCTAssertEqual(chat.model.composerReasoningEffort, "max")
    }

    func testSlashReasoningWaitsForTheRunningReply() async {
        let chat = await openChat()
        chat.receive(event(1, "message.start"))
        await waitUntil("running") { chat.model.activeStreamID != nil }

        let refused = await chat.model.executeSlashCommand(Self.command("reasoning"), args: "high")
        XCTAssertEqual(refused, .unsupported(friendlyMessage: "Wait for the current response to finish before changing reasoning."))
        XCTAssertEqual(chat.writes("config.set"), [])
    }

    func testPickingAModelWithAPresetSendsItsEffortThenFast() async throws {
        let chat = await openChat()
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        ModelPresetStore(server: Self.server).record(fast: true, for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["fast": .bool(false)]))
        await waitUntil("info") { chat.model.hermesSettings?.controls.fast == false }
        chat.host.next("config.set", .init(result: Self.modelReply(), before: [
            event(2, "session.info", ["model": .string("claude-opus"), "fast": .bool(false)])
        ]))
        chat.host.next("config.set", .init(result: Self.effortReply("high")))
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("reasoning"), .string("fast")])
        XCTAssertEqual(chat.writes("config.set").map { $0["value"] }.dropFirst(),
                       [.string("high"), .string("fast")])
        XCTAssertEqual(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey),
                       ModelPreset(effort: "high", fast: true))
        XCTAssertNil(ModelPresetStore(server: Self.server).preset(for: Self.sonnet.favoriteKey))
    }

    func testAPickWithoutAModelReportStillAppliesAndRemembers() async throws {
        let chat = await openChat()
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["model": .string("claude-sonnet"), "fast": .bool(false)]))
        await waitUntil("info") { chat.model.hermesSettings?.controls.fast == false }
        chat.host.next("config.set", .init(result: Self.modelReply()))
        chat.host.next("config.set", .init(result: Self.effortReply("high")))
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("reasoning")])
        _ = await chat.model.selectFastMode(true)
        XCTAssertEqual(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey),
                       ModelPreset(effort: "high", fast: true))
    }

    func testACanonicalPickAppliedAtOnceAppliesItsPreset() async throws {
        let chat = await openChat(canonical: true)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("session.mutate", .init(result: try settingsFixture("model")["result"], before: [
            .object(["session_id": .string("tip"), "seq": .number(1), "type": .string("session.info"),
                     "payload": .object(["model": .string("claude-opus"), "provider": .string("anthropic")])])
        ]))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("reasoning")])
    }

    func testAModelLessInfoAfterAnotherClientsSwitchStillRemembersNothingForTheOldModel() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.receive(event(1, "session.info", ["model": .string("claude-opus"), "reasoning_effort": .string("low")]))
        chat.receive(event(2, "session.info", ["running": .bool(false), "reasoning_effort": .string("medium")]))
        await waitUntil("info") { controls.effort == "medium" }
        chat.host.always("config.set", .init(result: Self.effortReply("high")))

        _ = await chat.model.selectReasoningEffort("high")
        XCTAssertNil(ModelPresetStore(server: Self.server).preset(for: Self.sonnet.favoriteKey))
    }

    func testAConfirmedPickAppliesItsPreset() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(confirm: true)))
        chat.host.next("config.set", .init(result: Self.modelReply(), before: [
            event(1, "session.info", ["model": .string("claude-opus")])
        ]))
        chat.host.next("config.set", .init(result: Self.effortReply("high")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        XCTAssertNil(chat.turn.settings.presetApplication, "nothing applies while the host asks")
        let shown = try XCTUnwrap(controls.confirmation)
        controls.cancelConfirmation()
        await controls.confirm(shown)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("model"), .string("reasoning")])
        XCTAssertEqual(chat.writes("config.set").last?["value"], .string("high"))
    }

    func testADeferredDashboardPickAppliesItsPresetWhenTheNextTurnRunsIt() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        ModelPresetStore(server: Self.server).record(fast: true, for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["fast": .bool(false), "running": .bool(true)]))
        await waitUntil("info") { controls.fast == false }
        chat.host.next("config.set", .init(result: Self.modelReply(deferred: true)))
        chat.host.next("config.set", .init(result: Self.effortReply("high")))
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        _ = await chat.model.selectComposerModel(Self.opus)

        let ended = expectation(description: "turn-end read")
        chat.host.expect(ended, onNext: "model.options")
        chat.receive(event(2, "session.info", ["model": .string("claude-opus"), "fast": .bool(false), "running": .bool(false)]))
        await fulfillment(of: [ended], timeout: 5)
        await waitUntil("read") { !controls.isLoading }
        XCTAssertNil(chat.turn.settings.presetApplication, "the host still runs claude-sonnet")

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        chat.receive(event(3, "session.info", ["model": .string("claude-opus"), "fast": .bool(false), "running": .bool(true)]))
        await waitUntil("preset") { controls.fast == true }
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("reasoning"), .string("fast")])
        XCTAssertEqual(chat.writes("config.set").map { $0["value"] }.dropFirst(), [.string("high"), .string("fast")])
    }

    func testADeferredCanonicalPickAppliesItsPresetWhenTheHostCommitsIt() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("session.mutate", .init(result: Self.deferredEdit))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)
        let recents = ModelRecentsStore(server: Self.server)
        XCTAssertTrue(recents.recentKeys.isEmpty)

        chat.receive(Self.frame(1, "session.info", ["model": .string("claude-sonnet"), "running": .bool(true)]))
        chat.receive(Self.frame(2, "session.info", ["running": .bool(false)]))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        chat.receive(Self.frame(3, "session.info", ["model": .string("claude-opus"), "provider": .string("anthropic")]))
        await waitUntil("preset") { controls.effort == "high" }
        XCTAssertEqual(recents.recentKeys, [Self.opus.favoriteKey, Self.sonnet.favoriteKey])
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("reasoning")])
    }

    func testADeferredPickAlreadyLiveInTheReadAfterItsAnswerAppliesItsPreset() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("session.mutate", .init(result: Self.deferredEdit))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await waitUntil("preset") { controls.effort == "high" }
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("reasoning")])
    }

    func testANewerPickAskingToConfirmEndsTheDeferredPicksWait() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(deferred: true)))
        _ = await chat.model.selectComposerModel(Self.opus)
        let hermes = ModelCatalogOption(id: "hermes-4-70b", displayName: "hermes-4-70b", providerID: "nous")
        chat.host.next("config.set", .init(result: Self.modelReply(confirm: true)))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(hermes)
        XCTAssertNotNil(controls.confirmation)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await readCatalog(controls, on: chat.host)
        XCTAssertNil(chat.turn.settings.presetApplication)
        XCTAssertNotNil(controls.confirmation)
        XCTAssertEqual(chat.writes("config.set").count, 2)
    }

    func testACanonicalDeferredPickTheHostRefusesAppliesNoPreset() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("session.mutate", .init(result: Self.deferredEdit))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)

        chat.receive(Self.frame(1, "session.updated", ["operation": .string("model"), "status": .string("refused"),
                                                       "reason": .string("model_resolution_failed"),
                                                       "target_model": .string("claude-opus"), "model": .string("claude-sonnet")]))
        XCTAssertEqual(chat.model.selectedModelID, Self.sonnet.id)
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await readCatalog(controls, on: chat.host)
        XCTAssertNil(chat.turn.settings.presetApplication)
        XCTAssertEqual(chat.writes("config.set"), [])
    }

    func testADashboardDeferredPickTheHostDropsAppliesNoPreset() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(deferred: true)))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)

        chat.receive(event(1, "notification.show", ["key": .string("model_switch.dropped"), "level": .string("warn"),
                                                   "text": .string("Stayed on claude-sonnet.")]))
        XCTAssertEqual(chat.model.selectedModelID, Self.sonnet.id)
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await readCatalog(controls, on: chat.host)
        XCTAssertNil(chat.turn.settings.presetApplication)
        XCTAssertEqual(chat.writes("config.set").count, 1)
    }

    func testADropArrivingAfterAGapStillEndsTheDeferredPicksWait() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(deferred: true)))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)

        chat.receive(event(1, "session.info", ["running": .bool(true)]))
        chat.host.next("session.events.since", .init(result: BotFixtureWire.replay(latest: 3)))
        chat.receive(event(3, "notification.show", ["key": .string("model_switch.dropped"), "level": .string("warn"),
                                                   "text": .string("Stayed on claude-sonnet.")]))
        await waitUntil("rebuilt") { chat.turn.engine.connectionState == .connected }
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await readCatalog(controls, on: chat.host)
        XCTAssertNil(chat.turn.settings.presetApplication)
        XCTAssertEqual(chat.writes("config.set").count, 1)
    }

    func testADeferredPicksConfirmationArrivingAfterAGapShowsAfterTheRebuild() async throws {
        let chat = await openChat(canonical: true)
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.next("session.mutate", .init(result: Self.deferredEdit))
        _ = await chat.model.selectComposerModel(Self.opus)

        chat.receive(Self.frame(1, "session.info", ["running": .bool(true)]))
        chat.receive(Self.frame(3, "session.updated", [
            "status": .string("confirmation_required"), "confirm_required": .bool(true), "confirm": .string("t9"),
            "confirm_message": .string("Opus costs about 5x more."),
            "payload": .object(["model": .string("claude-opus"), "provider": .string("anthropic")])]))
        await waitUntil("asked") { controls.confirmation != nil }
        XCTAssertEqual(controls.confirmation?.token, "t9")
        controls.cancelConfirmation()
        XCTAssertEqual(chat.model.selectedModelID, Self.sonnet.id)
        XCTAssertNil(chat.model.composerConfigurationNotice)
    }

    func testADeferredPickReplacedByAThirdModelAppliesNoPreset() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(deferred: true)))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)

        chat.host.always("model.options", .init(result: Self.catalog(active: "hermes-4-70b", provider: "nous")))
        await controls.reload()
        XCTAssertEqual(chat.model.selectedModelID, "hermes-4-70b")
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await readCatalog(controls, on: chat.host)
        XCTAssertEqual(controls.catalog.active?.id, "claude-opus")
        XCTAssertNil(chat.turn.settings.presetApplication)
        XCTAssertEqual(chat.writes("config.set").count, 1)
    }

    private func readCatalog(_ controls: BotChatControls, on host: BotSocketHost) async {
        let read = expectation(description: "catalog read")
        host.expect(read, onNext: "model.options")
        controls.refresh()
        await fulfillment(of: [read], timeout: 5)
        await waitUntil("read") { !controls.isLoading }
    }

    func testAnEffortAndFastPickAreRemembered() async {
        let chat = await openFastChat()
        chat.host.always("config.set", .init(result: Self.effortReply("max")))
        _ = await chat.model.selectReasoningEffort("max")
        chat.host.always("config.set", .init(result: Self.fastReply("fast")))
        _ = await chat.model.selectFastMode(true)
        XCTAssertEqual(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey),
                       ModelPreset(effort: "max", fast: true))

        chat.host.always("config.set", .init(error: 4002, message: "no"))
        _ = await chat.model.selectReasoningEffort("low")
        XCTAssertEqual(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey)?.effort, "max",
                       "a refused pick is not remembered")
    }

    func testALevelPickedAfterAnotherClientSwitchedIsNotRememberedForTheOldModel() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.receive(event(1, "session.info", ["model": .string("claude-opus"), "reasoning_effort": .string("low")]))
        await waitUntil("info") { controls.effort == "low" }
        XCTAssertEqual(controls.catalog.active?.id, "claude-sonnet")
        chat.host.always("config.set", .init(result: Self.effortReply("high")))

        let picked = await chat.model.selectReasoningEffort("high")
        XCTAssertTrue(picked)
        XCTAssertNil(ModelPresetStore(server: Self.server).preset(for: Self.sonnet.favoriteKey))
        XCTAssertNil(ModelPresetStore(server: Self.server).preset(for: Self.opus.favoriteKey))
    }

    func testAModelChangedWhileThePresetEffortIsSentGetsNoFast() async throws {
        let chat = await openChat()
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        ModelPresetStore(server: Self.server).record(fast: true, for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["fast": .bool(false)]))
        await waitUntil("info") { chat.model.hermesSettings?.controls.fast == false }
        chat.host.next("config.set", .init(result: Self.modelReply(), before: [
            event(2, "session.info", ["model": .string("claude-opus"), "fast": .bool(false)])
        ]))
        chat.host.next("config.set", .init(result: Self.effortReply("high"), before: [
            event(3, "session.info", ["model": .string("hermes-4-70b"), "fast": .bool(false)])
        ]))
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("reasoning")])
        let hermes = ModelCatalogOption(id: "hermes-4-70b", displayName: "hermes-4-70b", providerID: "nous")
        XCTAssertNil(ModelPresetStore(server: Self.server).preset(for: hermes.favoriteKey))
    }

    func testAPresetEffortTheModelDoesNotOfferIsNotSent() async {
        let chat = await openChat()
        ModelPresetStore(server: Self.server).record(effort: "none", for: Self.opus.favoriteKey)
        ModelPresetStore(server: Self.server).record(fast: true, for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["fast": .bool(false)]))
        await waitUntil("info") { chat.model.hermesSettings?.controls.fast == false }
        chat.host.next("config.set", .init(result: Self.modelReply(), before: [
            event(2, "session.info", ["model": .string("claude-opus"), "fast": .bool(false)])
        ]))
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))

        _ = await chat.model.selectComposerModel(Self.opus)
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").map { $0["key"] }, [.string("model"), .string("fast")])
    }

    func testAPresetIsNotAppliedWithoutAPickHere() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        ModelPresetStore(server: Self.server).record(effort: "high", for: Self.opus.favoriteKey)
        chat.host.next("config.set", .init(result: Self.modelReply(confirm: true)))
        chat.host.always("config.set", .init(result: Self.effortReply("high")))
        _ = await chat.model.selectComposerModel(Self.opus)
        controls.cancelConfirmation()

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await controls.reload()
        XCTAssertEqual(controls.catalog.active?.id, "claude-opus")
        await chat.turn.settings.presetApplication?.value
        XCTAssertEqual(chat.writes("config.set").count, 1)
    }

    func testTheFastChipFollowsTheSessionAndTheModelsCapabilities() async throws {
        let chat = await openChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await controls.reload()
        XCTAssertNil(chat.model.composerFastMode, "hidden until session.info reports it")

        chat.receive(event(1, "session.info", ["fast": .bool(false)]))
        await waitUntil("reported") { chat.model.composerFastMode != nil }
        XCTAssertEqual(chat.model.composerFastMode, false)

        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-sonnet")))
        await controls.reload()
        XCTAssertNil(chat.model.composerFastMode, "claude-sonnet has no fast mode")

        chat.receive(event(2, "session.info", ["fast": .bool(true)]))
        await waitUntil("on") { chat.model.composerFastMode != nil }
        XCTAssertEqual(chat.model.composerFastMode, true)
    }

    func testAFastToggleSendsOneSessionScopedConfigSet() async {
        let chat = await openFastChat()
        chat.host.next("config.set", .init(result: Self.fastReply("fast")))
        chat.host.next("config.set", .init(result: Self.fastReply("normal")))

        let on = await chat.model.selectFastMode(true)
        XCTAssertTrue(on)
        XCTAssertEqual(chat.model.composerFastMode, true)
        let off = await chat.model.selectFastMode(false)
        XCTAssertTrue(off)
        XCTAssertEqual(chat.model.composerFastMode, false)
        XCTAssertEqual(chat.writes("config.set"), [
            ["session_id": .string("runtime"), "profile": .string("work"), "scope": .string("session"),
             "key": .string("fast"), "value": .string("fast")],
            ["session_id": .string("runtime"), "profile": .string("work"), "scope": .string("session"),
             "key": .string("fast"), "value": .string("normal")]
        ])
        let again = await chat.model.selectFastMode(false)
        XCTAssertFalse(again, "the same mode is not resent")
        XCTAssertEqual(chat.writes("config.set").count, 2)
        assertNeverWritesHostDefaults(chat)
    }

    func testARefusedFastChangeKeepsTheMode() async throws {
        let chat = await openFastChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        chat.host.next("config.set", .init(error: 4002, message: "fast mode is not available for this model"))
        let refused = await chat.model.selectFastMode(true)
        XCTAssertFalse(refused)
        XCTAssertEqual(chat.model.composerFastMode, false)
        XCTAssertEqual(controls.errorMessage, "fast mode is not available for this model")

        chat.host.next("config.set", .init(result: Self.fastReply("normal")))
        let mismatched = await chat.model.selectFastMode(true)
        XCTAssertFalse(mismatched)
        XCTAssertEqual(chat.model.composerFastMode, false)
        XCTAssertEqual(controls.errorMessage, BotSettingFailure.unknownOutcome.localizedDescription)
        XCTAssertEqual(chat.writes("config.set").count, 2)
    }

    func testFastSurvivesAReattachAndAStaleToggleIsDiscarded() async throws {
        let chat = await openFastChat()
        let controls = try XCTUnwrap(chat.model.hermesSettings?.controls)
        let stale = try XCTUnwrap(controls.prepare(.fast(true)))
        chat.host.always("session.resume", .init(result: .object([
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
            "messages": .array([]), "info": .object(["profile_name": .string("work"), "fast": .bool(true)])
        ])))

        chat.model.suspendStreamForNavigation()
        await chat.model.reconnectStreamIfNeeded()
        await waitUntil("reattached") { chat.model.composerFastMode == true }
        await controls.apply(stale)
        XCTAssertEqual(chat.writes("config.set"), [])
    }

    func testTheFastChipDisablesOnceTheHostRefusesConfigSet() async {
        let chat = await openFastChat()
        XCTAssertTrue(chat.model.composerMayChangeFastMode)
        chat.host.next("config.set", .init(error: 403, message: "forbidden"))

        let refused = await chat.model.selectFastMode(true)
        XCTAssertFalse(refused)
        XCTAssertEqual(chat.model.composerFastMode, false, "the chip keeps showing the mode")
        XCTAssertFalse(chat.model.composerMayChangeFastMode)
    }

    func testSlashPersonalityListsTheHostsPersonalities() async {
        let chat = await openChat()
        chat.host.always("complete.slash", .init(result: .object(["replace_from": .number(13), "items": .array([
            .object(["text": .string("none"), "display": .string("none"), "meta": .string("clear personality overlay"),
                     "kind": .string("command")]),
            .object(["text": .string("concise"), "display": .string("concise"), "meta": .string("Brief answers"),
                     "kind": .string("command")]),
            .object(["text": .string("pirate"), "display": .string("pirate"), "meta": .string(""), "kind": .string("command")])
        ])])))

        let listed = await chat.model.executeSlashCommand(Self.command("personality"), args: "")
        XCTAssertEqual(listed, .executed(message: "Available personalities:\n\n- **concise** - Brief answers\n- **pirate**\n\n"
                                         + "Use `/personality <name>` or `/personality none`."))
        XCTAssertEqual(chat.writes("complete.slash"), [["text": .string("/personality "), "session_id": .string("runtime")]])
    }

    func testSlashPersonalityAsksThenSetsTheProfilesPersonality() async throws {
        let chat = await openChat()
        let settings = try XCTUnwrap(chat.model.hermesSettings)
        chat.host.always("config.set", .init(result: .object(["key": .string("personality"), "value": .string("pirate"),
                                                             "history_reset": .bool(false)])))

        let asked = await chat.model.executeSlashCommand(Self.command("personality"), args: "pirate")
        XCTAssertEqual(asked, .executed(message: nil))
        XCTAssertEqual(settings.pendingPersonality, "pirate")
        settings.cancelPersonality()
        XCTAssertNil(settings.pendingPersonality)
        XCTAssertEqual(chat.writes("config.set"), [], "cancel sends nothing")

        let set = await chat.model.confirmHermesPersonality("pirate")
        XCTAssertEqual(set, .executed(message: "Personality for **work** set to **pirate**."))
        XCTAssertEqual(chat.writes("config.set"), [[
            "session_id": .string("runtime"), "profile": .string("work"),
            "key": .string("personality"), "value": .string("pirate")
        ]])

        _ = await chat.model.executeSlashCommand(Self.command("personality"), args: "Clear")
        XCTAssertEqual(settings.pendingPersonality, "none")
        let cleared = await chat.model.confirmHermesPersonality("none")
        XCTAssertEqual(cleared, .executed(message: "Personality cleared for **work**."))
        XCTAssertEqual(chat.writes("config.set").last?["value"], .string("none"))
    }

    func testTheProfileChipListsTheHostsProfiles() async {
        let chat = await openChat()
        await waitUntil("profiles") { !chat.model.composerProfileOptions.isEmpty }
        XCTAssertEqual(chat.model.composerProfileOptions.map(\.name), ["default", "work", "setup"])
        XCTAssertFalse(chat.model.composerIsSingleProfileMode)
        XCTAssertEqual(chat.model.selectedProfileTitle, "work")
        XCTAssertEqual(chat.model.selectedProfileName, "work", "the menu's checkmark")
        XCTAssertTrue(chat.model.isSelectedProfile(Self.profile("work")))
        XCTAssertFalse(chat.model.isSelectedProfile(Self.profile("default")))
    }

    func testAnotherProfileStartsANewChatWithTheDraft() async throws {
        let chat = await openChat()
        let key = try XCTUnwrap(chat.model.hermesDraftKey)
        chat.drafts.setContent(ComposerDraftContent(text: "hello", quotes: []), for: key)

        let next = try XCTUnwrap(chat.model.newHermesSessionChat(profile: "default"))
        XCTAssertEqual(next.target, .new(profile: "default"))
        XCTAssertEqual(next.connection, Self.connection)
        await chat.model.handOffHermesDraft(to: next)
        let nextKey = next.target.draftKey(server: next.server, connectionID: Self.connection.id)
        let moved = await chat.drafts.draft(for: nextKey)
        XCTAssertEqual(moved?.text, "hello")
        let left = await chat.drafts.draft(for: key)
        XCTAssertNil(left)

        chat.drafts.setContent(ComposerDraftContent(text: "again", quotes: []), for: key)
        await chat.model.handOffHermesDraft(to: next)
        let kept = await chat.drafts.draft(for: nextKey)
        XCTAssertEqual(kept?.text, "hello")
        let stayed = await chat.drafts.draft(for: key)
        XCTAssertEqual(stayed?.text, "again")
        XCTAssertEqual(chat.turn.engine.target.profile, "work")
        assertNeverWritesHostDefaults(chat)
    }

    func testTheRememberedProfileIsPerServerAndFallsBackToCurrent() {
        let defaults = UserDefaults.ephemeral()
        let hermes = URL(string: "https://hermes.example")!, other = URL(string: "https://other.example")!
        XCTAssertEqual(HermesProfilePreference.resolve(for: hermes, listed: ["default", "work"], current: "default",
                                                       in: defaults), "default", "nothing saved")

        HermesProfilePreference.save("work", for: hermes, in: defaults)
        HermesProfilePreference.save("research", for: other, in: defaults)
        XCTAssertEqual(HermesProfilePreference.resolve(for: hermes, listed: ["default", "work"], current: "default",
                                                       in: defaults), "work")
        XCTAssertEqual(HermesProfilePreference.resolve(for: hermes, listed: [], current: "default", in: defaults),
                       "default", "an unread roster proves nothing")
        XCTAssertEqual(defaults.string(forKey: HermesProfilePreference.key(for: hermes)), "work")

        XCTAssertEqual(HermesProfilePreference.resolve(for: hermes, listed: ["default"], current: "default",
                                                       in: defaults), "default", "the host deleted work")
        XCTAssertNil(defaults.string(forKey: HermesProfilePreference.key(for: hermes)))
        XCTAssertEqual(defaults.string(forKey: HermesProfilePreference.key(for: other)), "research")
    }

    func testTheFolderPickerListsTheProfilesFoldersAndCompletesATypedPath() async {
        let chat = await openChat()
        chat.receive(event(1, "session.info", ["cwd": .string("/Users/me/notes")]))
        await waitUntil("folder") { chat.model.selectedWorkspacePath == "/Users/me/notes" }
        chat.host.always("projects.tree", .init(result: .object(["projects": .array([
            .object(["id": .string("p_launch"), "label": .string("Launch"), "path": .string("/Users/me/launch"),
                     "isAuto": .bool(false), "isNoProject": .bool(false), "sessionIds": .array([])])
        ])])))
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/sessions" else { return nil }
            return .json(200, .object(["sessions": .array([
                .object(["id": .string("a"), "cwd": .string("/Users/me/src/app"), "profile": .string("work")]),
                .object(["id": .string("b"), "cwd": .string("/Users/me/notes"), "profile": .string("work")])
            ])]))
        }

        await chat.model.loadWorkspaceSuggestions(prefix: "")
        XCTAssertEqual(chat.model.workspaceSuggestions, ["/Users/me/notes", "/Users/me/launch", "/Users/me/src/app"])
        XCTAssertEqual(chat.writes("projects.tree"), [["profile": .string("work")]])
        let listed = HermesHostFixture.requests.filter { $0.url?.path == "/api/sessions" }.compactMap { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?
                .first { $0.name == "profile" }?.value
        }
        XCTAssertEqual(listed, ["work"])

        chat.host.always("complete.path", .init(result: .object(["items": .array([
            .object(["text": .string("~/src/"), "display": .string("src/"), "meta": .string("dir")])
        ])])))
        await chat.model.loadWorkspaceSuggestions(prefix: "~/")
        XCTAssertEqual(chat.model.workspaceSuggestions, ["~/src/"])
        XCTAssertEqual(chat.writes("complete.path"), [["word": .string("~/"), "profile": .string("work")]])
    }

    func testAFilterTypedBeforeTheFirstReadStillShowsMatchingFolders() async {
        let chat = await openChat()
        chat.host.always("projects.tree", .init(result: .object(["projects": .array([
            .object(["id": .string("p_launch"), "label": .string("Launch"), "path": .string("/Users/me/launch"),
                     "isAuto": .bool(false), "isNoProject": .bool(false), "sessionIds": .array([])])
        ])])))
        var pages = 0
        _ = HermesHostFixture.configuration { request in
            guard request.url?.path == "/api/sessions" else { return nil }
            pages += 1
            guard pages > 1 else { return .park }
            return .json(200, .object(["sessions": .array([
                .object(["id": .string("a"), "cwd": .string("/Users/me/launchpad"), "profile": .string("work")]),
                .object(["id": .string("b"), "cwd": .string("/Users/me/notes"), "profile": .string("work")]),
                .object(["id": .string("c"), "cwd": .string("/Users/me/launch-research"), "profile": .string("research")])
            ])]))
        }
        let parked = expectation(description: "first read held")
        HermesHostFixture.onPark = { parked.fulfill() }

        let first = Task { await chat.model.loadWorkspaceSuggestions(prefix: "") }
        await fulfillment(of: [parked], timeout: 5)
        first.cancel()
        await chat.model.loadWorkspaceSuggestions(prefix: "launch")
        await first.value

        XCTAssertEqual(chat.model.workspaceSuggestions, ["/Users/me/launch", "/Users/me/launchpad"])
        XCTAssertEqual(chat.writes("projects.tree"), [["profile": .string("work")], ["profile": .string("work")]])
    }

    func testANewChatMovesAtOnce() async {
        let chat = await openChat()
        chat.host.always("session.workspace.move", .init(result: .object([
            "cwd": .string("/Users/me/launch"), "branch": .null, "git_repo_root": .null
        ])))

        let moved = await chat.model.selectWorkspacePath("/Users/me/launch/")
        XCTAssertTrue(moved)
        XCTAssertNil(chat.model.pendingHermesFolder)
        XCTAssertEqual(chat.writes("session.workspace.move"), [[
            "session_key": .string("tip"), "cwd": .string("/Users/me/launch"), "profile": .string("work")
        ]])
        XCTAssertEqual(chat.model.selectedWorkspacePath, "/Users/me/launch")
    }

    func testAStoredChatAsksFirstAndAMissingFolderSaysSo() async {
        let chat = await openChat(target: .session(profile: "work", key: "tip"))
        chat.receive(event(1, "session.info", ["cwd": .string("/Users/me/notes")]))
        await waitUntil("folder") { chat.model.selectedWorkspacePath == "/Users/me/notes" }

        let asked = await chat.model.selectWorkspacePath("/Users/me/gone")
        XCTAssertFalse(asked)
        XCTAssertEqual(chat.model.pendingHermesFolder, "/Users/me/gone")
        XCTAssertEqual(chat.writes("session.workspace.move"), [])

        chat.model.cancelHermesFolderMove()
        XCTAssertNil(chat.model.pendingHermesFolder)

        chat.host.next("session.workspace.move", .init(error: 4017, message: "working directory does not exist: /Users/me/gone"))
        let moved = await chat.model.confirmHermesFolderMove("/Users/me/gone")
        XCTAssertFalse(moved)
        XCTAssertEqual(chat.model.composerConfigurationErrorMessage,
                       "Hermes can't find the folder /Users/me/gone, so the session didn't move.")
        XCTAssertEqual(chat.writes("session.workspace.move").count, 1)
        XCTAssertEqual(chat.model.selectedWorkspacePath, "/Users/me/notes")
    }

    func testWorkspaceCommandPicksTheFolder() async {
        let chat = await openChat(target: .session(profile: "work", key: "tip"))
        chat.receive(event(1, "session.info", ["cwd": .string("/Users/me/notes")]))
        await waitUntil("folder") { chat.model.selectedWorkspacePath == "/Users/me/notes" }

        let asked = await chat.model.runHermesSlashCommand("/workspace /Users/me/launch")
        XCTAssertEqual(asked, .executed(message: nil))
        XCTAssertEqual(chat.model.pendingHermesFolder, "/Users/me/launch")
        chat.model.cancelHermesFolderMove()

        chat.receive(event(2, "message.start"))
        let refused = await chat.model.runHermesSlashCommand("/workspace /Users/me/launch")
        XCTAssertEqual(refused, .notDelivered)
        XCTAssertEqual(chat.model.sendErrorMessage, "Wait for the current response to finish before changing workspace.")
        XCTAssertNil(chat.model.composerConfigurationErrorMessage)
        XCTAssertNil(chat.model.pendingHermesFolder)
        XCTAssertEqual(chat.writes("session.workspace.move"), [])

        chat.model.clearComposerErrors()
        XCTAssertNil(chat.model.sendErrorMessage)
    }

    func testAFolderMoveStopsAtDispatchWhenATurnStarts() async {
        let chat = await openChat(target: .session(profile: "work", key: "tip"))
        chat.host.always("session.workspace.move", .init(result: .object(["cwd": .string("/Users/me/launch")])))
        withObservationTracking { _ = chat.model.isUpdatingComposerConfiguration } onChange: {
            MainActor.assumeIsolated { chat.receive(self.event(1, "message.start")) }
        }

        let moved = await chat.model.confirmHermesFolderMove("/Users/me/launch")
        XCTAssertFalse(moved)
        XCTAssertNotNil(chat.model.activeStreamID)
        XCTAssertEqual(chat.writes("session.workspace.move"), [])
        XCTAssertEqual(chat.model.composerConfigurationErrorMessage,
                       "Wait for the current response to finish before changing workspace.")
    }

    func testANewChatWhosePromptWentOutAsksFirst() async {
        let chat = await openChat()
        chat.host.next("prompt.submit", .init(error: 5000, message: "reply lost"))
        _ = try? await chat.turn.submit("hi", mode: .send)
        XCTAssertEqual(chat.writes("prompt.submit").count, 1)

        let moved = await chat.model.selectWorkspacePath("/Users/me/launch")
        XCTAssertFalse(moved)
        XCTAssertEqual(chat.model.pendingHermesFolder, "/Users/me/launch")
        XCTAssertEqual(chat.writes("session.workspace.move"), [])
    }

    private static let connection = BotConnection(id: UUID(), name: "Mac", address: URL(string: "http://hermes.local:9120")!,
                                                  username: "user", password: "fixture")
    private static let opus = ModelCatalogOption(id: "claude-opus", displayName: "claude-opus", providerID: "anthropic")
    private static let sonnet = ModelCatalogOption(id: "claude-sonnet", displayName: "claude-sonnet", providerID: "anthropic")
    private static let server = URL(string: "https://hermes.example")!

    private static func command(_ name: String) -> SlashCommand { SlashCommandCatalog.command(named: name)! }

    private static func profile(_ name: String) -> ProfileSummary {
        ProfileSummary(name: name, path: nil, isDefault: nil, isActive: nil, gatewayRunning: nil, model: nil,
                       provider: nil, hasEnv: nil, skillCount: nil)
    }

    private static var catalog: BotJSON { catalog(active: "claude-sonnet") }

    private static func catalog(active: String, provider: String = "anthropic") -> BotJSON {
        .object(["model": .string(active), "provider": .string(provider), "providers": .array([
            .object(["slug": .string("anthropic"), "name": .string("Anthropic"), "is_current": .bool(true),
                     "is_user_defined": .bool(false), "models": .array([.string("claude-sonnet"), .string("claude-opus")]),
                     "total_models": .number(2), "authenticated": .bool(true),
                     "capabilities": .object([
                        "claude-sonnet": .object(["fast": .bool(false), "reasoning": .bool(true)]),
                        "claude-opus": .object(["fast": .bool(true), "reasoning": .bool(true),
                                                "can_disable_reasoning": .bool(false)])
                     ])]),
            .object(["slug": .string("openrouter"), "name": .string("OpenRouter"), "is_current": .bool(false),
                     "is_user_defined": .bool(false), "models": .array([.string("gpt-x")]), "total_models": .number(1),
                     "authenticated": .bool(false), "capabilities": .object([:])]),
            .object(["slug": .string("nous"), "name": .string("Nous Portal"), "is_current": .bool(false),
                     "is_user_defined": .bool(false), "models": .array([.string("hermes-4-405b"), .string("hermes-4-70b")]),
                     "total_models": .number(2), "authenticated": .bool(true), "free_tier": .bool(true),
                     "unavailable_models": .array([.string("hermes-4-405b")]),
                     "capabilities": .object(["hermes-4-70b": .object(["reasoning": .bool(false)])])])
        ])])
    }

    private func settingsFixture(_ name: String) throws -> BotJSON {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/HermesAgent/canonical-settings.json")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("The source tree is not present (physical device or remote runner).") }
        return try JSONDecoder().decode(BotJSON.self, from: data)["reply"][name]
    }

    private static func modelReply(confirm: Bool = false, deferred: Bool = false) -> BotJSON {
        .object(["key": .string("model"), "value": .string("claude-opus"), "scope": .string("session"),
                 "confirm_required": .bool(confirm), "confirm_message": .string("Opus costs about 5x more."),
                 "deferred": .bool(deferred)])
    }

    private static let deferredEdit: BotJSON = .object([
        "session_id": .string("tip"), "operation": .string("model"), "status": .string("deferred"),
        "model": .string("claude-opus"), "revision": .number(2)])

    private static func frame(_ seq: Int, _ type: String, _ payload: [String: BotJSON]) -> BotJSON {
        .object(["session_id": .string("tip"), "seq": .number(Double(seq)), "type": .string(type), "payload": .object(payload)])
    }

    private static func effortReply(_ value: String) -> BotJSON {
        .object(["key": .string("reasoning"), "value": .string(value)])
    }

    private static func fastReply(_ value: String) -> BotJSON {
        .object(["key": .string("fast"), "value": .string(value)])
    }

    private struct Chat {
        let model: ChatViewModel
        let turn: HermesChatTurnCoordinator
        let host: BotSocketHost
        let client: BotClient
        let drafts: ChatDraftStore

        @MainActor func receive(_ frame: BotJSON) { client.onEvent?(frame) }

        func writes(_ method: String) -> [[String: BotJSON]] {
            host.requests.filter { $0["method"].text == method }.compactMap { $0["params"].fields }
        }
    }

    private func openChat(target: ConversationTarget = .new(profile: "work"), canonical: Bool = false) async -> Chat {
        addTeardownBlock {
            HermesHostFixture.reset()
            ModelPresetStore.remove(for: Self.server)
            ModelRecentsStore.remove(for: Self.server)
        }
        let host = BotSocketHost()
        host.always("session.create", .init(result: .object([
            "session_id": .string("runtime"), "stored_session_id": .string("tip")
        ])))
        host.always("session.resume", .init(result: canonical ? .object([
            "session_id": .string("tip"), "stored_session_id": .string("tip"), "replay_epoch": .string("epoch"),
            "subscription_id": .string("sub-1"), "revision": .number(2), "execution_generation": .number(1),
            "running": .bool(false), "messages": .array([]), "pending": .array([]), "prompts": .array([]),
            "info": .object(["profile_name": .string("work")])
        ]) : .object([
            "session_id": .string("runtime"), "session_key": .string("tip"), "running": .bool(false),
            "messages": .array([]), "info": .object(["profile_name": .string("work")])
        ])))
        host.always("session.events.since", .init(result: BotFixtureWire.replay(latest: 0)))
        host.always("model.options", .init(result: Self.catalog))
        host.always("profiles.list", .init(result: .object(["profiles": .array([
            .object(["name": .string("default")]), .object(["name": .string("work")]),
            .object(["name": .string("setup"), "role": .string("setup"), "previous_names": .array([])])
        ])])))
        let client = BotClient(http: host.connection(Self.connection, canonical: canonical))
        let engine = HermesConversation(server: URL(string: "https://hermes.example")!, connection: Self.connection,
                                        target: canonical ? .session(profile: "work", key: "tip") : target, wire: client)
        let turn = HermesChatTurnCoordinator(engine: engine, isNetworkAvailable: { true })
        let drafts = ChatDraftStore(persistence: BotMemoryDrafts(), debounceDuration: .seconds(60))
        let model = ChatViewModel(
            session: SessionSummary(profile: "work"), server: URL(string: "https://hermes.example")!,
            streamingScrollCoalescingDelayNanoseconds: 0, draftStore: drafts, backend: .hermes(turn)
        )
        await model.loadMessages()
        XCTAssertEqual(engine.connectionState, .connected)
        await waitUntil("catalog") { turn.settings.controls.catalog.active != nil }
        return Chat(model: model, turn: turn, host: host, client: client, drafts: drafts)
    }

    private func switchWithCatalogOutage(fast: Bool) async -> Chat {
        let chat = await openChat()
        let presets = ModelPresetStore(server: Self.server)
        presets.record(effort: "high", for: Self.opus.favoriteKey)
        presets.record(fast: true, for: Self.opus.favoriteKey)
        chat.receive(event(1, "session.info", ["fast": .bool(fast)]))
        await waitUntil("info") { chat.turn.settings.controls.fast == fast }
        chat.host.next("config.set", .init(result: Self.modelReply()))
        chat.host.next("model.options", .init(error: 5000, message: "catalog unavailable"))
        _ = await chat.model.selectComposerModel(Self.opus)
        return chat
    }

    private func turnOffFastWithReplyHeld(_ chat: Chat) async -> Task<Bool, Never> {
        let sent = expectation(description: "Turning off Fast")
        chat.host.withhold("config.set")
        chat.host.expect(sent, onNext: "config.set")
        chat.host.next("config.set", .init(result: Self.fastReply("normal")))
        let change = Task { await chat.model.selectFastMode(false) }
        await fulfillment(of: [sent], timeout: 5)
        return change
    }

    private func openFastChat() async -> Chat {
        let chat = await openChat()
        chat.host.always("model.options", .init(result: Self.catalog(active: "claude-opus")))
        await chat.turn.settings.controls.reload()
        chat.receive(event(1, "session.info", ["fast": .bool(false)]))
        await waitUntil("fast") { chat.model.composerFastMode == false }
        return chat
    }

    private func assertNeverWritesHostDefaults(_ chat: Chat, file: StaticString = #filePath, line: UInt = #line) {
        for request in chat.host.requests {
            let params = request["params"]
            XCTAssertNil(params["refresh"].flag, file: file, line: line)
            XCTAssertFalse(params["value"].text?.contains("--global") == true, file: file, line: line)
            XCTAssertNotEqual(params["scope"].text, "global", file: file, line: line)
        }
    }

    private func event(_ seq: Int, _ type: String, _ payload: [String: BotJSON] = [:]) -> BotJSON {
        .object(["session_id": .string("runtime"), "seq": .number(Double(seq)), "type": .string(type),
                 "payload": .object(payload)])
    }
}
