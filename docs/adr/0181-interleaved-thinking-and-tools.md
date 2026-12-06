# 0181. Interleaved thinking and tools

Area: chat-streaming

## Record activity boundaries without replacing the stream

For #1532, `ChatViewModel.liveActivitySegments` records reasoning UTF-8 byte ranges and tool-call index ranges over the existing `liveReasoningText` and `liveToolCalls`. A new tool start drains pending reasoning before recording its boundary; completions update the original call in place. Replay checks run before recording a boundary. UTF-8 offsets preserve combining-character chunks without rescanning accumulated reasoning into character counts. Segment IDs survive snapshot restoration and archival.

The transcript renders these runs in order, using the existing Thinking and tool disclosure views. Only a trailing reasoning run receives the live stream ID. All prior reasoning runs read as settled Thought cards. No extra streaming assistant rows, timers, animations, dependencies, or wire fields are introduced. Hidden, Collapsed, Expanded, VoiceOver traversal and Reduce Motion retain their existing controls, with cards in source order.

The view model computes archived `TranscriptActivity` lists by anchor when transcript structure changes. Group `activityOrder` keys are positions, not row IDs or timestamps. Ordered reasoning groups bypass legacy same-text deduplication because equal text in distinct rounds is legitimate. Live segment boundaries and archived lists are Equatable row inputs scoped to the activity anchor. Text-only ticks retain the one-row patch path. Activity anchors also remain foldable between stream completion and the durable history refresh.

## Project Hermes history by assistant round, keeping the next text anchor

`HermesTranscriptProjection` flushes each assistant round's reasoning and tool results separately, while attaching all pending rounds to the next text-bearing row. IDs retain `row-<start>` prefixes. Trailing rounds remain eligible for #1531's running reply anchor; `anchorTrailingCards` preserves their order keys. The running-turn rebuild flag, turn-end refresh guards, sequence deduplication and receipt-independent refresh after a rebuilt steered turn are unchanged.

Legacy WebUI gets interleaved live runs and snapshot restoration, but retains its existing merged durable history: its stored representation does not provide this round chronology. Bot rooms are unchanged.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `ChatTranscriptView.swift`, `HermesTranscriptHistory.swift`, `HermesChatTurnCoordinator.swift`, and `HermesMobile/Models/ToolCall.swift`.
