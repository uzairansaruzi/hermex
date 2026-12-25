# 0159. Test doubles and mocks

Area: testing

## Run MockURLProtocol handlers on a concurrent queue

`MockURLProtocol` runs its request handlers on its own concurrent `DispatchQueue` rather than on the caller's thread. URLSession drives every protocol instance from a single loading thread, so a handler that waits on that thread stalls every other in-flight request, and no test could express a race between two of them.

Lives in: `HermesMobileTests/APIClientTests.swift`

## Default test view models to a spy Live Activity manager

The test `makeViewModel` helper defaults `liveActivityManager` to `SpyChatLiveActivityManager`, so unit tests never drive ActivityKit. ActivityKit's synchronous reads can hold the main actor for seconds and starve a test's waits.

Lives in: `HermesMobileTests/ChatViewModelSendTests.swift`

## Keep Screen tests off the real notification center

`ScreenIdleNotification` is the local notice that a takeover ran out while the app was in the background; it says so and asks nothing, since control goes back when the app next runs. It is sent only if notifications are already allowed, so a Screen never raises the permission prompt. Tests use its `.off` case to stay away from the real notification center, which may stall a CI simulator for minutes on first use (#1580).

Lives in: `HermesMobile/Features/Screen/ScreenControl.swift`

## Count scripted-host reads outside the fixture lock

`TaskRunHistoryTests` counts a scripted host's reads with its own NSLock-guarded `ReadCounter`. `HermesHostFixture` runs a test's script under the fixture's own lock, so the script can't ask the fixture for its request count.

Lives in: `HermesMobileTests/TaskRunHistoryTests.swift`

## Ignore requests left over from an earlier test

A chat test can end while a page read it started is still on its way to the loading thread. `HermesHostFixture.reset()` had already emptied the log by then, so the next test counted that request as its own and failed. Each configuration now carries the current run's ID in a header, `reset()` starts a new run, and the fixture cancels a request from an earlier run without logging or answering it. A connection made before a `reset()` therefore stops working; make a new one after it.

Lives in: `HermesMobileTests/HermesConnectionTests.swift`

## Give a short RPC deadline only to the call under test

`HermesGateway` normally applies one `rpcDeadline` to every call on its socket. A test that asserted a completion's 50 ms expiry put that deadline on the chat's handshake, resume, replay and closing `subagent.list` too, and on a loaded CI runner one of those missed it and failed with a transport error (#1475). `HermesGateway.Options.callDeadline` lets `HermesChatTurnTests.openChat(completionDeadline:)` give only `complete.path` the short deadline on the same socket while every other RPC keeps the default 30 s.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobileTests/HermesChatTurnTests.swift`

## Bound every fixture signal a test awaits

A fixture that parks the test on a continuation until app code reaches a step holds the runner forever when that step never comes. A PR CI job stalled for 80 minutes with no output after `NetworkPathMonitorTests` (#1475); because output is buffered, the exact hanging test could not be identified from the log, and unbounded fixture continuation waits are a suspected cause. Fixtures signal steps with an `XCTestExpectation` or `CallCount`, and the test awaits them through `awaitSignal`, which fails after 30 s. PR CI also caps each test at 180 s, as `scripts/test-sim` does, so any future hang fails by name and the suite continues.

Avatar loading gets the same 30 s bound: `BotAvatarStore.refresh` decodes on a `.utility` detached task, which a busy runner starved past `waitUntil`'s 5 s default. The test empties `BotAvatarStore.shared` for its connection first, since the store outlives a test and a repeat would otherwise pass on the last run's pictures.

Lives in: `HermesMobileTests/TestWaits.swift`, `HermesMobileTests/BotMentionTests.swift`, `.github/workflows/pr-ci.yml`
