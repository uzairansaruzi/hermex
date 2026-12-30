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
