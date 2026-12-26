<div align="center">

<img src="docs/assets/readme/hermex-icon.png" alt="Hermex app icon" width="96" />

# Hermex

**Run your self-hosted [Hermes](https://github.com/NousResearch/hermes-agent) agent from your iPhone and iPad.**

[![iOS and iPadOS 18+](https://img.shields.io/badge/iOS%20%7C%20iPadOS-18%2B-000000?logo=apple&logoColor=white)](https://apps.apple.com/app/hermex/id6767006319)
[![Swift](https://img.shields.io/badge/Swift-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-brightgreen.svg)](LICENSE)
[![Follow on X](https://img.shields.io/badge/Follow-%40uzairansar-000000?logo=x&logoColor=white)](https://x.com/uzairansar)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-support-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/callmeuzi)

<a href="https://apps.apple.com/app/hermex/id6767006319">
  <img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/en-us" alt="Download on the App Store" height="50" />
</a>

[Website](https://hermexapp.com) · [Setup guide](https://hermexapp.com/setup) · [App Store](https://apps.apple.com/app/hermex/id6767006319) · [Report a bug](https://github.com/uzairansaruzi/hermex/issues) · [Contributing](CONTRIBUTING.md)

<table>
  <tr>
    <td align="center"><img src="docs/assets/readme/screenshot-chat.png" alt="The agent explains a route cache fix, with tool activity collapsed above the reply and the changed file below" width="200" /><br /><sub><b>Stream and steer work</b></sub></td>
    <td align="center"><img src="docs/assets/readme/screenshot-bots.png" alt="The Bots inbox with Hermes, Scout, and Pixel pinned above recent conversations" width="200" /><br /><sub><b>Chat with your bots</b></sub></td>
    <td align="center"><img src="docs/assets/readme/screenshot-git.png" alt="A Git diff in RouteCache.swift showing when to refresh a saved route" width="200" /><br /><sub><b>Review and commit changes</b></sub></td>
    <td align="center"><img src="docs/assets/readme/screenshot-tasks.png" alt="The Tasks list showing successful runs and upcoming jobs grouped by date" width="200" /><br /><sub><b>Run scheduled Tasks</b></sub></td>
  </tr>
</table>

More screenshots are on [hermexapp.com](https://hermexapp.com).

</div>

Hermex is a native SwiftUI app for iPhone and iPad. It connects directly to a [Hermes Agent](https://github.com/NousResearch/hermes-agent) host that you run. From your phone, you start and steer sessions, follow streaming work, answer the agent's questions, and review what it changed. Your server runs the agent and its tools, holds your data, and calls the model providers you configure.

- **Free.** Hermex has no subscriptions and no in-app purchases.
- **Private.** Hermex has no ads and no tracking. Agent traffic goes only to your server, except that an HTML report your agent sends can load images or scripts from the web when it shows, as a browser would. Push notifications are optional and off until you turn them on. They pass through an open-source relay that you can host yourself, and the relay never sees message text, server URLs, or credentials. [`docs/agents/push.md`](docs/agents/push.md) lists the metadata the relay does see. If you turn on usage reports, the app sends a weekly usage summary to the developer, never message text, server addresses or file names. See exactly what is sent in Settings.
- **Native.** Hermex runs on iOS and iPadOS 18 or later, and it isn't a web wrapper.

## What you can do

On a Hermes server, Hermex gives you these features:

- **Chat.** Stream replies with the agent's thinking and tool calls. Steer or stop a run, answer approvals and questions, and attach images and documents. Pick the model, Profile, and reasoning effort from the composer. HTML reports the agent sends render right in the chat, in your theme ([how to ask for one](docs/agents/theming.md#html-reports)).
- **Voice.** Dictate with the host's speech-to-text, and listen to replies in the host's voice.
- **Sessions.** Search, rename, pin, archive, branch, and export sessions, and group them into projects. Cached sessions stay readable offline.
- **Bots.** Chat with your Hermes bots one to one or in group chats.
- **Files and Git.** Browse and preview the session's workspace files. See the Git status, then stage, commit, push, and switch branches.
- **Tasks and Kanban.** Create scheduled Tasks, run them on demand, and read their run history. Manage Kanban boards and Cards with live updates.
- **Skills, Memory, and Usage.** Turn skills on and off, edit the agent's memory and soul, and read its usage.
- **Notifications and Live Activities.** Get a push when a reply finishes, and follow a run on the Lock Screen and in the Dynamic Island.
- **System integration.** Start chats from Shortcuts, and share files and text into a session from other apps. On iPad, the session list sits in a sidebar beside the open chat.
- **Multiple servers.** Add several servers and switch between them. Each server keeps its own sign-in, cache, and drafts.

## Getting started

Hermex is a client only. It doesn't ship, host, or provision a server. You run Hermes Agent on a machine you control, and you're responsible for securing it and keeping it reachable.

The [setup guide](https://hermexapp.com/setup) covers each step in detail.

1. [Install Hermes Agent](https://hermes-agent.nousresearch.com/docs/getting-started/installation) on your computer. Keep any working dashboard. For new setups, start the Webapp with `hermes webapp --no-open` and keep the one-use link private.
2. Run `hermes webapp --status` to find the actual address and port. If the Webapp only opens on localhost, [make it reachable](#make-the-server-reachable) from your phone.
3. Open the phone address in Safari and check for the Hermes sign-in page. A one-use browser link won't sign Hermex in. If Cloudflare Access requires a service token, skip Safari and use the [authenticated status check](#troubleshoot-the-connection).
4. In [Hermex](https://apps.apple.com/app/hermex/id6767006319), tap **Add your server**, then enter the address. If you use a Cloudflare Access service token, enter its **Client ID** and **Client Secret** under **Connection Options → Cloudflare Access**. Tap **Continue** and sign in when prompted.

For guided setup, tap **Set up Hermes**, choose your network and send the matching prompt to Hermes on your computer. You can also open the manual guide or go straight to Add Server.

### Make the server reachable

On a phone, localhost points to the phone itself. Choose a route in the [network setup guide](https://hermexapp.com/setup#expose). Keep your existing sign-in. For private access without sign-in configured, run `hermes webapp password` on the computer first. Wait for active chats to finish before changing the Webapp address or restarting the gateway.

- **Tailscale Serve (recommended).** Join the same Tailscale network on both devices. Keep the Webapp on loopback. Check existing Serve and Funnel routes before using the private HTTPS address.
- **Same Wi-Fi.** Only on a trusted network, run `hermes webapp --host 192.168.1.50 --no-open`, substituting your computer's Wi-Fi address. Check `hermes webapp --status` and use the reported address, such as `http://192.168.1.50:9120`. HTTP sends passwords and chats in plain text. Never forward the port on your router.
- **Existing HTTPS address.** Point your tunnel or reverse proxy at the Webapp port and forward WebSockets. For a proxy, including Tailscale Serve, set `webapp.public_url` to the exact HTTPS origin in `~/.hermes/config.yaml`. Never expose a password-only Webapp to the public internet.
- **Simulator only.** Use `http://localhost:9120` for a Webapp on the same Mac with the default port and sign-in enabled.

### Troubleshoot the connection

If Hermex can't connect, check these in order:

1. The server machine is awake, and Hermes is running.
2. The tunnel, proxy, or Tailscale route is connected.
3. From another device, `curl https://<your-host>/api/status` returns `"auth_required": true`. Behind Cloudflare Access, add the service token's `CF-Access-Client-Id` and `CF-Access-Client-Secret` headers.
4. For a proxy, the address in Hermex matches `webapp.public_url`. Older dashboards use `dashboard.public_url`.
5. The host offers password sign-in or a supported browser sign-in method. Hermex sends service-token headers with its API requests, but the browser sign-in window opens without them. If Cloudflare Access accepts only service tokens, use Hermes password sign-in. If Hermes only offers browser sign-in, the Access policy must also allow an interactive login.

If sign-in works but chats fail, check that your proxy forwards WebSocket connections.

## Server compatibility

Hermex signs in to Hermes 0.21.3 and later. On an older host, it asks you to update Hermes. Session edits and Move to Hermes need Hermes 0.22.3 or later.

We test each release against the `hermes-agent` commit in [`HERMES_AGENT_TESTED_SHA`](HERMES_AGENT_TESTED_SHA). Line 1 is the commit, and line 2 is the release that commit reports. Hermex decodes server responses tolerantly, so a field it doesn't know never crashes it. Include your Hermes version in bug reports.

Push notifications, Git fetch and pull, and provider limits in Usage need the open-source [hermex-push](https://github.com/uzairansaruzi/hermex-push) plugin on the host. Hermex installs the plugin when you turn on push for a server.

## Legacy hermes-webui servers

Hermex 1.x connected to [hermes-webui](https://github.com/nesquena/hermes-webui) servers. Those servers still work in Hermex 2.0 and still get fixes, but new features go to Hermes. Settings marks them **Legacy**.

- To keep using a webui server, sign in with its address and password as before. The [legacy setup guide](https://hermexapp.com/setup/webui) covers running it and making it reachable. A webui server listens on port 8787, and `curl https://<your-server>/health` checks that it's up.
- To switch to Hermes, use **Move to Hermes**. It copies a webui server's chats and drafts to a Hermes host. Push carries over when the Hermes host is the same Hermes install. Otherwise, turn notifications on again for the Hermes server. The webui server keeps working until you remove it.

The webui contract is pinned to the commit in [`UPSTREAM_TESTED_SHA`](UPSTREAM_TESTED_SHA). Upstream doesn't guarantee a stable API, so a newer or older server can break individual features.

## Build from source

Use the [App Store build](https://apps.apple.com/app/hermex/id6767006319) unless you're developing Hermex. To build it yourself, you need Xcode 27 and an iPhone, iPad, or simulator on iOS 18 or later. CI pins Xcode 27.1.

Open `HermesMobile.xcodeproj` and run the `HermesMobile` scheme. The Xcode target is `HermesMobile`, and the app's display name is Hermex. Xcode resolves the dependencies through Swift Package Manager.

To build from the command line, pick a simulator UDID from `xcrun simctl list devices available`:

```zsh
xcodebuild -project HermesMobile.xcodeproj -scheme HermesMobile -destination 'platform=iOS Simulator,id=<simulator-udid>' build
```

To run the tests, use the repository's test runner:

```zsh
scripts/test-sim <simulator-udid>
```

[`DEVELOPMENT.md`](DEVELOPMENT.md) covers the full local workflow, including signing and test logs. XcodeBuildMCP reads its defaults from `.xcodebuildmcp/config.yaml`.

## Documentation

- [`AGENTS.md`](AGENTS.md): the working agreement. It covers product boundaries, server-contract rules, locked dependencies, verification, and PR flow.
- [`CONTEXT.md`](CONTEXT.md): the project's vocabulary.
- [`DEVELOPMENT.md`](DEVELOPMENT.md): local development and server setup.
- [`CHANGELOG.md`](CHANGELOG.md): what changed in each App Store release.
- [`docs/agents/hermes-server.md`](docs/agents/hermes-server.md): how Hermex signs in to a Hermes host and reconnects.
- [`docs/agents/push.md`](docs/agents/push.md): the push components and the data the relay sees.
- [`docs/agents/`](docs/agents): the other agent conventions and feature notes.
- [`TESTFLIGHT.md`](TESTFLIGHT.md): the maintainer release runbook, TestFlight and App Store Connect operations.
- [`SECURITY.md`](SECURITY.md): how to report a vulnerability.
- [GitHub Issues](https://github.com/uzairansaruzi/hermex/issues): the roadmap, active bugs, and feature requests.

## Contributing

Contributions are welcome. [`CONTRIBUTING.md`](CONTRIBUTING.md) explains how to pick up work and open a PR. [`AGENTS.md`](AGENTS.md) holds the rules coding agents follow in this repo. Read the [Code of Conduct](CODE_OF_CONDUCT.md) too. The rules that matter most:

- Never invent an endpoint, RPC method, or JSON shape. Verify it against upstream source or a running server.
- Decode every server model tolerantly, so an unknown field never crashes the app.
- Add no third-party dependency beyond the locked list in `AGENTS.md` without approval.
- Don't change Hermes Agent or hermes-webui from this repo.

## Support the project

Hermex is free and built in the open. If it's useful to you:

- Star this repo so others can find it.
- Follow [@uzairansar on X](https://x.com/uzairansar) for updates and dev logs.
- [Buy me a coffee](https://buymeacoffee.com/callmeuzi) to support development.
- [Join the Hermex Discord](https://discord.gg/xDQWBCG4DQ) for help, updates, and other users.
- [Become a member](https://buymeacoffee.com/callmeuzi/membership) for early TestFlight builds, the members-only Discord channels, and a vote on what gets built next.

<a href="https://buymeacoffee.com/callmeuzi"><img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-callmeuzi-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black" alt="Buy Me a Coffee" height="40" /></a>

### Supporters

Hermex is funded by its members. Thank you.

**Patrons:** Robin Edwards

**Members:** Aaron Kaufer · @smkelly · Bill R · @theseanmckenna · Lindsay Leeds · Adam Hilliker · Jeff · Austin

**Founding members:** Alexey

<sub>Updated monthly from [Buy Me a Coffee](https://buymeacoffee.com/callmeuzi/membership). Members who join anonymously aren't listed. Email [uzairansar@gmail.com](mailto:uzairansar@gmail.com) to be added or removed.</sub>

## License

MIT. See [LICENSE](LICENSE).

The file-type icons in the workspace tree are [Pierre](https://pierre.computer)'s `@pierre/trees` icons (Apache-2.0), with a few additions from [T3 Code](https://github.com/pingdotgg/t3code) (MIT). The PDF, Word and Excel icons are adapted from Pierre's.

Hermex is an independent client. It isn't affiliated with Nous Research, Hermes Agent, or the [hermes-webui](https://github.com/nesquena/hermes-webui) project. Apple, the Apple logo, and App Store are trademarks of Apple Inc.
