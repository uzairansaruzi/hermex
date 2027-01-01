# 0194. Late replies to expired requests

Area: chat-composer

## A late reply is a new message

Hermes closes a request when its wait ends, so Answer and Ask Again prepare an ordinary, editable
message in the same conversation (`ChatFollowUp`). Ask Again asks for a new approval request, so
the usual card still decides, and names no command because the expired one can be sensitive.

Only the host's word opens an offer. For questions that is the saved result (`outcome` `timed_out`,
`status` `unanswered`) of the newest `clarify` call. For approvals it is a `request.cancel` with
reason `timeout`. At 1.0.0 hosts that relay chats to the gateway (the default) send
`approval.settled` without a reason (`gateway/session_pending_controls.py`), so Ask Again never
shows there. The phone's clock, a vanished card and a saved tool result do not stand in for it.

Lives in: `HermesMobile/Models/ClarifyResult.swift`, `HermesMobile/Features/Bots/BotPendingRequest.swift`

## The conversation says what is still open

`MissedQuestions.open` reads the prompts after the batch, so no record is kept on the phone and
every device agrees. A prompt that repeats a question answers it; one that repeats none retires the
batch. Lines are read apart because the host joins queued prompts into one message.

Equal text proves nothing, so a prepared answer belongs to one call: the host's call ID while it is
live, which the saved row repeats as `tool_call_id`, then that row. An ID can return after a
compaction, so the answer is refused when two loaded calls share it or the prompts since have
changed. Ask Again closes when a newer approval arrived, frames were lost, or another prompt was
sent. A complete replay keeps it open. Its timeout note survives a disconnect, because the host does
not send that cancel again, and leaves with the offer.

Lives in: `HermesMobile/Models/ClarifyResult.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/HermesChatRequests.swift`

## Send only into an idle chat, after reading it again

Send stays off until Hermes would start the message at once (`startsPromptAtOnce`). At 1.0.0 a
steer lives in host memory until its tools finish. A queued prompt is not announced to other
devices, merges into the one already waiting, and is dropped with a normal acknowledgement when it
repeats the running prompt (`tui_gateway/session_auto_continue.py`). The cost is waiting for a
response, or cancelling the late reply to stop it.

A replay can show another device's turn without its prompt, so each send first reads the newest
rows. A turn or reconnect seen after that read (`TurnMark`) refuses the tap and keeps the text; the
next tap checks again. Nothing is sent again by itself.

After a lost acknowledgement the late reply closes only when a newer row or queue entry holds its
exact text and files (`LostSend`). Prompts are compared as saved rows show them, because the host's
file references become attachments there. A second tap can land on the draft's Send button, so Send
and Stop ignore taps for 600 ms after a late reply closes.

Lives in: `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`

## The draft stays underneath

The composer shows the late reply over the draft, whose text, quotes and files stay where they are,
so no way of closing it can lose them. The late reply is not saved or held offline, because the
waiting send would take the draft's place. One `UITextView` shows both, so a change of `documentID`
replaces the document and clears Undo, which would otherwise carry one text into the other.

Attaching, review comments, Quote Reply and Ask Hermex are off meanwhile. Mention in Chat carries
the draft key and late reply it was offered for. Dictation writes into the draft it started on, so
Answer, Ask Again and Cancel wait for it to finish.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`, `HermesMobile/Features/Chat/ChatComposerView.swift`, `HermesMobile/Features/Chat/ChatComposerTextInputView.swift`

## Quoted host text is not trusted

At 1.0.0 `agent/context_references.py` expands `@file:`, `@diff` and other `@` references anywhere
in a prompt, so `ChatFollowUp.quotable` puts a visible space after each one it quotes.

`tools/clarify_tool.py` redacts the live card, but its saved result is raw. A choice that looks like
a credential is left out, and a question that does gets no Answer (`ChatFollowUp.showsCredential`).
Login, cookie, certificate and proxy arguments of `curl`, passwords given to `mysql`, `sshpass` and
`redis-cli`, and values assigned to a secret-sounding name count however they are spelled. It leans toward leaving things out and is not a copy of Hermes's
redactor: a secret with no recognisable shape, or known only to the host's vault, passes.

Lives in: `HermesMobile/Models/ClarifyResult.swift`

## Keep the keyboard when the tap lands in the answer field

A tap in the transcript closes the keyboard, and the answer field sits inside the transcript, so
the tap handler leaves the keyboard alone inside the text view being edited.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptView.swift`
