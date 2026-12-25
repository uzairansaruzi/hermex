# 0046. Hermes transcript history and rewind

Area: chat-transcript

## Join transcript pages by position, not id

`HermesTranscriptHistory` holds a Hermes session's settled history as its REST transcript pages bring it (#1047): display rows in the host's order, newest rows first, older pages put in front. A row's `id` is the host's `messages.id` and names the row on every page, but ids do not follow display order (a compaction re-inserts the session's first rows under new ids), so pages join by position and repeat rows drop by id. `offset` counts display rows back from the newest, so rows the host saved since the newest rows were taken shift every older page: the chat takes the newest rows again, or counts them while a turn runs, before it pages back. `HermesNewestCoverage`, the part of the transcript a newest read covered (#1054), is every row once the read reached the first, else its rows oldest first plus every row the host shows after them; it too is placed by position, never by an id range, and a row the offline cache holds there that the read lacks was cut on the host by a rewind or an undo.

Lives in: `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`

## Open a settled chat on its newest rows, then complete the page

A chat used to show nothing until its newest 100 rows arrived, tool output included. A settled chat that holds no rows yet now reads its newest 20 (`HermesREST.firstTranscriptLimit`) and shows them, then `ChatViewModel.loadRestOfNewestPage` reads the other 80. The chat, its offline copy and a search opened from a result still get the same 100 rows; only the wait changes. When the 20 hold no prompt, the other 80 are read before anything shows, because Undo on a canonical host rewinds the last prompt held and a long turn should not open without its question. A host notice is not a prompt, whether the host hides the row or types it (`model_switch`): it saves its `[System: …]` notices as `user` rows and doesn't count them as turns. A steer is one, as it is for the host's own `/undo`.

A running or failed turn still reads full pages. Its in-flight reply is laid after the turn's saved rows and compared with them, so a short read could show part of the turn twice. A read with rows already held does too, so it can reach them.

The second read can be cut short: a reattach makes its reply stale while the 20 rows stay, and a window resize replaces the view whose task runs it. The chat then still awaits the rest, and `ChatViewModel.restOfNewestPageRequest` changes, which starts the read again in whichever view shows the chat. It changes once more when a "Load older messages" read was running, since that one holds the new read back until it ends. Until the page is complete, a row the chat does not hold can be older than the ones it does, so the prompt of a turn another client starts is looked for only after the newest row held.

A short read is not the start of the chat. `HermesTranscriptHistory.isPartial` says so, and the read that completes the page widens `HermesNewestCoverage` to all of it. Otherwise the offline cache would keep rows the host cut there.

A chat with an offline copy keeps its saved rows above the first new one, and the host's rows replace them when the page is complete. The history does not hold those rows, so they offer no Edit or Regenerate until then.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Read only a finished turn's rows when they follow the rows held

Every turn's end re-read the newest 100 rows, tool output included, so that the reply took its saved id. A `complete` receipt (`message.complete`'s `persisted_turn`) names every row the turn saved in `row_ids`, so `HermesChatTurnCoordinator.settledRows` reads that many and one more. When the first of them is the last row held, unchanged, and the rest are exactly those ids, they go after the rows held. Otherwise it reads the newest rows as before: a compaction gives every row a new id, and an undo, a model switch or a row another client saved changes which one comes before the turn.

That check can't see a change further up, so a turn's end goes straight to the newest rows when:

- the rows held were last read on an earlier connection, or an earlier turn since was not read
- the newest page is still loading, an edit cut rows, or a rebuild laid out the running turn
- a row held is a queued prompt (`display_metadata._queued_prompt`): a dashboard saves the prompt when it accepts it, then hides that row and saves another when the turn starts, so the chat would show both

The rows held go through `mergeNewest` with the new ones, so `HermesNewestCoverage` still spans all of them for the offline copy.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`

## Keep Jump to Prompt outside the live history

Both the pinned dashboard and gateway Webapp serve `timeline` and `messages/around` ([#1742](https://github.com/uzairansaruzi/hermex/issues/1742)). The pin's `persistence/sqlite/conversation/_store/timeline.py` can keep a prompt's original row as its cursor while returning the current copy's `row_id` after compaction. Follow `next_cursor` verbatim.

A page can end before the answer to its last prompt. Continue uses the display offset from `messages/around` with `messages?order=oldest&include_compacted=true`. Both reads include the same lineage. Check the last displayed row’s ID before dropping the overlap. If a rewind or compaction moved the boundary, leave the current page in place. Carry the final assistant’s tool declarations so a result on the next page retains its arguments.

Oldest-first reads on the pinned host omit the total and any indication of more rows. The total from the initial jump can go stale while a turn streams. Read one overlap, up to 120 new rows and one extra row. Offer Continue only when that extra row is present. If the host now returns only the overlap, keep the current page and remove Continue.

Resolve an already displayed prompt to its current render ID just before scrolling, since a prepend shifts the indices. Otherwise render one independent page of up to 120 rows. Adding it to the newest rows would count the gap incorrectly in `nextOffset` and could make a later cache write or rewind treat those rows as contiguous. A send, leaving the chat or Back to Latest invalidates pending reads even if the connection stays up. A changed attach or stored key invalidates the page too.

Lives in: `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`, `HermesMobileTests/Fixtures/HermesAgent/prompt-jump.json`

## Search older messages without growing the live transcript

A search can cross hundreds of rows before its first match. Rendering each page as a prepend makes the phone lay out every intervening message. `ChatFind` scans one page at a time on request, keeps excerpts and row IDs, and stops on a matching page or at the start. A search opened from a server excerpt keeps looking for that passage.

The host accepts only human prompts as anchors for `messages/around`. A search hit can also be a reply, so the independent reader starts a latest-first read near the saved offset. If new messages pushed the row out of that window, it reads older overlapping pages until it finds the exact row ID, reaches the beginning or sees a repeated boundary. It keeps the whole matching page so tool results retain the declarations that came with them.

Continue locates the last displayed row again, drops the overlap and carries the last tool declarations into the next page. A missing ID leaves the current page in place. Closing search or changing the query cancels the pending selection.

## Restart history from the newest page after a compaction

`/compress` and `/compact` (#1050) send `session.compress` on the runtime once, with the Profile and any `focus`; a busy host refuses it (4009), and a rotated stored key in the reply's `info` is adopted first. Once the host removed rows, `HermesChatTurnCoordinator` starts the history again from the newest page, since the compaction archived or re-numbered every row held, and that page replaces the transcript, compaction card included; Load earlier reaches the rest. After a lost or unreadable answer, merging the newest page into the rows held could show turns twice, so `forgetHistoryUntilRebuild` resets the history and sets `needsRebuild`: the next attach, whether the recovery reattaches now or the chat already left, reads the newest page and rebuilds the transcript from it.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Re-read newest rows after a rebuilt running turn ends

`HermesChatTurnCoordinator` sets `rebuiltRunningTurn` when a rebuild lays out a running turn's saved rows with its cards anchored to its live reply (#1531). Until a turn's end re-reads the newest rows, each turn end does so even without a full receipt (`message.complete`'s `persisted_turn`), because a steered turn never gets one.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Resend a lost canonical undo unchanged

A canonical host has no `session.undo`, so `HermesChatTurnCoordinator.undo` rewinds the last saved prompt the history holds (#1603). An undo whose answer was lost (`engine.unansweredOperation`) is sent again as it was: the history read since may already lack its exchange, and a target derived from it would undo another.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Cancel the turn-end history refresh before re-reading after a rollback

`HermesChatTurnCoordinator.restoreCheckpoint` cancels `historyRefresh` before re-reading the newest rows after a whole-tree `/rollback` restore that removed history (#1728). A turn-end refresh still reading would bring back the rows the host just rewound.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Strip the host context footer before the mention note

The host appends its context footer after the trailing mention note in a prompt. `HermesChatTurnCoordinator.displayed(_:)` therefore strips the footer first (`MessageAttachment.hermesReferences`), then the note (`BotMentions.displayText`).

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## Rewind only Hermes prompts the host can cut and resend whole

`ChatViewModel.isHermesRewindable` allows a cut and resend only at a prompt that has the host's `rowID`, that compaction has not archived (the host cuts only in its live history), and that has no attachments, which a text-only resend would drop.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Keep an unsent Hermes edit when the cut lands but the send fails

`ChatViewModel.rewindHermesTranscript` cuts a Hermes session's transcript before the saved prompt `rowID` and sends the text in its place, once. Once the host takes it, the prompt shows where the cut was, the rows and cards it replaced go, and the turn streams after it; the turn's end re-reads the newest rows. With `retrying` (Retry on a failed last turn), a prompt the chat showed that is still unsaved as the last one is cut as its row, and a 4018 hides Retry. It returns why it failed, with nothing cut, or nil; on a canonical host the cut can go through while the send doesn't (#1341, decision 5), so the rows go, the text waits in `unsentHermesEdit` for the composer, and the reason says so.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Show a failed turn's saved reason above its notice

A `failed_turn` row's `content` is a generic notice ("This turn did not complete. Some actions may already have run…" or "Your request was not processed…"); the reason lives in `display_metadata.error`, with the structured `error_surface` beside it (`_failed_turn_display_metadata` in hermes-agent's `agent/conversation_loop.py`). Like Hermes Desktop's `failedTurnError` and `parseErrorSurface` (`apps/desktop/src/lib/chat-messages/hydration.ts`, `apps/desktop/src/lib/error-surface.ts`), `ChatMessage.failedTurnErrorText` trusts the reason only when `error_surface` is an object whose `layer` is one Desktop knows. It leads with the surface `message`, since `error` can be as bare as "HTTP 402", then adds `error` when it differs. The reason sits above the notice instead of replacing it, because the notice is the only place that says whether actions already ran. Rows without valid metadata, including older hosts, show the notice alone.

`MessageBubbleView` draws the reason as verbatim text, outside Markdown and transcript media parsing, so a provider error that echoes a `MEDIA:` line or a URL never loads anything. Copy, Quote Reply, Listen and Find in Chat read `assistantDisplayText`, the reason and notice together, so session search, which indexes only `content`, still finds the row it opens (#1966, #1970).

Lives in: `HermesMobile/Models/ChatMessage.swift`, `HermesMobile/Features/Chat/MessageBubbleView.swift`, `HermesMobile/Features/Chat/ChatFind.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
