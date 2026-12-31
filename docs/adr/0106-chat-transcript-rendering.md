# 0106. Chat transcript rendering

Area: performance

## Pass stable inputs to non-streaming transcript rows

`ChatTranscriptView` scopes streaming state to the reply or activity anchor that displays it. Other rows receive empty or nil values so their inputs stay stable between ticks.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Reuse unchanged rows and refresh their actions

SwiftUI sometimes reran every row without consulting `.equatable()` ([#1516](https://github.com/uzairansaruzi/hermex/issues/1516)). `TranscriptRowStore` compares each row's display values with the previous pass and reuses the same reference when they match. The position is a lookup hint. The comparison includes the render ID and loaded index, and SwiftUI still identifies rows by render ID.

`TranscriptRows` owns the store in a child view because the callbacks capture the parent transcript (see [ADR 0115](0115-stable-environment-actions.md)). Rows share a reference to the latest callbacks. A tap or media request looks up its handler when it fires. A change of media namespace or audio source identity starts a new set of actions so an older request retains its original scope. The row still derives the action context in its body, where it observes changes to the set of Hermes messages that can rewind.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Read the streaming scroll trigger in a leaf view

`ChatTranscriptView` reads the stream's coalesced scroll trigger only in `StreamingFollowTrigger`, which runs `onFire` each time it bumps. The trigger bumps once per drain tick while a reply streams and feeds only this scroll. Reading it in a leaf keeps each bump from re-running the chat screen's content (transcript derivations, every row's equality check, the composer) just to scroll.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Load transcript media only once it is on screen

The transcript is an eager stack, so every row mounts when a chat opens. `LoadsOnceVisibleModifier` calls `admit` with `id` the first time a media leaf is on screen, so opening a chat loads only the media the user can see; the leaf keeps the admitted id in its own `@State` and keys its load `.task` by it. Admission latches per `id`: scrolling away never withdraws it, so a load in flight keeps running, and a new `id` waits until the leaf is on screen again. Video posters are the exception: they use `LoadsUntilFarModifier`, which withdraws admission once the poster is more than two screens away, because each poster downloads a whole clip (ADR 0121).

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Keep delegated-work observation in its leaf

`HermesDelegatedWorkInlineView`, a bounded preview at the live end of the transcript, observes the roster itself, so tool updates stay in this leaf and the transcript only observes whether any workers are active. It is equal by `work`, which `onOpen` opens, so a stream tick above it skips its body. `HermesDelegatedWork` stores the count of every live worker, the omitted included, apart from `workers`, whose rows change with each tool a worker calls, so a toolbar reading it redraws only when the count does. `HermesWorkerCheckouts` publishes `checkouts` only when the list differs, for the row the transcript shows once no worker is live.

Lives in: `HermesMobile/Features/Chat/HermesDelegatedWorkView.swift`, `HermesMobile/Features/Chat/HermesDelegatedWork.swift`

## Tick the run-status pill inside a label-only TimelineView

`ChatActiveRunStatusView`, the run-status pill above the composer shown while the transcript is scrolled away from its bottom, never animates: a static dot marks it. An active run's elapsed time ticks once a second inside a `TimelineView` that wraps only the label, so the tick re-renders nothing else and stops when the pill hides.

Lives in: `HermesMobile/Features/Chat/ChatActiveRunStatusView.swift`

## Use overlay edge fades, not masks, in the scrolling transcript

`HorizontalOverflowFadeStyle` has two styles. The alpha mask fades the content itself, so any surface behind it (glass) shows through, but it costs an offscreen pass, so it is kept to fixed chrome. The overlay draws a gradient from clear to the host's background colour over the edge with no offscreen pass, so it suits views in a scrolling transcript.

Lives in: `HermesMobile/Features/Chat/HorizontalOverflowEdgeFades.swift`

## Own a diff's viewport width in its scroll body

`DiffCodeBlockScrollBody`, the horizontal-scroll layout of a settled diff, owns the viewport width so the post-layout width write re-renders only this view, not `ChatCodeBlock`, which would re-parse the diff.

Lives in: `HermesMobile/Features/Chat/MarkdownDiffCodeBlock.swift`
