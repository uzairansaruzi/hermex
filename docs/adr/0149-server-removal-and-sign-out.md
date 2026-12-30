# 0149. Server removal and sign-out

Area: settings-onboarding-auth

## Re-check the active server after sign-out awaits

`AuthManager.signOut` awaits push teardown and roster removal before it sets `.loggedOut`, and guards `state.server == active` first. Those awaits can outlast a switch to another server, which must stay on screen rather than be signed out.

Lives in: `HermesMobile/Auth/AuthManager.swift`

## Discard move journals after the server's entry is gone

`AuthManager.removeServer` calls `MoveToHermesJournal.discard(sources:destinationID:)` after the registry entry is removed, so a Move to Hermes still running finds no record and writes nothing more (#1216).

Lives in: `HermesMobile/Auth/AuthManager.swift`

## Keep webui cookies when clearing a Hermes server

`AuthManager.clearLocalArtifacts(for:)` deletes one server's local auth artifacts (its scoped custom headers, its Bot connection with that connection's cached avatars, shared sign-in and remembered Hermes Profile, and its cookies) without touching the registry or the global `server_url` key. A Hermes server's sign-in never uses the shared `HTTPCookieStorage`, so clearing a Hermes server leaves the cookies of a webui server on the same host. Its push pairing lives in the shared Keychain access group and is torn down by `PushRegistrar.forget`, which the removal paths await first.

Lives in: `HermesMobile/Auth/AuthManager.swift`

## Sign out only the webui server whose session expired

`APIClient` posts `APIClient.sessionExpired` with its server when that server answers 401, and `AuthManager.webuiSessionExpired(server:)` signs out only while that webui server is the active one. A late reply from a webui screen a server switch left behind must not sign out the server now open, Hermes (#899) or webui. Nothing is posted for an `/api/auth/` route (webui answers sign-out with 401 once the session has expired), for a 401 another origin sent after a redirect, or by the Move to Hermes copy client, which has its own cookies.

Lives in: `HermesMobile/Networking/APIClient.swift`, `HermesMobile/Auth/AuthManager.swift`

## Clear a removed server's chats and drafts after its entry is gone

`AuthManager.removeServer` is the only place that clears a server's state, so Settings, Move to Hermes and Replace can't differ. Replace once called it without the cache and draft purge its dialog promises (#2056).

It clears preferences, the offline cache, drafts and Live Activities after the registry entry is removed and the active server has changed. Before that the server's screens are still open, and the waits on the host leave time for them to write a transcript, a parked message or a Board back. Each step is best-effort and matches the exact server URL, or that URL followed by a separator, so `https://host` never matches `https://host:8443` or `https://host/hermes`.

The cache goes through the app's own container (`AuthManager.clearCache`, set in `HermesMobileApp`), because the removed server's views and their `modelContext` are gone by then.

Lives in: `HermesMobile/Auth/AuthManager.swift`, `HermesMobile/HermesMobileApp.swift`

## Run one removal per server and add it back only afterwards

A removal waits on the host, so a second one can start for the same URL, for example Replace while Settings is still removing the webui server. Run separately, the slower one would delete the sign-in, chats and drafts of the server just added. `AuthManager.removeServer` makes a second caller wait for the removal already running, and no server is added at that URL until it ends. The removal has its own task, so closing the screen that started it can't stop it halfway.

Lives in: `HermesMobile/Auth/AuthManager.swift`

## End a removed server's Live Activities

Nothing else ends them: a relaunch checks a Hermes session's activity only against the signed-in active server, so a removed server's chat title stayed on the Lock Screen until iOS retired it. `AgentLiveActivityManager.endActivities(of:)` first drops a run it is still driving, so an activity request in flight can't show it again.

Lives in: `HermesMobile/LiveActivities/AgentLiveActivityManager.swift`
