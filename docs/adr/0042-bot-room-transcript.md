# 0042. Bot room transcript

Area: chat-transcript

## Build room transcripts eagerly over a bounded window

Member replies in a bot room are hosted selection documents, and a lazy stack places unbuilt rows from an estimate, so the jump to a search hit missed on a cold open (#553). `BotRoomView` builds its transcript in an eager stack over a bounded window, `BotRoomTranscriptWindow`, which keeps the build to the newest page (`pageSize`, 50 events). `BotRoomTranscriptWindow.start` gives the index of the first shown event in the sequence-sorted `events`; an anchor outside the events (a reconnect restored a trimmed transcript, or the room restarted) falls back to the newest page. While the reader follows the bottom, each new event re-anchors the window on the newest page, so a long live visit does not grow the eager stack; scrolling back, loading earlier, or opening a search hit leaves the anchor where it is. Its `keeping` argument widens the window to a search hit that is present, so the hit's row is built by the time the jump runs (#553).

Lives in: `HermesMobile/Features/Bots/BotRoomView.swift`

## Offer member replies in the text-selection menu

A member reply is a hosted selection document, and the scroll view's long-press context menu would outrank its text selection, so the bubble carries no context menu and Reply cannot live there as it does on user messages. `ResponseSelectionInput` always registers Reply in the selection's edit menu and shows it only when `onReply` is set, which keeps long-press → Reply on every room message without chrome under each bubble. A message with no selectable text reaches the same Reply and Copy through a long-press menu on the sender name (#1861). Messages carry no visible action buttons, since a Reply and Copy pair on every message crowded the room. Swiping any message right past a threshold starts a reply, a vertical-dominant drag stays a scroll, and VoiceOver gets the same Reply as a named action when replying is allowed. The swipe is a UIKit pan so it can skip touches inside a horizontally scrollable code block, table or formula and inside an active text selection, and so iOS 26's full-width back gesture waits for it on messages while empty transcript space still goes back. The quoted line in the editor reads as plain text even when the original reply contains Markdown.

Lives in: `HermesMobile/Features/Chat/ResponseSelectionInput.swift`, `HermesMobile/Features/Bots/BotRoomView.swift`

## Let the inbox own the selected room

Folding a Duo can leave the old room view on screen while its replacement appears. `BotInbox` keeps one reader for the selected room and connection. A view may attach only when the previous owner has released the reader. A late disappearance cannot close the replacement's connection. The reader retains the draft, caret, focus, reply target and uncertain send during that handoff. Only the newest visible editor can update the caret. `ContentView` tells the selected room reader when the home layout is about to change, so the outgoing editor's focus loss cannot overwrite the saved caret. The split layout sometimes creates and removes a second editor during the transition. The remaining editor regains ownership so edits made after unfolding carry back to compact width. A change of room or connection retires the reader. The room's transcript state hands the reading place from the outgoing scroll view to its replacement, so folding keeps a scrolled-up position.

The reader also keeps the visible page range and follow state, so a fold reopens the room on the same page. A smaller viewport follows new content only if the reader was already following. The scroll container height already accounts for the composer and keyboard.

Lives in: `HermesMobile/ContentView.swift`, `HermesMobile/Features/Bots/BotInbox.swift`, `HermesMobile/Features/Bots/BotRoomReader.swift`, `HermesMobile/Features/Bots/BotRoomView.swift`

## Keep unsent room replies while switching conversations

Leaving a room closes the reader. The inbox keeps the draft text, reply target, any address inserted by Reply, and any unconfirmed send in memory. A new reader resumes the text for the same server, connection and room. The reply target, inserted address and unconfirmed send resume only for the same authority epoch. When the authority moves, whether the inbox sees it, a reopened reader does, or an open room's live state does, only the text is kept, without the address Reply inserted. Each send records the authority epoch it was written under, so a late uncertain outcome from an earlier epoch is dropped too. A room that another Hermes manages keeps the text the same way, so it is there if the room becomes writable again. Room drafts are pruned only after a complete room list. A partial list or an unavailable room driver leaves them in place. Removing the room or changing the connection identity drops this state. The inbox shows a Draft or Outcome Uncertain label and keeps the text private. Text shared during an unconfirmed send waits separately in memory. Retry resubmits only the original text. Confirmation makes the shared text available in the next draft.

Closing a reader can interrupt a dispatched write. Capture the draft after closing so that a new reader can offer Retry with the original event and thread IDs. Opening the room only reads. An automatically inserted address by itself leaves Send disabled.

The compact room editor can expand in place. Browsing the roster leaves the draft untouched until a member is picked. It shares the chat editor’s selection and expansion control. A completed room handle uses the member’s avatar but retains the typed handle as its label and source. The member’s Profile name can differ from its room handle. Only the handle routes a room message.

Lives in: `HermesMobile/Features/Bots/BotInbox.swift`, `HermesMobile/Features/Bots/BotRoomReader.swift`, `HermesMobile/Features/Bots/BotRoomComposerView.swift`, `HermesMobile/Features/Chat/ComposerChipToken.swift`
