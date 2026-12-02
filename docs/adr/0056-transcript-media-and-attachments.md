# 0056. Transcript media and attachments

Area: chat-transcript

## Load attachment images through APIClient, not AsyncImage

`RemoteAttachmentImage` loads attachment images through the authenticated `APIClient` instead of `AsyncImage`, which uses `URLSession.shared` and may not carry the server's auth cookie. `TranscriptImageCache` deduplicates concurrent requests and keeps the thumbnails in memory.

Lives in: `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`

## Leave media path containment to the server

`TranscriptMediaParser` turns standard `![alt](path)` images in an assistant message into transcript media when they name a raster image on the server's filesystem, with no workspace containment check on the phone. Containment is the server's job: `/api/media` owns the allow-list, and chat images live in the server's attachment store rather than in any workspace, so an image outside the workspace is the normal case rather than an attack. The phone normalizes the path and `/api/media` decides what it will serve.

Lives in: `HermesMobile/Features/Chat/TranscriptMedia.swift`, `HermesMobileTests/TranscriptMarkdownImageTests.swift`

## Read spaced `MEDIA:` paths the way the host does

A bare `MEDIA:` path ends at the first whitespace unless it starts with `/`, `~/` or a drive letter and does not already end in a deliverable extension; then it extends across spaces to the first deliverable extension followed by a boundary, never past the next `MEDIA:`, inline code span, Markdown image or Markdown link label on the line; a bracket that opens no link stays part of the path. A quoted or backticked path (`MEDIA:"/a b.txt"`) is taken whole. This mirrors `MEDIA_TAG_CLEANUP_RE` and `MEDIA_DELIVERY_EXTS` in hermes-agent's `gateway/platforms/base.py`, so a card names the file the host delivers (#1821). The host recovers a spaced path with an unknown extension by checking its disk, which the phone can't, so those keep the whitespace boundary.

Lives in: `HermesMobile/Features/Chat/TranscriptMedia.swift`, `HermesMobileTests/TranscriptMediaParserTests.swift`

## Sniff audio before image decode for extensionless media

`TranscriptMediaPreviewViewModel` checks extensionless remote media for audio (`isAudioData`) before the image decode, because a WAV header is a RIFF container, which sends ImageIO looking for a WebP codec.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaPreviewViewModel.swift`

## Check both attachment name and path for an audio extension

`AttachmentAudioDetection.isAudio` checks the display name's extension first, then falls back to the path's. A human display name like "Voice note" carries no extension even when the path ends in `.m4a`, so a single `name ?? path` candidate would miss it.

Lives in: `HermesMobile/Models/AttachmentAudioDetection.swift`

## Match attachments by lowercased basename

`MessageAttachment.identityKey` matches the same attachment across two representations, such as an optimistic local bubble and its server-reloaded copy, by the lowercased last path component of the first non-empty `name` or `path`, not the raw value. The server returns an attachment's `path` inconsistently on reload (usually a bare filename, occasionally the full upload path), so raw values fail to match an optimistic bubble's full upload path against its reloaded bare filename. Voice notes are the live case: #330 dropped their `[Attached files: <path>]` marker, which had silently backfilled the path on reload, so basename matching is now the only reliable key. It returns `nil` when the attachment has no usable name or path.

Lives in: `HermesMobile/Models/MessageAttachment.swift`

## Key inline audio players by attachment, not row position

In `MessageBubbleView.attachmentPreviews` each inline audio player takes its identity from the attachment (`path`, else `name`, else index). A transcript bubble's id is positional (`transcript:<index>`), so without this a recycled row would keep its old `@State` player model, and stale audio bytes, for a different clip.

Lives in: `HermesMobile/Features/Chat/MessageBubbleView.swift`

## Keep a detached Hermes chat's nil audio load key

A bubble hands its `InlineAudioPlayerView` the attachment source's load key unchanged. A detached Hermes chat's key is `nil`, which makes the player wait for the attach; a stand-in key would load now and show the failure.

Lives in: `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/InlineAudioPlayerView.swift`, `HermesMobileTests/HermesChatAttachmentTests.swift`

## Show a frame of the clip on a video card

`TranscriptMediaVideoPosterTile` loads the poster through the bounded thumbnail path (`transcriptMediaThumbnailData`, capped at `TranscriptVideoPoster.maximumDownloadBytes` / `BotArtifactBuffer.maximumBytes`), once the card is visible, and keeps only a JPEG frame capped at `ImagePreviewDownsampler.attachmentMaxPixelSize` in `TranscriptImageCache`; the clip's bytes are dropped after the frame is taken (including when `TranscriptMediaResolvedRemoteView` classifies an extensionless remote URL as video). Until the frame is ready, when the clip exceeds the automatic poster byte cap, or when AVFoundation cannot read the bytes, the card shows the plain play-icon tile with no spinner or error, and tapping still opens the full preview. The frame is requested at 0.5 s with zero time tolerances so it does not snap back to a black 0.0 s keyframe, falling back to `CMTime.zero` with unconstrained tolerances when a clip is shorter. Stored poster state is keyed to `posterKey` so segment-slot reuse never keeps an earlier video's frame.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaView.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/ChatAttachmentCoordinator.swift`, `HermesMobileTests/TranscriptImageCacheTests.swift`

## Key a video poster's load to the chat's attach generation

A Hermes host serves media only to an attached chat, so the poster's load task is keyed to the attach generation: a card shown before the chat attaches gets its frame once it does. `TranscriptImageCache` shares an in-flight load only within one generation, so a task restarted by an attach makes its own request instead of receiving the earlier generation's nil. Finished frames are cached by key alone.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaView.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`

