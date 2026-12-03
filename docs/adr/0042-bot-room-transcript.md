# 0042. Bot room transcript

Area: chat-transcript

## Build room transcripts eagerly over a bounded window

Member replies in a bot room are hosted selection documents, and a lazy stack places unbuilt rows from an estimate, so the jump to a search hit missed on a cold open (#553). `BotRoomView` builds its transcript in an eager stack over a bounded window, `BotRoomTranscriptWindow`, which keeps the build to the newest page (`pageSize`, 50 events). `BotRoomTranscriptWindow.start` gives the index of the first shown event in the sequence-sorted `events`; an anchor outside the events (a reconnect restored a trimmed transcript, or the room restarted) falls back to the newest page. Its `keeping` argument widens the window to a search hit that is present, so the hit's row is built by the time the jump runs (#553).

Lives in: `HermesMobile/Features/Bots/BotRoomView.swift`

## Offer member replies in the text-selection menu

A member reply is a hosted selection document whose long-press selects text and outranks the scroll view's context menu, so Reply cannot live in a long-press context menu there as it does on user messages. `ResponseSelectionInput` adds Reply to the selection's edit menu when its `onReply` is set, which keeps long-press → Reply on every room message without chrome under each bubble (#1861).

Lives in: `HermesMobile/Features/Chat/ResponseSelectionInput.swift`
