# 0179. Hermes workspace files

Area: workspace-git

## Build a child's path from its folder and name, never the listing's path

`HermesWorkspaceFileClient` reads a Hermes chat's workspace files (#1112) through the host's `/api/fs/*` routes on the sign-in its Bot screens share. Those routes read any host path a signed-in client names, so the fence is the client's own rule, not a security boundary: a workspace-relative path becomes `cwd + "/" + path` only when it is relative and climbs nowhere (`hostPath`). A child's path is always its folder's plus its name, never the listing's `path`, which the host resolves (`/private/var/…` for `/var/…`) and so can leave the folder that was asked for; `HermesSkillsClient.entries` follows the same rule. A file's download sends its host path without the stored key, so it works before the host has stored a new chat (#1138); a MEDIA path keeps the stored key so the host resolves it against the session. Rows, previews and errors carry only relative paths. Checked at the `HERMES_AGENT_TESTED_SHA` pin (ca678285) in `hermes_cli/web_routers/files.py`.

Lives in: `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`, `HermesMobile/Networking/Hermes/HermesSkillsClient.swift`

## Refuse host paths ending in characters Python strips

The host calls Python's `str.strip()` on the path, so a read of a path ending in a stripped character can return a sibling. `HermesWorkspaceFileClient.hostPath` refuses such a path. Python strips four ASCII separators in addition to Unicode whitespace.

Lives in: `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`

## Hide a refusal reason that names a host path

`HermesWorkspaceFileClient.send` turns one request's status into its failure (`HermesConnection.accepted`). A reason that names a path, as an `OSError`'s can, reads as the generic failure instead, so no host path reaches the screen. A dropped request reads as the webui's network failure.

Lives in: `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`

## Count lines by newline byte, not by Character

`HermesWorkspaceFileClient.lineCount` counts newline bytes in the text's UTF-8, because Swift reads `\r\n` as one Character that is not `\n`.

Lives in: `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`

## Treat a 200 listing with an error as the folder's failure

The host answers a folder it can't read with 200 `{entries: [], error}`. `HermesWorkspaceFileClient` reads that as the folder's failure, not an empty folder: `ENOENT` and `ENOTDIR` are a missing folder, `EACCES` is not.

Lives in: `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`, `HermesMobileTests/HermesWorkspaceFileClientTests.swift`

## Export a file from its bytes, not its preview

The host decodes text with replacement characters, so the preview is not the file. Save and Share download the file's own bytes instead of re-encoding the preview.

In This Chat, a successful document preview already has the original file on disk. Save and Share reuse it. If the preview rejects an empty or oversized file, an explicit export downloads the original to a temporary file with the same session key. The download bypasses the preview size limit and never feeds the exported bytes back into Quick Look or the HTML renderer.

Lives in: `HermesMobile/Features/Bots/BotArtifactPreview.swift`, `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`, `HermesMobileTests/HermesWorkspaceFileClientTests.swift`

## Keep chat outputs available across terminal backends

Files opens the outputs from the current chat (#1747). Those downloads carry the stored session key. Workspace lists the working folder independently, including in chats with no outputs.

The shared gateway returns `info.cwd` without `terminal_backend` on create and resume (`gateway/session_local.py`). The dashboard chooses the Profile's filesystem for each request (`hermes_cli/web_routers/files.py`). The browser uses the session's backend or, when omitted, the first supported backend in the Profile's configuration. Only local and SSH are supported. Before each listing, preview or download it checks that the Profile still uses that backend. The tree and file preview share one client so an SSH row cannot silently open its local namesake after a Profile change. The configuration check and filesystem read are separate requests, so the host still controls routing during the read.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Workspace/FileBrowserView.swift`, `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`

## Mention a chat output only while Workspace would list it

This Chat shows a file outside the workspace by its bare name, so that name could mention a different file at the top of the workspace. `ChatOutputs.Item.mention` therefore comes from the resolved absolute path and is missing for anything outside the folder.

This Chat downloads outputs by session and never lists the workspace, so nothing there proves the Profile's backend is local or that a file the transcript names still exists. The action appears once the backend is confirmed. That answer lasts for one connection: a disconnect withdraws it, and the next connection asks again, so one failed read does not hide the action until Files is reopened. Choosing it lists the file's folder (`confirmMention`) and leaves the draft alone unless that listing has the file, which applies the backend check and hidden-file rules Workspace rows get (#2168).

The host lists a link by its own type, so a link to a folder or to nothing looks like a file there. `GET /api/fs/stat` then has to accept the path as a regular file. Releases before 1.0 lack that route, so `GET /api/fs/read-text` makes the same check there.

Hermes expands `@diff` and `@staged` into Git output anywhere in a message unless a letter, digit, `_` or `/` comes first, so `notes-@diff.patch` would attach the working-tree diff. `WorkspaceFileMention` refuses any path its parser would expand (`HermesReferenceSyntax`).

A mention is plain `@path` text, as from a Workspace row: it gives the agent a path and uploads or inlines nothing. Hermes reads only `@file:` as a reference, so it neither expands `@path` nor checks where it leads. The app therefore refuses a link that leaves the folder itself, the rule the host applies to `@file:`. Workspace rows do not make this check. No listing marks links, but both routes return the resolved path, which has to sit inside the folder component by component. A folder that is itself reached through a link (`/tmp/app` for `/private/tmp/app`) never prefixes that path, so a mismatch lists the folder once and takes the resolved root from its entries. Without a resolved path or root the mention is refused, which includes a file over 64 MB on releases before 1.0, where the reply is only a 413.

The Files screen owns one pending mention for its rows and previews. Choosing another file, turning a gallery page, closing the preview or reconnecting drops it, so a late reply cannot reach the draft. The request also keeps the insertion it was tapped with, so a late reply that opens or closes during the check never receives a mention meant for the other text. A `file://` URL that names another host, or a `//host/path` address, is not a local output, because its path could match an unrelated workspace file.

Lives in: `HermesMobile/Features/Chat/ChatOutputs.swift`, `HermesMobile/Features/Chat/ChatOutputsView.swift`, `HermesMobile/Networking/Hermes/HermesWorkspaceFileClient.swift`

## Search workspace files on a client of its own

Workspace search (#1389) uses the `@` panel's whole-folder `complete.path` word. The legacy gateway uses the explicit folder. The shared gateway resolves the session's own folder and returns no hits without the runtime ID (`gateway/session_complete_path.py`). It also returns empty results for SSH folders. Files checks the backend before requesting completion. SSH searches filter the loaded tree and show that workspace search is unavailable without offering a retry. For local searches `HermesChatTurnCoordinator.searchWorkspaceFiles` joins the Profile's socket with a separate client for each search and leaves when it answers. A search cancelled while the socket opens leaves at once, so a socket only it wanted closes.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`
