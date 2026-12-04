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

## Cancel the video posters a fling passed

A video poster in the transcript downloads the whole clip to take its frame. It is admitted with `loadsUntilFar`: it loads once it is on screen, as other media do, keeps what it started while it is within two screen heights, and is withdrawn beyond that, which cancels its task. A settled reply hosts its media outside the transcript's scroll view, so its posters follow the whole reply's distance, which `MessageBubbleView` measures and passes through `ResponseSelectionScope.isFar`. `TranscriptImageCache` counts the callers waiting for each load and cancels the load once the last of them is cancelled, so a load another row still waits for keeps running, and a poster scrolled back to starts a fresh load. A poster load that finished without a frame is remembered for its key and attach generation, so withdrawing and readmitting the tile never downloads that clip again.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`, `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/ResponseTextSelection.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`
