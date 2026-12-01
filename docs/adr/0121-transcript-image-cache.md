# 0121. Transcript image cache keys

Area: persistence-cache

## Namespace attachment thumbnail keys by server and session

`TranscriptImageCache` is process-wide and survives the logged-in subtree's `.id(server)` teardown, so `AttachmentImageCacheKey` includes the server (and session) namespace rather than the relative path alone. Its `cacheKey` carries an `attachment|` kind prefix and the namespace's length so it stays apart from media keys and the namespace boundary stays fixed.

Lives in: `HermesMobile/Features/Chat/MessageBubbleView.swift`

## Scope linked-image keys by server and session

`TranscriptMediaImageCacheKey` is scoped by server and session so identical `MEDIA:` paths in different sessions or servers can't reuse each other's cached image and bypass the session-aware fetch. Its `cacheKey` carries a `media|` kind prefix and the namespace's length, keeping it apart from attachment keys.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Key Hermes thumbnails by connection, Profile and stored key

`HermesChatTurnCoordinator.attachmentCacheNamespace` keys a Hermes session's thumbnails in the process-wide `TranscriptImageCache` as `hermes|<connection id>|<Profile>|<stored key>`, so no other connection, Profile or session ever shows them.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Keep video poster keys apart from media keys and scoped per session

`TranscriptVideoPoster.cacheKey(forMediaKey:)` prefixes the server- and session-scoped `TranscriptMediaImageCacheKey.cacheKey` with `poster|`, so a video's poster frame never collides with an image cached for the same reference or leaks across servers or sessions — including extensionless remote URLs resolved to video by `TranscriptMediaResolvedRemoteView`.

Lives in: `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Load video posters near the screen and cancel the ones a fling passed

A video poster in the transcript downloads the whole clip to take its frame. It is admitted with `loadsWhileNear`: within one screen height of the visible area it loads, between one and two it keeps what it started, and beyond two it is withdrawn, which cancels its task. `TranscriptImageCache` counts the callers waiting for each load and cancels the load once the last of them is cancelled, so a fling through a chat of clips stops downloading the clips it passed. A load still wanted by another row keeps running, and a poster scrolled back to starts a fresh load. A settled reply hosts its media outside the transcript's scroll view, so each of its posters registers its frame in the reply's coordinates in `HostedNearnessFrames`, `MessageBubbleView` classifies every registered frame against the viewport it measures for the reply, and `ResponseTextSelection` passes the result to the posters through `ResponseSelectionScope.nearnessByID`; a long reply's posters are then admitted by their own distance, not the reply's. The reply hands each measured viewport to `HostedNearnessFrames`, so a poster that registers later is classified at once, and one registered before the reply's first measurement keeps its state until then. A poster load that finished without a frame is remembered for its key and attach generation, so withdrawing and readmitting the tile never downloads that clip again; a cancelled load is not remembered and starts again when the tile comes back near.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`, `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/ResponseTextSelection.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`
