# 0093. Hermes sessions list and lifecycle

Area: networking-hermes

## Name each Profile once so the host watches its sessions

`HermesCall.sessionMostRecent` is the Sessions list's one Profile-scoped read after it connects (#1046): the host watches a Profile's store for `sessions.changed` only once some call names that Profile. `SessionListViewModel.watchHermesProfile` makes that read for each listed Profile, and the host keeps watching every one named. A Profile the host no longer has answers 4064, which for the picked Profile means it is gone; any other failure only costs live updates.

Lives in: `HermesMobile/Networking/Hermes/HermesCall.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Skip a change that names only other Profiles

From 1.0.0 the host puts the Profiles that moved since its last broadcast in the `sessions.changed` payload's `profiles`; older hosts send an empty payload. A list showing one Profile used to read its rows again whenever any other Profile worked. `SessionListViewModel.changedOnlyOtherProfiles` skips the read only when every name is a Profile the server listed and this list isn't showing, so an empty payload, or a Profile created since the list connected, still reloads.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Space out the reads a working chat causes

While any chat works, the host broadcasts `sessions.changed` as often as every two seconds, and the list read every loaded page again for each one: megabytes over a few minutes with the list left open. The first change is still read after `HermesSessionListSource.changeDebounce`. The next read a change asks for waits until `changeSpacing` after that one, and covers every change until then, so the last change is always read. Reads never overlap, so one that takes longer than that is followed by the next at once.

A new session, a preview, the order or an unread dot can therefore trail by `changeSpacing` while chats work. Live states don't: a change that waits still reads `session.active_list` and `subagent.roster` after `changeDebounce`, both small. They are read together, as after a list read, or a row whose work outlives its turn would lose its Working label between the two. A change never cancels one still on its way: an approval check is a second round trip, so on a slow connection it would never land. A change that arrives meanwhile is covered by the next one, the `statusPollInterval` read or the next list read. Opening the list, returning from a chat, pulling to refresh, reconnecting and the list's own actions read at once.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Poll live states while a row is busy

`HermesSessionListSource.statusPollInterval` is the gap between live-state re-reads while a row is busy. `sessions.changed` can miss a turn's end, since post-turn work writes nothing.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Name the Profile when reading live states from a gateway

On a gateway socket (`speaksCanonicalProtocol`) `session.active_list` and `approval.pending` answer only for the Profile they name, or the gateway's own when they name none, so a chat waiting in another Profile looked idle and its approval lookup was refused with 4001 `not_found` (#2143, checked on a two-Profile 1.0.0 host). `SessionListViewModel` and `BotInbox` therefore ask once per Profile with a loaded row or a Bot Chat, on the shared socket, and look an approval up under the Profile whose list named it. `default` names the default Profile. A Profile that isn't served answers 4001; its rows keep their last known states, marked stale, and the others are unaffected.

A dashboard with in-process sessions ignores `profile` and lists every Profile's runtimes, and nothing in an item says whose it is. Asking it per Profile would credit each reply to the wrong rows, so it still gets one read without a Profile, and a stored id that two Profiles share marks neither row, even while paging still holds one of them back. A twin can also sit in a Profile the list isn't showing, so there a waiting row is marked only once its owner is proved (next section).

States are kept by Profile and stored id together, because stored ids can repeat across Profiles. The list's rows are told apart the same way (`SessionSummary.rowIdentity`). A kept state is dropped before each read once its row is gone or its id turned ambiguous, so a failed read can't hold it.

The in-chat banner looks up the waiting session in its own body. Read in the navigation destination's closure, the lookup ran before the list was covered and nothing redrew it, so the banner showed only when something else did.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/Bots/BotInbox.swift`

## Prove who owns a waiting chat on a dashboard that doesn't say

On a dashboard with in-process sessions, `HermesRuntimeOwners` marks a waiting row or bot only after `GET /api/sessions/{id}?profile=` finds that exact id in no other Profile. The host also matches id prefixes, so a longer `id` from the Profile asked counts as absent. So do the 404s "Session not found" and "Profile '…' does not exist." (naming the Profile asked) and the 503 "Session store is not initialized" a never-used Profile answers, or one unused Profile would hide every waiting chat. Only this check is that strict (`sessionRowProvingAbsence`); deep links and every other caller of `sessionRow` still take any 404 as missing. Any other 404, a reply without an id or naming another Profile, or any other failure leaves the wait unmarked, and the `statusPollInterval` read tries again (checked on 1.0.0 and the older `3b421578`).

Each Profile ruled out is remembered by the runtime's own `id`, not the chat's: a runtime never changes Profile, so the answer holds until that runtime ends, even if the chat is copied into that Profile later. Once proved, the runtime can go to another Profile only when the owner's Profile is still listed but no longer has the chat. `session.delete` refuses a running chat, so that owner was a guess made before the app knew the real owner's Profile. If the owner's whole Profile is deleted, nobody gets the runtime. A refresh reuses the answers and the lookups still on their way, or a busy host with many Profiles could restart it forever. A Profile that appears later is still unchecked, so the waiting marks are dropped until it is ruled out too. An id found in two Profiles is never remembered. Remembering shared ids was tried and dropped: it helped only after both Profiles had been opened, and kept hiding a waiting chat once its twin was deleted.

Only waiting rows are looked up, four requests at once at most, and each shows as soon as its own lookups finish. A gateway, or a host with one Profile, needs no lookup. `session.status` does name the owner's home folder, but only inside text written for people.

Lives in: `HermesMobile/Features/Hermes/HermesSessionLookup.swift`, `HermesMobile/Networking/Bots/BotClient.swift`

## Show the newest sessions before the rest of the first page

The list used to wait for 100 sessions and 100 scheduled ones, though the home opens on about a screenful and five scheduled rows. The first read asks for 30 (`HermesREST.firstSessionLimit`) and 5 (`ScheduledSessionGroups.previewLimit`) and shows them, then the rest of each hundred loads, so the same rows end up listed and saved offline. A reload reads the same windows again, so a host that sends an `ETag` can answer each unchanged one with a 304.

Until the rest lands, `hermesHeldRows` keeps the cached rows the first read left out. Without them a cached list would shrink to 30 rows and grow back at every launch. It keeps only rows of the Profiles on show, because a launch paints the Profile it last listed before the host says which one is current. For the same reason an unread mark or a returned-from row is settled only by the newest read, once that brought its row, and live states are read again once the rest is listed.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Networking/Hermes/HermesSessionPage.swift`

## Describe a waiting approval only from descriptions Hermex knows

A "Needs you" row says what an approval is for (#2167) from the `approval.pending` reply the list already reads. The host redacts credentials in `description` and `command`, but both can still hold private text: a plugin rule or an MCP server writes its own description, and commands name files and hosts. So `SessionApprovalPreview` matches `description` exactly against fixed strings in the host's `approval/detection/patterns.py` and `approval/gate.py` and shows Hermex's own translated phrase. It never shows the host's text, on screen or to VoiceOver. Anything else keeps the plain Approval label: joined findings, any `kind` other than `command`, unreadable ones included, categories about credentials, and a string a later host rewords. Update the strings with the Hermes pin.

On a dashboard only a proved wait gets a description (see "Prove who owns a waiting chat on a dashboard that doesn't say"). A row whose second waiting runtime is still unproved loses its description until that check finishes; checks on other rows don't touch it.

Several approvals show only their count, and only when each carries its own `request_id`, so no line suggests one answer covers them all.

A description is kept with the runtime it came from. It goes when that runtime stops waiting, a second runtime waits on the same session, the lookup fails, the Profile's states turn stale, or the list stops listening. The Approval label outlives some of these as a last known state; the description doesn't, because an answer given meanwhile could leave it describing a different request. An unchanged runtime keeps it while the next lookup is on its way, or the line would blink on every poll. A reply to a lookup sent before the list stopped listening describes nothing, each row's answer clears its own outdated description without waiting for the other lookups, and once any lookup answers "method not found" every description goes and later replies add none.

Lives in: `HermesMobile/Features/SessionList/SessionRowView.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Delete sessions over RPC, never REST `DELETE`

`HermesCall.sessionDelete` deletes that exact stored session and its messages under `profile` (#1048). The host refuses with 4023 while a runtime in its process holds the session; REST `DELETE` has no such check, so it is never used.

Lives in: `HermesMobile/Networking/Hermes/HermesCall.swift`

## Ignore `active_id` in the project delete reply

`deleteHermesProject` removes the project only: its sessions stay in the list, now in whichever lane claims their folders. The reply's `active_id` is Desktop's pick and can still name the deleted project, so it is never read.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Treat any non-idle `session.active_list` status as running

`LeftoverLiveActivitySettlement.runningKeys` takes each listed `session_key` whose status isn't `idle` as running, including a status this build doesn't know. An unfamiliar state then never ends a run's leftover Live Activity.

Lives in: `HermesMobile/LiveActivities/AgentLiveActivityManager.swift`

## Skip `session.title` after a canonical `session.create`

In `BotCreator.ensureChat`, a canonical host's `session.create` already titled and hid the Bot Chat (#1603), and the host has no `session.title`. The step is marked done without a title write when `client.speaksCanonicalProtocol`.

Lives in: `HermesMobile/Features/Bots/BotCreator.swift`

## Persist a lazily created Bot Chat with a title write

On other hosts the row `session.create` makes is lazy. `BotCreator.ensureChat`'s `session.title` write persists it, so the roster and the phone's exact-title lookup find the chat before any prompt.

Lives in: `HermesMobile/Features/Bots/BotCreator.swift`
