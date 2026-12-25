# 0086. Hermes gateway socket

Area: networking-hermes

## Send client.capabilities first on every gateway socket

Without `client.capabilities` the host treats the socket as a build that predates server-to-client requests: approvals are withdrawn unsent, clarify is answered empty, and sudo and secret prompts are skipped. `HermesGateway.handshake` sends `HermesCall.clientCapabilities` as the first frame after `gateway.ready` on every socket, reconnects included, with exactly the contract's one key. A host older than the capability answers -32601 and connects as before; the shared web client ignores any rejection here too, so only a lost socket fails the handshake.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobileTests/HermesGatewayTests.swift`

## Ping the gateway every 15 s to beat the silence deadline

The host sends no JSON heartbeat of its own, so an idle socket would hit the 45 s silence deadline in `receive`. `HermesGateway.startHeartbeat` sends `gateway.ping` every `Options.heartbeatInterval` (15 s), only after the handshake. The pong is just more inbound traffic: its string id matches no pending call, so `consume` drops it and it never settles an RPC. A failed send is a lost socket.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobileTests/BotClientTests.swift`

## Close the gateway socket on .background only

`HermesGateway.closeForBackground` closes the socket when the app goes to the background (#902), so the host sees a clean close rather than a half-open socket the tunnel notices only at its idle cutoff. It is silent: no attached screen hears it, because each suspends on `.background` itself. The chat, inbox, rooms and editor reconnect on `.active` onto a fresh socket, ticket and handshake; the creators reconnect on their next Create. `ContentView` calls `HermesConnections.closeForBackground` on `.background` only, so Control Center and banners (`.inactive`) keep the socket.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobile/Networking/Hermes/HermesConnection.swift`

## Probe the gateway socket after a network path change

A network handover can leave the socket open but dead (#1372). `HermesGateway.probe` sends `gateway.ping`, and any frame within `Options.probeDeadline` (8 s) proves the socket alive; silence ends it as lost, so attached screens hear `.transport` once and reconnect onto one replacement. The ping is sent in its own task beside the deadline rather than before it, so a send that never returns can't hold the deadline off. Calls made while a probe runs wait on it; nothing happens while no socket is open or while it opens, and a leave, background, retirement or fault ends the probe early. `ContentView` calls `HermesConnections.networkPathDidChange` only while the app is not in the background, which has already closed the socket, and the path is satisfied: an unsatisfied path alone never closes a healthy socket, and the call never opens a connection or a socket.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/ContentView.swift`

## Drop the gateway socket after a dashboard restart

After the dashboard restarts (#1075) its old socket can linger half-open behind a tunnel. `HermesGateway.dropSocket` ends the socket as lost, so attached screens hear `.transport` once and reconnect on their own, as after any drop. Nothing happens while no socket is open or opening.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`

## Use one socket per Profile on a Webapp or a relayed dashboard

On a gateway's Webapp, and on a 1.0.0 `hermes serve` / `hermes dashboard` that relays `/api/ws` to the gateway, `HermesConnection.profileGateways` gives each Profile's chats their own `HermesGateway` while one holds it (#1341, decision 2; #1899). Session ids repeat across Profiles, and a canonical session's events don't name their Profile, so one socket may carry only one Profile's sessions; on a single-Profile gateway the shared relayed socket also refuses every other Profile's `session.create` and `session.resume` with `profile_mismatch`. The relay is detected from the `session_relay` object on public `/api/status` (`HermesConnection.relaysSessions`), which exists before any socket opens. It has no `/api/webapp/socket-ticket`, so its Profile sockets take the plain `/api/auth/ws-ticket` and name the Profile as `/api/ws?profile=` (`HermesConnection.gatewayUpgrade`).

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesREST.swift`

## Confirm a Profile socket's refusal against the shared socket

The Webapp closes a Profile's socket before accepting it when its gateway doesn't serve that Profile, which the upgrade reads as a 403 (#1606). A relayed dashboard accepts the socket and then closes it with 4513 (`gateway_inaccessible:profile_parked`). A proxy refusing sockets refuses the shared one too, and a relay whose gateway is down closes the shared one too, so `HermesGateway.open` reports `BotFailure.profileNotServed` only after `HermesConnection.opensSharedSocket` succeeds. It then reads `HermesProfileServing` so the signed-in status says why, when the host gives a reason (#1611).

Settings' Profiles section stays Webapp-only. A relay dials each Profile's own gateway (`SessionRelay._home_for`), so the launch gateway's `multiplex_standalone_reason` can name a limit that other Profiles' separate gateways already cover. On a relayed host the section could claim 1 of N served while every chat opens, so only a refused socket (`.profileNotServed`, with its Fix action) says a Profile isn't served.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`

## Wait 75 s for gateway.ready on a relayed dashboard

The relay accepts `/api/ws` and only then finds the gateway, waiting up to 60 s (`_SETTLE_S`) for one it starts or one that is restarting, plus a 10 s dial, before it sends `gateway.ready` or closes with 4513. Under the 45 s silence deadline a cold start would read as a dead socket and reconnect into the same wait, so `HermesGateway.handshake` waits `relaySettleDeadline` (75 s) for the first frame when `HermesConnection.relaysSessions`; every later frame keeps the 45 s deadline. `NativeBotSocket.receive` maps the relay's 4513 to `BotFailure.gatewayUnavailable`, which isn't retried on its own and on a Profile's socket can mean the Profile isn't served, except when its reason (`gateway_unavailable: <reason>`) names a failure that passes on its own (`dial_failed`, `dial_refused`, `ticket_unavailable`, or a gateway still `gateway_starting` or `gateway_draining` when the wait ran out): that is `.transport` and reconnects like any lost socket. A missing or unreadable reason counts as unavailable. 4514 (the gateway's socket dropped under the relay) is `.transport` too, so every screen, Bot Rooms included, reconnects after a gateway restart.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`, `HermesMobile/Networking/Bots/BotProtocol.swift`

## Forward gateway server requests in their original envelope

Server requests have string ids and no replay sequence. `HermesGateway.consume` forwards a frame with a string id and a method in its original JSON-RPC envelope rather than unwrapping it like an event, so screens cannot mistake it for a sequenced event.

Lives in: `HermesMobile/Networking/Hermes/HermesGateway.swift`
