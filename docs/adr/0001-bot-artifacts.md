# 0001. Bot artifacts

Area: bots

## Capture bot artifact context with the transcript

`BotArtifactContext` (connection, Profile, session and generation) is captured with the transcript and never reconstructed from the currently selected server. An artifact download then goes to the connection and session that produced it.

Lives in: `HermesMobile/Features/Bots/BotArtifact.swift`

## Leave bot artifact paths for the host to resolve

`BotArtifactReference.path` keeps paths server-side. Relative paths and `~` are resolved by the host's `fs/download` using the originating session and Profile, never by Foundation on iOS.

Lives in: `HermesMobile/Features/Bots/BotArtifact.swift`

## Check host-absolute paths before URL parsing

`BotArtifactReference.path` checks `BotAttachmentUpload.isHostAbsolute` before parsing the reference as a URL. A Windows host's `C:\…` would otherwise parse as a URL with scheme `C`.

Lives in: `HermesMobile/Features/Bots/BotArtifact.swift`

## Strip download URLs to their path for bot artifacts

Desktop may emit an authenticated download URL. `BotArtifactReference.path` extracts only its path and never carries the URL's token, Profile override or session override forward.

Lives in: `HermesMobile/Features/Bots/BotArtifact.swift`

## Stream Hermes videos by Range through a resource loader

A Hermes video in the media preview, from a `MEDIA:` reply or an `@file:` attachment card, plays from `/api/fs/download` with HTTP Range requests instead of being downloaded first, so a clip past the 25 MiB in-memory cap plays and seeks (#1917). The pinned host serves that route with Starlette's `FileResponse` (`hermes_cli/web_routers/files.py`, `fs_download`), which answers `Range` with `206`, `Content-Range` and `Accept-Ranges: bytes`; the gateway's Webapp mounts the same app (`gateway/run_api.py`), so dashboard and Webapp behave alike.

`AVPlayer(url:)` can't carry the connection's sign-in: Hermes reads a bearer token, page token or session cookie, plus the server's custom headers, and the only way to get them onto AVFoundation's requests is an `AVAssetResourceLoaderDelegate`. `HermesMediaFile` gives the asset a made-up `hermex-media://<uuid>/media.<ext>` URL that holds no token, and `HermesRangeLoader` sends each loading request's range through `HermesConnection.authorized`. It is opened through `BotClient.mediaFile`, so every range and the original download pass the same owner checks as `artifactData`: the artifact context's connection, the client's attempt, and the chat's attach generation. A path-bound `?ticket=` file URL would let AVPlayer fetch directly, but it puts a credential in a URL that AVFoundation can log or cache, and it drops custom headers such as Cloudflare Access.

Each range is read with a data-task delegate, not `URLSession.AsyncBytes`. Iterating `AsyncBytes` byte by byte ran at about 15 MB/s with a core pinned in a Debug build off the main actor, and far slower on it, while AVPlayer reads ahead in large ranges. A `206` whose `Content-Range` doesn't start at the requested offset or stops short of the request, or a body that ends early, fails the load instead of finishing it.

A profile whose workspace is on an SSH machine streams `fs/download` without Range and, for GET, without `Content-Length` (`_remote_download_response`). Before building the player, the preview asks for `bytes=0-1`: a `206` streams, a `200` means the host can't range, so the preview downloads the original once to a file (indeterminate progress when the host sends no length) and plays that. `/api/files/stream` ranges SSH files too, but it applies managed-file roots and profile scope that `fs/download` doesn't, so it isn't a drop-in.

A failure AVFoundation reports on the player item (a deleted file, a refused range) puts the preview in its error state with Try Again; nothing else would surface it.

Lives in: `HermesMobile/Networking/Hermes/HermesMediaFile.swift`, `HermesMobile/Networking/Bots/BotClient.swift`, `HermesMobile/Features/Chat/TranscriptMediaPreviewViewModel.swift`

## Download whole files on the transfer session

A whole-file download (export, save, share) can take minutes on a slow link while bytes keep arriving. The standard session's 30 s resource deadline killed those (#1917), so whole downloads use `HermesConnection.transferSession`: a 60 s idle timeout fails a stalled transfer, and the resource deadline is the system's 7 days. Previews keep the standard session and the 25 MiB cap. A streamed video's original goes to disk through a download task (`HermesFileDownload`) rather than into memory; the preview's view model owns that transfer, so closing the preview cancels it. The task's delegate is installed when the task is created, so a cancellation that lands before the task starts still completes the wait. The downloaded file belongs to a `QuickLookTemporaryFile`, and the Files export document and the Photos save hold that owner until they are done, so closing the preview can't delete the file under them. SwiftUI's `fileExporter` keeps the last exported document alive after its sheet closes (seen on iOS 27.2: the scene bridge's action subscriber retains it), so the document holds the file through a lease that the preview releases when the exporter finishes or the preview disappears; otherwise every exported original stayed in `tmp` until the next export.

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesFileDownload.swift`, `HermesMobile/Features/Workspace/FileExportSupport.swift`
