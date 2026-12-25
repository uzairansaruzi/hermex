# 0111. Performance signposts

Area: performance

## Keep signpost names and metadata free of user data

`PerformanceSignposts.swift` records signpost intervals on the paths users feel most, for Instruments' `os_signpost` instrument under the app's subsystem and category `Performance` (`DEVELOPMENT.md` § Launch arguments and profiling): `Launch`, `Session Open`, `Load Earlier`, `Transcript Apply`, `Markdown Parse`, `Stream Batch Apply`, `Cache Read`, and `Cache Write`. `Stream Batch Apply` covers both a stream's reveal ticks (`forced=0`) and the flushes that skip the tick on completion, cancel, error, interim reply and snapshot (`forced=1`). The signposter is compiled into every build, because Instruments profiles Release builds and an idle signposter costs almost nothing until a recording turns it on. Names are static strings and metadata is integer counts only, marked `.public`; never put prompt or message text, titles, paths, URLs, session IDs, or model names into a name or its metadata, because a trace leaves the device with whoever records it.

Lives in: `HermesMobile/Config/PerformanceSignposts.swift`

## Mark a SwiftUI change with an event, not an interval

`Older Rows Added` and `Streaming Text Shown` are events, sent just before the state change that makes SwiftUI lay out older rows or a reply's newest text. As intervals ended on the next main-queue turn they stopped before that layout in a third or more of the streaming updates measured, and in 1 of 15 chat opens: the run loop can drain the main queue before SwiftUI applies the change, and SwiftUI reports no end of layout. The main thread's samples after the event show the real cost.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/MarkdownRenderer.swift`
