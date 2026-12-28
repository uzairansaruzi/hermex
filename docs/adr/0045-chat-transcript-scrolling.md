# 0045. Chat transcript scrolling

Area: chat-transcript

## Preserve the reader's offset with ChatScrollPositionController

`ChatScrollPositionController` keeps the reader's exact vertical position through layout changes SwiftUI would otherwise move them for. It snapshots the UIKit scroll geometry, then corrects during the following layout passes for a bounded window, deliberately without animation, since it preserves a position rather than navigating to one. **Prepend:** older rows go above the reader and the offset shifts by the net content-height growth; `ScrollViewProxy.scrollTo(_:anchor:)` can only align a row to a coarse anchor, which loses the gap the Load Older button occupied and causes a visible hop. **Hold:** a disclosure toggle resizes a row below the reader and the offset must not move; SwiftUI can re-apply a default anchor on that size change (seen at the exact top after a status-bar scroll), which shows as an offset change in the same run-loop turn as a size change and is put back, while any other offset change (VoiceOver, a hardware keyboard, a follow scroll) is deliberate and releases the hold. **Reflow:** a column-width or text-size change rewraps every row and the raw offset lands on another passage (#1414); rows, and the plan and compression card between them, report frames through `rowFrameChanged` under the layout they were measured in, the first frame of a new layout captures the reader's place from the old frames, and the anchor row's new frames restore it; a reader at the top stays at the top through any change in the bars' insets and is undone like a hold with its resync (#1528), a reader following the live edge is left alone, as is a prepend or hold already in flight, and otherwise it ends like a hold without the resync. **Handoff:** after a size-class change rebuilt the transcript (`ChatContinuity`), the new controller keeps the old one's reading place as a reflow does and undoes the bottom anchor SwiftUI opens a new transcript at. Any user movement releases the hold.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Draw the newest rows first

A row in the transcript's eager `VStack` costs time even off screen. Opening a chat drew its newest 100 messages, which took up to 2.3 s when they held a lot of code on the iPhone 17e simulator, and each streamed update passed over all of them again. `TranscriptWindow` opens a chat with its newest 20 rows drawn. `EarlierRows` adds two at a time as the reader nears the first one: within six screens of it at rest, within two while the chat moves. A row stays once it is drawn. A row that shows nothing, such as a tool step in a folded turn, isn't counted. It also stays out of the stack, which would otherwise add its spacing around the empty row: 10 pt for every step a folded turn hid (#2109).

Rows that aren't drawn are still loaded, so Find searches them. Before the chat scrolls to a match, `reveal` draws it with 20 rows above it, so the match can sit part-way down the screen. A history page opened from Jump to Prompt draws all its rows.

The window belongs to `TranscriptReader`, so it survives a size-class rebuild and starts over when the chat is opened again. It remembers its first row by render ID: older history that arrives above that row waits until the reader gets there, and when the ID is gone after a rebuild of the history, the newest 20 rows show.

A status-bar tap scrolls to the top without a scroll phase, and rows added on the way left the reader short of it. `EarlierRows` therefore adds nothing while `isScrollAnimating`. Once that scroll reaches the top it holds the reader there and draws every row at once.

After a `scrollTo`, SwiftUI sets the offset again in a later turn. When rows were added in the same update as the scroll, it still used the heights from before them: a chat opened 146 to 237 points above its end and stopped following, and a Find match landed a turn too low. `willScroll` marks each scroll the chat asks for, and `EarlierRows` skips its next five steps, about 80 ms.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`, `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Follow the reader's row while rows are added above it

SwiftUI reports the rows' new places about 5 ms before it resizes the scroll view, and a frame can be shown in between. Moving the offset at the first of the two showed one wrong frame, so `ChatScrollPositionController` measures how far the first visible row moved and applies it when `contentSize` changes.

While a finger or momentum moves the chat, that distance is added to the current offset, which keeps the momentum. At rest `holdReadingRow` arms the hold a disclosure uses and moves its target along with the row, because SwiftUI puts its opening bottom anchor back on a size change until a finger has scrolled the chat, for example after a size-class rebuild. A reader who follows the live edge needs neither. No rows are added while another hold keeps the offset fixed.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Identify tool rows by the ID that Show in Chat scrolls to

When a `ForEach` has string IDs, `scrollTo` with a string searches only those and skips an `.id` set on the row itself (measured on iOS 27.3). Tool rows had both, so Show in Chat did nothing for a file written by a tool once #1967 put all of a group's calls in one `ForEach`. `ToolActivityGroupView` now uses the scroll target as the `ForEach` ID.

A call in a message that isn't drawn has no row to scroll to, so `showChatOutput` reveals its message first.

Lives in: `HermesMobile/Features/Chat/ToolActivityGroupView.swift`, `HermesMobile/Features/Chat/ChatView.swift`

## Keep a search reader in place when a reply lands

After a fold, SwiftUI can reapply the initial bottom anchor when the message count changes, even after the reader has scrolled away from a selected match. While that selection is active the transcript uses the same brief offset hold as a disclosure. Selecting a different match releases the hold. Each match is a message, and a long message uses the first highlighted glyph to place the matching passage in view.

The live chat and each open history page own separate instances of `TranscriptReader`. A fold restores a selected match until the reader scrolls. After that it restores their reading position, including in earlier messages. A history page cannot replace the live chat's scroll position or disclosure choices.

An expanded long prompt is a disclosure choice keyed by its row, so a prompt the reader opened or a search hit revealed stays open across a fold and when the row scrolls back into view. Bot rooms keep their own choices in their room's `TranscriptReader`. The choices live in memory only.

## Hold prepend compensation for a bounded window

Text and attachment layout can settle over several run-loop passes after older rows are prepended. `ChatScrollPositionController.restoreAfterPrepend` keeps applying the same net-height correction for a short bounded window (`beginPreservation(mode: .prepend, window: 1)`) rather than once, then releases ownership back to normal scrolling.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Capture the reader's place just before rows arrive above them unasked

Prepend compensation adds the height growth to the offset it captured, and a finger or momentum overrides it. Load earlier is a tap, so it captures before the read starts. The rest of a chat's newest page (ADR 0046) loads while the reader may be scrolling, so `ChatScrollPositionController.captureAtRest` waits until the transcript is still and captures right before those rows go in. Capturing when the read starts, as Load earlier does, made a reader who scrolled meanwhile jump to older messages.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`, `HermesMobile/Features/Chat/ChatView.swift`

## Keep the live edge steady as a reply starts and ends

Automatic follow and SwiftUI's size-change anchor both target the bottom of the transcript. The last user message can sit above a working row or queued messages. Scrolling to that message while SwiftUI follows the bottom moves the viewport twice. Only an explicit jump to the latest content can animate.

The working row uses part of the space already reserved above the composer. When it disappears, the bottom anchor takes back that space so the final reply stays in place. Taller accessibility text can still expand the row.

On reflow or handoff, the first measured row can be below the reading line. In that gap we preserve the offset relative to the top inset. Only a reader already at the top gets a top resync.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`, `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Resync SwiftUI with its own scroll after reverting its offset

When a hold has to undo an offset SwiftUI applied, SwiftUI's own notion of the offset is stale, and lazy rows it believes are off-screen stop hit-testing until a scroll SwiftUI performed itself resyncs it. `ChatScrollPositionController` sets `didRevertSwiftUIOffset` in that case, and `resyncAfterHold` is that scroll.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Resync SwiftUI only when a hold sits at the transcript top

The resync is a SwiftUI scroll to the transcript's top, so it only describes the held position when that position is the top. SwiftUI's anchor re-application has only been seen there (after a status-bar scroll). `ChatScrollPositionController.shouldResync` requests it only at the top; anywhere else the controller leaves SwiftUI alone rather than make the reader hop.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Release the disclosure pin on content-size quiet, not a fixed window

The offset pin a disclosure toggle arms releases once the content size has been quiet for `ChatScrollPolicy.disclosureHoldQuietPeriod` (0.3 s). Lazy rows can keep laying out well past the animation, and SwiftUI re-applies the bottom anchor on each of those size changes after a status-bar scroll, so a fixed window is not enough. `disclosureHoldMaximum` (2 s) caps the hold for transcripts that never go quiet.

Lives in: `HermesMobile/Features/Chat/ChatScrollPolicy.swift`

## Wait for momentum before treating a drag release as final

Finger-lift velocity is not a reliable signal: a gentle fling can report zero and still decelerate. `ChatScrollPolicy.dragSettleDelay` (0.16 s) is how long a finished drag waits for momentum to announce itself before the release position is treated as final.

Lives in: `HermesMobile/Features/Chat/ChatScrollPolicy.swift`

## Judge a drag's follow opt-out at finger lift

`ChatScrollObserver`'s coordinator records whether the reader was at the bottom when the finger lifted, before waiting `dragSettleDelay` for momentum. Streaming growth during that momentum-detection window must not turn a release at the live edge into an opt-out from follow.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Re-pin to the bottom without animation after a transcript relayout

`ChatViewModel.transcriptRelayoutScrollToken` is bumped whenever something re-lays out the transcript under the reader without adding a message: the server transcript replacing the lighter cache-first render of a cold open (#289), or the skill catalog turning sent `/slug` text into chips. The richer server content (tool-call and reasoning cards, content parts) is taller than the cached render, so `ChatViewModel.loadMessages` bumps the token once the reconcile lands, and the view puts a reader who was pinned to the bottom back there without animation; an animated re-pin shows the height growth as a visible scroll jump.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`
