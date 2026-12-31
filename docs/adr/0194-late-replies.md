# 0194. Late replies to expired requests

Area: chat-composer

## Answer an expired request with a new message, never with a decision

Hermes closes a request when its wait ends, so a late answer has nowhere to go. Answer and
Ask Again prepare an ordinary message in the same conversation (`ChatFollowUp`), and nothing
is sent until the user taps Send. Ask Again asks Hermes for a new approval request, so the
usual card still decides. Its message names no command: the expired one can carry a
sensitive payload.

Lives in: `HermesMobile/Models/ClarifyResult.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Offer a late reply only on the host's word that the wait timed out

For questions the proof is the saved result: `outcome` `timed_out` and `status`
`unanswered` (or a legacy result's own timeout marker). Any other or unknown status still
reads as "No answer" in the history but offers nothing. Only the newest `clarify` call
counts, so one that is running, submitted, cancelled or unreadable closes an older batch.

For approvals the proof is a `request.cancel` with reason `timeout` for the card that was on
screen (`BotRequestWithdrawal`). At 1.0.0 a host that relays chats to the gateway (the
default) sends `approval.settled` instead, with no reason
(`gateway/session_pending_controls.py`), and Ask Again never shows there. The phone's clock, a
vanished card and a saved tool result do not say which approval expired, so none of them
stands in for the reason. The prompts loaded at that moment are kept as the offer's mark
(`expiredApproval`), so a prompt from another device closes it even before Ask Again is tapped.
The timeout note stays through a disconnect, because the host does not send that cancel again. It
leaves together with its offer (`ChatViewModel.requestWithdrawal`), so it never sits under a
conversation that has moved on.

Lives in: `HermesMobile/Models/ClarifyResult.swift`, `HermesMobile/Features/Bots/BotPendingRequest.swift`

## Retire a missed question by reading the conversation

`MissedQuestions.open` derives what is left from the prompts after the batch, including queued
ones. The first question a line repeats is the one it answers: the prepared message starts with
it, so a response that mentions another question leaves that one open, and "Which Region?" does
not answer "Region?". Lines are read apart because the host joins queued prompts and steers into
one message. A batch that asks the same text twice numbers the copies, “Region? (2)”, because the
plain text could not say which one was answered. A result that ends the saved history has no
message to anchor to, so the prompts after it are found by row ID. A live batch sits under its
turn's reply, so prompts already sent when it was asked are left out. A prompt that repeats no
question means the user moved on, which retires the batch, and so does rewriting the question out
of the message. No record is kept on the phone, so a relaunch, a reconnect and another device all
agree.

Lives in: `HermesMobile/Models/ClarifyResult.swift`

## Check the follow-up again just before it is written

Each tap carries the ID of the follow-up it was made on (none for an ordinary draft), and
`sendDraftMessage` drops it when the composer has moved on. Otherwise a second tap would send the
draft that came back after the first. A second tap can also land on the button drawn for that
draft, which is live again within one frame, so Send and Stop ignore taps for 600 ms after a
follow-up closes (`mayBeSecondTapOnFollowUp`). `sendFollowUp` then checks that the request is
still open, on the tap and again at the moment of the write, because attaching can bring in an
answer from another device. A refused follow-up stays in the composer with its text until the user
cancels it.

Equal text proves nothing: two batches can both ask "Which region?", and the same prompt can be
sent twice. A prepared answer belongs to one `clarify` call. For a saved call that is its row
(`ToolCall.id`). For one still live it is the host's call ID, which the saved row repeats as
`tool_call_id` (`ToolCall.savedCallID`), so the answer survives the turn being saved. Hermes keeps
call IDs unique among the messages it holds in memory, but an ID can return after a compaction, so
a live call's answer is refused when two loaded calls share its ID, and moves to the saved row as
soon as that row loads. The prompts seen when it was prepared (`liveCallMark`) must still match,
so a later batch that reuses the ID after a compaction is not mistaken for it. A follow-up is
refused once Hermes has replaced its Bot Chat. Ask Again stays open while no newer approval
arrived (the cancel of one this phone never saw counts, and so do frames this phone lost, but not
a refresh whose replay is complete) and the prompts above the highest row ID known when it was
prepared, saved or not, are the same list. Prompts are compared as a saved row shows them
(`ChatMessage.sentPromptText`): the host's file references become attachments there, so the text
typed on this phone is reduced the same way.

When the acknowledgement is lost, Send waits for the reattach, as for any prompt. The follow-up
closes when the host then shows the same text in a row above the highest row ID known at the send,
or as a new queue entry (`deliveredFollowUpID`). Counting copies in the loaded history would
mistake an older page for a delivery. The connection can return while the history read fails,
which leaves the old rows on screen and the question looking open. A replay can also show another
device's turn starting and ending without its prompt. So every follow-up first reads the newest
rows and is not sent if that fails. The read repeats when a turn ran meanwhile, because its rows
may predate it. Submitting still reads Git and saves the draft, so a turn or reconnect seen after
the read (`TurnMark`) starts the check over instead of sending, still with the text that was on
screen at the tap. Delivery also needs the same file references, since a prompt of files alone has
no text to compare. After a lost acknowledgement (`lostFollowUpSend`) it closes if they hold its
exact text; edited text stays, and the retired question refuses it. The lost send belongs to the
chat, so cancelling and answering again checks too, but it remembers which follow-up it was
(`LostSend.followUpID`), so its delivery never closes a later one with the same words.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Hold a late reply until the response finishes

A follow-up can be prepared and edited at any time, but Send stays off until Hermes would start
the message at once (`startsPromptAtOnce`): no response, compression, queued or hidden prompt,
held queue or unresolved lost turn. At 1.0.0 every way to send into a running turn can lose or
repeat it. A steer lives in host memory until its tools finish, and Stop and Send becomes a steer
while a tool runs, so a reconnect shows the question as open. A queued prompt is not announced to
other connected devices, merges into the one already waiting, can be turned into a steer from its
bubble, and is dropped with a normal acknowledgement when it repeats the running prompt
(`tui_gateway/session_auto_continue.py`). A prompt sent to an idle chat starts a turn every device
sees. The cost is that answering during a response means waiting for it, or cancelling the
follow-up and stopping it.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/ChatComposerView.swift`

## Lay the follow-up over the draft instead of replacing it

While a follow-up is open the composer edits `ChatViewModel.followUp`. The draft's text,
quotes and attachments stay where they are, in the view and in `ChatDraftStore`, so Send,
Cancel, a crash or a relaunch cannot lose them. The follow-up itself is not saved.
`sendFollowUp` leaves the staged files out, and attaching is off until it closes, because a
file added then would join the hidden draft. A follow-up is not held offline: the waiting
send would take the draft's place in the store.

One `UITextView` shows both texts, so `ComposerTextView` takes a `documentID`. Its coordinator
takes the current binding on every update; the one from the first render would write follow-up
typing into the draft. A new ID replaces the whole document, which also clears the undo history,
so Undo cannot bring one text into the other. The draft's caret is kept in `ComposerEditorPosition`
and returns with it.

Mention in Chat goes into the text on screen. It carries the draft key and follow-up ID it was
offered for, does nothing once either has changed, and is off while a follow-up is sending. Review
comments, Quote Reply and Ask Hermex are off for the whole follow-up, so a written comment never
depends on how a send ends. A follow-up starts only from a button in the transcript, which the
review sheet covers, so none can start while a comment is being written. Comments do not check the
draft key: it is renamed when a new chat's first prompt is accepted, the draft moves with it, and
the open sheet is not redrawn, so the check would drop the comment after showing it as added. The
Shortcuts notice describes the draft, so it hides too, but a waiting text can still be opened or
discarded. Text the app hands back, such as an offline message that expired, goes to the draft.

Dictation writes into the draft it was started on, so Answer, Ask Again and Cancel are
disabled until it finishes; switching would otherwise drop the recording.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/ChatComposerView.swift`, `HermesMobile/Features/Chat/ChatComposerTextInputView.swift`

## Break `@` references in quoted host text

At 1.0.0 `agent/context_references.py` expands `@diff`, `@staged`, `@file:`, `@url:` and any
plugin's `@name:` anywhere in a prompt, inside quotes and code too, and Bot Chat resolves
`@name` as a mention. A question written by the agent could pull files into the user's
message. `ChatFollowUp.quotable` puts a space after each such `@` in questions and choices.
The space is visible, unlike a zero-width character, so the user sees exactly what is sent. A
response the user types keeps its references.

Lives in: `HermesMobile/Models/ClarifyResult.swift`

## Never quote a credential back

`tools/clarify_tool.py` redacts the live card's question and choices, but its saved result holds
the raw text. `ChatFollowUp.showsCredential` checks that text for the shapes Hermes masks: vendor
key prefixes, long mixed tokens, secret assignments, headers and flags (in a shell line or an
argument list), URL logins, signed URLs, password hashes, private keys and phone numbers. Names
follow the host's rule, a secret word plus `=`, `:` or a quoted key, and any value counts,
including `$NAME`. A `curl`, `wget`, `sshpass`, `mysql`, `mariadb` or
`redis-cli` command with any flag counts, because their logins have too many spellings to read. The
text is also checked with its line breaks removed, since a key can be split across lines. Terminal escapes and invisible characters are removed first. It was checked
against every input of the 1.0.0 redactor tests (`tests/agent/test_redact*.py`). A matching choice
is left out, and a matching question gets no Answer, because the message has to quote it. It leans
toward leaving things out, and is not a copy of Hermes's redactor: a secret with no recognisable
shape, or one known only to the host's vault, passes. The history row keeps showing what it did
before.

Lives in: `HermesMobile/Models/ClarifyResult.swift`

## Keep the keyboard when the tap lands in the answer field

A tap anywhere in the transcript closes the keyboard, and the answer field sits inside the
transcript, so tapping it again to move the caret closed it too. The transcript's tap handler
hit-tests the point and leaves the keyboard alone inside the text view being edited. A tap
elsewhere still closes it.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`
