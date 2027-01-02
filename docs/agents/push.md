# Push notifications

Push is optional and off until the user enables it for a server from the Hermes
connection screen. After the first run started from the phone, a one-time offer
(`NotificationOffer`, #863) only opens Settings → Notifications with the push
section expanded; setup still waits for its own confirmation there. This page is
the map. bots.md owns the protocol detail:
see [Push provisioning](bots.md#push-provisioning) and
[Push previews and taps](bots.md#push-previews-and-taps).

## Components

- **Plugin.** `hermex-push` runs on the user's Hermes host (installed from
  `uzairansaruzi/hermex-push`). It watches the agent, seals each notification's
  text with AES-256-GCM, and posts the event to the relay. Tool arguments and
  results never leave the host. When a paired host has an older plugin loaded
  than the newest this build knows, or than the version `plugin/plugin.yaml`
  declares on the plugin repo's `main` (read from GitHub about once an hour,
  with no cookies, server address, or credentials; #1842), Settings →
  Notifications offers to update it. The dashboard loads the update only when it restarts: a loaded plugin of
  0.4.0 or newer lets the phone restart it, while an older one still needs one
  restart on the host ([Push provisioning](bots.md#push-provisioning)).
  From 0.5.0 it also lists its mounted routes, which other features that need
  the plugin gate on, so the plugin is useful without push set up (#1235).
  From 0.6.0 it adds git fetch, pull and branch-create routes for Hermes chats
  (#1236, [Workspace on a Hermes host](bots.md#workspace-on-a-hermes-host)).
  From 0.7.0 it serves provider account limits for Hermes Usage
  (#1237, [Insights on a Hermes host](bots.md#insights-on-a-hermes-host)).
- **Relay.** A Cloudflare Worker in the same repository. The default is
  `https://hermex-relay.hermex-relay.workers.dev`; a host overrides it with
  `HERMEX_PUSH_RELAY_URL`, so self-hosting is a server-side setting. The relay
  stores a hash of the install key plus the device tokens, and forwards events
  to APNs. It sees device tokens, the notification kind, a coarse source (bot,
  webui, other), a subagent flag, thread and collapse ids, the raw agent
  session id, and timestamps. Progress events add a status, the tool's name,
  and a call count. Supporting plugin versions may also send the seconds the
  host will keep waiting on a question or approval, or `unlimited` for a
  question with no limit. Supporting relays use this to set the APNs
  expiration, which is best effort. Title, subtitle, body, profile name, the
  bot's name, and request id stay inside the sealed blob, which the relay
  cannot open.
  Live Activity updates go out at APNs priority 10 when an activity starts or
  its status changes (running, waiting, done, failed); same-status progress
  goes at priority 5, at most once a second. A run's end can send two
  priority-10 pushes: an alerting update, then the silent `end`. iOS budgets
  priority-10 pushes. The app declares `NSSupportsLiveActivitiesFrequentUpdates`
  (#1371) to ask for a larger allowance, which the user can turn off in iOS
  Settings (`ActivityAuthorizationInfo().frequentPushesEnabled`); ordinary
  updates still arrive, and neither setting promises delivery timing.
- **App.** `HermesMobile/Push/` provisions the host, stores the pairing,
  registers the device token with every paired relay, and routes taps. The
  app target carries the Time Sensitive entitlement, so the relay's
  non-reply banners (approval, clarify, turn error) can break through a Focus
  when the user allows it; the extension leaves the interruption level alone.
  Settings can also send one test `reply` through the paired relay, sealed on
  the phone, to check relay → APNs → extension (not host → relay). It registers
  the device again first, and reports a failure there instead of sending.
- **Notification Service Extension.** `HermesNotificationService` opens the
  sealed preview on device with the preview key. If opening fails, the banner
  stays content-free. After opening, a missing avatar, a failed donation or
  update, or a timeout during donation delivers the ordinary opened banner.
  Eligible bot notifications use the avatar the app published to the app group ([Push previews and taps](bots.md#push-previews-and-taps), #957).

## Where the keys live

- The plugin's key pair stays on the host in `plugin-data`, so reinstalling
  the plugin cannot unpair a phone.
- On the phone, each server's `PushPairing` (relay URL, install key, preview
  key) is one Keychain item in the access group shared with the extension,
  keyed `push_pairing::<server URL>`. The install key is a bearer capability:
  it never appears in a log, a printed URL, or `UserDefaults`.
- The extension reads the same group with `SecItemCopyMatching` and finds the
  candidate records by matching the payload's `install_hash` against each
  stored `sha256(install_key)`. It tries the candidates until one opens the
  preview. Avatar lookup requires both keys to match that record and all
  such records to agree on a relay URL.

## Isolation rule

Pairing is per configured server, and everything derived from a pairing stays
with that server. The device token registers with each paired relay
independently, a tap resolves its server through the pairing, and removing a
server wipes its keys (`PushRegistrar.forget`). Nothing one server's push
touches may show up under another. A server without a pairing gets local run
alerts instead, which route the same way: their `server_hash` must match a
configured server (`ResponseCompletionNotificationRequest.destination`).

A tap only navigates (`PushNotificationRouter.link`). A webui push opens its
webui session (see Moved webui servers below for one that moved to Hermes). Any other push on a Hermes server opens the session its
`session_id` names, the stored key, through the Hermes session link (#1176,
#1177): the Sessions list looks it up under the Profile an opened preview wrote
back, or in every Profile with previews off, refusing a key two Profiles have.
A subagent's push opens the session that delegated to it, past the subagent's
own compression segments, and a Bot Chat's opens its bot. A Hermes
chat's local run alert carries its Profile and stored key and opens the same
way. The approval card shows only when the host's own runtime still holds the
approval; a session another process runs (Hermes Desktop's private backend, a
standalone TUI) opens with its transcript and no card.

One caveat: two configured servers that reach the same host (LAN and a tunnel,
webui or Hermes) pair with the same install, because the host hands out one key
pair. For a non-webui push with a sealed preview, the tap router first checks
which current pairings can open it and match any Profile the extension wrote
back. If none can, the tap just opens the app. With previews off the install
hash still selects the candidates. Among eligible servers a tap prefers the
active server and otherwise takes the first by URL. The chosen server's kind
picks the route: a webui server's Bot connection or a Hermes server's session.
A webui push only ever takes a webui server, even while a Hermes alias is active.
The relay keys a device by install and token, so both entries share one
registration: removing or turning off one keeps it for the other, and only the
last one deletes it
(`PushRegistrar.forget` and `disable`, #1178). Both wait for an in-flight device
write (a token refresh, preference save, or another entry's enable) before
deciding, so they judge the tokens the entries end up holding; removing an entry
that never paired doesn't wait. Another entry keeps only the token it
holds, and a Keychain that can't list the entries deletes nothing (turning off
fails instead). Turning one off in Settings also leaves the
host's plugin enabled while another entry is paired or still registering its
device; only the last one disables it (`HermexPushProvisioner.disable`). Their preferences are that one
registration too, so the last choice saved under either entry applies to both.

## Clearing delivered alerts

Reading a Hermes chat's history from the host clears its delivered `reply` alert if that
arrived before the read began. An `approval` or `clarify` alert clears once that history
holds the result of the tool call that asked, whichever client answered. Both need an opened preview, because only that
names the Profile. With previews off, and for webui chats, alerts stay until the user
clears them. The matching rules and their limits are in
[ADR 0189](../adr/0189-clearing-delivered-alerts.md) (#2162).

## Moved webui servers

After Move to Hermes (#707), the Hermes destination holds the webui server's
move record, which outlives the webui entry and goes with the destination
(`MovedWebuiRoute`, #1217).

- A webui push, a webui chat's local run alert and a webui Live Activity's
  tap are about a run on the webui server, so they open there while it is
  configured, with the run's live stream and approval card. Once it is
  removed they open on the destination.
- Any other webui link opens on the destination first, looked up in every
  Profile, so it finds where the session actually is rather than where Review
  mapped its Profile. Only when every Profile was read and none has it does it
  open on the webui server, if that is still configured. A read that fails is
  never absence.
- Pairing stays installation-scoped. A same-host move copies the webui
  server's pairing to the destination (`MovePushPairing.carry`), so after the
  webui entry is removed its webui pushes still reach the one paired Hermes
  server holding a record, which opens them; two such servers open nothing. A
  cross-host move copies nothing, and removing the webui entry ends its old
  host's pushes as removing any server does.
- A local alert for a removed webui server matches the record's server hash.
- Bare `session?id=` links and webui Profile Shortcuts name no server. Once a
  move could own one, it opens only where every candidate agrees, counting
  unmoved webui servers, and otherwise opens nothing: the active server never
  breaks the tie.
