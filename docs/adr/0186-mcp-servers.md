# 0186. MCP servers

Area: networking-hermes

## Send `refresh: true` with every MCP server Test

`HermesCall.mcpServerTest` always sends `refresh: true`. Without it the host answers for a connected server from its saved tool list and contacts nothing, so a Test would pass on a server that has just died (#1736).

Lives in: `HermesMobile/Networking/Hermes/HermesCall.swift`

## Keep the state the host reports next to a Test result

`mcp.servers.status` is what the agent has now, and a Test is a separate connection that closes again. `HermesMCPHealth.test` therefore never changes a row's state and doesn't read status again: a server can be Failing for the agent and pass its Test. The tool counts can differ too, because status also counts the resource and prompt tools Hermes adds itself (16 against 12 for a server with 12 tools at 1.0.0).

Lives in: `HermesMobile/Features/Settings/HermesMCPHealth.swift`

## Read `needs_auth` before the status word

A server waiting for sign-in is reported as `connecting` or `failed` with `needs_auth: true`, never as a status of its own. `HermesMCPServer` checks the flag first, except on a connected or disabled server. `configured` means that the host has no runtime state for the server, which is every enabled server of a Profile that a `hermes serve` host wasn't started with, so it reads "Not checked" rather than as a failure.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPServer.swift`

## Drop a Test that outlives its Profile selection

Two Profiles can have a server with the same name, and a Test can take 30 s or more. `HermesMCPHealth` clears its results on a Profile switch and drops any reply from before it, also when the user has switched back since. The host still finishes the dropped Test.

Lives in: `HermesMobile/Features/Settings/HermesMCPHealth.swift`

## Update the MCP Servers row when Settings reappears or the host is updated

Only opening the page can show that a host lacks `mcp.servers.status` (-32601, kept in `HermesConnection.unavailableMethods`). `SettingsServerPage` reads that in `onAppear`, after the page has closed, because removing a row's `NavigationLink` while its page is open can close the page before its message is read.

The page tells the user to update Hermes, so an update has to bring the row back without a relaunch. `HermesConnection` forgets its unavailable methods whenever the host reports another version, which it reads when it signs in and when it reconnects after a dropped socket, before any call goes out. An update made outside the app therefore counts from the next such reconnect. `HermesConnections.reconnectGateway` forgets them as well, because an update run from the app can move the host to newer commits of the same version. The page reads the row again when the server's version changes or an update run ends.

Lives in: `HermesMobile/Features/Settings/SettingsServerPage.swift`, `HermesMobile/Networking/Hermes/HermesConnection.swift`

## Finish an MCP sign-in on the phone's own loopback

`HermesMCPSignIn` gives the host a `127.0.0.1` redirect that only this phone serves (`HermesLoopbackListener`, shared with the Hermes browser sign-in) and relays the callback (#1737). The listener keeps one callback, the first whose `state` equals the one in `auth_url`; until `expectedState` is set it keeps none. Only an http or https `auth_url` is opened. A server with its own `redirect_port` ignores the proposed address, so the listener moves to the port named in `auth_url`. `iss` is relayed because a provider that advertises it fails without it. The link, code and state are never logged or stored.

Only the MCP listener keeps an `error` callback (`keepsErrors`). The browser sign-in to Hermes keeps reading codes alone.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`, `HermesMobile/Networking/Hermes/HermesBrowserSignIn.swift`

## Let a started MCP sign-in answer before cancelling it

`oauth.start` can take 30 s and its reply carries the only id that can cancel the flow. Dropping the call when the user leaves would leave the flow open for 5 minutes, and the host refuses a second one meanwhile. `start` therefore runs in its own task and is cancelled on the host once it answers. A start lost with its socket can't be cancelled, so the next one can read "Another sign-in is already in progress." until the host gives up.

A server switch retires the connection before the page is gone, so that cancel goes out on `HermesConnections.ownConnection`, and only while the server is still saved.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`

## Cancel every MCP sign-in that didn't succeed, also after a denial

At 1.0.0 a flow that ended in an error is opened again 5 minutes later by the host's parked connection. It then waits for a callback nobody will send and refuses every new sign-in meanwhile. `oauth.cancel` marks the flow so that this can't happen. Checked on two local hosts, one with the cancel and one without.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`

## Wait quietly only for a refusal the app caused

The host needs about 8 s after a cancel, longer with a slow provider, before it accepts a new start. For 45 s after its own cancel, `HermesMCPSignIn` retries a start refused as "already in progress" each second and keeps showing "Signing In…". The host uses 5024 for every failed start, so the message is what tells them apart. Outside those 45 s the refusal is someone else's flow and is shown at once.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`

## Never send an MCP callback twice without asking the host first

A callback that never left the phone is sent once the socket is back. One that was sent and got no reply is followed by a poll, and goes out again only while the host still reports `pending`, up to 8 times and with a poll before each. `pending` doesn't say whether the first copy landed. If it did, the host refuses the next one ("already received") and leaves the flow as it is. A refused resend therefore counts as delivered, and the poll decides how the sign-in ended.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`

## Trust a saved MCP sign-in for 65 minutes

After a successful sign-in the host still reports `needs_auth: true` until it reconnects, which it tries after 5 minutes and then at doubling gaps of up to an hour. `HermesMCPSignInMemory` remembers the success per connection, address, Profile and MCP server, so the row reads "Not connected yet" instead of "Needs sign-in", also when the page is reopened. It forgets when the host reports the server connected, when a Test fails, or after 65 minutes. By then the host has retried, so a `needs_auth` that remains is a real one. A lapse within that time can be hidden for at most that long, and a Test shows it at once.

A page left open reads the status again when the app returns from the background, so the row doesn't outlive that time or the host's reconnect. The read shows no spinner and keeps the rows when it fails. It is skipped, or its reply dropped, while a sign-in runs. The browser sheet and the iOS prompt only make the scene inactive, so they never start it.

The memory isn't written to disk: after a relaunch the row reads "Needs sign-in" until the host reconnects, and signing in again is harmless.

Only a row the host reports as needing sign-in says when Hermes connects. A "Not checked" server is one this host doesn't run, so nothing would reconnect it.

Lives in: `HermesMobile/Networking/Hermes/HermesMCPSignIn.swift`, `HermesMobile/Features/Settings/HermesMCPHealth.swift`, `HermesMobile/Features/Settings/MCPServersView.swift`

## Offer Sign In after a failed Test only where the host can't tell

`oauth_needed` on a Test says only that the server uses OAuth, and is true for any failure. It turns Test into Sign In only on a "Not checked" or "Not started" server, whose `needs_auth` is never set.

Lives in: `HermesMobile/Features/Settings/HermesMCPHealth.swift`
