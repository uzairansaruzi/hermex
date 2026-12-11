# 0183. Chat VoiceOver

Area: chat-transcript

## Mark each turn with one invisible heading element

VoiceOver's Headings rotor jumps between turns (#1530). Every turn gets one heading: "You" before a prompt and the Bot's name (or "Assistant") before the first reply row that shows a bubble or activity. Later rows in the same reply get no heading, so the rotor goes from turn to turn instead of from one tool row to the next. `TranscriptTurnHeadings` picks the rows; it sits in `TranscriptStructureMemo`, so nothing is computed while scrolling.

The heading is a separate 1 pt overlay element, not a trait on the row. A reply's first row can be the UIKit-hosted Markdown view or a tool group, and both contain several elements. Putting `.isHeader` on them would make every child a heading, and giving them a combined label would hide their links and code blocks from VoiceOver. The block is an `.accessibilityElement(children: .contain)` container, and the heading's `accessibilitySortPriority(1)` makes VoiceOver read it first. An overlay does not change layout, so nothing moves on screen.

Lives in: `HermesMobile/Features/Chat/TranscriptTurnFolding.swift`, `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Read the reply once, when its run ends while watched

When VoiceOver is running, `ChatView` reads the reply aloud when a run completes. It hooks into `handleRunEnd` instead of streaming, so it never reads tokens one by one. It reads only when the run ended while the chat was watching (`ChatRunEnding.endedWhileWatching`). History loaded on open, reattach or reconnect is never read. The chat must also be on screen in the active scene, and a stream ID is read at most once. The announcement is `.low` priority, so it waits for VoiceOver to finish what it is saying. The text is the final reply's row, cleaned up by `SpeechTextNormalizer`. On Hermes, that row still holds the whole live turn (interim text and the final answer) until the history refresh splits it.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`
