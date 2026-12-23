# Multi-server state isolation

Which app state is **per-server** versus intentionally **global**, where each
lives, and which tests guard the isolation. Almost all isolation holds by
construction through the server-keyed view tree and cache keys described below;
"Clear Offline Cache" is explicitly scoped to the active server.

## How a server switch works (the mechanism most isolation relies on)

`ContentView` keys the logged-in subtree on the active server URL:

```swift
case .loggedIn(let server):
    SessionListView(authManager: authManager, server: server, …)
        .id(server)   // ContentView.swift
```

A Hermes server (#899) is routed by its kind first: `HermesServerHome` (the Bots
inbox and the Sessions list, #709) while signed in, its own sign-in form while signed out, each keyed by
`.id(server)` the same way.

`AuthManager.State.loggedIn(server: URL)` carries the active server's normalized
URL. A Hermes server's URL can carry a proxy prefix (`https://host/hermes`, #1751) and
is still its whole identity: `https://host/a` and `https://host/b` are two servers
with their own sign-in, caches, drafts and per-server keys. Switching servers stays in `.loggedIn` but changes the URL, so `.id(server)`
**tears down and rebuilds the entire session/chat/settings stack** against the
new server. Every view passes that same `server: URL` down to its view model and
to `CacheStore`. Two consequences:

- All transient, view-local selection state (`@State` for selected session,
  project filter, composer pickers, etc.) is destroyed on switch — it **cannot**
  carry between servers.
- Every cache read/write is parameterised by the active `server` URL.

## Per-server state

| State | Server kinds | Where it lives | How it's scoped |
| --- | --- | --- | --- |
| Push notification preferences | both | Server-scoped shared Keychain pairing (`PushPairing.preferences`) | Replies, subagent mute, and previews apply to this device for that server. Every relay registration sends its confirmed choices, including after token rotation. Settings → Notifications separates these from the global local-alert and Live Activity excerpt preferences. |
| Live Activity identity | both | ActivityKit attributes (`AgentRunActivityAttributes`) | A webui run's carries its configured `server` (#566), a bot's names its server and Bot connection in `bot:<connection UUID>:<Profile>` and its route, and a Hermes session's (#1179) carries its `server`, its session link and its stored key under `hermes:<profile>:<root>`. Reuse requires the same server, so equal IDs on two servers never share an activity; relay routes use that server's pairing; a tap opens through the server-qualified route, switching servers first. Cold launch checks an unpaired Hermes session's activity only against the signed-in active Hermes server. A stored key a legacy compression moved lives in the standard defaults (`LiveActivityPushKeys`), keyed by the push server plus the activity's ID and stream. Tested in `LiveActivityTests`, `HermesChatLiveActivityTests` and `PushRegistrationTests`. |
| Auth cookies | webui | `HTTPCookieStorage` (shared jar) | Cleared/queried per active server URL (#16). Same-host/different-port servers still share the jar — documented #16 limitation. |
| Custom request headers | webui | Keychain, per-server-scoped keys (#16) | `CustomHeaderStore` is hydrated for the active server; SSE + requests source headers from the active store. |
| Display name / initials / **Header Logo Color** | both | `ServerAccount` in the Keychain registry blob (`Models/ServerAccount.swift`) | Per-server. The **active** server's identity is mirrored into the global `@AppStorage` keys (`SessionIdentitySettings.*`, `HeaderLogoColor.storageKey`) by `ServerRegistry.mirrorIdentityToDefaults`, on activate / set-active / identity-edit / remove — **never on first insert**, so first-run/single-server behavior is unchanged. Consumers (session-list avatar, header logo tint, New Chat / Send primary-action tint) read the mirrored global keys and therefore follow the active server automatically. |
| Offline session/message cache | both | SwiftData (`CachedSession`, `CachedMessage`), in the app's own container, not the app group (#1509, `CacheContainer`) | Keyed by `serverURLString` (the active server URL's `absoluteString`) on the unique `cacheKey` and on every read/write predicate. A Hermes server's rows (#1054) add the Profile and the session's lineage root to the key. See below. |
| Session unread marks | webui | UserDefaults (`SessionUnreadStore`) | Per-server dictionary under `session-inbox-seen.<server absoluteString>`, with session IDs as keys and server `lastMessageAt` timestamps as values. A successful list load seeds new rows and prunes absent sessions; sign-out or server removal drops that server's dictionary. |
| Default model / profile | webui | Server defaults are not persisted locally; unfinished new-chat choices can be | Settings re-fetches defaults from the **active** server. A non-empty new-chat draft may also retain that server's effective composer choices in `ChatDraftStore`, keyed by server URL plus `newChat`; removing the server discards those records. Without a saved draft, new sessions use the server's current defaults. |
| Active project / session selection | webui | View-local `@State`; the last selected session id in UserDefaults (`SessionNavigationPersistence`) | The project filter is not persisted; it is destroyed and rebuilt on switch via `.id(server)`. The last selected session is kept per server under `sessionNavigation.lastSelectedSessionID.<server absoluteString>` and reopened once the list loads. Removing the server does not delete that key. |
| Browsed Kanban Board | both | UserDefaults, per-server key (`KanbanBoardPreference.key(for:)` = `kanban.selectedBoard|<server absoluteString>`) | Per-server since #259: `KanbanFeatureState` restores the last locally browsed Board on load after validating it against the server's fresh Board list, and drops a stale slug silently. Local browsing never calls the server's switch endpoint. A Hermes server's Kanban (#1043) uses the same key with its configured URL. Tested in `KanbanFeatureStateTests` (`testBrowsedBoardIsRestoredForTheSameServerAndIsolatedFromOthers`). |
| "Show CLI sessions" toggle | webui | UserDefaults, per-server key (`SessionRowDisplaySettings.showCliSessionsKey(for:)` = `sessionRow.showCliSessions|<server absoluteString>`) | Per-server since #19: the toggle mirrors the server's own `show_cli_sessions` setting (adopted on Settings load, written back via `POST /api/settings`), so an adopted value on one server cannot leak to another. Reads fall back to the pre-#19 global key as a migration seed, then to shown-by-default. Tested in `CliSessionsSyncModelTests`. |
| "CLI and Messaging Sessions" toggle | Hermes | UserDefaults, the same per-server key | Phone-only (#1674): the host has no such setting. Hides every row with a source chip from that server's list. No legacy-global fallback, so it starts on for every Hermes server. |
| Favorite and recent models | both | UserDefaults, per-server keys (`hermes.mobile.favoriteModels|<server absoluteString>`, `hermes.mobile.recentModels|<server absoluteString>`) | Per-server since #1550. The first server read after upgrading takes the old shared list, and the other servers start empty. Sign-out and server removal delete them. Tested in `ModelFavoritesStoreTests` and `AuthManagerStateTests.testServerRemovalClearsOnlyItsModelLists`. |
| Remembered Thinking and Fast per model | Hermes | UserDefaults, per-server key (`hermes.mobile.modelPresets|<server absoluteString>`, `ModelPresetStore`) | Since #1750: the Thinking level and Fast setting last chosen for each model (by model and provider) in a Hermes chat, applied when the host runs a pick of that model there: at once, once confirmed, or for a pick it deferred past the running response, once the catalog shows it live (#1771); never when a chat opens. Local only, never written to the host; an unreadable value reads as empty. Sign-out and server removal delete it. Tested in `HermesChatSettingsTests` and `AuthManagerStateTests.testServerRemovalClearsOnlyItsModelLists`. |
| New Hermes session's Profile | Hermes | UserDefaults, per-server key (`HermesProfilePreference.key(for:)` = `hermes.selectedProfile|<server absoluteString>`) | Since #1015: the Profile last picked in a Hermes chat's Profile chip or, since #1046, the Sessions list's Profile menu. New Session and the Sessions list use it while a fresh `profiles.list` still has it, else the host's `/api/profiles/active` `current`, and drops a stale pick silently. Never written to the host. Sign-out and server removal delete it. Tested in `HermesChatSettingsTests.testTheRememberedProfileIsPerServerAndFallsBackToCurrent` and `AuthManagerStateTests.testSigningOutOfAHermesServerDeletesOnlyItsSignInAndShowsItsForm`. |
| Hermes Sessions list's last-read Profile | Hermes | UserDefaults, per-server key (`hermes.lastListedProfile|<server absoluteString>`, `HermesProfilePreference.lastListed(for:)`) | The Profile whose host read the Sessions list last applied. A list opened without a Profile or a pick shows that Profile's cached rows while it connects, and offline, without taking it: it never names the Profile the host settles or New Session's. Sign-out and server removal delete it. Tested in `HermesOfflineCacheTests.testAListWithoutAPickShowsTheProfileItLastReadWhileItConnects` and `AuthManagerStateTests.testSigningOutOfAHermesServerDeletesOnlyItsSignInAndShowsItsForm`. |
| Shortcuts picker's Hermes Profile names | Hermes | App-group UserDefaults, per-server key (`HermesProfileNameCache`, `hermesProfileNames.v1|<SHA-256 of server absoluteString>`) | Since #1180: the Profile names and titles the server's Bots roster last showed, which the New Chat in Profile picker titles that server's section with and lists while its `/api/status` can't be read. Kept through sign-out, which the picker still lists the server across; server removal deletes it. A Hermes Profile entity's id names its server (`<server URL>|<profile>`), so equal names on two servers are two choices. The key is a digest so the app group holds no server URL. Tested in `AppIntentNewChatInProfileTests` and `BotInboxTests.testEachRosterReadLeavesTheProfilesNamesForShortcuts`. |
| Bot Screen holds | Hermes | Keychain, scoped by server (`KeychainStore.Key.screenHolds`, `ScreenHoldStore`) | Since #1567: the viewer id and last input of each takeover this iPhone holds, by Profile. The id is a capability on the host. A server switch hands back the departing server's holds on a connection of their own; sign-out and removal hand back, then delete. |
| Device Access | Hermes | Keychain, scoped by server (`KeychainStore.Key.deviceAccess`, `DeviceAccess`) | The device id and token this iPhone registered with the host, what each Profile may use, and the writes of the last day (ADR 0185). Sign-out and removal revoke on the host with a connection of their own, then delete. Tested in `DeviceAccessTests` and `AuthManagerStateTests.testSigningOutOfAHermesServerDeletesOnlyItsSignInAndShowsItsForm`. |
| Alarms an agent set | Hermes | UserDefaults, one key for the iPhone (`deviceAlarmDetails`, `AlarmKitAlarms`), each entry naming the device id and Profile that set it | The label, owner and timer end that AlarmKit doesn't return. An agent sees and cancels only its own. Kept through sign-out and server removal, like the alarms (ADR 0185). Tested in `DeviceAccessTests.testAnAgentSeesAndCancelsOnlyTheAlarmsItSet`. |
| Bot Screen switch | Hermes | UserDefaults, per-server key (`BotScreenSettings.key(for:)` = `botScreen.enabled|<server absoluteString>`) | Since #1567: whether the server's bots offer a Screen. Off by default and set only from a Hermes server's page. Sign-out and server removal delete it. |
| Hermes Sessions list's All Profiles | Hermes | UserDefaults, per-server key (`hermes.sessionsShowAllProfiles|<server absoluteString>`, `HermesProfilePreference.showsAllProfiles(for:)`) | Since #709: whether the home's Sessions list shows every Profile's sessions. Set only while true. Picking one Profile clears it; server removal deletes it. Tested in `HermesSessionListTests.testAllProfilesListsEveryProfileUntilOneIsPicked`. |
| hermex-push update offer | both | In memory (`HermexPushUpdateOffers`), plus UserDefaults per-server key `hermexPush.dismissedUpdate\|<server absoluteString>` | Since #1803: the last plugin standing a check accepted for a paired server, keyed by its URL, and the offer the user dismissed on its Sessions card. Disabling push clears the offer; sign-out and server removal delete both. Tested in `HermexPushProvisioningTests` and `SessionListCardTests`. |
| Bots inbox section order | both | UserDefaults (`BotSectionOrderStore`) | Per-server and per-Bot-connection key `bot-inbox-section-order.<connection UUID>|<server absoluteString>`, holding the Desktop section ids the user placed from "Reorder Sections…". Never sent to Desktop; removing the Bot connection deletes it. Tested in `BotInboxTests.testPlacedSectionsKeepTheirOrderPerConnectionAndResetReturnsToAToZ`. |
| Chat attachment and linked-image thumbnails | webui | In-memory `TranscriptImageCache` (process-wide `NSCache`, 48 MB / 150 images, emptied on memory warning) | Keyed by `AttachmentImageCacheKey(namespace, path).cacheKey` or `TranscriptMediaImageCacheKey(namespace, reference).cacheKey`, where `namespace` is `server.absoluteString|session`. Each flattened key is `attachment|` or `media|`, then the namespace's UTF-8 length, the namespace, and the path or reference ID, so the two kinds and the namespace boundary can't collide. The cache survives `.id(server)` teardown, so the key—not view identity—is the isolation; it is not cleared on a server switch or sign-out. Callers cannot default to an empty namespace. `TranscriptMediaParserTests.testAttachmentAndMediaCacheKeysNeverCollide` covers the two kinds and the namespace boundary; no test compares one path across two servers or sessions. |
| Limits widget snapshot | Hermes | App group `Widgets/provider-limits.json` (`ProviderLimitsSnapshotFile`, `completeUntilFirstUserAuthentication`) | Since #1409: the percentage windows the active server's Usage last loaded, for one Profile, with each provider's own measurement time; the server is a SHA-256 of its URL, so the file holds no URL, credential or session. Written only by `ProviderLimitsPublisher` with a ticket taken before the load, and only the newest ticket writes; leaving the signed-in active server (switch, sign-out, refused sign-in, removal) and saving or removing its Bot connection (`BotConnectionStore`) invalidate tickets before deleting the file, and removing another server leaves it. The widget's Usage link opens only on that signed-in active server and connection, never switching. Tested in `ProviderLimitsSnapshotTests`. |
| Bot widget snapshot | Both | App group `Widgets/bot-chats.json` and `Widgets/BotAvatars/` (`BotWidgetSnapshotFile`, `completeUntilFirstUserAuthentication`) | Since #1643: each server's roster as its Bots inbox last read it (Profile, shown title, avatar file), under a SHA-256 of the server URL and a display-name title that is neutral when it is empty or repeats the address; no URL, host, connection UUID, credential or session. Written by `BotWidgetPublisher` on each roster read, kept through sign-out, overwritten by a replaced connection's next read, and deleted with its avatars in `AuthManager.removeServer` and by a webui sign-out, which removes the server. Avatars exist only for configured bots. Tested in `BotWidgetTests`. |
| Bots inbox cached roster | both | Caches `BotRoster/<SHA-256 of server absoluteString>-<connection UUID>.json` (`BotRosterCache`, `completeUntilFirstUserAuthentication`) | Since #1403: the raw `profiles.list` rows the connection's last live read returned (at most 200 rows and 2 MiB, else no file), painted while the inbox connects, never live status, rooms or photos. An open the connection change or a close outdated paints nothing; each live read replaces it, an empty one deletes it. Replacing or removing the Bot connection deletes its file; sign-out, server removal and a webui server's Clear Offline Cache delete the server's, and each removal revokes saves of rosters read before it. Tested in `BotInboxTests` (`testACachedRosterNeverCrossesConnectionsOrOutlivesItsRemoval`). |
| Server kind and release | both | `ServerAccount.kind` and `serverVersion` in the Keychain registry blob | Set when the server is added; a missing or unknown kind reads as webui, and one unreadable entry never drops the list. A webui server and a Hermes server never share a URL (`addServer`, `addHermesServer` and onboarding refuse one already registered). Tested in `ServerRegistryTests`. |
| Move to Hermes records | Hermes | `ServerAccount.movedWebuiServers` on the destination's entry in the Keychain registry blob | Since #1215: each record names the webui server that moved (its normalized id), the explicit Profile mapping chosen at Review (a Hermes Profile or Keep on webui; an unreadable mapping reads as unmapped), completion, and the last-known remaining, unchecked and oversized counts (nil is unknown, never zero). At most one record per webui server across the registry. `AuthManager.commitMove` writes the record with its new or adopted destination in one acknowledged Keychain save (`ServerRegistry.commit`); a failed save publishes nothing and puts back a new destination's sign-in. An adopted destination keeps its sign-in, identity, preferences and pairing; a new one takes the source's name, initials and color, never its custom headers. `ServerRegistry.update` keeps the stored records, so an identity edit can't drop them. Records survive removing the webui entry and signing out of the destination, and go when the destination is removed. The commit never switches the active server or touches push; `MovePushPairing.carry`, after Move is confirmed, copies the source's pairing (queued, no relay call) only when the destination host reports the same install and the destination has none. Tested in `MoveToHermesCommitTests`. |
| Move to Hermes question | webui | `ServerAccount.moveToHermesPrompt` on the webui server's entry in the Keychain registry blob | Since #1267: nil until the one-time "Move <server> to Hermes" sheet asks, then `asked` (the chat list's invite banner shows) and `dismissed` (its ✕), never back. `AuthManager.askAboutMoveIfDue` asks only the signed-in active server, when it is a webui server without a move record, once a launch, over that server's own chat list (not a pushed chat or a hidden iPad sidebar), after any other sheet or the sign-in offer closes; another webui server waits for a launch with it active, and the question closes when its server stops being the signed-in active server; a server with a move record shows its move banners instead. `ServerRegistry.update` keeps the stored value; removing the server deletes it. Tested in `MoveToHermesModelTests` and `ServerRegistryTests`. |
| Move to Hermes journal | both | Application Support `MoveToHermes/<sha256 of webui id and Hermes id>/` (`plan.json` + `log.jsonl`, `completeUntilFirstUserAuthentication`) | Since #1216: one folder per webui→Hermes move, named by a hash so it holds no address; it keeps chat ids, titles and folders, never credentials. `plan.json` freezes Review (mapping, Hermes Profiles, scan) before the commit; the log records each import and metadata write, flushed before it is sent, and the final report before the record is marked complete. A folder no move record owns is deleted by `MoveToHermesPending.all` unless a runner in this process holds it; removing the destination deletes its folders (`AuthManager.removeServer`). A damaged log stops all work until a fresh scan; an unreadable one is kept and never acted on. Tested in `MoveToHermesRunnerTests`. |
| Hermes server sign-in | Hermes | Keychain, `bot_connection::<Hermes server URL>` | The same `BotConnection` record a webui server keeps for its own Hermes connection, under the Hermes server's own URL, so every Bot store keys by it unchanged. Sign Out deletes it and its Bot data but keeps the server; removing the server deletes only its record and Bot data, never a same-host webui server's cookies. Both drop its push pairing: the relay delete is best-effort and is skipped while another server shares the registration. A refused login signs out only the active Hermes server, and a webui 401 never does. Tested in `AuthManagerStateTests`. |

### Offline cache keying (`Persistence/CacheStore.swift`)

- `CachedSession.cacheKey = "\(serverURLString)|session|\(sessionID)"`;
  `CachedMessage.cacheKey` additionally includes the message + sort index.
- **Reads** (`cachedSessions`, `cachedMessages`) filter on
  `serverURLString == <active>` (and `sessionID` for messages).
- **Writes** (`cacheSessions`, `cacheSession`, `cacheMessages`) insert with
  `serverURLString` and run their stale-row cleanup under a `serverURLString`-
  scoped `FetchDescriptor`, so re-caching one server **cannot** delete another
  server's rows.
- TTL expiry (a store-side `delete(model:where:)`) and the 5,000-message
  overflow eviction (counted with `fetchCount` first), both run by
  `saveAndTrim`, are intentionally **global** cache-health policies — a shared
  on-device budget across all servers, not a per-server leak.
- All call sites pass the active `server` URL: `SessionListViewModel` and
  `ChatViewModel`.

### Hermes rows in the offline cache (`Persistence/CacheStore+Hermes.swift`, #1054)

- A session is keyed `<server>|hermes|<Profile>|<lineage root>` (the list row's
  identity) and keeps its tip, which it opens by, as `sessionID`. A message is
  keyed `<server>|hermes|<Profile>|<lineage root>|row|<row id>`, with
  `hermes|<Profile>|<lineage root>` as its `sessionID`. Each Profile has its
  own store, so the same id in two Profiles is two rows. webui keys are
  unchanged and can't meet these.
- **No sweep on a partial page.** The list and a transcript arrive a page at a
  time, so a write only upserts. A session goes when this phone deleted or
  archived it, when a walk from the list's first page reached its end without
  it, or by the TTL. A message goes when a newest transcript read no longer
  holds it inside the part that read covered: after the first of its rows the
  cache holds, by cached position, or anywhere once it reached the first row (a
  rewind or undo). Position, not id, since a compaction re-inserts the first
  rows under higher ids. Otherwise it goes by the TTL or the cap.
- Read while an empty list or chat connects, and while the host can't be
  reached (`CacheFallbackPolicy`, which also reads a Hermes `BotFailure`): the
  list shows the Profile's cached rows and a chat its newest cached page,
  read-only, until a read succeeds. Only the unreachable case shows the offline
  banner. Sign-out, server removal and `clearCache(for:)` take the Hermes rows
  with the server's others.
- **A bot's Bot Chat (#1144)** caches its transcript only, never a list row
  (a webui server's list reads and sweeps every session row of its server),
  under `hermes-bot|<connection UUID>|<Profile>|<canonical root>`, which a
  compaction that moves its stored key leaves in place. Its chat shows the
  newest cached page, read-only, before the attach, until the first newest
  read replaces it; an attach that finds another root than the preview's drops
  it. An archived Bot Chat, opened by its key, keeps its own copy under
  `hermes-bot-archive|<connection UUID>|<Profile>|<lineage root>`, including a
  legacy compression chain listed under its tip's "Bot Chat (continued)" title,
  and reads its bot's copy of that root while it has none. Each copy's newest
  read drops the rows the host cut from the other copy of the same root too,
  writing nothing there, so an undo seen in either chat stays undone. It never becomes the
  bot's preview, and the bot's attach on another root leaves it. Deleting the
  bot, a roster that no longer lists it, or discarding its connection removes both copies, and a clear or removal revokes the writes of chats already
  attached until they attach again (`CacheStore.hermesCacheEpoch`).
  Deleting an archived Bot Chat removes both copies of its root and revokes those writes too.
  `HermesOfflineCacheTests` covers the root, the list and server isolation.

## Retained draft attachments

Draft content and settings remain keyed by server and context. Their app-owned
attachment copies share a 200 MB device-wide budget, measured from file lengths
on disk rather than optional server upload sizes. Staging only checks that the
oldest inactive copies could make room, then saves the new copy under its lease.
The caller calls `commitStagedAttachments(_:)` once it keeps the copy (the composer
adopts the file, an edited paste replaces its text, or a share import lands), and
only then are older copies reclaimed. Copies still awaiting commit count toward
admission but never toward that trim, so a refused, failed or cancelled stage never
costs another draft its attachment (#2003). Text edits during a trim are kept, and
a trim that loses a race with attachment changes retries. Unreferenced
copies left by interrupted saves or cleanup are reclaimed first, excluding live
reservations. There is no
age expiry or cleanup UI.
Optional `lastUsedAt` metadata in the version-4 draft document records genuine
use; reading drafts for enumeration does not refresh it. Equal recency uses the
persisted attachment order, then filename, for a stable eviction order.

`ChatDraftStore` serializes admission and trimming with persistence and cleanup.
Trimming writes removed references before deleting copies and rechecks live
ownership and edits after the suspending write. A shared copy takes its newest
reference's recency and survives while any reference is protected. Composer and
operation leases protect open windows, restores, uploads, queued and in-flight
sends. A protected-only budget refuses new staging through the attachment error
path. Retained restores and standalone voice uploads do not consume new space.

Webui staging keeps the 20 MB file limit and admits at most 10 attachments,
including concurrent reservations and retained records awaiting restore. Bot
attachments use the same disk budget and protection, while retaining their
existing transport limits (8 files, 25 MB each, 100 MB total). Share-inbox originals
and server uploads are outside this store and are never eviction targets.

## Global (intentionally shared) state

These are app-wide preferences, stored as plain `@AppStorage` (see the block at
the top of `Features/Settings/SettingsView.swift`). They are deliberately **not**
per-server:

- App theme (`AppTheme`)
- Thinking slider look (`ThinkingSliderLook`)
- Haptics (`AppHaptics`)
- Response-completion notifications + permission flag (`ResponseCompletionNotifications`). Local alerts cover runs that complete or fail (never stopped ones). Each carries a hash of its server, so a tap only opens its own server's chat, and an alert whose server was removed opens nothing. A server with a stored push pairing suppresses local alerts on both chat run end and cold-launch reconciliation; disabling its pairing restores this global preference without affecting other servers.
- One-time notification offer flag (`NotificationOffer.hasOfferedKey`): asked once per install after the first run started from the phone, whichever server it ran on (#863). #769's offer after the first Hermes connection shares it. The offer reads only the active server's pairing and saved Hermes connection.
- Live Activity response-excerpt privacy (`AgentRunLiveActivityPrivacy`)
- Session-row display toggles (`SessionRowDisplaySettings`: message count, workspace, cron — the CLI toggle moved to per-server storage in #19, see the per-server table above)
- Sidebar disclosure state (`sessionSidebar.profilesAreExpanded` / `projectsAreExpanded`)
- Chat transcript display toggles (`ChatTranscriptDisplaySettings`: thinking/tool cards, attachment paths, timestamps, code-block wrap)
- Streaming send behavior (`StreamingSendBehavior`)
- Adaptive Glass preference (`adaptiveGlass.isEnabled`)
- Usage reports (`UsageReports`, #1662): consent and the week's tallies are device-wide. One report counts every configured server and names none of them; see `usage-reports.md`.
- **Primary-action tint *toggle*** (`PrimaryActionTintSettings.isEnabledKey`) — the
  on/off behavior is global; only the *color* it applies (Header Logo Color) is
  per-server.

`APIClient`'s HTTP sessions (`APIClient.sharedSession` and
`sharedPublicMediaSession`) are also process-wide and outlive server switches,
so a newly opened chat reuses warm connections (#688). They hold nothing
server-specific: connections pool per host, auth cookies live in the shared jar
(scoped as in the table above), custom headers are applied per request, and the
#277 cross-origin redirect guard is a per-task delegate bound to each client's
server. Never invalidate these sessions or give them a session delegate.
`CrossOriginRedirectHeaderTests` covers the sharing and the per-task guard.

"Which server am I on" is surfaced only by the avatar + Settings (+ the #283
long-press menu) — there is no separate on-screen server label.

## Clear-cache behavior (issue #18 change)

"Clear Offline Cache" (Settings → Servers → the active webui server → Offline Data) is **scoped to the active
server**: `CacheStore.clearCache(for: server, in:)` deletes only that server's
cached sessions/messages. Other configured servers' offline data and the Hermes
server itself are untouched. The footnote and confirmation copy state this
explicitly, matching the implemented behavior.

Additionally, removing a server (`SettingsServerPage`) purges that server's cache
via the same scoped call, so a removed server leaves **no orphaned rows**
(resolves the W2 follow-up deferred from PR #286). This is done in the Settings
view layer (which holds the SwiftData `modelContext`) rather than in
`AuthManager`, to avoid coupling auth to persistence. The purge is best-effort:
because the cache is server-keyed, a leftover row can never surface as another
server's content even if the purge fails.

## Where isolation is tested

| Dimension | Tests |
| --- | --- |
| Session cache read isolation | `CacheStoreTests.testCachedSessionsReturnsOnlyUnexpiredVisibleSessionsForServer` |
| Message cache read isolation (same sessionID, two servers) | `CacheStoreTests.testCachedMessagesAreScopedToTheirServerForTheSameSessionID` |
| Cross-server stale-deletion guard (sessions) | `CacheStoreTests.testCacheSessionsForOneServerDoesNotDeleteAnotherServersStaleSessions` |
| Cross-server stale-deletion guard (messages) | `CacheStoreTests.testCacheMessagesForOneServerDoesNotDeleteAnotherServersMessages` |
| Session unread scoping and removal | `SessionRowAttentionStateTests.testUnreadStoreScopesEqualSessionIDsByServer`, `AuthManagerStateTests.testSignOutAndServerRemovalClearOnlyTheirUnreadMarks` |
| Scoped clear-cache (one server cleared, other intact) | `CacheStoreTests.testClearCacheRemovesOnlyTheGivenServersData` |
| Hermes cache rows (two Hermes servers and a webui one; per-Profile keys; cleared with their server) | `CacheStoreTests.testHermesRowsStayWithTheirServerAndClearWithIt`, `testHermesKeysCarryTheServerProfileAndLineageRoot` |
| Per-server identity (no re-seed, mirror on activate/set-active/update/remove) | `ServerRegistryTests` (`testActivateDoesNotReseedIdentityWhenServerAlreadyExists`, `testSetActiveMirrorsTheNewActiveIdentityToDefaults`, `testUpdateMirrorsToDefaultsOnlyWhenServerIsActive`, `testReactivatingAnExistingServerMirrorsItsIdentityToDefaults`, `testActivatingANewServerDoesNotMirrorIntoEmptyDefaults`), `AuthManagerStateTests.testUpdateServerIdentityPersistsAndMirrorsTheActiveServer` |
| Per-server browsed Kanban Board | `KanbanFeatureStateTests.testBrowsedBoardIsRestoredForTheSameServerAndIsolatedFromOthers`, `testStaleSavedBoardIsDroppedAndColdStartFallsBackToCurrentBoard` |
| Per-server custom headers | `CustomHeaderSSEInjectionTests.testSSEStreamSourcesHeadersFromActiveServerStore`, `CustomHeaderAuthManagerTests` (`testLaunchMigratesLegacyGlobalHeadersToActiveServerScope`, `testLaunchKeepsLegacyGlobalHeadersWhenTheirMigrationFails`), `AuthManagerStateTests` (`testSignOutLeavesOtherServerHeadersAndRegistryIntact`, `testAddServerFailureKeepsActiveServerAndItsHeaders`) |
| Per-server cookies | `AuthManagerStateTests` (`testSignOutClearsOnlyActiveServerCookies`, `testRemoveNonActiveServerClearsOnlyItsCookies`, `testUnauthorizedClearsOnlyActiveServerCookies`) |
| Default model/profile | No persisted state to leak (server-fresh per active server); covered by the switch mechanism. |
| Chat thumbnail cache (attachment vs. media key, namespace boundary) | `TranscriptMediaParserTests.testAttachmentAndMediaCacheKeysNeverCollide`. The same path under two servers or sessions has no test. |

## Links that name a server

A Bot link (`bot?server=…`), a webui push link (`webui-push?server=…`) and a Hermes session
link (`session?server=…`, #1176) each name their configured server. Each router reads only the
registry and auth state, and drops a link for an unconfigured server. A link for another
server switches to it first; a webui push or session link does so even from another server's
sign-in form, where a Bot link waits for that sign-in. The session lookup
then runs on the named server's own saved connection, after the switch, so a link never reads,
signs in to or opens anything on a server it doesn't name. A webui push or session link
also replaces every link already held (`PendingLinks`), so the sign-in it waits for never
routes an older link to another server first. `HermesSessionLinkTests` covers the routing.

## Bot connection and drafts

Bot Mode has a separate per-server Keychain connection and ephemeral cookie jar.
`HermesConnections` keeps one shared `HermesConnection` for the active server's saved
connection, keyed by configured server and connection UUID and compared on address,
account, password and headers; another server or a changed configuration retires it,
so its jar, sign-in, gateway socket and late replies never reach another server or
account (`HermesConnectionTests`, `HermesGatewayTests`). Switching, signing out,
removing the server and replacing or removing its Bot credentials or headers retire it
at once, even with a sign-in in flight (`AuthManagerStateTests`, `HermesConnectionTests`).
Its Connection Headers belong to the Hermes connection's own record, never the webui's
`custom_headers::<server>`: it never reads, copies or falls back to the webui's
custom headers (`HermesConnectionTests`).
Its stored `install_id` is only compared with the same record's host, never matched
across configured servers. The connect form offers a webui server's saved Hermes sign-in
to a new Hermes server only at exactly the same parsed address, never by `install_id`;
accepting copies it into the new server's own record with a new UUID and leaves the
webui server's record as it was (`AuthManagerStateTests.testASavedSignInIsOfferedOnlyAtExactlyTheSameAddress`).
Bot drafts use configured server + connection UUID + Profile, independently of
webui session IDs. Recent Bot/room transcript value snapshots stay in a bounded memory cache keyed by
configured server hash + connection UUID + bot/room. New screens can display them
before reconnecting, but never restore runtime identity or action permissions.
The same removal/clear paths invalidate recent snapshots and their writer tokens.
The bounded local search cache uses a hash
of the configured server URL plus connection UUID and Profile, and is cleared
with that server’s offline cache or connection removal. See [Hermes server](hermes-server.md) for
identity, removal and recovery rules. `BotDraftTests` covers disk persistence,
connection/server removal and compatibility with existing webui records.
