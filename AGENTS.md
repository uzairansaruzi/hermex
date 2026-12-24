# Hermex

Hermex is a native SwiftUI iPhone and iPad client for a self-hosted **Hermes** host (default) and legacy `hermes-webui` servers (fixes only; new features target Hermes). The phone is the control and review plane; the server owns execution, tools, models, and user data.

- **Targets:** `HermesMobile` (main app/scheme), `HermesShareExtension`, `HermesLiveActivityWidget` (Live Activities, Bot, and Provider Limits widgets), `HermesNotificationService`, and `HermesMobileTests`.
- **Open & fast:** No tracking; push relay and weekly usage reports are opt-in. Treat performance regressions seriously.
- **Defaults, not dogma:** Favor the smallest correct model and fight scope creep. Maintainer instructions override these rules; if a rule fights the task, say so and get maintainer sign-off before breaking it.

## Scope and safety

- Preserve unrelated changes in `git status`. Start from the maintainer's request; read the GitHub issue and comments when one is in scope. Pick unrequested work only from the open release milestone labeled `ready-for-agent`. Keep plans and scratch files out of the worktree.
- **Never kill by pattern** (`pkill -f`, `pgrep | kill`, or path-matched PIDs) — kill only PIDs you spawned. Leave `rm -rf`, `git push --force`, and `simctl shutdown all` to the maintainer.
- **Never touch live servers** (no restarts, tunnel/Tailscale edits, or mutating real sessions). Read-only `curl` is fine; mutating smokes must use one disposable session you create and delete (plus anything it branched).
- **Never install unsigned simulator builds.** `CODE_SIGNING_ALLOWED=NO` is CI/compile-only and breaks Keychain entitlements.
- **Never touch production App Store Connect / TestFlight** (`com.uzairansar.hermesmobile`) without explicit ask. `"push to branch testflight"` uploads the committed branch to the side-by-side **Hermex Branch** app via `scripts/branch-testflight` — not a git push (`DEVELOPMENT.md`, `TESTFLIGHT.md`).
- Credentials, the server registry, session tokens, and custom headers live in Keychain — keep them, App Store Connect secrets, and tester data out of repo files and command output.

## Working with the server

- **Never invent an endpoint, header, RPC method, event, or JSON shape.**
  - **Hermes (default):** verify against (a) a live host, then (b) pinned `hermes-agent` source (`apps/shared/src/gateway-contract.openrpc.json`, `hermes_cli/web_server*.py`, `hermes_cli/web_routers/`, `plugins/<name>/dashboard/`; `scripts/local-hermes` caches the pinned checkout in `~/Library/Caches/hermex-local-hermes/<sha>/src`).
  - **Legacy `hermes-webui`:** verify against (a) a live host, (b) `https://get-hermes.ai/api-docs/`, then (c) pinned `.codex-tmp/hermes-webui/api/routes.py` (`UPSTREAM_TESTED_SHA`).
- Decode every server `Codable` tolerantly (optionals for added, omitted, or renamed fields; never crash on unknown keys).
- Gate `hermex-push` companion features on `/capabilities`, never versions; route changes on already-mounted plugins (`hermex-push`, Kanban) need a host restart (`docs/agents/hermes-server.md`).
- Pin-advance and fixture-capture runbooks live in `docs/agents/hermes-server.md` (`HERMES_AGENT_TESTED_SHA`) and `DEVELOPMENT.md` (`UPSTREAM_TESTED_SHA`).
- **No new third-party dependencies without approval.** Locked direct packages: `LDSwiftEventSource`, `swift-markdown-ui`, `Splash`, `Highlightr`, `KeychainAccess`, `SwiftMath` (resolved in `Package.resolved`), plus bundled Pele (`HermesMobile/Resources/pele.global.js`).

## Hit every surface

Before finishing UI or behavior changes, check every surface that applies:

- **Entry points:** chat, session list/Bots inbox, context menus, Settings, hardware-keyboard shortcuts, deep links, App Intents, widgets, share extension, and Live Activities.
- **Targets:** verify target membership for shared models/resources across all five Xcode targets. New targets need App ID registration before merge (#659).
- **Multi-server isolation:** credentials, custom headers, cache, drafts, selections, and identity stay scoped to their server (`docs/agents/multi-server-state-isolation.md`).
- **Reverse states:** every action needs its inverse and visibility (archive/restore, pin/unpin, start/stop, rollback).
- **Remote & reconnect:** localhost, local/tailnet HTTP, and tunnels (Cloudflare idle drops); backgrounding reattaches instead of resending.
- **Native quality:** Dynamic Type, VoiceOver, Reduce Motion, light/dark, keyboard focus, and localization (`docs/agents/i18n.md`).

## Taste

- **Architecture:** `HermesMobileApp` owns the scene, `AuthManager`, and SwiftData; `ContentView` keys the logged-in tree by active server and hosts `HermesServerHome`. Hermes routes through `HermesConnection`/`HermesGateway`, `HermesREST`/`HermesCall`, and `HermesConversation`/`HermesChatTurnCoordinator` (`HermesMobile/Networking/Hermes/`, `HermesMobile/Features/Chat/`, `Bots/`, `Hermes/`). Legacy webui routes through `APIClient`/`Endpoint`/`SSEClient`/`ChatStreamCoordinator`. Shared widget code lives in `HermesMobile/Widgets/`; `Config/`, `ci/`, and `.github/workflows/` are release-sensitive.
- Keep wire complexity at the networking boundary, screen state in `@MainActor @Observable` view models, and views dumb.
- Make async ownership explicit: handle cancellation, stale results, reconnects, and duplicate events; never mutate state after the owning view or task is gone. Optimistic UI requires clear rollback, and never show success before the server confirms.
- **No Swift comments:** `ci/check_comments.py` fails files that gain comment lines. Say it with names and types; put non-obvious decisions (server quirks, iOS bugs) in `docs/adr/` in the same PR.
- **Default to no helper copy:** avoid footers (`appFooter`), `SettingsLabel(note:)`, inline `.caption`/`.footnote`, or `ContentUnavailableView` descriptions that restate labels, explain obvious controls, add scope caveats, or reassure. Add copy only for non-obvious consequences (data loss, privacy limits, billing, error/blocked states).
- Dense, calm, native Liquid-Glass UI. No continuously repainting animations (outside documented exceptions in `docs/agents/performance.md`); every animation respects Reduce Motion.
- Builds use Swift 5 language mode with targeted concurrency; fix real build errors, not strict Swift 6 noise.
- **Vocabulary:** **Tasks** are cron jobs; Kanban work units are **Cards** (`CONTEXT.md`).

## Verifying

- Run affected tests locally before committing or handing off: `scripts/test-sim <assigned-udid> --only HermesMobileTests/<TestClass>`. Run the full suite locally only for shared test infra, `.xcodeproj` changes beyond removing deleted sources, or `Config/`. Docs/scripts-only changes run their own checks (`python3 -m unittest discover -s scripts/tests` for runner changes). PR CI runs the full suite on app changes.
- Add tests only for new or changed behavior not already covered (one representative case per behavior; skip new tests for pure UI/layout changes verified on simulator, deletions, or already-covered refactors). Assert only observable outcomes and server-needed fields — never whole request bodies, copy, constants, defaults, internal helper choreography, or decoding Swift already guarantees — using `URLProtocol` mocks, Keychain doubles, in-memory SwiftData, and scripted fixtures, never a live server, sleeps, or polling (`ci/check_test_waits.py`). Before finishing, prune any new test that duplicates existing coverage or would break on a contract-preserving refactor.
- For UI or runtime changes, verify feasible paths yourself on a signed Debug build on your assigned simulator on the final head (subagents sharing the parent's simulator do not launch builds). Script known `agent-device` steps into one command; check the screen only when the next step depends on it, and to verify the result. On a login screen, run `scripts/sim-login <udid>`; on a hang, run `scripts/sim-doctor <udid>` and report its `FIX:` line. Report what you actually exercised and provide a short test plan for hardware-only checks (`DEVELOPMENT.md`).
- **PRs:** never push, open, update, or merge without explicit ask. `master` is protected; keep one concern per PR with conventional-commit titles, and verify branch, head SHA, and changed files before and after opening. Follow `.github/PULL_REQUEST_TEMPLATE.md` and `CONTRIBUTING.md`; attach before/after images for UI changes and a short video for motion/timing (`gh --attach`, never committed). `CHANGELOG.md` is written at release time, not per PR. When merge isn't pre-authorized, report ready-to-merge once checks and reviews clear; a rate-limited review bot can be ignored.
- **Skip CI by default for maintainer PRs:** when a merge of a maintainer-authored PR is authorized, don't wait for `Build and Test`. Once `Tooling Tests` passes and review bots are clean on the head, merge with `gh pr merge <pr> --squash --admin --match-head-commit <sha>`; investigate any CI failure already reported first. Wait for full CI on outside contributions and on PRs touching `.xcodeproj`, `Config/`, `ci/`, `.github/workflows/`, shared test infra, or dependencies. Master CI is the backstop and tests the latest queued master: when it fails, stop bypass merges, find which merged PRs that run covered, and fix forward or revert.

## Topic guides

- `CONTEXT.md` — canonical domain vocabulary
- `DEVELOPMENT.md` — setup, simulator tools, XCTest, Branch TestFlight, webui pin
- `TESTFLIGHT.md` — App Store Connect and release gates
- `CONTRIBUTING.md` — external contributor PR flow
- `docs/adr/` — architecture and quirk decisions
- `docs/agents/hermes-server.md` — Hermes connection, reconnect, capabilities, Hermes pin
- `docs/agents/bots.md` — Hermes sessions, Bots, rooms, shortcuts, shares, Live Activity
- `docs/agents/multi-server-state-isolation.md` — per-server state isolation
- `docs/agents/kanban.md` — Kanban contract and interaction rules
- `docs/agents/screen.md` — Bot Screen (`display.*` / `hermex-screen`, plugin updates)
- `docs/agents/push.md` — push relay, keys, plugin updates
- `docs/agents/usage-reports.md` — weekly usage reports
- `docs/agents/performance.md` — performance invariants and guards
- `docs/agents/theming.md` — colors, fonts, HTML reports
- `docs/agents/i18n.md` — localization, String Catalog, plurals, RTL
- `docs/agents/issue-tracker.md`, `docs/agents/triage-labels.md` — issues, milestones, labels
- `docs/agents/feature-gap-index.md`, `#1668` — legacy webui parity and Hermes parity epic
