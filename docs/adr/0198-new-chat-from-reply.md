# 0198. New Chat from Reply

Area: chat-composer

## Put a word joiner after `@` in quoted host references

The host expands `@diff`, `@staged`, `@file:`, `@folder:`, `@git:`, `@url:` and any plugin `@prefix:` anywhere in a prompt, including inside a blockquote, inline code or a fence, and appends what it read to the turn (`agent/context_references.py`). A quoted answer that only mentions `@file:secrets.env` would send that file, and a failed expansion can refuse the whole turn. `prompt.submit` has no parameter that turns this off for an ordinary message. `ComposerQuoteMessageFormatter` puts U+2060 right after the `@`, which the host's patterns don't match and nobody sees. A backslash, backticks or a joiner before the `@` all still expand. The boundary classes are spelled out because ICU's `\w` includes combining marks and Python's does not, so `\w` would miss references the host matches. Every Hermes quote gets this, Quote Reply and Ask Hermex included, because the host expands them all alike. The saved quote keeps its original text, a reference typed by the user still expands, and a legacy webui send is unchanged (#2169).

Lives in: `HermesMobile/Features/Chat/ComposerQuote.swift`

## Give each reply's new chat its own draft slot

A new session's draft is keyed by Profile and folder, so quoting a reply into that slot would replace or join an unrelated unsent New Chat. `ConversationTarget.new` carries a `HermesNewChatSource`, here a `HermesReplySource`: the source conversation's key and the reply's `message_uid`, and drafts under `ChatDraftKey.Context.hermesReply`. The text can't be the identity, because two replies can both say "Done". The row ID can't either: a compaction copies the messages it keeps into new rows, and only `message_uid` stays the same. A row without one falls back to its row ID. The host gives older rows their ID a slice at a time (`_advance_message_uid_backfill`), so a draft saved under the row ID moves to the `message_uid` slot when the reply is opened again. A Bot Chat's source is its root, which is also the key it has after the host replaces it and it becomes an archived session. The first accepted prompt moves the draft to the session's key like any other new session, which frees the slot. The slot also remembers the folder the new chat was in when the user left it, saved with the draft and not in its key, so a chat moved to another folder resumes there (#2169).

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`, `HermesMobile/Features/Hermes/HermesConversation.swift`, `HermesMobile/Persistence/ChatDraftStore.swift`

## Don't reopen a reply's new chat while its first message is sending

The composer stays editable during a send, and a refusal puts the submitted text and quote back in front of anything typed since. That can arrive after the user leaves, so a second composer on the same slot would show only the later text, and its next edit would overwrite the restored part. `beginSourcedSend` marks the submitted slot, and the source reply's action is disabled until `endSourcedSend`, which runs after the result is written, whatever it is. `openReplyChat` checks again after its waits. Both use the key the send started with, because an accepted prompt moves the draft to the session's key, and both the `message_uid` and row ID slots count as the same reply. The mark is kept in memory, so it can't outlive the app. Only one composer can hold the slot, so nothing has to be merged between two. Other chats keep their existing refusal behavior (#2169).

Lives in: `HermesMobile/Persistence/ChatDraftStore.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/ChatView.swift`

## Offer a new chat only from a finished, saved reply

`HermesTranscriptProjection` gives a `replyID` only to an assistant row with no tool calls, no display kind, no interrupted mark and no `finish_reason` that means it was cut short or failed (compared as the host does, trimmed and lowercased), and the row offers the action only as the last reply of its turn. A reply still on screen from the live stream has no saved identity, so the action waits for the history read that follows every turn. Offering it earlier would need a second key and a move between them (#2169).

Lives in: `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`, `HermesMobile/Features/Chat/ChatTranscriptView.swift`

## Delete a reply's unsent chat with its source session

The slot is reachable only from the source reply, so once the host confirms a delete made in Hermex, `discardReplyDrafts` removes the drafts and attachment copies quoted from that session, and `updateDraft` drops later writes to them, such as an upload that finishes afterwards. On iPad the new chat can still be open then, so its hold on those copies is dropped too. A refused or unconfirmed delete keeps them. A session deleted by another client also keeps them: a row missing from a paged, filtered list isn't proof of deletion, and guessing could destroy unsent work. The same holds for a reply removed by a rewind. Those drafts stay until the source, its Profile, connection or server is removed in Hermex (#2169).

Lives in: `HermesMobile/Persistence/ChatDraftStore.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/Settings/ArchivedSessionsViewModel.swift`

## Quote only the reply's visible text

The quote drops what the transcript draws as media, using the same `TranscriptMediaParser` pass and workspace root, because a `MEDIA:` tag or a bare image path is an attachment to the reader. A reply with nothing else offers no new chat (#2169).

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Check the Profile before leaving the source chat

`openReplyChat` reads `profiles.list` first and stays in the source chat when the Profile is gone or the host doesn't answer. While the chat is reattaching the action is disabled, because the answer isn't known yet. Leaving the chat or the app cancels the check, so a slow answer never opens a screen, saves a draft or shows an alert afterwards. Opening New Chat first would leave the quote on a screen that can't connect, next to a Profile picker that could move it to another Profile. A Session's new chat opens in the folder the host reports, or in the listed one while the chat is still attaching; a Bot Chat's uses the Profile's default folder, like any new chat there (#2169).

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`

## Let the latest choice open a chat

New Chat from Reply and a tapped session reference both wait for the host and then open a chat in the same place. Starting either one, or a fork, cancels the other's wait. `openReplyChat` checks again just before it saves the quote, because a chat opened meanwhile cancels the wait only once its transition ends. The host still finishes a fork already sent, but once another choice, leaving the chat, a prompt page change or backgrounding has overtaken it, it neither opens nor reports a failure; a finished one waits in Sessions (#2164, #2169).

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
