# 0183. Chat VoiceOver

Area: chat-transcript

## Mark each turn with one invisible heading element

VoiceOver's Headings rotor jumps between turns (#1530). Every turn gets one heading: "You" before a prompt and the Bot's name (or "Assistant") before the first reply row that shows a bubble or activity. Later rows in the same reply get no heading, so the rotor goes from turn to turn instead of from one tool row to the next. `TranscriptTurnHeadings` picks the rows; it sits in `TranscriptStructureMemo`, so nothing is computed while scrolling.

The heading is a separate 1 pt overlay element, not a trait on the row. A reply's first row can be the UIKit-hosted Markdown view or a tool group, and both contain several elements. Putting `.isHeader` on them would make every child a heading, and giving them a combined label would hide their links and code blocks from VoiceOver. The block is an `.accessibilityElement(children: .contain)` container, and the heading's `accessibilitySortPriority(1)` makes VoiceOver read it first. An overlay does not change layout, so nothing moves on screen.

Lives in: `HermesMobile/Features/Chat/TranscriptTurnFolding.swift`, `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Read only replies to runs watched until they finish

When VoiceOver is running, a reply is read aloud only if the chat was on screen in the active scene from the moment it saw the run running until the run's completion arrived live. A run already running when the chat opens counts: someone who opens a chat mid-reply and waits there is waiting for that reply. Leaving the chat or deactivating the scene (backgrounding or locking) forgets every watched run; coming back to the chat or the app watches a run that is still going once the stream has reattached. So a completion found on reattach, after a foreground replay, or in frames buffered while away is never read. `ChatView` keeps the watched run IDs and checks VoiceOver, visibility and scene state again just before posting.

The view model captures the run's ID and reply text in its completion callback (`ChatViewModel.completedReply`), before a queued next turn can start in the same handler. The text comes from the message that streamed during the run, not from a later lookup of the transcript's last reply, so a run with no text reads nothing. Each completion is read once, at `.low` priority, so VoiceOver finishes what it is saying first, and nothing is read per token. The streamed message holds the whole live turn (interim text and the final answer). A reply is captured only when its `message.complete` arrived live (`HermesChatTurnCoordinator.completionArrivedLive`); frames replayed on attach or reconnect apply as not live, so a run that finished before the chat opened is never read even though the coordinator keeps it active until the snapshot. Auto-read is Hermes only: on legacy webui, SSE `done` swaps the streamed row for the saved transcript before the reply can be captured, and legacy gets fixes, not features.

Once Read replies aloud takes the first live delta, suppress the completion announcement for that run. A second reading would repeat the reply or undo the user's Stop, even if the queue had already drained before completion. A later run that delivers its text only at completion still gets its own announcement while earlier audio plays.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
