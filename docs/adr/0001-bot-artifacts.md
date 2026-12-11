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

## Stream Hermes videos through the owning connection

For [#1917](https://github.com/uzairansaruzi/hermex/issues/1917), the player gets a token-free asset URL. A ticket in a URL could leak through AVFoundation logs or caches and would omit custom headers such as Cloudflare Access. The resource loader sends ranges through the same authenticated connection as the original download. A data-task delegate avoids the per-byte cost of `AsyncBytes`, which saturated a core at about 15 MB/s in Debug.

The pinned host serves `/api/fs/download` with Starlette's range-capable `FileResponse`. SSH workspaces use `_remote_download_response`, which can return 200 without a length even for a range probe. Play that original from disk. Switching to `/api/files/stream` would change profile and managed-root restrictions.

On iOS 27.2, AVPlayer retried a refused range roughly 400 times in two seconds while the item stayed ready. Surface a refusal only for a current request, since a seek can cancel a request during reauthentication. Leave transient network retries to the player. A failed seek or unsupported codec still permits exporting the original.

Lives in: `HermesMobile/Networking/Hermes/HermesMediaFile.swift`, `HermesMobile/Networking/Bots/BotClient.swift`, `HermesMobile/Features/Chat/TranscriptMediaPreviewViewModel.swift`

## Transfer and retain originals

The standard 30-second deadline cut off active downloads. Whole files, the Range probe and streamed ranges use a 60-second idle timeout and the system's seven-day resource limit, since an open-ended range stays open as long as playback reads it. An empty `200` for a video original is refused, as the capped path refused it.

SwiftUI's `fileExporter` retained its last document after dismissal on iOS 27.2 and skipped completion on cancellation. Document copies share a releasable file lease so the picker can outlive the preview without pinning the original until the next export.

Lives in: `HermesMobile/Networking/Hermes/HermesConnection.swift`, `HermesMobile/Networking/Hermes/HermesFileDownload.swift`, `HermesMobile/Features/Workspace/FileExportSupport.swift`
