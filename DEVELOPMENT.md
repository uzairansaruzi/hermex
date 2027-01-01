# Development

This app is developed against a self-hosted Hermes host, the default server kind, and keeps legacy support for `hermes-webui` servers (over HTTPS, or local/tailnet HTTP). See [`README.md`](README.md) for the product overview and [`AGENTS.md`](AGENTS.md) for the working rules.

> Sections covering TestFlight and App Store Connect are **maintainer-only ops** — they require the maintainer's Apple Developer account and App Store Connect access. Contributors never need them to build, test, or run the app.

## Primary Test Target

Use a self-hosted **Hermes host** (default) over HTTPS (or local/tailnet HTTP):

```text
https://<your-host>
```

Before debugging the app, verify the host is reachable:

```zsh
curl https://<your-host>/api/status
```

For local simulator testing without a live host, run `scripts/local-hermes` (or `scripts/local-hermes --gateway`); see [Local Hermes test server](#local-hermes-test-server).

For **legacy `hermes-webui`** testing, point at your `hermes-webui` server over HTTPS (if `HERMES_WEBUI_PASSWORD` is set, use it to sign in) and verify reachability with:

```zsh
curl https://<your-server>/health
```

## Compression continuation recovery

When a WebUI chat send is rejected with HTTP 409 and `code: "session_rotated"`,
the server supplies `continuation_session_id` for the compressed conversation's
continuation. Hermex loads that session on the same server, verifies the Profile,
and opens it only after restoring the rejected composer submission. The draft
and retained attachments move together; the message is **not automatically
resent**. If the user edits while recovery is pending, the rejected text and
quotes are retained alongside those edits for review before explicit resend.
The same retention applies to rejected `/queue` and `/steer` fallbacks, before
slash-command result handling can consume the composer.
A late rejection still rolls back its optimistic message and retains its files,
even if the view has left. After a successful handoff the covered parent composer
is cleared, and that sealed parent cannot start another POST on Back.
An invalid target, failed load, stale view, or existing nonempty draft at the
destination keeps the original draft in place rather than overwriting it.
Other HTTP 409 responses retain their own recovery behavior.

Focused coverage lives in `APIClientAuthAndErrorTests` and
`ChatViewModelSendTests`. For a manual simulator check, open a sealed compressed
parent, send a draft with an attachment, and verify that its continuation opens
with the draft intact and no new agent run until Send is tapped again. Also
check leaving the parent during recovery and a destination with an existing draft.

## Upstream Contract Pin

The legacy `hermes-webui` integration is tested against the commit in the root [`UPSTREAM_TESTED_SHA`](UPSTREAM_TESTED_SHA) file — the only copy of the pin, so it cannot drift. Keep a read-only local checkout at `.codex-tmp/hermes-webui` (gitignored; never edit or import from it):

```zsh
git clone https://github.com/nesquena/hermes-webui .codex-tmp/hermes-webui
```

Refresh with `git -C .codex-tmp/hermes-webui pull` when advancing the pin, and inspect the pinned revision directly (e.g. `git -C .codex-tmp/hermes-webui show $(cat UPSTREAM_TESTED_SHA):api/routes.py` or `git -C .codex-tmp/hermes-webui describe --tags --exact-match $(cat UPSTREAM_TESTED_SHA)`).

To advance `UPSTREAM_TESTED_SHA`:

1. `curl` the read-only endpoints in `Endpoints.swift` against a live `hermes-webui` server and exercise only session-scoped mutating endpoints against one disposable session (then clean up that session and anything it branched; never run host-wide mutations such as server updates or cron deletion against a live host).
2. Update `UPSTREAM_TESTED_SHA` to the validated commit and record the commit (plus any changed handler or JSON shape) in the issue or PR.

For direct **Hermes** hosts, the pin is [`HERMES_AGENT_TESTED_SHA`](HERMES_AGENT_TESTED_SHA); its advance and fixture-capture runbook lives in [`docs/agents/hermes-server.md`](docs/agents/hermes-server.md#pin-and-minimum-release).

## SSE and Cloudflare Stream Verification

Chat streaming uses `GET /api/chat/stream?stream_id=...` over Server-Sent Events. The stream response uses `Content-Type: text/event-stream; charset=utf-8`, `X-Accel-Buffering: no`, `Connection: keep-alive`, and sends `: heartbeat` comments about every 30 seconds while no app event is ready. If the connection is cut while the upstream stream is still active, returning to the foreground or reconnecting should use `GET /api/chat/stream/status?stream_id=...` and reattach to the same stream instead of resending the user message.

Cloudflare's free-plan idle timeout is roughly 100 seconds, so a gap with no events longer than that cuts the stream and reconnect logic must handle it even with normal heartbeat behavior. The server's CSRF check compares `Origin`/`Referer` against `Host` on POSTs; the native client sends neither header, so the server treats it as curl-equivalent and allows it.

## Local-Only Fallback

For contributors without access to the tunnel:

1. Clone the upstream server:

```zsh
git clone https://github.com/nesquena/hermes-webui.git
cd hermes-webui
```

2. Run it with Docker or directly with Python, following the upstream README.

For simulator-only testing, `http://localhost:8787` can work when the server is running on the same Mac. For physical-device testing, use HTTPS, a local network address (a private IP, `.local` or single-label name), or a Tailscale IP or `ts.net` name; the app's ATS policy allows plain HTTP to exactly those (`HermesMobile/Resources/Info.plist`).

## Hermes Host Setup

For new installs, follow the [Webapp guide](https://hermexapp.com/setup). Run `hermes webapp --status` to check the bind address, port and sign-in method. The gateway's Webapp needs sign-in for Hermex. A one-use launch link works only in a browser. For a proxy, use `webapp.public_url` with the exact HTTPS origin. Verify that `/api/status` reports `"auth_required": true` and test the sign-in page from the phone.

Older dashboards use `dashboard.public_url`. A loopback dashboard without sign-in may provide a page token. Hermex can use that token and warns about the open server. See [No sign-in](docs/agents/hermes-server.md#no-sign-in-1314) for the distinction.

## Example Server Setup (macOS + launchd)

One proven way to run the server natively on macOS is through launchd, for contributors who want a local reference (this is not the maintainer's setup, which runs on a different Mac):

- LaunchAgent: `~/Library/LaunchAgents/com.hermes.webui.plist`
- Local bind: `127.0.0.1:8787`
- Tunnel target: `http://127.0.0.1:8787`

```zsh
launchctl load ~/Library/LaunchAgents/com.hermes.webui.plist
launchctl unload ~/Library/LaunchAgents/com.hermes.webui.plist
launchctl kickstart -k gui/$(id -u)/com.hermes.webui
```

## Xcode version

Local work, PR CI, and release builds all use **Xcode 27.1 (27A9275)**, so a
change that compiles on this Mac compiles on CI. CI and release builds run on
GitHub's `xcode-27` runner image with `DEVELOPER_DIR` pinned in
`.github/workflows/pr-ci.yml` and `.github/workflows/release-candidate-testflight.yml`.
Check yours with `xcodebuild -version`. With several Xcodes installed, select
27.1 for one shell with `export DEVELOPER_DIR=<path to Xcode 27.1>.app/Contents/Developer`,
or for the whole Mac with `sudo xcode-select -s <path to Xcode 27.1>.app`.
Move the local Xcode and both workflow pins together.

## Local XCTest

Use the repository runner for local tests, including when XcodeBuildMCP is
available. It builds a signed Debug app once and runs XCTest serially on the
assigned simulator (once, or up to N times with `--repeat N`). Separate worktrees can test concurrently on separate devices.

Give each checkout its own simulator. If you were assigned a UDID, use it.
Otherwise claim one:

```zsh
scripts/test-sim --assign   # prints only the UDID on stdout
```

It picks an idle iPhone on iOS 27.3, or on the newest other runtime when no
27.3 one is free or installed. It skips booted devices, iPhone Duo, renamed
devices, and any device another checkout has claimed. If nothing is free, it
stops; it never boots or creates a device.

Running tests on an explicit UDID claims that device too, whatever its model and
even if another checkout had claimed it but isn't using it. Each checkout holds
one claim: its latest standard iPhone, or its latest other device if it has used
no such iPhone. Asking again returns that device. A claim ends two hours after
the checkout last used the simulator, or when the checkout is deleted, so ask
again when you come back to a task.

The claim covers `scripts/test-sim` and hermex-flow's `run-sim.sh`. Other tools
ignore it, so pass them the UDID, never a name: the same name exists on several
runtimes. The runner rejects an ambiguous name, uses only the device you pass,
and refuses to boot a fifth simulator.

Run at most three builds or test runs at once, at most two of them cold builds,
with one simulator per active test lane. These are guidelines for whoever starts
the lanes; the runner enforces only the four-simulator boot limit and, on a Mac
with 16 GB or less, one build at a time.

A run that boots its simulator shuts it down again once the tests finish, pass
or fail, so a session's device doesn't keep holding gigabytes of memory after
the session ends. A simulator that was already booted stays booted. Pass
`--keep-booted` to leave a device the run booted running, for manual testing or
a quick fix-and-rerun loop. After a timeout, a setup failure, or a test runner
that hung on its retry, the device stays up for `scripts/sim-doctor`. On a 16 GB Mac
the run always shuts its simulator down unless `--keep-booted` is passed, even
one that was already booted or that timed out: one leftover simulator pages the
host enough to break every other runner's boots.

The tests run inside the installed app, so a test can change its real Keychain,
cookies and defaults. `HermesMobileTests/TestHostStateGuard.swift` snapshots
them when the test bundle starts and restores them when it finishes. A simulator
signed in with `scripts/sim-login` stays signed in after a run. A run killed
before it finishes can still sign it out.

```zsh
# Focused tests; repeat --only for multiple classes or individual test methods.
scripts/test-sim <simulator-udid> --only HermesMobileTests/BotLiveActivityTests

# Stress a flaky test: up to 10 iterations in one build and launch, stopping at
# the first failure. Use this rather than calling the runner in a loop.
scripts/test-sim <simulator-udid> --only HermesMobileTests/BotLiveActivityTests --repeat 10

# Full suite (also builds): use the same assigned UDID throughout the session.
scripts/test-sim <simulator-udid>
```

Choose local coverage using `AGENTS.md` § Verifying: slices run affected tests,
and PR CI, which runs every retained test with one simulator worker, is the
full-suite gate. `--only` limits execution, but still builds the app and test
target. Each `--only` must select at least one test: one that ran none, such as a
file name whose class is called something else, stops the run instead of
passing on the other selections. That check comes after the build, so confirm the
class or method is declared (`git grep`) before you run it.

The build dominates a focused run: 191 affected tests execute in seconds inside a
two-minute command. Order a slice's runs to need few builds: the new regression
test alone on the old code (red), then the fix and one run of every affected
class. Pass `--keep-booted` while more runs or a simulator proof follow, and shut
the device down once the slice is done.

The runner waits for simulator readiness, terminates any running Hermex app on
that device (an app left attached by a build-and-run makes the test runner hang
before connecting, `0 tests executed`; set `HERMEX_BUNDLE_ID` if
`Config/Local.xcconfig` changes the bundle ID), then holds locks on the simulator
and checkout until testing finishes. A competing runner reports the current
owner immediately; different checkout/device pairs run independently, except
on a Mac with 16 GB of RAM or less, where they wait their turn on one host build
lock (up to an hour) because two simulators building at once page memory.
hermex-flow's `run-sim.sh` takes the same locks. XcodeBuildMCP and other
build/install tools do not: keep them on their session's assigned device, and
do not run them during its test run.

Before each test attempt, a bounded `get_app_container` check skips termination
if Hermex is not installed (terminating an absent app can hang on iOS 27).
Both the check and termination have a 25-second limit, or `--boot-timeout` or
the remaining test budget if shorter. Only a missing-bundle result skips
termination; other lookup errors stop the run. A not-running exit status is
ignored; a timeout still stops the run.

Build products live in the checkout's gitignored `.build/DerivedData/`, which
XcodeBuildMCP also uses (`.xcodebuildmcp/config.yaml`), so launching the app
after a test run reuses that build instead of compiling a second copy, and
removing a worktree removes its build. Timestamped logs live under
`~/Library/Developer/Xcode/DerivedData/hermex-tests-<checkout-path-hash>/runs/`;
the full absolute checkout path determines the hash, so identically named
worktrees do not share them. The command prints the log directory at
startup and test counts/failures at completion; `command.json`, `test.log`,
`summary.json`, and `Tests.xcresult` retain the evidence.

Wait on the runner using the longest supported tool wait; avoid separate log
polls or status commands. It checks readiness with bounded commands (120 seconds
for boot operations) and allows 30 minutes for build and tests. Each test gets
three minutes (`-default-test-execution-time-allowance`), so a deadlocked test
fails on its own instead of spending the whole run.
`--boot-timeout` and `--test-timeout` override those limits in seconds when a
known workload requires it.

It retries in two cases, once per run. Xcode sometimes fails with `The test runner hung
before establishing connection` before any test runs: the app launches, but
XCTest inside it never hears that the simulator's `testmanagerd` is ready, and
xcodebuild gives up after several minutes. The runner doesn't wait for that:
once the build is done and the log has then been silent for 150 seconds before
any suite started, it stops the attempt and treats it as the same hang. It
tells the build is done from the `PruneExplicitPrecompiledModules` line xcodebuild
logs after the last build step; without that line it waits for xcodebuild. On that failure, and only when no
test passed, the runner reboots that simulator (its own UDID only), stops the app,
and reruns once within the same test time limit, printing `RETRY:`. The retry
writes `test-retry.log`, `summary-retry.json`, and `Tests-retry.xcresult` next
to the first attempt's files. A simulator that has just booted can also lose the
app's first launch (`Failed to install or launch the test runner`, `No such
process`). No test ran then either, so the runner reruns the same way, without
the reboot. Every other failure is reported without a retry.

Exit codes: **0** passed; **1** build/test failure; **2** busy device, setup, or
result-verification failure; **124** timeout; **130** interrupted. On a busy
device or infrastructure failure, report the blocker and log path; stop rather
than rebooting, erasing devices, clearing caches, or rerunning unchanged tests.
Each run also saves the Mac's swap use at start in `memory.log`.
For actual test failures, inspect the recorded failure and follow the repo's
baseline-check procedure where applicable. On timeout or interruption, the runner
terminates the isolated process group it spawned, including remaining descendants,
and leaves other jobs and the simulator itself alone.

Runner checks: `python3 -m unittest discover -s scripts/tests -v`.

### Stuck simulators

`scripts/sim-doctor [udid]` says why a simulator is stuck and prints the one
command that clears it. Every probe has a 20-second limit, so it is safe to run
while things hang. Exit 0 means nothing needs clearing; 1 prints a `FIX:` line.

- `SERVICE`: CoreSimulator itself stopped answering. Only the owner restarts it,
  because that stops every booted simulator.
- `MEMORY`: the device doesn't respond while the Mac is paging. On a 16 GB Mac,
  simulator processes then sit in uninterruptible waits, and boots and launches
  stall. Free memory first; booting another simulator makes it worse. Heavy swap
  alone only warns.
- `DEVICE`: one simulator stopped answering while CoreSimulator still does. The
  session that owns it shuts it down and boots it by UDID.
- `ZOMBIE_APP`: Hermex is a zombie the simulator still lists as running, so
  `launch` and `terminate` never return. A debugger that detached, or was
  killed, while the app was stopped leaves this. Restart that simulator. To get
  a backtrace without causing it, end lldb with `kill`:
  `lldb -p <pid> --batch -o continue -k "thread backtrace all" -k kill`, and
  don't `simctl terminate` the app while lldb holds it.

## iPhone Duo

The iPhone Duo simulator (iOS 27.1) is the only full test of a fold. The app fills
466x678 closed, compact, with the status bar and toolbar buttons in a vertical
bar on the trailing edge, and 951x669 open, regular width, in the split.

- `agent-device fold closed|open` changes the pose. Wait for the panel to settle
  before a screenshot, and take a new snapshot: refs and coordinates don't carry
  over. Simulated rotation did not change either pose when this was written.
- A fold swaps the compact stack for the split, so screens rebuild. What must
  survive one lives above them, as the open chat does in
  `HermesSessionListNavigation`, or in a store, as drafts do. Dictation stops and
  keeps what it heard.
- The detail column spans the window behind the sidebar. Anything measured or
  pinned to it uses its safe area, not its bounds.
- Only bar items reach the vertical bar, and only ones that fit it. A segmented
  picker floats in a horizontal bar of its own even with
  `.axisBehavior(.verticalPreferred)`, and a custom-label `Menu` needs that
  modifier. Content inside a list never moves. `HermesHomeChrome` reads
  `toolbarVerticalEdge` and swaps the home's switch and header pill for bar
  buttons, and the chat splits its trailing cluster into one item each.
- Unfolded, the vertical bar is the split's detail column's, so the detail
  root carries the home's items (`HermesHomeDetailBar`) and the sidebar shows
  none. The sidebar's own `toolbarVerticalEdge` follows whether it shows a bar,
  so `SessionSplitView` reads it in the detail. Removing the system sidebar
  toggle must come before the sidebar's column width, or the sidebar narrows.

## PR CI

`.github/workflows/pr-ci.yml` pins the hosted Xcode path (`Xcode_27.1.app`),
iOS runtime (`SIMULATOR_RUNTIME: com.apple.CoreSimulator.SimRuntime.iOS-27-2`),
and phone model (`iPhone 17`). Update these together after checking the
runner's installed software; a missing pin fails setup rather than selecting
another toolchain or runtime. `iOS-27-2` is the current full-device runtime on
the `xcode-27` image (`iOS-27-0` predates the Xcode 27.1 SDK and spends
minutes migrating on boot, and `iOS-27-1` ships only `iPhone Duo`). The
`xcode-27` image ships no iOS 26 runtime, and downloading one would add
minutes to every run, so iOS 26 is deliberately not covered on CI to keep it
fast. Run the affected tests on a local iOS 26 simulator when a change depends
on OS behavior.
CI resolves the device UDID, builds for testing with no simulator running
(disabling unused code coverage and compiler index store), and then runs
`ci/run_ios_tests.py`. The runner boots the selected simulator and waits for
`simctl bootstatus -b`, runs the complete suite serially
(`-parallel-testing-enabled NO`) from the generated `.xctestrun` with
`NSUnbufferedIO=YES` for live unbuffered logs and silence-based stall
detection, retries the whole run at most once and only on clearly identified
infrastructure failures, and always terminates its process group.

A test that fails an assertion gets one immediate retry
(`-retry-tests-on-failure -test-iterations 2`). If the retry passes, the run stays
green and the report lists the test under "Flaky tests", with a warning on the
run page; fix tests that keep appearing there. A test that fails twice, or that
crashes the app, still fails the run. `scripts/test-sim` never retries a failed
test, so flakes stay visible locally.

Earlier hosted experiments on Xcode 26 were measured and rejected
(details in the closed PRs):

- Booting the base device during the build and testing on it serially (#845):
  booting *during* compilation competed with the compiler on the 3-core runner,
  tripling the build. Booting *after* `build-for-testing` avoids compiler
  contention while eliminating Xcode 27's parallel-clone boot and 120 s
  `deviceservice.lockdown` timeouts.
- Caching Swift packages and Xcode compilation results (#838): each compile
  job's cache key covers its whole module's sources, so one edited app file
  missed every compile job of the app target, the build's longest step, and a
  typical PR built no faster; only reruns and test-only PRs gained. Package
  caching saved about 3 s net.

The test step has a 25-minute hard cap (with a 22-minute internal runner budget
and a 6-minute silence cutoff reset on every byte of output) inside a 60-minute
job budget, so a stalled runner cleans up cleanly and fails fast instead of
leaking orphaned `xcodebuild` processes into reporting and artifact uploads.

`ChatViewModelSendTests/testOnDeviceSpeechRendersLongMultiSentenceTextToTheEnd`
skips itself on CI, where it took from 2 s to over 6 minutes per run.
Nothing else exercises real speech rendering, so after changing `OnDeviceSpeech`
or `ListenAudioPlayer`, run it locally:

```zsh
scripts/test-sim <simulator-udid> --only HermesMobileTests/ChatViewModelSendTests/testOnDeviceSpeechRendersLongMultiSentenceTextToTheEnd
```

The Actions summary records phase timings, the failed phase, assertion messages,
and slow tests. Failure artifacts include setup/build/test logs and any result
bundle. Tests run with `-collect-test-diagnostics never`, as locally: on the
`xcode-27` image a failure otherwise spends 10 minutes timing out a
simulator sysdiagnose. A missing bundle does not establish an infrastructure flake; inspect the
failed phase before rerunning. The reporter cannot turn a failed build or test
green. Validate workflow changes with `actionlint .github/workflows/pr-ci.yml`
and `python3 -m unittest discover -s ci -p 'test_*.py'`.

A separate Linux job, Tooling Tests, runs the `scripts/tests` and `ci/` Python
suites and the TestFlight build-number selector test on every PR and master
push, including docs- and scripts-only PRs that skip the macOS runner. CI Gate
fails when it fails.

## Build and Launch on a Simulator

Defaults and verification policy live in `AGENTS.md` § Verifying. Always install a normally signed Debug build (ad-hoc signed by Xcode) on simulators — `CODE_SIGNING_ALLOWED=NO` is compile/CI-only and strips entitlements, causing Keychain writes to fail with `errSecMissingEntitlement` and silently breaking sign-in. Never hand-sign a simulator app.

Use your harness's simulator tools when available; for XcodeBuildMCP or CLI directly:

```zsh
xcodebuildmcp simulator list --enabled
```

```zsh
xcodebuildmcp simulator build-and-run --simulator-id <simulator-udid> --output jsonl
```

In an XcodeBuildMCP session, call `session_set_defaults` with `simulatorId` set to
your assigned UDID before the first build. The `simulatorName` in
`.xcodebuildmcp/config.yaml` is only a fallback: every checkout shares it, and
XcodeBuildMCP takes the first device with that name on any runtime. Never commit a
UDID there. Change the name only when a new simulator should become the shared
repo default.

### Signing a simulator in

Each simulator has its own Keychain, so a fresh or erased one starts logged out. When the installed Debug build shows the login screen (or Bots has no connection), run:

```zsh
scripts/sim-login <simulator-udid>
```

It relaunches the app with `HERMEX_DEV_*` environment variables read from the macOS Keychain; `DevAutoLogin.swift` (DEBUG builds only) signs in through the normal login paths. Nothing is printed and nothing is stored in the repo. One-time setup, prompting for each password:

```zsh
security add-generic-password -s hermex-webui -a <server-host> -w
security add-generic-password -s hermex-bot -a <bot-username> -j <bot-address> -w
```

`hermex-bot` is optional; with it the script also saves the Bot connection and turns Bot Mode on.

`scripts/sim-login <simulator-udid> --hermes` also adds a Hermes server at the `hermex-bot` address, signed in with the same username and password, and opens it once per launch; switching away afterwards sticks until the next run. It needs `hermex-bot`, or all three of `HERMEX_BOT_ADDRESS`, `HERMEX_BOT_USERNAME` and `HERMEX_BOT_PASSWORD` in the environment, which replace the Keychain item for that run. Without `--hermes` the script behaves as before.

### Local Hermes test server

For tool and approval turns without a real model or the real host, run the pinned hermes-agent on this Mac:

```zsh
scripts/local-hermes
```

The first run clones the commit in `HERMES_AGENT_TESTED_SHA` into `~/Library/Caches/hermex-local-hermes/` and installs it with `uv` (network needed); later runs start in seconds. It runs `hermes serve` with `dashboard.sessions: legacy`, so its sockets keep the in-process session protocol instead of relaying to a gateway, and serves `http://127.0.0.1:9199` with the credentials it prints (`hermex` / `hermex-local`), backed by a scripted stub model: every turn says "Let me run a quick check.", asks to run `python3 -c "print(1)"` behind a manual approval, then replies "The command returned: …" with the result or the denial; a prompt that mentions "clarify" asks one `clarify` question instead, and one that names an absolute image path asks `vision_analyze` about it. **Approving really runs that command on this Mac.** Each run uses a temporary Hermes home, deleted on exit, with a fixed install id, so a saved connection keeps working across restarts. Ctrl-C stops only the process group the script started.

It listens on loopback, so only the simulator can reach it. Sign in with the password in both modes: Browser sign-in redirects to the stub's unreachable public URL. To open it as a Hermes server, run:

```zsh
HERMEX_BOT_ADDRESS=http://127.0.0.1:9199 HERMEX_BOT_USERNAME=hermex HERMEX_BOT_PASSWORD=hermex-local \
  scripts/sim-login <simulator-udid> --hermes
```

That also saves it as your webui server's own Hermes connection if that server has none yet. To point an existing webui server's connection at it instead, open Settings → your server → **Hermes connection**, enter `http://127.0.0.1:9199` and the printed credentials, and save. This replaces that server's saved Hermes connection until you enter the real one again. `scripts/sim-login` never replaces an existing connection, so it won't switch back for you.

`scripts/local-hermes --gateway` runs `hermes gateway run` with the Webapp on instead, at `http://127.0.0.1:9121` with the same credentials: the gateway's own listener, whose sockets speak the canonical session protocol (#1341). Hermex connects to it like any Webapp behind sign-in (#1606). `scripts/capture-hermes-fixtures --local --gateway` records its attach, replay and detach replies, its turns' receipts, queue, stop refusal and clarify answer, and its session edits, as `HermesMobileTests/Fixtures/HermesAgent/canonical-*.json`.

## Launch arguments and profiling

Debug builds read these launch arguments; Release builds compile none of them in.

| Argument | What it does |
|---|---|
| `--rating-prompt-eligible` | Makes this launch eligible for the App Store rating prompt, so its real navigation and stream guards can be exercised. It rewrites the stored rating and tip-jar counters. |
| `--stale-runtime-send` | Fails the first chat send of this launch with hermes-webui's `agent_runtime_stale` 409 instead of sending it, so the composer's restart banner and **Copy fix prompt** can be checked without updating Hermes on a server (#955). Later sends go to the server as usual. |
| `--hitch-meter` | Shows a frame-hitch readout in the top-leading corner, such as `12.4 ms/s · 3 hitches · 60 Hz`: late-frame milliseconds per second, hitch count, and the refresh rate the display link reports, over the last second. It takes no touches, VoiceOver skips it, and it updates at most twice a second. |

```zsh
xcrun simctl launch <simulator-udid> com.uzairansar.hermesmobile --hitch-meter
```

The `HERMEX_DEV_*` environment variables (`HERMEX_DEV_SERVER_URL`, `HERMEX_DEV_PASSWORD`, `HERMEX_DEV_BOT_ADDRESS`/`_USERNAME`/`_PASSWORD`, and `HERMEX_DEV_HERMES_SERVER=1` for a Hermes server) sign a Debug build in; `scripts/sim-login` sets them from the macOS Keychain (§ Signing a simulator in).

### Recording signposts

`HermesMobile/Config/PerformanceSignposts.swift` marks eight intervals and two events in every build, under the bundle ID as subsystem (`com.uzairansar.hermesmobile`, or `com.uzairansar.hermesmobile.branch` for Hermex Branch) and category `Performance`. Metadata is counts only; never add text, titles, paths, URLs, or IDs.

| Interval | Measures | Metadata |
|---|---|---|
| `Launch` | The app's `init` to the first frame after a home list (webui or Hermes) holds session rows, cached or read; rows in a collapsed group count | `rows` |
| `Session Open` | A session-list open (tap or keyboard, or a Hermes list pushing its chat) to the first transcript frame, or to the empty state when the transcript is empty | `messages` |
| `Load Earlier` | Load earlier (button or pull) to the layout of the prepended rows | `messages` |
| `Transcript Apply` | Painting the cached transcript, or applying a reloaded one | `messages` |
| `Markdown Parse` | Parsing one markdown block | `chars` |
| `Stream Batch Apply` | Applying one batch of streamed tokens and reasoning: each reveal tick of a stream (`forced=0`), or a flush on completion, cancel, error, interim reply or snapshot (`forced=1`; completion can flush more than once) | `mutated` (0 or 1), `forced` (0 or 1) |
| `Cache Read` | A SwiftData read of cached sessions or messages | `rows` |
| `Cache Write` | A SwiftData write of cached sessions or messages | `rows` |

| Event | Marks | Metadata |
|---|---|---|
| `Older Rows Added` | Older Hermes rows going into the open chat: the rest of the newest page, or a page from Load earlier | `added`, `messages` |
| `Streaming Text Shown` | A streaming reply taking its newest text | `bytes` |

An event is the moment before SwiftUI lays the change out; read what it costs from the main thread's Time Profiler samples after it (`docs/adr/0111-performance-signposts.md`).

In Xcode: Product → Profile (a Release build), choose the Animation Hitches or Time Profiler template, add the `os_signpost` instrument from the library, and filter it by the subsystem and category `Performance`.

From the command line, with the app running on a simulator (`--attach` takes the app's display name, `Hermex`), then print the recorded intervals as XML:

```zsh
xcrun xctrace record --template 'Time Profiler' --instrument os_signpost \
  --device <simulator-udid> --attach Hermex --time-limit 30s --output /tmp/hermex.trace
xcrun xctrace export --input /tmp/hermex.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="OSSignpostIntervals"][1]'
```

Events are in the `os-signpost` tables instead.

### Counting transcript renders

Debug builds count the body evaluations of the transcript's heavy views in memory (`HermesMobile/Config/RenderProbe.swift`): `ChatTranscriptMessageBlock` (also per row `renderID`), `MessageBubbleView`, `MarkdownRenderer`, `ToolActivityGroupView`, `ReasoningBlockView`, and `ResponseTextSelection`'s host updates. `ChatTranscriptMessageBlock.compared` counts the comparisons in `TranscriptRowStore`. `ChatTranscriptMessageBlock.unequal` counts those that required a new row. Release builds compile the probe to an empty function. `ChatTranscriptRenderBudgetTests` uses it to check that text and reasoning ticks re-render no settled row. To read it by hand, pause a Debug build in lldb, run `expr RenderProbe.reset()`, continue through a stream, pause again and run `po RenderProbe.snapshot`. Only the named totals may leave the process; never log row identities.

### Watching the Bot connection log

`HermesConnection` logs Bot sign-ins and the gateway socket's lifecycle under the bundle ID as subsystem and the category `HermesConnection` (`docs/agents/hermes-server.md`). In Console.app, select a cabled iPhone, start streaming, and filter `subsystem:com.uzairansar.hermesmobile category:HermesConnection` (`com.uzairansar.hermesmobile.branch` for Hermex Branch). Check it on a device: the simulator's `log show` doesn't show these lines.

## Raw xcodebuild Fallback

Use raw `xcodebuild` for builds when XcodeBuildMCP is unavailable, when validating lower-level build failures, or when matching the GitHub Actions release/archive commands exactly. Local XCTest uses `scripts/test-sim` above. The TestFlight workflows continue to use raw `xcodebuild` and are not replaced by XcodeBuildMCP.

List available simulators:

```zsh
xcrun simctl list devices available
```

Build for an available iPhone simulator:

```zsh
xcodebuild -project HermesMobile.xcodeproj -scheme HermesMobile -destination 'platform=iOS Simulator,id=<simulator-udid>' build
```

## TestFlight

Production internal/external uploads, signing setup, release gates, and review notes
live in [`TESTFLIGHT.md`](TESTFLIGHT.md). The separate branch-app upload is below.

### Branch TestFlight upload (CLI) — the "push to branch testflight" command

When the owner says **"push to branch testflight"**, upload the current *feature branch*
to the side-by-side **Hermex Branch** internal TestFlight app. This is a TestFlight
upload, **not** a Git push. Never merge, Git push, or upload the production
`com.uzairansar.hermesmobile` TestFlight app unless the owner explicitly asks.

Branch TestFlight app identity:

- App Store Connect app name: `Hermex Branch`
- Main bundle ID: `com.uzairansar.hermesmobile.branch`
- Share extension bundle ID: `com.uzairansar.hermesmobile.branch.shareextension`
- Live Activity widget bundle ID: `com.uzairansar.hermesmobile.branch.liveactivitywidget`
- Notification Service Extension bundle ID: `com.uzairansar.hermesmobile.branch.notifications`
- Display name: `Hermex Branch`
- App group: `group.com.uzairansar.hermesmobile.branch`
- URL scheme: `hermes-agent-branch`
- SKU: `hermes-mobile-ios-branch`

Steps:

1. Validate the branch first: at minimum `git diff --check` plus a simulator build; run
   focused or full tests based on the branch's risk.
2. Commit the work, then run from the feature branch:

   ```zsh
   scripts/branch-testflight
   ```

   It archives Release with `Config/BranchTestFlight.xcconfig` and a `YYYYMMDDHHMMSS`
   build number, uploads with the internal-only `Config/BranchTestFlightExportOptions.plist`,
   and keeps the archive and log under `build/branch-testflight/<build-number>/`.
   It refuses to run on `master` or with uncommitted changes. It signs in with the
   `hermex` key saved in `asc`, so it also works while the Mac is locked. That key can't
   assign an app group: for a new target, turn on App Groups for its branch app ID at
   developer.apple.com first.
3. Tell the owner the version and build number it prints. TestFlight shows the build
   after App Store Connect finishes processing.

## Full-App Manual Regression Checklist

Run this on the first release candidate of each marketing version ([TESTFLIGHT.md](TESTFLIGHT.md#test-the-release-candidate)).
Capture bugs, polish notes, and follow-up ideas in [GitHub Issues](https://github.com/uzairansaruzi/hermex/issues).

### Onboarding/Auth
- Fresh install opens onboarding.
- Valid server URL + password logs in.
- Wrong password shows clear error.
- Server/tunnel down shows useful error.
- Sign out and reconfigure returns to onboarding.

### Sessions
- Load sessions online.
- Pull to refresh.
- Search sessions.
- Create new session.
- Pin/unpin.
- Archive/restore.
- Move to project and back to no project.
- Duplicate/fork.
- Delete disposable session only.
- Offline cached session list displays clearly.

### Chat/Streaming
- Open existing session at latest message.
- Send normal message.
- Watch response stream.
- Stop response.
- Send while streaming using each configured behavior.
- Background/foreground during active stream.
- Long response over 2 minutes.
- Network interruption recovery.
- Offline cached transcript is read-only.

### Message Actions
- User message: edit, fork, copy.
- Assistant message: listen, stop listening, select text, regenerate, fork, copy.
- Older edit/regenerate shows discard warning.
- Local assistant command cards do not expose destructive message actions.

### Composer
- Model picker and favorites/recents.
- Reasoning picker.
- Workspace picker.
- Profile switch, including new-session confirmation.
- Attach file.
- Capture a photo with the camera; check denial, cancellation, and attachment import.
- Attach one photo.
- Attach multiple photos.
- Paste image/file.
- Failed upload preserves draft.
- Voice input allowed, denied, stopped, and sent.
- Haptics on send/response completion on device, in Sessions chat and Bot Chat. Bot Chat also plays them on Stop and answers; rooms on send, Stop and approve, never on completion. A Bot turn that finished in the background plays none.

### Slash Commands
- `/help`
- `/new`
- `/model`
- `/workspace`
- `/reasoning`
- `/title`
- `/personality`
- `/skills`
- Direct skill slash shortcut.
- `/queue`
- `/steer`
- `/interrupt`
- `/status`
- `/btw`
- `/background` and `/bg`
- `/branch` and `/fork`
- `/undo`
- `/retry`
- `/compress` and `/compact`
- Unsupported commands show friendly local message.

### Server Panels
- Files list/search.
- Text file preview.
- Image preview.
- Unsupported binary preview.
- Tasks list/detail/output.
- Skills list/search/detail/linked file.
- Memory notes/profile.
- Usage analytics timeframe switching.

### Polish/Launch
- Light and dark mode.
- Portrait and landscape.
- Largest Dynamic Type.
- VoiceOver core path.
- App icon visible.
- Launch screen acceptable.
- Privacy permission prompts readable.
- TestFlight install path documented.
