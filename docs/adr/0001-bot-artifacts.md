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

A Hermes video in the media preview plays from `/api/fs/download` with HTTP Range requests instead of being downloaded first, so a clip past the 25 MiB in-memory cap plays and seeks (#1917). The pinned host serves that route with Starlette's `FileResponse` (`hermes_cli/web_routers/files.py`, `fs_download`), which answers `Range` with `206`, `Content-Range` and `Accept-Ranges: bytes`; the gateway's Webapp mounts the same app (`gateway/run_api.py`), so dashboard and Webapp behave alike.

`AVPlayer(url:)` can't carry the connection's sign-in: Hermes reads a bearer token, page token or session cookie, plus the server's custom headers, and the only way to get them onto AVFoundation's requests is an `AVAssetResourceLoaderDelegate`. `HermesMediaFile` gives the asset a made-up `hermex-media://<uuid>/media.<ext>` URL that holds no token, and `HermesRangeLoader` sends each loading request's range through `HermesConnection.authorized`, so a refused sign-in is retried and every byte stays on the owning server's connection. A path-bound `?ticket=` file URL would let AVPlayer fetch directly, but it puts a credential in a URL that AVFoundation can log or cache, and it drops custom headers such as Cloudflare Access.

A profile whose workspace is on an SSH machine streams `fs/download` without Range and, for GET, without `Content-Length` (`_remote_download_response`). The loader serves a `200` by skipping to the requested offset and marks byte-range access unsupported, but with no length AVFoundation can't play it, so preview fails there while export still works. `/api/files/stream` ranges SSH files too, but it applies managed-file roots and profile scope that `fs/download` doesn't, so it isn't a drop-in.

Lives in: `HermesMobile/Networking/Hermes/HermesMediaFile.swift`, `HermesMobile/Features/Chat/TranscriptMediaPreviewViewModel.swift`

## Download whole files on the transfer session

A whole-file download (export, save, share) can take minutes on a slow link while bytes keep arriving. The standard session's 30 s resource deadline killed those (#1917), so whole downloads use `HermesConnection.transferSession`: a 60 s idle timeout fails a stalled transfer, and the resource deadline is the system's 7 days. Previews keep the standard session and the 25 MiB cap. A streamed video's original goes to disk through a download task (`HermesFileDownload`) rather than into memory; the preview's view model owns that transfer, so closing the preview cancels it and drops the downloaded file.

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesFileDownload.swift`
