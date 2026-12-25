# 0121. Transcript image cache keys

Area: persistence-cache

## Namespace attachment thumbnail keys by server and session

`TranscriptImageCache` is process-wide and survives the logged-in subtree's `.id(server)` teardown, so `AttachmentImageCacheKey` includes the server (and session) namespace rather than the relative path alone. Its `cacheKey` carries an `attachment|` kind prefix and the namespace's length so it stays apart from media keys and the namespace boundary stays fixed.

Lives in: `HermesMobile/Features/Chat/MessageBubbleView.swift`

## Scope linked-image keys by server and session

`TranscriptMediaImageCacheKey` is scoped by server and session so identical `MEDIA:` paths in different sessions or servers can't reuse each other's cached image and bypass the session-aware fetch. Its `cacheKey` carries a `media|` kind prefix and the namespace's length, keeping it apart from attachment keys.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Shrink a `MEDIA:` image whose link has no file extension before showing it

A `MEDIA:` link with no file extension isn't known to be an image until its bytes arrive, so `TranscriptMediaResolvedRemoteView` keeps the picture itself instead of asking `TranscriptImageCache` for it. It keeps the thumbnail `TranscriptImageCache.thumbnail(from:)` makes off the main actor, not the original: the row holds the picture for as long as the chat is open, and drawing the original decodes it at full size for a 210 by 132 point tile. The original is shown only when no thumbnail can be made. Web images written in Markdown (`![alt](https://…)`) don't come this way: MarkdownUI loads and keeps those itself.

Lives in: `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Key Hermes thumbnails by connection, Profile and stored key

`HermesChatTurnCoordinator.attachmentCacheNamespace` keys a Hermes session's thumbnails in the process-wide `TranscriptImageCache` as `hermes|<connection id>|<Profile>|<stored key>`, so no other connection, Profile or session ever shows them.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Keep video poster keys apart from media keys and scoped per session

`TranscriptVideoPoster.cacheKey(forMediaKey:)` prefixes the server- and session-scoped `TranscriptMediaImageCacheKey.cacheKey` with `poster|`, so a video's poster frame never collides with an image cached for the same reference or leaks across servers or sessions — including extensionless remote URLs resolved to video by `TranscriptMediaResolvedRemoteView`.

Lives in: `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Cancel the video posters a fling passed

A video poster in the transcript downloads the whole clip to take its frame. It is admitted with `loadsUntilFar`: it loads once it is on screen, as other media do, keeps what it started while it is within two screen heights, and is withdrawn beyond that, which cancels its task. A settled reply hosts its media outside the transcript's scroll view, so its posters follow the whole reply's distance, which `MessageBubbleView` measures and passes through `ResponseSelectionScope.reach`. `TranscriptImageCache` counts the callers waiting for each load and cancels the load once the last of them is cancelled, so a load another row still waits for keeps running, and a poster scrolled back to starts a fresh load. A poster load that finished without a frame is remembered for its key and attach generation, so withdrawing and readmitting the tile never downloads that clip again.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`, `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/ResponseTextSelection.swift`, `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`

## Shrink Markdown web pictures to the column's width

MarkdownUI loads a `![alt](https://…)` picture at full size and keeps up to 100 of them. Six 12-megapixel photos took the app from 50 to 351 MB. `MarkdownWebImage` stands in for both of its image providers. It decodes the picture off the main thread, no wider than the widest reading column at 2x (`maxPixelWidth`), and gives it a scale that keeps its own size in points, so replies lay out as before. The limit is on the width, not the long edge, so a tall screenshot stays readable. An extremely tall picture shrinks further, to what the whole cache may hold (`maxPixelCount`).

These pictures have their own `TranscriptImageCache`, keyed by the URL alone as MarkdownUI's was, and are fetched with MarkdownUI's settings: the shared cookies go along, the server's custom headers do not. So a picture on a legacy WebUI host loads with that host's login, and until it leaves the cache another chat that links the same address shows it too. They load when the reply appears, not once on screen: they have no size until they load, and growing in view would push away the text being read.

Lives in: `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Try a failed picture load again before showing "Media unavailable"

The shared `TranscriptImageCache` tries a load again after about 0.5 s, 2 s and 5 s before it returns nil, but only when the load failed in a way that can pass: a dropped or refused connection, a timeout, a Hermes connection that went stale, or a server error (5xx) from a legacy Hermes WebUI host or a remote URL, such as WebUI's 503 when all its request workers are busy, the burst a long chat makes when it opens. A Hermes host's artifact download reports a 5xx as `BotArtifactFailure.unavailable`, the same error as a 404, so it is final there. A final answer is not tried again: 401 (session missing or expired), 403 (path outside the allowed roots), 404 (file gone), any other 4xx, a load that returns no bytes, and a cancelled load show "Media unavailable" at once. The loaders report why they failed by throwing; `TranscriptImageCache.isTransientLoadFailure` decides. Each delay is spread by up to a quarter either way, so rows that failed together do not retry together. A load made while the chat waits to attach is not retried; the attach generation starts a new load. Video posters are never retried: each try downloads the whole clip. Caches built without `retryDelays` (tests) try once. A remote URL without a file extension is not a picture load and is not retried: `TranscriptMediaResolvedRemoteView` downloads it whole through the data loader to find out whether it is a picture, audio or a video, so a retry could fetch a whole clip again, the cost video posters avoid.

Lives in: `HermesMobile/Features/Chat/TranscriptImageCache.swift`, `HermesMobile/Features/Chat/TranscriptMediaView.swift`
