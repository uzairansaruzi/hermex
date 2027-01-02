# Bot Mode

Bots run on the configured server's direct-Hermes connection: on a Hermes server its
own sign-in, on a webui server an optional one. The connection itself (sign-in, host
identity, the connect form, Connection Headers, the shared gateway socket, logging, the
handshake, the pin, the reconnect contract and feature detection) is in
[hermes-server.md](hermes-server.md). This file covers what the screens do on top of it.

The disconnected inbox offers one Connect action with the editor's drawn,
neutral-default playful faces. Motion pauses while covered or inactive and is
still with Reduce Motion. Setup help copies a generic prompt for the user's
agent; copying sends nothing and includes no credentials or configured address.
The prompt discovers the existing backend and asks before changing setup.

`HermesConversation` (`Features/Hermes/`) is the conversation engine (#903): it
attaches one screen to one Hermes session for a `ConversationTarget`, replays what
was missed, holds frames while attaching, reconnects, and hands its owner the
session's frames in `seq` order, with a rebuild signal when some were lost
(`HermesConversationOwner`). It keeps the stored key and the runtime id
apart (ADR 0091). The Profile goes on every call.
Recovery only reads; deliberate writes go through its `write`, which revalidates the
attach and runtime at the socket write, and nothing is resent. Answers to host requests
go through its `answer`, which every Hermes chat shares: one `write` per call, and the
host's verdict (answered, already resolved, or a batch still open). The owner gets the
replay reply and the snapshot whole and restores open requests from them, with its
own guard against a newer request on screen (see the blocking requests below). Targets:
- `.canonicalChat(profile)`: the Bot Chat, found by exact title on every attach. Only
  this target runs the title lookup. A changed root is the host's new Bot Chat
  (ADR 0005); the old one, a messaging channel's or an API conversation, is
  retitled `Bot Chat (<platform> <id>)`. The attach follows the new one: the
  old chat's turn ends as cancelled, its
  `/btw` and background tasks go, and a notice after the new chat's rows says the earlier
  conversation is in Sessions, as it does when the cached copy, shown or not, is of the old
  root. Until that notice shows, a send, rewind, undo, compress or branch is not sent
  (#1339).
- `.session(profile, key)`: a stored session. It resumes its key with no lookup and
  takes the stored key the host resolved (a compression tip, or `stored_session_id`
  in the reduced reply of a session that has not started).
- `.new(profile)`: `session.create` with only `profile` (no Bot Chat title, not
  hidden), once; it then becomes `.session` on the `stored_session_id`, so a
  reattach resumes it. The owner moves the `.new` draft to the session's key once the
  host accepts the first prompt, never before (ADR 0018). Bot Chats
  are still created only by `BotTransport.ensureBotChat`, for a new Bot and for an agent from the marketplace (ADR 0202).

Each target has its own draft key (`ChatDraftKey.hermesSession` for sessions, which
`discardBotDrafts` removes with its connection); a bot's chat keeps the `.bot` key it always
had. Nothing a Hermes chat reads is written to the local search index (Local search below).

`HermesChatTurnCoordinator` (`Features/Chat/`) is the engine's Sessions owner (#1010): it
runs a `.new` or `.session` target in the main chat. It conforms to
`ChatTurnCoordinating`, the run surface `ChatViewModel` reads (`ChatStreamCoordinator` is
the webui conformer), and reduces frames onto the shared `ChatStreamCoordinatorDelegate`,
so message building, pacing and run endings are webui's. Text is delta-driven (unlike Bot
Chat): `message.delta`, `message.interim`, `reasoning.delta` and
`tool.start`/`tool.complete` (by `tool_id`) append; `thinking.delta` and
`reasoning.available` are never reasoning; `session.title` sets the title with no rename
call; `session.usage` feeds the context indicator; `message.complete`'s text is appended
only when the deltas never carried it. Settled history comes from REST transcript pages
(#1047), not the snapshot: `GET /api/sessions/{key}/messages?profile=&order=latest&limit=100&offset=&include_compacted=true`,
where `offset` counts display rows back from the newest and each page is oldest first. Both
`session.resume` calls omit messages. A settled chat opens on its newest 20 rows
(`HermesREST.firstTranscriptLimit`), or on the whole hundred when those hold no prompt;
`ChatViewModel.loadRestOfNewestPage` reads the rest of the hundred once it is connected, and
until then a cached chat keeps its saved rows above them. A running or failed turn, and every
later read, takes full pages. `HermesTranscriptHistory` joins pages by position
(row ids are not in display order: a compaction re-inserts the first turn under new ids) and
drops repeats by id; a page shorter than its limit is the first row. Rows the host saved since the newest
rows were taken shift every older page, so an older page adds only its rows before the first
row already held, and every newest read goes back page by page until it reaches the rows held
(at most five pages), so a turn of more than a page leaves no hole. Load earlier after a turn
the history has not taken (no `persisted_turn` receipt, or a turn still running) reads the
newest rows first: idle, the transcript takes them; mid-turn, they are only counted, and the
older page's offset skips them. A full older page that adds nothing (rows the chat never
heard of, such as another client's) keeps paging open and makes the next Load earlier do the
same. `HermesTranscriptProjection` makes each row `<key>/row-<id>`
with `rowID = id`: tool rows join their call by `tool_call_id` with the full output, `hidden`
rows and `[System:` notices never show, `codex_*` columns are never read, a skill turn's
expanded skill shows as the typed `/skill` line (a port of the host's
`describe_skill_invocation`, which `session.resume` applies and a REST page does not), and the
latest `_compressed_summary` row places the "Context compaction · Reference only" card after
the compacted turns. On the rebuild signal (a gap, a backwards `seq`, a reset replay, a new
runtime) the reattach re-reads the newest rows before the frames held meanwhile go out, lays
the snapshot's in-flight prompt and reply after them, and drops the held deltas that reply
already holds after the replayed text (the host appends each delta there before emitting
it); a continuous reattach applies the replayed frames instead, so a return from the
background repeats nothing. A `message.complete` whose `persisted_turn` (0.21.5) is
`complete` reads that turn's rows once the turn ends, or the newest page when they may not
directly follow the rows held (ADR 0046), so its rows take their ids in place (positional render ids from a high base keep every row where it was; an
older page moves the base back), unless a send or another turn started meanwhile. Background
cards and local slash output (a goal's notice) are the chat's own: each stays after the row it
followed, or last when that row was a streamed one.
A failed read keeps what is shown and sets the chat's load error, whose retry reads again. A turn's
identity, start and end are ADR 0036's. An `error`
before the turn's `message.start` ends it at once; after it, one with no completion ends
it failed when the host settles. Busy sends map through `BotPromptMode`: Queue is
`prompt.submit queued:true` (the host holds one merged slot, restored from the snapshot's
`queued.user`; the transcript shows it last as a dimmed "Queued" bubble outside `messages`,
#1379, until its `message.start` adds the real row; there is no composer receipt), Steer is
`session.steer` (a refusal keeps the draft and the run), and Stop & send is
`session.redirect`. Stop is `session.interrupt`, confirmed first only when a queued prompt
or an open request would be lost; any client's stop (an interrupted `message.complete`)
clears the bubble. On a Webapp host each queued prompt is its own admission with a menu
(#1743): Edit (`prompt.replace_queued`, needs `replace` in the row's `controls`; the edit
goes to the back of the queue as a new admission, one `submission_id` per Save), Steer Now
(`prompt.steer_queued`, needs `steer` and a running turn) and Delete (`prompt.cancel`, every
row; on a row the queue just started it stops that turn). None is retried; the list follows
the host's next `pending`. A refusal's `message` is only its reason code, so any refusal shows
"This prompt has already started or changed." A dashboard's merged slot offers Copy only. A Send
shows no model or reasoning change: no `config.set` or `session.cwd.set` goes out.
Send and Queue carry staged files (#1012; see the attachments section below). New Session
is the home's Sessions side (see Sessions list on Hermes below), on the server's picked
Profile or the dashboard's `/api/profiles/active` `current`.

Edit Message, Regenerate Response and `/retry` rewind the session (#1049): one
`prompt.submit {session_id: <runtime>, text, truncate_before_row_id, confirm_truncate: true,
confirm_empty_truncate: true}` (`HermesCall.promptRewind`, never `queued`, never an ordinal)
cuts the host's transcript before the prompt's REST row `id` and starts the turn under its
history lock. Edit sends the edited text; Regenerate and `/retry` (the last prompt) resend the
prompt as it shows, so a `/skill` turn resends its typed line, which the host expands again.
They are offered only at a prompt the host saved (it has a `rowID`) in its live history (a row
compaction archived, REST `active: 0`, is never found and always 4018) with no attachments,
since a text-only resend would drop them, and on the replies after it.
The rows a cut drops (ADR 0046) are soft-archived
(`active=0`): no client shows them again and no call restores them, so the discard warning says
so. `/undo` is `session.undo {session_id: <runtime>}` → `{removed}`, then a newest-page read
replaces the transcript; Send waits until it settles, since a second one would remove another
exchange. 4009 (busy) asks to wait, 4018 (a row cut elsewhere) says
the message can't be changed, and any other refusal shows the host's message (5008 is a failed
write). Each is sent once: a lost or unreadable answer holds Send and reattaches, whose rebuild
shows what the host did (#508). A failed edit's text goes back to the composer, after any draft.

Fork From Here, `/branch [name]` and `/fork [name]` branch the session (#1051):
`session.branch {session_id: <runtime>, name?, count?}` (`HermesCall.sessionBranch`, sent once)
copies the host's visible history into a new session whose `parent_session_id` is this one, with
`{"_branched_from": <parent>}` as its `model_config`, and answers its `stored_session_id` and a
runtime of its own, which counts as this phone's for a later delete. The branch opens on top of
the chat; this chat is unchanged. Tool rows are never copied, as on Desktop. `count` keeps the
first rows of the host's display projection whose role is user or assistant and whose content has
text, compacted rows and the hidden compaction summary included (`HermesBranchCount`, checked
against `scripts/local-hermes` on both sides of an in-place compaction and after tool turns), so
Fork From Here reads every older page first and counts from the first row through the chosen one;
it is offered on any row the host saved (`rowID`). `/branch` copies everything, under its name or
the parent's next lineage title. 4008 (nothing to copy yet) asks to send first; any other refusal,
such as a name in use (5008), shows the host's message. The host counts from the first row of the
session's whole lineage (ADR 0130), so Fork From Here reads the session's own row
(`GET /api/sessions/{id}?profile=`) first and refuses one with a `parent_session_id` but no
`_branched_from` (`HermesBranchParent.standsAlone`), pointing at `/branch`; a branch's lineage
is itself. In-place compaction, the default at the pin, adds no lineage.

A branch shows a "Forked from <parent>" row (`ForkOrigin`) that opens the parent. A chat opened
from a row naming a parent (`HermesSessionChat.parentKey`) reads its own row,
`GET /api/sessions/{id}?profile=`, and only a `_branched_from` naming that parent counts: a reset
continuation also has a parent. The parent's row then gives its title. Each row read is the whole
stored row, about 60 KB, so a chat opened without a parent reads none. The chat asks once the
session is attached, so a first attach that failed leaves it to the next connect
(`ChatViewModel.checkHermesForkParent`).
Checked against `scripts/local-hermes` at the `HERMES_AGENT_TESTED_SHA` pin (`ca678285`,
0.21.5): a cut answers `{status: "streaming", user_row_id, survivor_user_row_ids}` and its rows
leave the REST page; a cut row is 4018 afterwards; a running turn refuses both calls with 4009;
`session.undo`'s `removed` counts rows (0 once nothing is left); and a `/skill` row's REST
`content` is the expanded skill, which a rewind of the typed line stores again unchanged.

`/compress [focus]` and its alias `/compact` (#1050) are `session.compress {session_id:
<runtime>, profile, focus_topic?}` (`HermesCall.sessionCompress`), never the host's `slash.exec`.
The composer shows "Compressing context..." until the host answers; a running turn is refused
locally and a busy host with 4009, both with the wait copy. `{status: "compressed"}` with rows
`removed` (or no count, from a compute host) starts the history again from the newest page
(ADR 0046) and posts one note built like webui's: "Context compressed." with the summary's
`headline` and `token_line` and the focus. `compressed` with `removed: 0` (nothing to gain, or a
summary that would grow the transcript), `aborted`, `pending` (the compute host is still at it)
and `{compressed: false, lock_held: true}` show the host's `message`, else the summary's `note`
or `headline`, on the status line and keep the draft. After `pending`, the compute host's late
answer, `status.update {kind: "compacted"}` (the kind an in-process compaction also emits),
re-reads the history from the newest page; until it comes, a rebuilding attach starts the
history again too. A lost or unreadable answer is never resent (#508); the next
attach rebuilds the history.
On a host set to legacy rotation
(`compression.in_place: false`), a compaction, manual or mid-turn, moves the session to a new
stored key, which `session.info` (and the compress reply's `info`) reports as
`stored_session_id`: `HermesConversation.adoptStoredKey` takes it while connected, so later
pages, uploads and titles follow it, while `root`, the draft key and the list row keep the
original. A bot's `.canonicalChat` follows it too (#1145, reversing #1099), so `/compress`
leaves it writable; its next attach still finds the tip by title. `/clear` deletes nothing: it opens a new chat in this one's place,
`ConversationTarget.new(profile:cwd:model:)` with the chip's model (the `model` and `provider`
`session.info` reported while the chip's catalog is unread or failed) and the last reported `cwd`,
whose first attach is `session.create {profile, cwd, model, provider}`; reasoning, personality
and yolo start at the new chat's defaults, and the old chat stays in the list with its history
and draft, so nothing asks first. Checked against `scripts/local-hermes` at the pin: a running
turn refuses `session.compress` with 4009; a small session answers `compressed` with
`removed: 0` and a "Compression refused (summary would grow …)" headline; a long one answers
`{status: "compressed", removed: 10, summary: {headline: "Compressed: 28 → 18 messages",
token_line}}` and emits `session.info` with the same `stored_session_id` (in place), and
`session.create` with `cwd`, `model` and `provider` reports them in its `info`.

Its goal, `/btw` and `/background` are `HermesChatSideTasks` (#1013); the main chat routes
only these three `/` commands and sends any other `/` text as typed. Every goal verb and a
new goal's text is `command.dispatch {name: "goal", arg}`: `exec` output shows as a notice,
and a `send` reply's `message` goes out once as a `prompt.submit queued:true` Send, shown as
its `display` when the host names one (#508). A new goal waits for a running turn, as on
webui; the control verbs (the host's `is_goal_control`) run mid-turn, since a goal's own
turns keep the session busy, and a resume's message then joins the host's queue. A 4004
refusal keeps the host's message, a 4001 reattaches, and a typed `/goal` that fails keeps
its draft. Goal Details shows the goal’s status, waiting or pause reason, turn budget,
completion criteria, checks and subgoals from the current attach. It shares the goal
menu’s control snapshot, including updates that only change checks or wait conditions.
The goal menu reads `session.control.read`
on each attach and every `session.control.update`, and lists the loop and heartbeat beside
the goal (#1142): Pause or Resume, behind one confirmation, is one `session.control
{action: "loop.pause"…}` whose reply snapshot shows unless a control frame came first, and
a reattach discards an unconfirmed one. Without `session.control` they show only their state. `/btw` is `prompt.btw` and works
mid-turn: its panel (the clarification's slot, collapsed to one line when a host request
takes the slot, or full screen) shows the question, a static waiting line, then
`btw.complete`'s text, matched by `task_id`; it never enters the transcript, and one
question waits at a time. `/background` is `prompt.background`: a transcript card that
`background.complete` replaces with the result, kept across a rebuild but, as on webui, not
past leaving the chat. Completions ride the
replay; when an attach lost frames, a waiting question reads unavailable and each task
without a result is read once from `GET /api/sessions/bg_<id>/messages?profile=` (its last
reply that is not a tool call; a 404 or none reads unavailable). A completion that beats its
ask's reply is kept until the task id is known. Nothing is resent.

Its plan and how its last turn ended are `HermesChatActivity` (#1139), which the coordinator
only forwards frames and snapshots to. The plan is `HermesPlanState`:
`todo.updated` and a snapshot's `todo_state`, revision-monotonic, an empty list at revision
1 or later clears it, and a new runtime drops it, since its revisions start again. The host
keeps one plan across turns, so a plan belongs to a turn only when that turn's `todo.updated`
revised it, or a snapshot revised it while the chat followed that turn: still running, or ended
while the chat was away with its prompt the only one the history saved since it began, which
places the plan. A plan a snapshot restored otherwise (reopening the chat, a new runtime, another
turn since) is held for revision order but not drawn. While its turn runs with a step open it pins
above the composer (`HermesPlanStrip`: under the run-status pill, over the request card and `/btw`
panel; hidden on the offline cache's copy); once every step is done or the turn ends it settles as
`HermesPlanRowView` after that turn's prompt, by `persisted_turn.user_row_id` or, while the turn is
the newest and the chat showed its prompt (its own send or a prompt it queued), the last prompt
shown. A turn another client started shows no prompt here, so its plan settles only by its row.
A saved row the transcript no longer holds hides the plan, and `/undo` drops the plan of the turn
it removed, so a cut never moves a plan under an earlier prompt.
The outcome row (`HermesTurnOutcomeRow`, below) sits under the last turn, and shows in
an empty chat too, for a first turn that failed before the host saved any row: a
failed `message.complete` gives the failure and notice, and once the turn settles one
`session.resume` (no messages) reads the retained `inflight.user` for Retry, then the newest rows
for its prompt's row. That snapshot can name a later turn than the one the chat saw fail, and a
failure's `message.complete` may carry no receipt, so the row is always the history's last prompt
dated at or after the snapshot's `inflight.started_at` (the host saves a prompt at submit, before
its turn can fail), and only when the prompt before it is dated earlier: a turn submitted between
the two reads saves a later prompt, and Retry is then not offered. A row once found stays only
for that same `started_at`. Retry is the
chat's rewind (`promptRewind`) with that text, from a tap only. A failed turn shows no error line.

Its delegated workers are `HermesChatActivity.delegatedWork` (#1140), a
`HermesDelegatedWork` (below) on the chat's own socket and attach: listed once connected, on a tap
of the button or the sheet's refresh, and after coalesced `subagent.*` lifecycle frames, never
polled; a reset or leaving drops it. While it counts a worker, the `person.2` button in
`ChatView` opens `HermesDelegatedWorkView`. It shares a toolbar group with the count from
`HermesChatActivity.processes`. The offline copy hides both buttons. A history row with
`display_kind: "async_delegation_complete"` draws as `HermesDelegationCompletionCard`; live, it
arrives with the newest rows the delivery's turn re-reads when it ends.

Its host notices are `HermesHostNotices` (#1746): `notification.show` and `notification.clear`,
which both gateways send for credits, a slow agent start, a dropped model switch, the low-disk
question, a plugin's `post_message` and `/login`'s sign-in link. They are kept by `key` (else
`id`), newest last; a known key is replaced in place and a clear withdraws it. A `ttl` notice
shows only from a live frame and hides after its `ttl_ms` on one scheduled task; the others also
come back from every replay, in order, a rebuilding one's too (so a first open shows them), and
stay until cleared or dismissed. The live frame that reveals a gap still applies, since the
rebuild replays only what follows it. A new runtime or replay epoch (a host restart, or the host ending a
session nobody watched for its orphan grace, 5 minutes by default; a canonical session keeps its id)
drops the old lifetime's notices and timers; a gap or a cut-short replay within one epoch keeps them.
A dismissed key stays
hidden until the host sends new text for it. `HostNoticeRow` shows the newest above the composer
(its `detail` on a tap) and says how many wait behind it; never a transcript row, the error line
or a haptic. Nothing is cached: leaving the chat drops them and their timers.

Its host requests are `HermesChatRequests` (#1011, #1141), on the Bot request model below and
the engine's `answer`. Each takes the clarification's slot above the composer, collapsible
to its bar while the transcript stays readable. An approval shows as `ApprovalRequestCard`
with only the host's choices (`ApprovalScope.Host.hermes`, #1584); a question, a sudo or secret
prompt, a Desktop task and a connection operation show as the Bot request card, whose copy
names Hermes, in a bot's chat too (the Desktop-task and
connection bodies live in `Features/Chat/HermesRequestCards.swift`). A Desktop task is shown,
never answered: its card keeps the chat's Stop, which asks first only when something else
would be lost. A connection operation follows the rules below, answered
with `connection.respond` from the card; 4004 leaves the card inert and reattaches, and a lost
reply warns on the card and reconnects. Account operations' global `connection.update` never
reaches a session. Password-vault prompts are credential cards (#1735); unknown methods get no card and are never answered. A batch question never
gets a bare answer: Skip locks each outstanding `qid` empty. Skip all is `config.set {key:
"yolo", value: "on", scope: "session"}`, then `approval.respond once` for the card on
screen. Model settings' Approvals row reads `session.info`'s `yolo`, which the host also sets for its own
bypass (`approval_mode: off` or a `--yolo` launch), and the `session.info` written ahead of
the `config.set` reply moves it, not the reply. Turn off sends `value: "off"` only for the
session's own flag: a host-wide bypass only reports. `request.cancel` leaves the
withdrawal note at the transcript's end, silent for this phone's Stop or Stop & send. Stop
& send leaves the cards: a redirect while a tool waits on a request only steers. A
reattach replaces the list from `open_requests`, one per envelope id. A question or
credential prompt answered in Desktop sends no cancel, so its card stays until the next
attach, or until an answer here comes back `expired` and it leaves quietly. Any open
request shows "Waiting for you" in the run-status pill. A refused password (`.rejected(401)`)
holds Update sign-in above the composer and blocks every attach on that chat, so foregrounding,
a network change and a send all send nothing; the pill signs the Hermes server out to its
sign-in form (`HermesUpdateSignInAction`, installed by `HermesServerHome`), whose save signs it
back in with fresh chats. The `config.set` yolo shape (`{key,
value: "1"|"0", scope}` back), `session.info`'s `yolo` and `approval_mode`, and the
redirect's steer during a tool are verified against `tui_gateway/methods_config_set.py`,
`tui_gateway/server.py` and `agent/interrupt_control.py` at `ca678285`.

A bot's Bot Chat opens in the main chat (#1145, #1146): a `.canonicalChat` target, or a Bot
Chat row opened by its key (`HermesSessionChat.botChatRoot`, the row's lineage root, which also
scopes its cache): a legacy chain's "Bot Chat (continued)" tip from Archived, or a "Forked from"
parent, since Sessions and Archived send a Bot Chat row itself to its bot. One
`HermesChatPolicy` keeps Bot Chat's rules (#1127 decision 3), read by `HermesSlashCommands`,
the message menu and the composer: `/new` (and `/reset`), `/clear` (pointing at `/compress`),
`/resume`, `/sessions`, `/branch`, `/fork`, `/title`, `/undo` and `/retry` are refused with
copy before anything is sent and left out of the panel, Hermex's and the host's alike; Edit,
Regenerate and Fork From Here are not offered (the outcome row's Retry stays); the Profile chip
shows the bot's Profile and picks no other. `/btw`, `/background`, `/goal`, `/yolo` and
`/compress` run as in a session. The title is the bot's pill (`HermesBotChatPill` over
`BotChatTitlePill`): the roster row from the chat's `profiles.list` read (a bare row for
the Profile until it answers), the avatar from `HermesChatSettings.avatars` (what the shared
`BotAvatarStore` holds at once, then each picture that read's `profiles.get_asset` pass fetches,
so a chat opened straight from Archived needs no Bots inbox visit), and the face from the
turn (`HermesChatTurnCoordinator.titleFace`, with the beat rules below). A tap opens
`BotProfileEditorView`; closing it reads the roster again. The same roster and pictures give the
composer's `@` panel this connection's other bots above its files, and the editor their chips; every send
mode appends Desktop's note to the typed text's mentions and the chat shows the text without it
(the optimistic row, the snapshot's in-flight prompt and the queued receipt). A session sends
`@` text as typed. A restored prompt drops the host's context footer and reference lines before
the note, so an attachment never exposes it. A `.canonicalChat`'s turns drive the Bot Live
Activity (below), which takes the bot's name and avatar again when a roster read lands
mid-turn, and draws its avatar again when the bot's picture arrives after the activity started. A row opened by its key keeps the session's `hermes:` activity, whose tap is the session link to
that key, never the Bot activity's lookup by title (ADR 0068). Update sign-in is
`HermesUpdateSignInAction`. Rooms never
open here: a room's session (`HermesSessionRow.isRoomSession`, hidden and titled `Group: …`)
is left out of search results and the Archived screen (#1127 decision 7, #1146).

Every bot route ends in the Bots inbox (#1146): its row and pinned tile, a bot search result, a
deep link, a push tap and a Live Activity tap set `BotInboxSelection`. Archived Bot Chats
and Sessions hits without a passage go through the bot deep link first. A Sessions hit with
a passage supplies a `BotDestination` directly so the excerpt stays out of the URL.
The selection's `chat(server:connection:)` opens `ChatView` on the bot's `.canonicalChat` with
the destination's root as `linkedRoot`. The inbox owns what follows: Update sign-in pops back to the inbox's sign-in form
(it installs its own `HermesUpdateSignInModifier`), and the device-local read mark (#506) is
set on open and return. A bot link closes the Hermes home's Settings, so one opened from an
Archived screen under Settings lands on the inbox. A deliberately archived Bot Chat is not the
bot's canonical chat (the title lookup leaves it out), so its row opens the bot's current chat;
Unarchive brings it back first.

Bot Chat's own screen (`BotChatView`, `BotConversation`) was removed in #1148: a bot's
chat is a Hermes chat on its `.canonicalChat`, and only rooms keep a screen of their own.
For a bot's chat, the title lookup can recover archived history and resume can
auto-continue unfinished backend work; neither is guaranteed to be read-only.

An attach and every reconnect follow the reconnect contract in
[hermes-server.md](hermes-server.md#reconnect-contract).

Room messages reuse the Sessions transcript's long-press seam.
`chatMessageContextMenu` supplies the menu from a plain `[ChatMessageActionItem]`, so a
transcript names its own actions without owning a chat view model; `BotMessageActions`
builds that list, Copy over the Markdown source, by the canonical-chat policy of #481.
Under a message the shared `ChatMessageMetaRow` shows the room's `created_at` on user and
member messages, following Settings → Chat → Message Timestamps; Copy stays in the menu.
Rooms draw no dated gap separators (#1147).

A failed turn gets an outcome row under it (`HermesTurnOutcomeRow`, #878), after
any live reply and before the plan and request card. Its failure half is
`HermesChatActivity.failure`, decoded by `HermesTurnOutcome` from the
snapshot's retained `inflight` (`error`, `error_surface {layer, code,
retryable, resets_at?, message?}`, `recoverable`). The host keeps that until the
next turn starts or the session closes, so reopening, backgrounding and a push
tap all rebuild it. The row shows a Hermex title (the surface's own `message`
first, then the `endpoint` layer so a local endpoint's timeout points at that
endpoint, then the code, then the layer, else "The turn failed"), the raw `error`
capped at four selectable lines, "Limit resets at …" while `resets_at` is in
the future (no timer; a passed time drops on the next redraw), and Retry when
`retryable` is true, or `recoverable` is true without a surface. Retry is
`HermesCall.promptRewind`: one `prompt.submit` that cuts at the failed prompt's
saved `row_id` and resends the raw `inflight.user` (for a `/skill` turn, the
expansion with its attachment references and mention note, which the displayed
invocation leaves out), with both confirmations and never `queued`; 4009 says
to wait and changes nothing, 4018 says the message can't be changed, hides
Retry for that row and rereads. The host resolves the cut against its in-memory history, so a
turn whose agent never started (`runtime`/`agent_init_failed`) always gets 4018:
its prompt row is saved at submit but never reaches that history.
`HermesChatActivity.notice` holds what only `message.complete` carries: an `https`
`billing.billing_url` ("Open billing page" in Safari; the host's long billing
text is left out) and the host's `warning`, shown verbatim even under a
successful reply. It is live-only: replay rebuilds it while the ring holds the
turn's frames, and a gap that could hide a newer turn's start drops it. Both
survive suspend and a continuous reconnect, clear on `message.start` and on the
next accepted send, and are never cached. Rooms are unchanged.

Hermex shows no reactions (#1147). The host's `display_metadata.reactions`
on `session.resume` rows and its live `message.reaction` event are ignored, and
the phone never calls `message.react`.

Room member messages sit in a `ResponseTextSelection` document, so text selects in
place as it does in Sessions. The scroll-view context menu outranks the selection
long-press, so those rows pass `longPress: false`: Copy stays a VoiceOver action and the
selection menu supplies Copy and Select All. User messages keep the long-press menu.

The room transcript is an eager `VStack` because of that document. It is a hosted view
controller, and a lazy stack places rows it has not built from an estimate: under load a
room's jump to a search hit landed on the wrong rows, on a hosted test's cold first
iteration. Eager is affordable only over a bounded list, which is what incident #463 was
about: `BotRoomTranscriptWindow` draws a room's newest 50 events, anchored by sequence
number because room history is prepended.

A bot's canonical chat shows the teammates it is waiting on (`HermesTeammateWaits`, #2149) from
`bot_delivery.list({profile})`, where `profile` is the sender. `HermesTeammateStrip` sits above the
composer: `waiting_on_you` and failed deliveries always show, and the rest fold into one line. The
read runs when the chat appears, on each connection and when its turn starts or ends, then every 5
seconds only while that turn runs or a delivery is unsettled; the inbox never reads it. A failed
read keeps the last rows and says so, or retries three times when there are none, and a host without
the method is asked once per connection record. A row names a Profile, never a prompt, so nothing is
answered, retried or resent from the sender: a tap pushes the target's own canonical chat
(`BotInboxSelection.teammates`) over the sender's, matched by Profile id in the sender connection's
roster. No match, or more than one, keeps the row without a route. A target the roster lacks is
looked up with `profiles.list`, and only a completed read settles it as missing. A failed one is
tried again on up to four delivery reads, then on every twelfth while something else keeps the poll
going. A tap reads the list again and opens only if that delivery is still listed: a Profile deleted
and recreated under the same name starts without the old deliveries, and a failed row is otherwise
not polled. A tap that opens nothing restarts the read cycle. Dismissing a failure only hides it on
this phone. A teammate's question reaches the list only if a client had the teammate's chat open
when it asked: the host declines it otherwise (`_unanswerable_clarify`), while an approval waits
either way. Hermex doesn't attach to teammates' chats to change that.

Delegated work stays attached to its owning Hermes chat. A toolbar count
appears only while `subagent.list({session_id})` reports live workers; it opens a
sheet with at most 64 rows showing the host's hierarchy, goal, status, model and
latest tool. The roster is read once after each connection, on an explicit
refresh, and after coalesced `subagent.spawn_requested`, `subagent.start`,
`subagent.progress`, `subagent.tool` or `subagent.complete` events. It is never
polled, and token/reasoning events never trigger a read.

A worker tail is loaded only when tapped through
`subagent.tail({session_id, subagent_id})`. Both host and client cap it at the
latest 16 KiB and say when earlier output was cut. Cancelling or timing out a
list/tail read fails only that optional inspection request; it never closes an
otherwise usable chat. Interrupt and Steer are the worker writes. Before
Interrupt, the phone re-lists immediately before
`subagent.interrupt({session_id, subagent_id})` and compares the row's
`started_at` and `delegation_id`, so a worker that finished during confirmation
or an id replaced between snapshots is not dispatched. Current hosts generate
each `subagent_id` with a fresh UUID suffix; inside the interrupt handler they
resolve the transport-owned record once and act on that exact agent object.
The confirmation states that Hermex cannot resume the worker and that its parent
and siblings continue. An interrupt is never retried; a lost reply has an
unknown outcome. Ownership rejection asks for a reconnect, and hosts without
the methods simply show no worker control.

The same sheet lists Checkouts (#2148): the folders `session.worktrees({session_id})` reports for
the Session and its workers, kept by `HermesWorkerCheckouts` apart from the live roster. It is read
once per connection, on the sheet's open and refresh, on leaving a review, when a worker joins or
leaves, and on `subagent.complete` (a short-lived worker can come and go between roster reads),
never per tool event. Rows arrive one per folder and lane, so rows sharing a `path` become one
checkout naming each goal; a row with no worker reads "Other checkout". The Session's own folder is
left out unless a worker used it, and nothing is listed when it is the only one. Hosts without the
method show no checkouts. With no live worker, a "3 worker checkouts" row at the end of the
transcript opens the sheet. A checkout opens `HermesCheckoutReviewView`: status, This Branch, diffs
and the pull request `git/review/pr-list` has for that exact branch, all read through
`HermesCheckoutReader` (ADR 0178).

Steer sends `subagent.steer({session_id, subagent_id, text})` with trimmed,
non-empty text from a system alert. It does not re-list first: the host checks
ownership and `accepting_steer` at dispatch and answers `queued` or `rejected`.
`queued` is not delivered. A worker past its last tool batch reports the text as
`missed_steer`, and the parent agent sees that note, so the alert says the worker
may not see it and Hermex parses no extra state. `rejected` reads as no longer
taking steering and never shows "Steer sent". Steer is sent once, never retried,
and only while the worker is still in the roster for the same attach; a lost
reply has an unknown outcome. Pausing new spawns is host-wide and has no
control here. Every wider delegation, spawn-tree and verification RPC
remains outside the BotClient allowlist.

Completed async delegation is durable transcript history, not user authorship.
The gateway projects its delivery row with
`display_kind: "async_delegation_complete"` plus display-only counts, duration
and delegation id. Hermex renders that typed row as a compact timeline card and
opens the untouched server report in a results sheet. It never recognizes
completion prose by prefix. The worker toolbar remains live-only and disappears
when `subagent.list` has no active rows; reopening the conversation restores
the result card from the host transcript rather than a second local history.

The three method names, exact parameters and result shapes were verified against
`tui_gateway/methods_subagents.py` and
`tests/tui_gateway/test_subagent_snapshot.py` at `HERMES_AGENT_TESTED_SHA`
`3abeca16e66cad4875f7b40beb0eb54bc4a589d5`. No live worker was interrupted for
validation. The completion display kind and metadata were verified at the same
pin in `gateway/wake.py`, `hermes_state_messages.py` and
`tui_gateway/session_history.py`.

**Background processes.** The count beside workers shows how many processes
are running. On a crowded compact toolbar, More lists workers and processes
together. The count stays available while the host lists finished rows. Hosts
without process support show no button. For other initial read failures,
the button opens Refresh without claiming a count. Hermex
reads `process.list` on attach, at turn end, on opening the sheet and on manual
refresh. Live `agent.terminal.output` chunks extend the matching running row.
The sheet keeps up to 64 rows, running first, with up to 16 KiB of output each.
No process state is cached offline. After confirmation, Hermex re-lists and
sends `process.kill` once with the attached runtime as `session_id` and the
row's `session_id` as `process_id`. Never send `process.stop`. Its dashboard
handler calls `kill_all()` across the registry, including other sessions.

A blocking request is whatever has parked the bot. The gateway sends JSON-RPC
server requests with string ids; at the pin the methods are `clarify`,
`approval`, `sudo`, `secret`, `vault.unlock_prompt`, `vault.save_login`,
`vault.code`, `terminal.read`, `window.read`, `preview.read`, `preview.act`,
`tour`, `theme.apply` and `theme.pick` (`tui_gateway/contracts/server_requests.py`). `BotClient` forwards those
envelopes separately from sequenced events and integer-id RPC replies. Both
`session.resume` (including `omit_messages`) and `session.events.since` restore
`open_requests: [{id, method, params}]`. Requests belong to the current runtime.
Replay always includes the array; resume omits it when empty, so an empty or
omitted array clears the requests. A newer live request or cancellation cannot be
overwritten by an older in-flight snapshot. Unknown request methods remain
needs-attention without an answerable card. Apart from the theme requests below, the
phone never replies to a request frame without a tap, not even with -32601 for a kind it cannot handle: the host treats
that reply as the answer and would withdraw the request before Desktop could
answer it. Request payloads and credential values are never cached. A Hermes session in
the main chat shares this model and the answer dispatch (see `HermesChatRequests` above).

`request.cancel {id, method, reason}` withdraws only the matching envelope.
A disconnect drops the requests and reconnect restores the host's current list,
independently of replay-ring truncation. The phone never retries an answer.

When the withdrawn envelope is the card on screen, the chat leaves one caption
line in its slot (`BotRequestWithdrawal`): `timeout`, `interrupted` or
`session_closed` (the work stopped), `shutdown`, or any other wording as a
generic "withdrawn" line, worded per family (approval, question, other).
`resolved` (answered on another surface) and a cancel without a reason stay
silent; other requests answered elsewhere send no cancel at all. The renderer's
own tasks (`tour`, `terminal.read`, `window.read`, `preview.read`,
`preview.act`) and a request queued behind the card are silent too. A stopped
run is silent when this phone stopped it: a Stop or an Interrupt send
(`session.redirect`) in flight, an acknowledged Stop, or an Interrupt the host
answered `redirected` (not `queued`) or a voice stop, for the card it stopped. A cancel that arrives while the phone is
away is matched in the reconnect replay against the envelope (id and method
only) on screen when it left. It must be the replay's last `request.cancel`:
request frames are not sequenced, so a later cancel is the only trace of a
card that took the slot after it. A truncated replay stays silent. The note clears on the next accepted
prompt, a new request, or leaving the connection, and is never cached.
A withdrawn approval whose reason is `timeout` also offers Ask Again, which only
prepares a message (ADR 0194). A host that relays chats to the gateway settles
with `approval.settled`, which has no reason, so it never offers it.

Connection operations (`manage_connections`) are an event plus an RPC, not a
server request: nothing reaches `open_requests` and `request.answer` does not
apply. `connection.request` opens an operation, every `connection.update`
carries the full snapshot again (keep the highest `seq` per `op_id`; the
`settled: true` frame closes it), and the snapshot's `pending_connection`
restores it, so an omitted field clears the card. `BotConnectionOperation`
reads all three tolerantly: an unknown `kind`, `action` or `state` keeps its row
but offers nothing, and an operation with no readable row is needs-attention
without a card. The card answers with `connection.respond {owner, op_id,
result}`, where `owner` is `{type: "session", session_id}`. A host older than
0.21.5 takes a bare `session_id` instead, and each release refuses the other's
key with `4000`, so `HermesCall` picks the shape from the `/api/status` version
the last sign-in read (numeric part only; a missing, partial or unreadable one
gets `owner`). `result` is one row's `approved` (with `env` for an MCP
install's `required_env`; a plain field starts at its `default` and sends it,
since the host never fills one in) or `skipped`, or `{settled_by: "continue"}` alone;
`BotClient` refuses every other shape. A managed connector's `connect_url`
opens in the browser and the host notices the new account by itself. An MCP
sign-in (`authorize`, or an install that turns into OAuth) redirects to the
host's own loopback, so the phone shows "Finish on the Mac" and only Skip.
Skip leaves the bot waiting until every row is connected or skipped; Continue
releases it at once, and Guide or Queue sends Continue first so the message
does not wait behind the blocked tool. One answer to an operation is out at a time: a
Hermes chat's card waits while Continue is out, and Send waits while a row's answer is.
A Continue whose operation was replaced before the write is not sent, and the message is held.
`4004` means the operation had already
settled. Setup values stay in the row's view state and are cleared on send.
Try again on a failed managed row (`connectors.connect {reconnect}`) and
`connectors.operation.wake` are not used. The shapes are verified against
`tui_gateway/contracts/connectors_operation.py`, `tui_gateway/methods_connectors.py`
and `tools/connectors/mcp.py` at 0.21.4 (`d337b736`); the `owner` rename against
`apps/shared/src/gateway-contract.openrpc.json` at 0.21.5 (`ca678285`).

`BotApprovalRequest` keeps the host's own `choices`
(`once`/`session`/`always`/`deny`) and only rebuilds them when an older host omits
the field. Unknown choices never invent permanent permission. Approvals still
use `approval.respond` with the underlying queue `request_id`, which differs
from the server-request envelope id. `resolved: 0` means already resolved.
`approval.received` is deliberately never called.

An approval that lists `jobs` (`kind: schedule`, Hermes 1.1.2) is several proposed Tasks on one
card. The host refuses an allow without `include`, the kept jobs' own 1-based `index` values, and
refuses `include` on any other approval; Deny omits it. `HermesChatRequests` keeps the selection
with the exact request, so a reconnect restores it and a changed proposal starts again with every
Task kept, as Desktop does. A job without a readable, unique, positive `index` is never listed or sent, and
the card then shows the host's whole description. "Skip all this session" is not offered, because
YOLO never covers schedule cards.

In a room the same batch can only be denied, because `groups.approve` has no `include`. A canonical
host refuses that allow; a legacy one reads the missing `include` as every job and saves them all.
`BotRoomAction` therefore offers Deny alone whenever `jobs` is present and not null, readable or not,
and the card cannot be answered at all when the host's `choices` list leaves out `deny`.

The shapes are verified against `gateway/session_pending_controls.py`,
`tools/cronjob_turn_proposals.py` and `tui_gateway/contracts/prompt_voice.py` at `d8778557`.

`ApprovalReview` holds what the host attaches for inspection: `edit` (Hermes 1.0.0) and `file_diff`,
`effect`, `runs_on`, `boundary` and `why` (1.1.2). Each part is optional and an unreadable one is dropped,
so the plain command card remains. Four host quirks matter:

- `edit` is not redacted and its `arguments` are the raw tool call. The app only checks whether
  `old_text` is the call's `old_string`, which means the text is an excerpt and has no real line numbers.
  Never display, log or notify with `arguments`. With `paths`, `new_text` is a V4A patch, not file content.
- `file_diff` of a V4A patch is wrapped in one synthetic `@@ -1,N +1,N @@` hunk, so its numbers are not
  file lines, and `path` joins every target with `, `.
- `file_diff.partial` means the middle was cut: a ` ⋯` row, then the tail, whose line numbers are unknown.
- `effect.unreadable` mixes attachment names with `some recipients`, `thread recipients` and
  `draft recipients`, so it never gives a count of hidden recipients.

`approval.pending` omits all of it; only the event, its replay and `session.resume` `prompts` carry it.
The shapes are verified against `gateway/session_pending_controls.py`, `acp_adapter/edit_approval.py`,
`tools/builtin/files/guards.py`, `tools/connectors/effects.py` and `approval/boundary.py` at `d8778557`.

It also reads `pattern_keys` (else `[pattern_key]`) and `tool_name`, all
optional, for the one scope line under the command. `ApprovalScope` (in
`Models/Approval.swift`, shared with the Sessions approval card) turns the keys into a
sentence saying what Allow session covers in this chat and what Always allow
covers for this Profile; a raw key never reaches the screen. A shell key is the
host's danger description, quoted as sent. A `plugin_rule:` key names its tool,
raw and monospaced, from the default `<tool>:<sha12>` rule key, else
`tool_name`, else the `<tool>` in the command. `execute_code`,
`ssh_config_write`, `cua:` and `tirith:` keys get plain labels, and anything
else is "every action like this one". Hermes keeps a Tirith finding
session-only even under Always, so a mixed prompt says so and a Tirith-only
prompt (no Always offered) names only the chat. No Allow session offered (a
smart-denied prompt, a room approval) means no line, and so do the one-time
`mcp_elicitation` and `protected_instruction_file` keys, whose every allow
choice is a single accept. The key shapes are verified against
`tools/approval.py` at `ca678285`.

`BotQuestionRequest` reads single and batch clarification from `clarify`
server requests (there is no `pending_clarify` snapshot field), including locked
`answers` restored on reconnect. A question outranks an approval or credential
prompt. Single questions use `request.answer({id, result: {answer}})`. Batch
answers use one `clarify.lock({request_id, question_id, answer})` per outstanding
question; `remaining: []` completes the batch and `status: expired` stops sending.
Unexpected remaining questions trigger reconciliation without claiming completion.
Multi-select answers remain JSON array strings. Skip sends an empty `answer`
without `answers`, the host's cancel-all shape for a batch.

Live and restored requests are answered through the `request.answer` proxy on a legacy
host and with a response frame on a canonical one (ADR 0090).
`sudo` and `secret` are `BotCredentialRequest`s and send `result: {value}`; an empty
value is the host's skip or decline. Credential input uses a `SecureField` and passes
directly to dispatch without storing the value. The field offers Password AutoFill
(`.password`) and is keyed by request id, so a replacement request never inherits a
half-typed value. With no associated domain, iOS offers no "Save Password?" afterward.

The password-vault prompts are `BotCredentialRequest`s too (#1735), with params
`vault.unlock_prompt {backend, display_name}`, `vault.save_login {origin, site}` and
`vault.code {site?, hint?}` (`tui_gateway/contracts/server_requests.py`, host
deadlines 120/180/180 s in `gateway/session_vault_prompt.py`). Unlock is a masked
field sent once. Save login is "Email or username" (`.username`, Return moves on)
plus a masked password, sent as one JSON string `{"identifier", "password"}` built by
`BotCredentialRequest.saveLoginValue`; Save needs both, because the host reads a login
missing either as declined. The code is a visible `.oneTimeCode` number-pad field so
iOS offers the code from Messages, sent as typed (the host strips spaces and dashes).
Skip sends `""` for all three. Both gateways replay an unanswered vault prompt in
`open_requests`, so reopening the app inside the deadline shows the same card.

While a chat covers the compact session list, the list keeps its busy-only
`session.active_list` read (5 s) running only while another listed row has a state
(`SessionListViewModel.coverHermes(byChat:)`). When one turns Input or Approval, a
glass capsule under the nav bar reads "<chat> needs you" and opens that chat. The read
is the active server's own list, so nothing shows for another server, and it doesn't say
which prompt is open. Backgrounding closes the list, which ends the watch until the list
shows again.
The old per-kind answer methods (`sudo.respond`, `secret.respond`,
`mcp.setup.respond`) no longer exist at the pin and are off the allowlist.
`clarify.respond` is the canonical protocol's clarify answer on a gateway Webapp
(`hermes-server.md` § The canonical session protocol).

`terminal.read`, `window.read`, `preview.read`, `preview.act` and `tour` require
Desktop renderer data the phone cannot supply. Their cards report the wait and
retain Stop.

`theme.apply` and `theme.pick` come from `set_theme`, in the `desktop_ui` toolset a
`gui` session gets on a gateway Webapp (#1727; `hermes-server.md` § The agent's surface note). They get no card and never join the open requests: a Hermes
chat answers each one at once, without a tap, once per envelope id, live or restored
from `open_requests` (`HermesThemeRequest`), through the same answer path as a credential:
a gateway Webapp takes only the response frame (its `request.answer` says `expired`) and then
sends `request.cancel` with `resolved`. `theme.apply {accent?, mode?, layout?}`
sets the app-wide light/dark mode and accent as Settings > Appearance does, then answers
`{value}` with JSON text: `{success: true, applied: {mode?, accent?}}`, where `accent` is
the swatch id sent, `custom:#RRGGBB` for a hex, or null for `nous` and `theme` (the theme's
own accent, as on Desktop). Desktop's swatches land on Hermex's: green, cyan (Teal) and
violet (Indigo), pink, red and orange. `mono`, an unknown value, or any `layout` refuses the
whole request with `{success: false, error, available}` and changes nothing. `theme.pick
{picker}` is answered with `{said}`, telling the agent to ask in the chat (Hermex has no
picker card), never `{cancelled}`, which reads as the user dismissing a card. The texts are
for the agent, in English and outside the String Catalog. Only an attached chat on screen
receives them; a Desktop window attached to the same session may answer first.

Nothing but a theme answer is sent without a tap. Generation, runtime and request id are captured
on tap and revalidated at socket dispatch. `ok` means accepted; `expired` means
already answered or withdrawn. A JSON-RPC rejection leaves the connection usable.
A lost reply has an uncertain outcome and is never automatically resent.

The request contract is verified against
[`server_requests.py`](https://github.com/NousResearch/hermes-agent/blob/3abeca16e66cad4875f7b40beb0eb54bc4a589d5/tui_gateway/server_requests.py),
[`methods_prompt.py`](https://github.com/NousResearch/hermes-agent/blob/3abeca16e66cad4875f7b40beb0eb54bc4a589d5/tui_gateway/methods_prompt.py)
and [`contracts/server_requests.py`](https://github.com/NousResearch/hermes-agent/blob/3abeca16e66cad4875f7b40beb0eb54bc4a589d5/tui_gateway/contracts/server_requests.py)
at the compatibility pin. The 0.21.1 → 0.21.2 diff does not change public
`groups.*` request/result/error shapes. Profile creation adds optional flags and
strips channel credentials by default; canonical empty chat creation and prompt
submission retain the shapes Hermex sends.

A Hermes chat shows the card in its request slot above the composer
(`HermesChatRequests`); a room shows its approvals in the transcript
(`BotRoomActionCard`). The surfaces,
choice buttons, decision buttons and copy are the Sessions approval and
clarification vocabulary, shared through `PendingRequestSurfaces.swift` and
`ChatDecisionButtonStyle` rather than copied; the credential field reuses the
same response field and submit button as the Sessions clarification card. Like Sessions, "Always allow"
writes a permanent host rule without a second confirmation.

Returned artifacts use the transcript media parser. Assistant images, `MEDIA:`
references and `file:` links open in native Quick Look; image thumbnails
are downsampled off the main actor. Text never fades in while snapshots grow.
Ordinary external web links retain their normal behavior. Remote image URLs and
unknown media forms do not gain authenticated access to other hosts.

`BotArtifactContext` captures connection UUID, Profile, durable compression-tip
session ID and conversation generation. `BotClient` downloads through the shared
signed-in connection using `GET /api/fs/download?path=…&profile=…&session_id=…`.
Relative paths are resolved by the host's session cwd; no iOS filesystem base or
webui transport is used. Known same-origin media/download links contribute only
their path; embedded auth tokens and identity overrides are discarded. Redirects
are rejected. Each preview response is capped at 25 MB, including chunked responses
with no length header; a Hermes chat's MEDIA file export reads the whole file (#1112). Disconnect cancels downloads, stale completions are rejected,
and dismissal removes the preview's temporary file. No persistent artifact cache
is shared between conversations. Missing routes, denied files and unknown formats
leave an explicit preview failure or the native viewer's unsupported-file state.

The scoped download route and Profile/session parameters were verified in the
running host's OpenAPI schema, with source verification of
`hermes_cli/web_routers/files.py::_fs_download_path` and `fs_download`. The handler
validates session ownership even for absolute paths. An authenticated read of a
public README through the tunnel, bound to an existing session and Profile,
returned the original bytes with attachment disposition. Native format playback
still needs owner testing with returned artifacts.

Imports allow eight files, 25 MB each and 100 MB total
(`BotAttachmentUpload.prepare`). Images are converted off the main actor to JPEG or PNG
when they contain transparency, limited to 4096 pixels on the longest edge; PDFs, text,
audio and common document formats retain their original bytes.

These limits are Hermex's own: Hermes accepts 256 MB per `file.attach` file and 25 MB per
`/api/chat/image-upload` image, with no count or total cap. The total stays at half of
`ChatDraftStore`'s 200 MB retained budget so one message cannot evict every other draft's
attachments, and eviction waits until the composer keeps a staged file or a share lands (#2003). The composer banner names
each skipped file with its reason (#1972). Skips from one pick accumulate until the next
pick, a send that includes attachments, or dismiss; a text-only send leaves the banner up
because those files still weren't sent.

A plain-text paste longer than 3,000 UTF-16 units (Hermes Desktop's limit) stages as a
`pasted-text.txt` file instead of entering the editor (#1381); a second paste staging at
the same time takes `pasted-text-2.txt`. File and image pastes keep precedence, an IME
composition keeps UIKit's paste, and ⌘⇧V or the edit menu's Paste as Text puts the text
inline. This keeps the editor small, not the prompt: the host may expand the file inline,
warn, or leave a stub that agent tools read, as for any document below. Webui sessions
and rooms always paste inline.

Tapping an unsent paste's tile opens its text from the local copy, with Edit (#1456). Save
writes a new copy, points the tile and draft record at it, saves the draft, then deletes
the old copy, so a failure leaves the original. The sheet is read-only while a send may be
reading the file or its outcome is unknown, and past `StagedPasteText.editableBytes` it
shows only the start, read-only.

Send and Queue upload the selected files and put only acknowledged references in
that prompt. Steer/Redirect remain text-only. Images use the authenticated
`POST /api/chat/image-upload?profile=…` with `{filename, data_url}` using the
matching JPEG or PNG data URL and require
`{ok: true, path}`, reading `mime_type` when present. This stores the image without
touching `attached_images`, and deliberately avoids `image.attach_bytes` and its
shared next-prompt queue.

On a canonical gateway (#1644) the prompt names each image in `prompt.submit`'s
`attachments: [{path, mime}]` (exactly those keys; PNG, JPEG, GIF or WebP; at most
10; the path in that Profile's image folder). The host routes it natively or by
text for its model and stores the user row with its own notes: trailing
`[Image attached at: <path>]` and `[screenshot]` lines after the caption (`What do
you see in this image?` when there was none), or leading `[The user sent an image…`
notes in text mode, each naming a `cache/documents/native-inputs/` copy.
`MessageAttachment.hermesReferences` reads both as chips, as Desktop draws them as
pictures. On a dashboard listener, which has no per-prompt images, the prompt
carries the returned absolute path with the vision-tool instruction used by
Hermes's `_build_image_ref_message`, and analysis uses the host's configured
`vision_analyze` tool; other clients see those two lines as text.

Documents use `file.attach` with `{session_id, name, data_url}` on the captured
runtime and require `attached`, `path` and `ref_text`. The returned `@file:` token
is included verbatim. Hermes may append an expansion warning for a file outside
the session cwd; that warning does not reject the prompt. The path remains
available to agent tools. Actual document interpretation depends on the host's
tools and file format.

Both upload handlers were checked against the 1.0.0 pin (`2e0157dd`) and a
disposable local host with a synthetic image and PDF. Neither reports byte progress.
Missing methods/routes fail visibly and preserve the draft; removing attachments
leaves the existing text-only path available. Cancellation and partial failure
never submit the partial set. Files already uploaded remain host-owned; there is
no verified session-scoped delete API, and the client never deletes guessed paths.
Cancel upload retains the local draft. A lost prompt acknowledgment preserves text
and local copies; recovery silently restores them to the ordinary composer.
Accepted sends clear the durable record before deleting local copies.

On Send or Queue, the composer tracks staged files by ID in upload order
([#1419](https://github.com/uzairansaruzi/hermex/issues/1419)). It names the file
being read or uploaded and checks off each acknowledgment. If the active or
failed file falls past the first three tiles, its badge appears on the collapsed
count. Tap the count to reveal that file in the strip. The composer guards the
captured files against removal, editing and repeat submission through the prompt
acknowledgment. Cancel and a stale upload clear the marks and release the files.
A failure keeps the draft and marks the file until it’s removed, replaced or sent
again. Editing an earlier paste clears its checkmark and leaves the failed file
marked. A retry uploads the whole set on the current attach, including earlier
successes.

A Hermes chat takes this path (#1012). `ChatAttachmentCoordinator`
stages only the local copy under the same limits and image conversion, under the
session's `ChatDraftKey.hermesSession`; Send and Queue upload in
`HermesChatTurnCoordinator.submit` on the captured attach and runtime, with Cancel on
the composer's uploading line. With files staged during a run, Steer drops out of the
send button and a Steer default queues; Stop and send stays text-only and leaves the
files staged. The submission mark is written just before the prompt. A lost answer
holds Send, restored with the draft, while the chat reattaches and rebuilds; that
attach releases the hold and the mark. The transcript turns the
reference lines back into chips (`MessageAttachment.hermesReferences`): the instruction
pair, and a lone `@file:` token plain or quoted. It drops the host's saved
`--- Context Warnings ---` and `--- Attached Context ---` footer, which repeats the path
and inlines a text file. No host path is shown, live or after a rebuild, and ↑ recalls
only the typed text. A chip has a name and no path, so tapping one shows the local copy
when this phone sent it and otherwise says it has no server path; audio shows as a
file, not a player.

Assistant `MEDIA:` documents in Hermes sessions (`isHermesDocumentCandidate`: the
`BinaryFilePreview.quickLook` formats) open in the same native preview as sent files
(`BotArtifactPreview`, capped at 25 MB). A host path's preview downloads as a sent file
does, from the chat's attach. A remote URL's preview is a public fetch on the cookie-less
`APIClient.sharedPublicMediaSession`, with neither server's credentials or headers and no
redirects. The row's download button is the uncapped MEDIA export every other file uses
(`ChatViewModel.transcriptMediaData`), whose remote URLs keep the webui media policy, so a
document past the preview cap still saves and shares. Other files keep the download-only
row, and webui sessions are unchanged. A document's row follows the interface direction;
other media keeps its LTR anchor inside RTL messages (#259).

Dictation in a Hermes session follows the Dictation Provider setting as on webui
(#1071), but `HermesTranscription` uploads one JSON `POST /api/audio/transcribe` for
the chat's Profile on the `.provisioning` deadline, never the webui's multipart
`/api/transcribe`. An empty successful transcript is silence: nothing is inserted and
nothing fails. The host's `{detail}` is the failure Server first falls back on-device
from. There is no capability probe, because `/api/audio/voice-config` returns provider
keys. Server first also streams the take to `WS /api/audio/transcribe-stream` while
recording (#1938) and uses its final text when it has any. A host without live STT
answers the socket with an error; Hermex then asks once for `?mode=preview`, which only
shows words. Without a final text the recording uploads as before
(`docs/adr/0031-voice-input.md`).

A bot's chat keeps its draft under the `.bot` key: server + connection UUID + Profile.
After uploads finish, immediately before prompt submission, the client flushes an
unresolved marker to disk. Upload interruptions never mark a draft ambiguous. An acknowledged
send consumes the draft; explicit admission failures preserve its text. An
ambiguous outcome preserves its draft across navigation and relaunch. During
recovery, the client clears the local unresolved marker without changing text or
attachments, then reloads the host state before enabling commands. No held-message
warning, resolve/discard dialog or extra resend confirmation appears. The composer
stays editable, and the next deliberate Send/Steer/Queue/Redirect uses its ordinary
rules. A lost or unrecognized acknowledgment schedules recovery; it never causes
an automatic prompt retry. Identical text in recovered history cannot reliably
attribute a submission, so it never silently consumes the restored draft.

`BotPromptMode` validates the acknowledgment for each operation. `session.steer`
accepts `status: queued` as guidance queued, not read; `session.redirect` accepts
`redirected`, or `queued` during initialization. Both return `rejected` without
consuming the draft. Send and Queue use `prompt.submit` with `queued: true`,
which prevents a raced Desktop turn from turning a fresh send into the host's
configured steer/interrupt behavior. `queued` acknowledges a follow-up;
`streaming` acknowledges immediate admission if the previous work already ended.
The handler's `voice_stopped: true` special case is reported as speech stopped,
not as a new prompt. Unknown result shapes preserve the draft and recover the
connection; they are never treated as successful sends.

All four modes share the durable submission marker. An action captures the
connection generation, runtime, turn revision and draft at the tap; confirmation
and socket dispatch reject stale actions. No automatic retry or fallback changes
one action into another. Missing methods become unavailable for that conversation
lifetime. A `4010` correction rejection preserves the draft but does not permanently
hide the operation, since an initializing agent may gain support shortly afterward.
A receipt records admission only; it is not a queue list and Stop clears it.

Contract checked against the issue's pinned hermes-agent source, without live
mutation: `tui_gateway/methods_session.py` correction handlers,
`methods_prompt.py` submit and side-agent handlers,
`session_auto_continue.py::_handle_busy_submit`, and
`session_lifecycle.py::_interrupt_session_turn`. The command catalog's `/queue`
only adds a prompt. Queue inspection/edit/remove/resume remain unavailable until
an installed host exposes a verified safe management contract. The phone does
not synthesize a queue from receipts or call generic slash commands to manage it.

Stop affects current conversation work, including Desktop work, queued prompts,
pending approvals and process-wide speech playback. Confirmation actions carry
connection-generation and turn-revision guards and are single-use. No Stop retry
occurs after disconnect. Acknowledgement alone does not establish completion;
current idle does. The accepted server race remains: a Stop already sent may reach
later Desktop work because the ordinary RPC has no expected-turn guard.

Roster identity is server-owned. `BotProfile` reads the Desktop title from
`ui_meta["hermes-bots"]`, then the core `display_name`, then the Profile name
(`default` reads as Hermes, as in Desktop); description follows the same order.
`BotAvatarStore` fetches `profiles.get_asset` only for rows flagged `has_avatar`,
decodes the data URL into a bounded thumbnail off the main actor, and keeps the
image in memory keyed by connection UUID plus Profile with the Desktop look
revision (`ui_meta_revisions["hermes-bots"]`). An unchanged revision skips the
fetch; a missing revision refetches on every roster load. Loading a roster drops
every other connection's images, and removing or replacing a connection purges
its entries, so equal Profile names on two hosts never share a picture. A
malformed, oversized or missing asset leaves the row on its static shape fallback.
Desktop uploads a still 160x160 PNG of its own drawing for any bot without an asset
(`pushLocalAvatars`), sometimes from an older look than the host holds. Unless the
look's `imageKind` is `photo`, the store treats that PNG as missing and keeps the
answer for the revision, as Desktop does (`isBackfilledFacePng`), so the face stays
drawn and animated. Hermex marks uploaded photos with `imageKind: photo`, so this rule
keeps them visible. An unreadable asset is not remembered and is fetched again next load.
Hermex renders Desktop's compatible classic shape and color metadata; blobatars,
pets and other Desktop renderers remain Desktop-owned. `BotAvatarShape` also has 21
ready-made avatars (`BotAvatarLibrary.swift`, flat paths and upright eyes from Open Bot
Avatar, MIT), stored in `shape` like any other. Name-seeded faces only use
`BotAvatarShape.classic` (ADR 0003). Desktop's
source draws a circle for a shape it doesn't know, in the bot's color. Drawn faces blink on a
sparse `BotBlinkSchedule` (shut and open entries every 3 to 5 s, phase seeded by
Profile name) so nothing repaints between blinks; only the open bot's face in the
chat title takes Desktop's 15 fps working pose, and only while its turn is live.
It sways for a 30 s beat (`BotWorkingSchedule`) from when the turn starts or
resumes working after an approval, or when the app returns to the foreground
mid-turn, then holds a still lean that only blinks (`BotWorkingBeat` owns the
rule). An arriving approval, opening the chat onto one, stopping, and the
`.unknown` reconciliations of stream events and same-turn reconnects never
start a beat, and the face is still while the app is inactive.
The title face also reads the turn (`HermesChatTurnCoordinator.titleFace`): while the bot
needs attention (any blocking request, readable or not) it shows Curious eyes and
only blinks, and after a host-reported failure (`HermesChatActivity.failure`, which also draws
the outcome row) it shows Sad eyes until the next send; a user Stop rests.
These state faces override a pinned expression, and VoiceOver adds "Needs attention" or "Turn failed" after the name. Inbox rows,
pinned tiles, rooms, chips and the Live Activity avatar keep the pinned expression.
Reduce Motion, the shape and expression picker tiles, photos and the extensions
render one still frame; inbox rows and pinned tiles blink.
The drawn face's rest `expression` (sixteen Bloub-derived eye geometries in
`BotAvatarExpression`, in Bloub's units of body radius and degrees, which
`BotAvatarMarkView` scales onto the mark) is a Hermex-owned key in the same look object: Desktop's
`saveBotMeta` spreads server keys into its local copy and re-sends the whole
object, so the key survives a Desktop save, and Desktop ignores it when drawing.
Unknown values read as neutral.

`BotInbox` owns the roster for one configured server and one live subscription
that lasts while the inbox is on screen. `open()` connects, reads
`profiles.list`, then keeps its client on the shared socket; the gateway advertises `change_events`
in `gateway.ready` and broadcasts `sessions.changed` whenever any served
Profile's `state.db` moves (floored at two seconds, `change_watcher.py`). Each
event coalesces into one `profiles.list` reload with at most one more queued,
spaced by one second, applied only when the reply is the newest request and the
wire still owns the inbox. Every roster read starts a live-status read
(below) without waiting for it. Event reloads skip the avatar pass: a look change
never moves `state.db`, so nothing new would be there. Leaving the screen,
backgrounding, pull-to-refresh and Reconnect all go through `close()` then
`open()`; a dropped socket keeps the roster on screen, says live updates
stopped, and makes pin and hide inert until the next `open()`.

Roster organization is Desktop's. `pinned`, `hidden`, `sectionId` and
`sectionName` in `ui_meta["hermes-bots"]` are honored: pinned bots sit above the
list as large avatar tiles with the name beneath and nowhere else, the rest are
grouped under Desktop's named sections, newest first within each, and hidden
bots stay out unless revealed for the session (dimmed, in their own section) or
named by a search. Pin, Unpin, Hide, Unhide and "Move to Section" are the row's
long-press menu and the pinned tile's menu.

Desktop stamps the section's name beside its id on every filed bot and backfills
it for older members (0.21.4 and later); section order and empty sections stay
in each Desktop's plugin storage (`bot-sections-v1`) and never reach the phone.
The phone groups by `sectionId`, heads each section with the name most members
carry (ties go to the first member in `profiles.list` order), and treats a bot
with no name, or a null `sectionId` after a delete, as unfiled. Sections sort
A–Z (`localizedStandardCompare`, ties by id); unfiled bots and every group room
follow as one final block, headed "Other chats" only when a named section is on
screen. With no named sections the list has no headers.
Rooms are never sectioned (ADR 0013). Section changes arrive with
the next roster read (open, pull to
refresh, or a `sessions.changed` reload), as pin and hide changes do.

"Move to Section" files one bot per action, like Desktop's row menu. It offers
every named section on the roster, pinned and hidden members included (the
bot's own section inert), "New Section…" and, while the bot is filed, "Remove
from Section". Filing writes `sectionId` and `sectionName` together. A new
section gets Desktop's id format (`sec-<epoch ms base 36>-<5 base-36 chars>`)
and a trimmed, non-blank name; a name that exactly matches a roster section
joins it instead. Desktop adopts an unknown id at the end of its own list, and
the phone places it in the A–Z tail of its order. Remove writes explicit
`null` for both fields, never drops them: Desktop merges host meta over its
local copy, so a missing key would keep the stale section alive there. An
empty section disappears from the phone but stays in Desktop's list until
deleted there.

"Reorder Sections…" in the + menu, or the home's filter (shown with two or more named sections the
list can head; a section of only pinned bots lives in the tiles and is left out,
keeping any placed slot through a drag)
places sections for this phone only: `BotSectionOrderStore` keeps the placed ids in
`UserDefaults`, keyed by configured server and connection UUID, never sent to
Desktop. Placed sections keep their position, the rest follow A–Z after them,
and ids the roster no longer has are ignored. "Reset to A–Z" forgets the
placement; removing the connection deletes it.

"Sort By" in the same menus picks how chats sit inside each group (the pinned
tiles, each section, and the unfiled block): Activity (the default, the attention
order below) or Manual (#1981). Switching to Manual freezes each group's current
order, hidden members included, after any order the group already had, so
Manual → Activity → Manual keeps the user's placement. "Reorder Chats…" (Manual
only) drags rows within one group; a member the sheet leaves out, such as an
unrevealed hidden bot, keeps its slot. In Manual a status or a new message
never moves a row; a chat that first shows in a group (a new bot, or one
pinned or filed into another section) joins its end and leaves its old group's
order, and chats arriving in one read join A–Z. A bot the roster no longer
lists, deleted here or elsewhere, leaves every order. Loading the cached
roster places nothing by itself; a live roster read, the room list, room pin or
hide, and switching to Manual (which freezes what is on screen) do. `BotChatOrderStore` keeps the mode and the per-group ids in
`UserDefaults` keyed like the section order, never sent to Desktop; removing
the connection, signing out or removing the server deletes it.
`groups` are executable group rooms, not Desktop organization sections. Their read-only viewer is described below. A
description of 24 characters or fewer reads as a role chip beside the name when
the chat has a preview; the activity label is the time today, the weekday within
the past week, otherwise month and day (`BotInboxDateLabel`). A pin, hide or
section write is `profiles.configure` with the whole `hermes-bots` object as
received plus the changed fields, under `ui_meta_expected_revisions` set to the
row's `ui_meta_revisions["hermes-bots"]` (0 when absent), which is how the
gateway's key-wise merge keeps Desktop-only fields intact. Nothing moves until
`applied.ui_meta` is true and the roster is re-read; a conflict re-reads the
roster, shows the fresh state and a one-line notice, and never claims success.
The Profile editor is reachable from a bot row's context menu and the bot chat
toolbar. It is bound to the exact configured-server URL, Bot connection UUID and
Profile name for its whole lifetime. `profiles.describe({name})` supplies the
role, full SOUL instructions, pinned model, installed skills, configurable
toolsets and configured MCP servers. `model.options` supplies only the picker
inventory. Equal Profile names on different Bot connections never share state,
and every dispatch plus every reply revalidates the current Keychain connection.

Save is explicit. One `profiles.configure({name,...})` request carries only dirty
sections and interprets `applied` per section, so successes advance their own
baseline while failed or model-confirmation sections remain visibly unsaved. A
guarded model is resent by itself with `confirm_expensive_model` only after a
second user confirmation. A disconnect never causes an automatic retry.

**Describe It.** `BotAvatarGeneration` opens a hidden draft (`session.create`) and sends a short
flat design prompt through `prompt.btw`, whose tools are denied at dispatch, reads
`btw.complete`, then closes the draft and deletes its empty row. The edited bot's model answers;
the create sheet uses the `default` Profile. `BotGeneratedAvatar` checks the answer (a small path
grammar, and both eyes on the body), a bad avatar gets one repair try, and the result is a draft
stored under the Hermex-owned `hermexAvatar` look key until Save. `prompt.btw` reports a failed model
call as ordinary text, such as a provider rejecting the Profile's key (Profiles keep their own
`.env`), so an answer with no JSON is shown as the host's own words with no repair try. A stored value is written back
untouched until the user picks a face. Never use `prompt.submit` here: on a live host (0.22.5) it
ran `terminal` and `write_file` with no approval, survived `close_on_disconnect`, auto-continued
on `session.resume`, and the agent's background review then created a skill. `llm.oneshot` has no
tools, but its 60 s host timeout failed with a long prompt. On a slow model `prompt.btw` took 12 s
and 40 s with this prompt against 198 s with upstream's 15 KB one. It can't be stopped, so closing
the sheet only ignores the answer.

Appearance writes merge the received `ui_meta["hermes-bots"]` object, changing
only title and compatible static avatar keys while retaining Desktop-owned keys.
They include `ui_meta_expected_revisions["hermes-bots"]`; a conflict leaves the
phone's edit dirty until the user explicitly reloads Desktop's latest appearance.
Avatar bytes are a separate `profiles.set_asset` write after that metadata write
has succeeded. Uploads are normalized to JPEG, capped to the host's 2 MB decoded
limit, and replacing only the asset updates the in-memory avatar even though the
look revision does not advance. Saving or clearing a photo invalidates any older
inbox fetch for that profile, including an image still being decoded.

Capability pickers edit only rows returned by `profiles.describe`: disabled skill
names, the enabled toolset pin and configured MCP servers. They do not expose a
second skills marketplace, Tasks implementation or global server settings. The
existing webui Tasks, Skills and Settings screens are not linked from this editor
because there is no verified identity mapping from a direct-Hermes connection and
Profile to those separate webui contracts.

The typed BotClient exception for this editor admits `profiles.describe`, the
documented `profiles.configure` fields and avatar-only `profiles.set_asset`; it is
not a generic Profile or gateway command surface. These handler shapes were
verified against the compatibility pin `3abeca16e66cad4875f7b40beb0eb54bc4a589d5`
(`profiles.describe`, `profiles.configure`, `profiles.set_asset`) without a live
mutation. The local upstream checkout at `cd2bd160579d5240e52d01e2f735da55ff4242ef`
was also inspected for drift; the editor contract remains present.

The inbox socket reconnects on its own. A lost socket or a failed roster read
keeps the roster on screen and retries quietly with delays of 1, 2, 4, 8, 16
and then 30 seconds for as long as the inbox is open; nothing is shown and no
button is needed. Only a refusal the user must act on (sign-in, identity, an
unsupported host, a 4xx) shows the message and the Reconnect button. The one
exception is an empty roster after three route failures in a row (`URLError`,
502-504, 520-530): the skeleton gives way to what to check and Reconnect while
the quiet retry continues. Leaving the screen or backgrounding cancels the retry.

The hero face on the create and edit screens is `BotInteractiveFaceView`, after
Bloub: it blinks on the shared schedule, its eyes follow a finger dragged over
it, a tap squishes it into a surprised face for a moment, and it plays short
bits on its own. `BotFaceBit` is the repertoire (glance left, right or down,
double blink, wobble, hop, spin), each 0.5 to 0.9 s of ease-out poses that start
and end exactly at rest; the typing glance alone runs 1.6 s so one glance covers
a burst, and a cue for the bit already playing is ignored. `BotPlayfulSchedule` picks one every 4 to 9 s, seeded
by the bot's name, with a spin at most every tenth slot; a screen can also cue
a bit for what the user just did (hop for a shape, wobble for a color, glance
down while typing the name). A bit runs its own 60 fps timeline for its
duration and then hands back to the blink schedule, so nothing repaints while
the face is left alone. Only the hero moves; picker tiles and rows stay still.
Reduce Motion keeps the eyes still, plays no bits and drops the squish. The first swatch, stored as Desktop's `#ffffff`,
is adaptive: `Color.botBody` paints it white in dark appearance and black in
light, with eyes inverted to match, so the face and the swatch never vanish
into the background.

## Sessions list on Hermes

A Hermes server's Sessions list (#1046) is `HermesSessionListView`: the webui list's rows,
live states and row menu on a `SessionListViewModel` built with a `HermesSessionListSource`,
the Sessions side of the home (#709), or pushed by a chat's `/sessions`. It lists one Profile,
the server's pick (`HermesProfilePreference`, shared with the composer's Profile chip and
never written to the host), switchable from its Profile menu, and follows a pick made
elsewhere when it reappears. The home's list starts without one and asks the host's
`current` when no pick is saved. Above the rows the home shows Tasks, Kanban, Skills, Memory
and Usage, as webui's list does and under the same Settings toggles; each opens on the
listed Profile.

All Profiles (#709), the picker's first entry and remembered per server, lists every
Profile's sessions merged, each row tagged with its Profile, and keeps the pick for New
Session. The host lists one Profile at a time, so `HermesProfilePages` keeps each Profile's
pages and holds back every unpinned row older than the oldest one a Profile with more pages
has read; "Load more" reads the next page of each Profile with more. Every listed
Profile is named on the socket (`session.most_recent`). Search asks each Profile, the
offline cache is written per Profile and read across
all of them, and project lanes and the Archived row, which are one Profile's, are hidden.

The page is `GET /api/sessions?profile=&order=recent&archived=exclude&limit=100&offset=&min_messages=1&exclude_sources=cron,kanban,oneshot,subagent,tool`
(`HermesREST.sessionList`); every parameter is sent, because the defaults order by creation,
list empty sessions and keep machine-run sources. `total` is never read: it counts rows the
list never shows. Each page also appends every pinned row its own rows missed, so
`HermesSessionPages` keeps a row once by identity (`_lineage_root_id`, which only a legacy
compression chain carries, else `id`) and drops archived rows; ADR 0133 says which page ends the
list. The first hundred comes in two reads: 30 sessions
(`HermesREST.firstSessionLimit`) and the 5 scheduled ones the home shows, then the rest of
both, and until that lands the cached rows the first read left out stay listed. A row is opened and marked by its `id`, the chain's tip, and an
unreadable row is skipped without shortening its page. Titles and `preview` (the first prompt,
flattened and cut at 60 with `...`) drop the reference lines a Hermex send appends, whole or
cut off (`MessageAttachment.hermesTitle`); the host's instant title cuts a photo's line at 48
before the photo's name, so such a row reads as untitled and the open chat's header falls back
to the first prompt's attachment.

Unread is the host's `unread`, shared with Desktop. Opening a row sends
`PATCH /api/sessions/{id} {unread: false, profile}` and clears the dot at once, showing the
host's mark again if the write fails; Mark as Read and Unread send `unread` the same way. A
session's writes go one at a time, each once the last has landed, so the host keeps the
newest. The first read after a chat closes marks it read again when the host calls it unread,
since the reply that finished while it was open was seen. A session no client has marked reads
as read.

After it connects, the list sends `session.most_recent {profile}`, without which the host sends no
`sessions.changed` for that Profile (ADR 0093); 4064 (or a list 404) means the Profile is gone, so
the list moves to the server's pick or the dashboard's `current`.
`sessions.changed` reloads the loaded pages a second later, and at most every ten seconds
while changes keep coming (until then a change reads only the live states), one read
in flight and at most one more queued, and only the newest read applies; one whose `profiles`
(1.0.0) names only known Profiles the list isn't showing is skipped. Each read is followed by
`session.active_list` (one per listed Profile with rows on a gateway, ADR 0093), mapped onto
that Profile's rows by `session_key`; without a gateway a `waiting` item counts only once no
other Profile holds its id (ADR 0093). `waiting` shows Input (an
approval or a question, which the item can't tell apart), `starting`, `working` and
`streaming` show Working, and the rest nothing; while a row is busy it re-reads every 5 s, as
the inbox does. The socket listens while the list is on screen, rests while a chat covers it
(so the open's read mark still goes out), closes when the list leaves or the app goes to the
background, and reconnects on the inbox's backoff after a drop. It stops on the refusals the
inbox stops on (`BotConnectionAdvice.isRetryable`); pull to refresh tries again.

### Row actions (#1048)

A Hermes row's menu and swipes rename, pin, archive, delete, duplicate and Export as JSON
(`SessionRowActionPolicy`), and Move to Project (below). The host has no HTML export. A session
link opens a row's session from outside the app (below). Each action goes to the row's own Profile.

- **Pin, archive and rename** are `PATCH /api/sessions/{id}` with one field and `profile` in
  the body (`HermesSessionChange`). `pinned` and `archived` apply across the compression
  lineage, and `pinned: true` also unhides. Pin and archive show at once and put the row back,
  where it stood, if the host refuses; a list read already out is dropped and the list reads
  again once the host answers. An archive shows "Archived · Undo" once the host confirms
  (#865). A rename keeps the host's cleaned title; its refusals (a title in use, over 100
  characters, the canonical Bot Chat's) are 400 `{detail}` and stay in the rename sheet.
- **Delete** is `session.delete {session_id, profile}`, never REST `DELETE`
  (ADR 0130). `HermesSessionDeletion` closes this phone's own idle runtimes on the
  session first (`session.close`): the runtimes a
  `session.resume` on the connection reached (`HermesConnection.attachedRuntimes`), as
  `session.active_list` still lists them. A busy one refuses before anything is sent ("Stop the
  reply first"); a 4023 after that is another app's runtime, and nothing changed. The host does not
  check runtimes in another process, such as Desktop's own gateway.
- **Export as JSON** is `GET /api/sessions/{id}/export?profile=`: the session row with every
  message, unredacted (system prompt and host paths included), written to a temp file named
  after the title and offered in the share sheet.
- **Duplicate** (#1051) is that export, imported again as an independent copy
  (`HermesSessionDuplication`), tool output, reasoning and timestamps included;
  `session.branch_stored` would keep only user and assistant text. The copy takes a new id in
  the host's shape (`YYYYMMDD_HHMMSS_<6 hex>`), drops `parent_session_id`, `_lineage_*`,
  `timings` and each message's `id`, and goes in untitled, neither archived nor pinned:
  `POST /api/sessions/import {sessions: [copy], profile}` answers `{ok, imported, skipped,
  imported_ids, …}`, skips an id the Profile has, refuses a bad payload whole (400), and fails
  the whole import on a title in use, hence untitled. Then `PATCH {title}` names it "<title>
  (copy)", "(copy 2)" and on while the host has the title (at most 10 tries); a copy it won't
  title stays untitled. Past the host's limits (10,000 messages or 5 MB per session; 413 past
  25 MB) it says "too large to duplicate" and nothing is imported. The copy opens, and sorts by
  its messages' timestamps. Only the export's live rows are copied: a compacted session's copy
  starts at its summary.
- **Archived Sessions**, at the list's end and in Settings, is `ArchivedSessionsView` with a
  `HermesArchiveSource`: `GET /api/sessions?profile=&order=recent&archived=only&limit=100&offset=&exclude_sources=…`
  (no `min_messages`), paged as the list is. The hidden filter is off there, so archived
  hidden Bot Chats are listed, as "Bot Chat · <Profile>", and a room's sessions are not; the
  pinned back-fill still brings unarchived pinned rows, so only `archived` rows are kept. A
  page of room sessions alone shows no row, so the screen reads on, and says "No archived
  sessions" only once the pages end. A Bot Chat row opens in its bot on the Bots tab (#1146).
  Unarchive and Delete work as on the
  list; a restored Bot Chat is back in the Bots inbox. From the list it shows the list's
  Profile; from Settings, the server's pick, else the dashboard's `current`.

Contract checked against `scripts/local-hermes` at the `HERMES_AGENT_TESTED_SHA` pin
(`ca678285`, 0.21.5): `hermes_cli/web_routers/sessions.py` (`rename_session_endpoint`,
`export_session_endpoint`) and `tui_gateway/methods_session.py` (`session.delete`,
`session.close`, `session.title`).

### Projects (#1052)

A Hermes project is a set of host folders, per Profile (`$HERMES_HOME/projects.db`), never a
tag: a session belongs to the project with the deepest folder its `cwd` or git root sits in,
and the host derives that. The list's Projects rows are `projects.tree {profile}`, read after
every list read (so on `sessions.changed` too) and after a project change: the user's projects,
then the automatic per-repository ones (`isAuto`), as Desktop shows them; the "No project"
bucket (`isNoProject`) is the unfiltered list. A failed read keeps the last rows. Each row's
count is the host's `sessionCount`. Picking one filters the list to the rows in that node's
`sessionIds` (the REST rows, so pinned and unread stay), and pages on until the lane holds every
listed id or the list ends (`HermesProjectTree`, `fillHermesLane`). `active_id` is
never read (ADR 0093).

- **New Project** (the Projects + and a row's Move menu) is `projects.create {profile, name,
  folders: [folder], primary_path: folder, color}`. The sheet's required folder field completes
  host paths from `/` or `~/` with `complete.path {word, profile}`, outside any session, building
  each suggestion from the item's `display`; from a row's Move menu it starts on that session's
  `cwd`. The host lists at most 30 entries per folder, files included, in name order with the
  hidden ones first, so `~/` in a busy home folder can list only hidden entries: the field then
  asks for more of the name. A folder another project has as its primary is 5063, whose message
  names that project and stays in the sheet.
- **Rename and recolor** are `projects.update {profile, id, name, color?}`; **Delete** is
  `projects.delete {profile, id}`, a hard delete that leaves the sessions alone ("Sessions stay;
  only the project is removed."). An automatic project has no record, so it offers neither.
- **Move to Project** lists the user's projects with a primary folder, and asks first: Hermes
  works in that folder from then on, files aren't moved, and a busy session's running reply
  moves too. It is `session.workspace.move {session_key, cwd, profile}` on the stored id, which
  works with no runtime and moves a live one mid-turn; the reply is `{cwd, branch,
  git_repo_root}`. "Moved · Undo" moves it back to the `cwd` it left. A folder the host lacks is
  4017 and says so. There is no "No project": a folder has no none.

Checked against `scripts/local-hermes` at the pin: `tui_gateway/methods_projects.py`,
`methods_config.py` (`projects.tree`), `project_tree.py` (`build_tree`), `methods_complete.py`
(`complete.path`) and `methods_session.py` (`session.workspace.move`).

### Search (#1053)

The list's search field filters the loaded rows at once (title, an untitled row's first
prompt, folder, model and Profile, as webui's does), then, after webui's 350 ms debounce,
adds the host's matches from the listed Profile:
`GET /api/sessions/search?q=&profile=&limit=50&exclude_sources=cron,kanban,oneshot,subagent,tool`
(`HermesREST.sessionSearch`, read by `HermesSessionSearch`). The host matches session ids
first, then message text through FTS5 with each word prefix-matched; it never matches
titles, so a title search finds only loaded rows and sessions whose messages share its
words. Results are one per compression lineage, archived and hidden ones included, and carry
no `pinned`, `unread`, `hidden` or `cwd`.

- **Merge.** The host's matches follow the local ones in the host's order, so a pasted id
  leads. Each merges by identity (`lineage_root`, the list's `_lineage_root_id ?? id`): a
  loaded row shows as listed, and any other from the result's own fields, with recency
  `last_active ?? session_started` (a content match without the session's row has no
  `last_active`). A search stops paging, since it reads the whole Profile. A new query or
  Profile clears the host's matches at once; the same search running again, as when a chat
  opened from them closes, keeps them until the host answers. A pin, delete, archive, restore
  or rename the host confirms shows on the matches too, since no list read refreshes them, and
  they follow the project lanes each list read brings. A search that ran before the list's
  socket was attached (`.stale`, as when `/resume` opens a list searching) runs once it is.
- **Snippets.** A content match (one with a `role`) carries FTS `snippet()` text with `>>>`
  and `<<<` around each match; `SessionSearchExcerpt(hermesSnippet:)` bolds those spans and
  never shows the marks. An id match's snippet is only its preview and shows nothing.
- **Rooms.** A room's session (hidden, titled `Group: …`) is never a match (#1146); the reply
  has no `hidden`, so the title prefix alone drops it.
- **Labels.** An archived match shows "Archived", opens as a session and offers no Archive;
  restoring stays on the Archived screen. The payload has no `hidden`, so a match titled
  exactly "Bot Chat" is that Profile's canonical Bot Chat ("Bot Chat · <Profile>"); it opens
  in its bot through the bot deep-link route (`AppIntentRouter`, then `ContentView`'s
  `pendingBotDestination`), which first pops the inbox's pushed screens so the inbox can
  resolve it. It offers no pin, rename, move, archive, delete or read mark: it belongs to its
  bot, whose inbox keeps its own read mark, and `pinned: true` would also unhide it.

Checked against `scripts/local-hermes` at the pin: `hermes_cli/web_routers/sessions.py`
(`search_sessions`) and `hermes_state_search.py` (`search_sessions_by_id`, `_fts_match_sql`).

### Offline cache (#1054)

Every list read and every settled transcript a session's chat holds go to the webui offline
cache (`CacheStore+Hermes.swift`), keyed by server, Profile and lineage root; the keys and the
no-sweep removal rules are in [multi-server-state-isolation.md](multi-server-state-isolation.md).
An empty list, and a chat with nothing on screen, show the cached copy at once while they
connect, read-only through `isViewingCachedData` but provisional (`isCachedCopyProvisional`):
no offline banner, no Cached labels, no read marks, and the composer holds Send rather than
saying to reconnect. A list without a Profile or a pick shows the Profile it last read
(`HermesProfilePreference.lastListed`) without taking it, and a chat paints from
`prepareInitialMessageLoad`, before its push animation ends. A chat whose attach already failed
(one `ChatView` starts as it appears) shows a Bot Chat's copy as the offline state at once.
When a list read or a chat's attach fails because the host can't be reached
(`CacheFallbackPolicy`: a connectivity `URLError`, `.transport`, or a proxy's or tunnel's 408,
502-504 or 520-530), the list shows the Profile's cached rows and a chat its newest cached page
as the offline state, under the offline banner, as on webui: no send, row action, history
action, New Session or Archived screen. Any other failure drops the provisional copy and shows
the error as before, but for a Bot Chat's, which stays as the offline state (#1144). The list
reconnects on its backoff and the chat's engine on its own; the first read that succeeds
replaces the cached rows with the host's, which share their identities. A chat shows cached
rows only (no tool or reasoning cards, no compaction card), and search reads only them.

## Tasks on a Hermes host

The Tasks screens run on a Hermes host through `HermesCronClient` (#1040), the
`CronDataClient` beside webui's `APIClient`. It reads `GET /api/cron/jobs`, a bare array
of every Profile's jobs, paused and completed included, and sends `POST /api/cron/jobs`,
`PUT …/{id}` with `{updates}`, `POST …/{id}/pause` and `…/resume`, and `DELETE …/{id}`,
each with the job's own `?profile=` (a hint the host checks). An update never names the
job's id or Profile: the host can't move a job, so the editor locks the Profile. A 424
on create is saved with the host's warning. Another 4xx shows the host's `detail`; a 403,
502-504 or 520-530 never comes from Hermes and gets the connection's proxy or tunnel
copy. Running state is a `fire_claim` or a
`latest_execution` still `claimed` or `running`; recent runs are each job's `last_run_at`
and `last_status`. The editor reads `GET /api/cron/delivery-targets?profile=` and
`GET /api/skills?profile=` for the Task's Profile, and `model.options {profile}` and
`profiles.list` over the gateway. The list warns once when any enabled Task's
`scheduler_heartbeat_age_s` passes 180 s, three missed 60 s ticks. Jobs carry
`hermes_home`, a host path, which is never decoded. Toast notifications are webui-only.
It is a row on the home's Sessions side (#709).

Run Now (#1041) is `POST …/{id}/trigger?profile=`, which runs the job before it answers,
so it gets the long deadline and goes out on its own task. `TaskDetailViewModel` then
reads the list every 5 s until the host's outcome: the trigger's job, or a read where the
Task no longer runs and its `last_run_at` is newer than before the tap. "Running" shows only
once a read does. ADR 0153 has which failures keep reading and which show. Three failed reads in a
row end it with the read's error. Leaving the screen stops the reads, never the run, and nothing
is resent. A paused Task asks first, because the trigger
resumes it; a completed one has no Run Now, because the host refuses it. The list's row
action runs the same machine and shows each list it reads, unless a change or a refresh
landed on the list while that read was out.

Stop (#1729) is `POST …/{id}/cancel?profile=`, which ends only the live run and leaves the
schedule, pause state and next run alone. The list carries that run as `live_execution`
beside `latest_execution`, so a non-null one also counts as running (it covers a scheduler
run behind a refused Run Now's newer row). A host whose list lacks the `live_execution` key
offers neither Stop nor the editor's Missed runs. Stop replaces Run Now while the Task runs,
asks first, then reads the list every 5 s, with Run Now's three-failure limit, until the
Task no longer runs: "Stopped" when `last_status` is `cancelled`, otherwise "Finished before
it could stop". `cancelled: false` shows the host's `detail` and reloads. A Run Now already
following the run settles the Stop instead of a second read loop. A stopped run clears
`last_error`, so the header shows "Last run stopped" with `latest_execution.error` instead
of the failure box. Missed runs is `catch_up`: `true` runs one catch-up, `false` skips,
`null` is the host default (`cron.catch_up_missed`). Create sends it only when not the
default; an edit sends it only when changed, `null` for Server default.

Run history (#1042) is `GET …/{id}/runs?profile=&limit=100`: the Task's newest 100 run
sessions (`cron_<job>_<YYYYmmdd_HHMMSS>`), newest first, as one page with no offset or
total, so there is no "Load more". A row decodes only its id, start and end, `is_active`,
model, tokens and cost; never `system_prompt`, and not `preview`, which is the Task's prompt
behind the scheduler's cron preamble on every run. Its `title` is the session's own unless the host
labels the run `"<STATUS> · <reason>"` (a stopped session run, a script-only run): a leading
`CANCELLED`, `FAILED`, `MISSED` or `COMPLETED` is that run's own outcome. A run's output is its session's final
reply, the last assistant message without tool calls, from `GET /api/sessions/{id}/messages?profile=`;
a 404 shows the run as unavailable. The host keeps one outcome per Task and stamps
`last_run_at` once the run's session has ended, so the detail reads the job before its runs,
and only the newest run that ended by `last_run_at` shows `last_status` and `last_error`. An
`is_active` run shows running, and other runs claim nothing, as do runs read before a newer
outcome (a finished Run Now's, or a refresh whose runs read failed) until the next read. The
detail's latest output is that run's reply, read only when it failed. A page without its
`runs` list is a failed read. Nothing reads `/api/fs/*`.

## Skills on a Hermes host

The Skills screens run on a Hermes host through `HermesSkillsClient` (#1069), the
`SkillsDataClient` beside webui's `APIClient`, bound to the inbox's selected Profile, which
the screen names (its subtitle on iOS 26, in the title before). It reads `GET /api/skills?profile=`, a bare array with disabled
skills included, whose `enabled` becomes the app's `disabled` (the Tasks editor's skill list
shares that decode), and `GET /api/skills/content?name=&profile=`. A toggle is
`PUT /api/skills/toggle` with `{name, enabled, profile}` in the body, where the host reads the
Profile first; a refusal rolls the row back and shows the host's `detail`, and a missing skill
is a 404 `{detail}`. The host sends no tags, and has create and edit routes the app does not
use. It is a row on the home's Sessions side (#709).

A skill's linked files (#1070) are the other files in its SKILL.md's folder, the content
reply's `path` without `/SKILL.md`: an opaque handle, never shown, logged or persisted (ADR 0152).
The detail lists it with `GET /api/fs/list?path=` and each
folder directly inside it, two levels in all, as one flat sorted list of paths relative to the
skill, without SKILL.md or dotfiles. A listing the host can't read, including its 200
`{entries: [], error}`, adds no files and no error. A file opens through
`GET /api/fs/read-text?path=`; `binary` shows No Preview, and `truncated` (past 512 KiB)
shows the start with a "Preview truncated" note. Every path is the folder joined
with names from its own listing, never the listing's `path` (ADR 0179). A name
that is empty, `.`, `..` or holds a
separator is refused before any request.

## Workspace on a Hermes host

A Hermes chat's Files, its previews, transcript file links and MEDIA references read the host
through `HermesWorkspaceFileClient` (#1112), the `WorkspaceFileClient` beside webui's
`WebUIWorkspaceFileClient`. The chat's workspace (`HermesWorkspaceContext`) is its server,
Profile, stored key, and the `cwd` and `terminal_backend` the latest `session.info` or attach
reports; a Move to Project changes `cwd`, and the open tree drops everything and lists the new
folder. Files opens the chat's outputs once the session has a stored key and a working folder.
Output previews use the same session-scoped downloads as transcript media. Workspace can
browse local and SSH folders. When the shared gateway omits `terminal_backend`, the first
workspace read establishes which filesystem the Profile uses, and every later read checks it
(ADR 0179). Transcript workspace links, the composer's
`@` panel (#1113) and Git (#1114) still require an explicitly local workspace.

- **Fence.** The fence is the client's rule, not a security boundary (ADR 0179). Paths
  across the seam are workspace-relative; only the
  Hermes client composes `cwd + "/" + path`, and it refuses an absolute path, a `..` component
  or a path with nothing past the root before any request. A child's path is its folder's plus
  its `name`, never the listing's `path`. A file's download (`/api/fs/download`)
  sends its host path with `profile` and no `session_id` (#1138); a MEDIA path goes as the reply
  wrote it, with `session_id`. Rows, previews and errors show relative paths,
  and a refusal whose `detail` names a path reads as the generic failure.
- **ENOENT-as-200.** `GET /api/fs/list` answers a folder it can't read with 200
  `{entries: [], error}`: `ENOENT` or `ENOTDIR` on the root is the folder-missing state, on a
  subfolder that row's failure; `EACCES` is a permission failure. None reports an error.
- **Lazy folders.** The host lists one folder at a time, and a macOS-protected folder (Desktop,
  Documents, Downloads, …) can block 6–11 s before answering `Interrupted system call`. So a
  Hermes chat lists the workspace root only after Workspace is selected. Each folder stays
  closed until tapped. Webui opens its top-level folders (#1138).
- **Hidden folders.** The listing hides `.git .hg .svn .cache .next .turbo .venv __pycache__
  build dist node_modules target venv` and credential files, as Desktop does; the app adds no
  workaround. A symlinked folder lists as a file, so it is not browsable and opens the preview's
  "can't preview" state.
- **Reads.** `GET /api/fs/read-text` is the first 512 KiB, decoded with replacement
  characters, so it is only a preview: Save and Share always download the file. `binary` shows
  No Preview, and `truncated` shows the start with a "Preview truncated" note, without a line
  count. A symlinked folder answers 400 `Path points to a directory` to `read-text` and
  `download` alike (`BotArtifactFailure.folder`), which shows No Preview whatever its name.
  Image, Quick Look and MEDIA previews and MEDIA thumbnails stop at 25 MB; Save and Share (of a
  file, or of a MEDIA image or video whose preview stopped there), and an inline MEDIA file's
  export and audio, have no cap, as on webui. Save and Share accept an empty file; every other
  download treats an empty body as a failed read. Inline MEDIA in the
  transcript downloads as sent files do, on the session's Profile and stored key.
- **Caches.** The tree's expansion is kept per server, Profile, stored key and `cwd`, so two
  chats in one folder never share it. A `cwd` change closes a file preview or file link opened
  from the old folder.
- **`@` panel and chips (#1113).** The composer's `@` panel asks `complete.path` on the
  attached runtime, not `/api/fs/list`: the host completes against the
  session's `cwd` and ranks and caps its own rows (30). A name of two or more characters
  with no `/` goes as `@file:name`, the host's fuzzy search over every folder (#1388); a
  path, one character or the bare `@` lists one folder. An `@path` in the draft or transcript
  becomes a chip when `complete.path` for that plain path lists it, so a big folder still
  confirms it. Same `local` gate as Files. A `cwd` or backend change drops the chips and the pass in
  flight, and the chat checks again in the new folder; an open panel asks again there (a
  webui switch does not reload it: that switch is optimistic). A `complete.path` with no
  reply fails only that lookup, never the chat's connection.
- **Session references (#2164).** `HermesSessionReferences` belongs to one chat, so its server and
  Profile never change. It titles every `@session:<profile>/<id>` in the transcript and draft, once
  per Session, and reads the recent list again after a reconnect to pick up renames; a tap always
  resolves the exact ID again before opening. The `@` panel's order is Bots (a bot's chat only), Git
  (`@diff` and `@staged` inside a repository, ADR 0199), Sessions, Files (`BotAtPanelSection`). Up and Down on a hardware keyboard highlight a row and Return picks
  it; with none highlighted Return keeps sending or typing a newline. `@session:`, `@diff` and `@staged` are never asked of
  `complete.path` as chips. See ADR 0195.
- **Files search (#1389).** A Files query the `@` panel would send as `@file:name` also asks
  that search, debounced, and lists the host's file hits (never folders) in a Workspace
  section above the loaded tree's matches ("Open Folders"), minus paths the tree already
  shows. SSH only supports filtering loaded files. ADR 0179 has what each gateway needs and why the
  search runs on a client of its own. Spaced names work too. One-character and path-shaped queries
  filter the loaded tree only. The section stays
  up while the root listing loads or fails, under its error bar and Try Again. Opening a hit
  opens its preview without listing or expanding a folder above it. A reply that lands after
  the `cwd` moved is stale; a failed search shows "Workspace search unavailable" with Try
  Again, never No Matches.
- **Git reads (#1114).** The Git menu, Changes sheet, diffs and turn-changes card read
  through `HermesGitClient`, the `GitDataClient` beside webui's `WebUIGitClient`, mapped into
  webui's Git models. A folder outside a repository hides Git. It
  shows the whole repository holding the `cwd`: `GET /api/fs/git-root?path=<cwd>` resolves the
  root once per folder, and `git/status`, `git/review/list?scope=uncommitted` and
  `git/review/diff` all take `path=<root>`, since their paths are root-relative. Rows are
  `review/list`'s (uncapped, sorted) joined by path with `status.files`' flags, which the host
  caps at 200; a row past the cap has no `unstaged` flag and takes untracked and conflicted from
  its status letter, so the list is never marked truncated. A staged row past the cap gets its
  diff from `git/file-diff`, the whole change against HEAD (ADR 0178). Before the first commit
  there is no HEAD and `file-diff` answers `""`, so a
  new (`A`) file there shows its current content from `fs/read-text` as all additions. Tool paths
  are relative to the `cwd` or absolute; the turn-changes card anchors them to the `cwd`,
  collapses `.` and `..`, and maps them to root-relative row paths before joining. `git-root`
  resolves symlinks (`/private/tmp/app`) while the `cwd` keeps its spelling (`/tmp/app`), so the
  `cwd` is matched to the root by the root's trailing folders; a symlink that renames a folder
  leaves the path unmapped. A diff over 512 KiB shows webui's too-large notice, and a
  `Binary files … differ` patch the binary one. A failed git call is 400 `{detail}`, git's
  stderr: it reads as "Repository status unavailable", and neither it nor the root is shown or
  logged. Fetch and Pull show only through the hermex-push plugin (Sync, below); without it they
  are hidden and the menu shows the branch and `↑ahead ↓behind` as a row above Changes
  instead. The turn-end refresh and the
  Changes card work as on webui. A `cwd` or backend change closes an open Git sheet and reads the
  new folder's repository.
- **This Branch (#1386).** The Changes sheet's "Uncommitted | This Branch" control, Hermes only,
  reads `git/review/list?scope=branch` and `git/review/diff?scope=branch` at the root. The host
  picks the merge-base itself (the first of origin/HEAD, origin/main, origin/master, main and
  master that has one) and ignores a `base` sent; no base answers no files and `base: null`
  ("No base branch found"). Every row is `status: "M", staged: false`, added and deleted files
  too, so rows carry counts only and no kind chip; the branch name and detached flag come from
  `git/status`. Each scope keeps its own state, and branch review progress is keyed by the
  repository plus the merge-base (`GitDataClient.progressScope`), so the working tree's status
  never prunes it. Read-only: writes stay on the commit sheet and the Git menu.
- **Since turn start (#1392).** An idle Send in a `local` folder (no turn running, no other send
  or rewind in flight) waits for one `git/review/rev-parse` before its prompt goes out; the sha
  is bound to the turn that send starts, whose start frame can beat the reply. A failed read
  sends without a base; a cancel or reattach meanwhile sends nothing. Any other turn (a queued
  prompt, another client's, a rewind), a folder move, `/undo` and an attach that lost frames
  outside the turn drop it; a reopened chat has none. At turn end the latest turn's File changes
  card reads `git/review/list?scope=lastTurn&base=<sha>` (`git diff --numstat <sha>`: commits
  since it plus the tree's tracked uncommitted changes, all `M`, then untracked files as `?`)
  apart from the toolbar's status, and its rows and diff use `review/diff?scope=lastTurn&base=`,
  so committed work keeps its counts and opens. An untracked row's range diff is empty, so it
  reads `git/file-diff`, which all-adds only a file still untracked. The card says "Since turn
  start", or "Uncommitted changes" without a base or after a failed read, with what each covers
  behind an info button. Progress is keyed by the base. No exact turn snapshot exists: edits
  that predate the turn, and other clients' edits, are in the range.
- **Git writes (#1115).** Stage Changes, Commit, Commit & Push, Push and the inline commit button
  go through `HermesGitClient` too, on `git/review/stage|unstage|revert|commit|push` with
  `path=<root>`, each `{ok}` or 400 `{detail}`. The host guards none of it, so the client does.
  Stage, unstage and revert always name one `file` (without one the host acts on the whole tree,
  `git clean -fd .` included), sent as `:(literal)<path>`, since the host hands it to git as a
  pathspec where `*` would reach other files; `HermesREST.isGitFile` refuses a blank, absolute,
  `.` or `..` path. Each write reads `git/status` and `review/list` again and acts on the rows
  matched by exact path, never trimmed: the host keeps an untracked name's spaces but trims a
  tracked one's, so a path listed twice is refused. A conflicted row (including a `U` past the
  status cap) can't be staged or discarded; a rename can't be discarded or unstaged (its row
  names only the new path). A commit refuses with nothing staged (the host would `git add -A`) or with a
  conflict; push refuses a detached HEAD, which the host skips silently. Discard unstages a staged
  row, then reverts it, which deletes an untracked or newly added file. "Commit selected" is a
  sequence, because the host has no temporary index: ADR 0177 has its order, when it is refused up
  front and when it restores the staged files. Before the first commit it is refused because the
  host's file-less unstage fails there. A failed restore is reported (before the commit as its own
  refusal, after it as "Committed, but some files couldn’t be staged again." with the
  sha). After a commit `git/review/rev-parse` gives the sha (null before the first commit). Writes
  belong to the chat (`HermesChatTurnCoordinator.gitWriteDispatch`): a write begun while a turn
  runs, a message is sending or the screen shows cached data sends nothing, and each request
  checks again as it goes out, also stopping once the chat reattached or left the folder. A
  folder change also retires the chat's Git state (`GitWorkspaceAvailabilityViewModel.retire()`),
  so a quick commit or push still running there shows no toast or alert in the new folder. The
  Git menu and the commit sheet share one `GitWriteLock` per repository: while either writes (a
  quick commit's message wait included), the other's write controls are disabled and its writes
  refused. A suggested message is `commit-context`'s diff (or the selected files' `file-diff`s,
  a new file's current content before the first commit, when that is empty), sent to
  `llm.oneshot` with the `commit_message` template, `recent` as `recent_commits`, the chat's
  runtime as `session_id`, temperature 0.8 as Desktop sends it, and the last suggestion as
  `avoid` on Regenerate. Every write reads the status again, and so does a failed one (webui's
  failed writes don't, and only a Hermes sheet shows the commit's sha: `GitDataClient.isHermes`).
  A refusal reads as "Git couldn’t finish this change on your Hermes host.", never git's stderr.
- **Branches (#1116).** The composer's branch picker lists `GET git/branches?path=<root>` (local
  heads, then remote-tracking refs with no local head) and switches with `POST git/branch/switch
  {path, branch}`, which runs `git switch`. A remote row goes out by its short name
  (`origin/x` → `x`), and only while a fresh read of the list has no other branch called
  `x`; a name the host would rewrite (`HermesREST.isBranchName`) is refused (ADR 0174). A
  switch is a write the chat owns, as above, holds
  the repository's `GitWriteLock` (the picker is disabled while another write holds it), and any
  uncommitted change, untracked files included, refuses it with "Commit or discard first.":
  there is no stash, and `git switch` would carry the changes across. After a switch the status
  and branches are read again.
- **Sync (#1236).** The host's git routes end at `branch/switch`, so Fetch, Pull and New Branch
  go through hermex-push 0.6.0's `POST /api/plugins/hermex-push/git/fetch|pull {path}` and
  `git/branch {path, name}` (`git fetch --prune`, `git pull --ff-only`, `git switch -c name`
  from HEAD), each `{ok, message}` or 400 `{detail}` as the host's own routes answer. They show
  only while the plugin's `/capabilities` lists all three (`HermesGitClient.supportsSync()`,
  read with each Git load through the chat's own connection), and are hidden, exactly as before,
  for no plugin, an older one or one not loaded. Each is a write the chat owns, holding the
  `GitWriteLock`, and reads the status again after it; git's `message` is not shown. New Branch
  is allowed on a dirty tree, carrying the changes, which is the usual reason to make one; a
  switch to an existing branch still refuses them, and there is still no stash. Pull is
  fast-forward only, with webui's confirmation copy.

## Memory on a Hermes host

The Memory screen runs on a Hermes host through `HermesMemoryClient` (#1073), the
`MemoryDataClient` beside webui's `APIClient`, for the Profile the home's Sessions side
lists (#709). My Notes and User Profile are `<path>/memories/MEMORY.md` and `USER.md`, where
`path` is the Profile's `profiles.list` row, read on every load and save; no other path is ever
built, and it is never shown, logged or kept (ADR 0075). They are read with
`GET /api/files/read?path=` (404 is empty; a file over 512 KiB or
not UTF-8 shows the section read-only) and written with `POST /api/files/upload`, which
creates a missing folder. Not `/api/fs/*`, which since 0.22 follows the dashboard's Profile to
its SSH terminal machine, where these host paths don't exist (#1566). Agent Soul is
`GET`/`PUT /api/profiles/{name}/soul`.
`GET /api/config?profile=` is the whole unredacted config; only `memory` is decoded: a
section whose flag is off is hidden, and `memory_char_limit` and `user_char_limit` (default
2200 and 1375) are counted in Unicode scalars, Python's `len`, with Save off over them.

A save re-reads the file and refuses with `MemoryConflict` ("Changed on the host", the draft
kept, Reload drops it) when it no longer matches what the editor opened with and doesn't
already hold the draft (a retry after a save whose reply was lost is no conflict); notes and the
user profile are then written by `MemoryCanonicalizer` in the agent's own entry format
(entries joined by `\n§\n`, trimmed as Python trims, no BOM, CR or empty or repeated entries)
and read back; ADR 0075 has why, and the window in which the agent can still write.
Project context
and modified times are webui-only. It is a row on the home's Sessions side (#709).

## Updating Hermes

A Hermes server's Settings card shows the host's update standing under its Version row
(#1075), one callout in the push section's style. `HermesUpdateClient` reads
`GET /api/hermes/update/check` when Settings appears (the host caches it for 24 hours; Check
adds `?force=true`): `{install_method, current_version, behind, update_available, can_apply,
update_command, message, commits?}`, where `behind` is 0 when current, -1 for an unknown count
and null when the check couldn't run, and only a git install `can_apply`. Any other install
shows its `update_command` with Copy, except `managed-runtime`, whose command is a sentence.
Update asks first, because running turns stop and the host restarts, then sends one
`POST /api/hermes/update` (no body): `{ok: true, pid, action_id}`, `{ok: true,
already_running: true}`, which is followed like a new run, or 200 `{ok: false, error, message,
update_command}` for an install it won't update in place. A POST that fails without the host's
answer reads the status once and follows a run the host reports, rather than offering another.

`HermesUpdateMachine` follows the run every 3 s. It reads
`GET /api/actions/hermes-update/status?lines=40` (`{running, exit_code, pid, lines, receipt?}`),
then, once the receipt says success, the public `GET /api/health` (`{ok, version}`). A read
with no answer (a dropped connection, a proxy's 502, Cloudflare's 530) is the dashboard
restarting. The receipt summary (`{outcome, started_at, post_version, …}`, also
`GET /api/hermes/update/receipt`, 404 before any update) is the outcome. Only one that
differs from the receipt read before the POST counts, and an exit code only while
the status still names the POST's `pid` (ADR 0144).
Success is done once health answers on `post_version`; partial and failed show the last
✗ or ⚠ line of the update log. No answer for 2 minutes, or 2 minutes on another release,
ends in "Restart the dashboard on the host" with `hermes dashboard` and Check again, which
reads once. A wait stops after 10 minutes on what the host last said, unless the run has
finished and only the release is left to wait for. Both limits count only time the app watched.
The status read signs in again on the restarted dashboard's first 401, through
`HermesConnection`. Once done, the saved version follows (`AuthManager.hermesServerUpdated`)
and the shared gateway socket is dropped so Bot screens reconnect at once.
`HermesUpdateModel.watch` paces the reads itself; `HermesRestartWait` serves push's restart and
Serve Every Profile. The model is per server and outlives Settings; another server becoming active
retires its connection and pauses the reads, and Settings picks them up on return.

## Insights on a Hermes host

The Usage screen runs on a Hermes host through `HermesInsightsClient` (#1074), the
`InsightsDataClient` beside webui's `APIClient`, bound to the inbox's selected Profile, which
the title names. A window is `GET /api/analytics/usage` and `GET /api/analytics/models`, both
`?days=&profile=`, and `insights.get {days, profile}` over the gateway, mapped into webui's
`InsightsResponse`. Totals, sessions, cost (`estimated_cost`, as webui) and the daily chart
come from usage; `daily` lists only days with sessions, by UTC date, so the chart is carried on
to today. The hit rate is computed here, cache reads over input plus cache reads, and reads a
little above webui's because the host reports no cache writes. The models card is one row per
model and billing provider, the provider leading its subtitle, in the host's order; the same
pair can repeat (auxiliary usage), as on the dashboard's Models page. Messages come from
`insights.get`, which counts only visible sessions among the newest 500 (no Bot Chats), so
they read "≈". The host has no hours or sessions list here (`InsightsFeatures.hermes`): the
picker has no Today, top sessions never show, and a failed read is the screen's error rather
than a fallback. Limits (#1237) show only where hermex-push's capabilities list
`GET /provider-quota`: the providers come from the Profile's `model.options` (its `provider`
active, each authenticated row keyed), and each card from
`GET /api/plugins/hermex-push/provider-quota?provider=&profile=&refresh=`, which answers in webui's
`/api/provider/quota` envelope, so selection and cards are webui's. An OpenRouter key without a
spending limit has no window and so no card, where webui shows its credit balance. A store the host can't read (a 503
whose `detail.error` is `state_db_…`, or 5017) gets its own copy, never the host path the 503
names. Empty-window sums arrive as null and read as 0. It is the Usage row on the home's
Sessions side (#709).

## Opening a bot from outside the app

One URL route lands on a bot conversation: `hermes-agent://bot?server=…&
connection=…&profile=…[&conversation=…]` (`BotDestination` and the parser live in
`Features/Bots/BotDeepLink.swift`, the host in the widget-shared
`HermesDeepLink`). It routes only by identity the server owns — configured server
URL, Bot connection UUID, Profile name — so equal display names, or equal Profile
names on two connections, can never resolve to each other.

`BotDeepLinkRouter` decides the outcome before anything navigates, from the Bot
Mode gate, the server registry, the destination server's Keychain connection and
the auth state: Bot Mode off, an unconfigured server, or a removed or replaced
connection drops the link and the app just opens; signed out holds it until the
next sign-in; another server activates first, and the rebuilt tree routes it. The
roster is never waited on to route: `BotsInboxView` resolves the held destination
(ADR 0015). Opening follows the ordinary canonical resume rules: a
link never sends a prompt and never auto-continues on its own.

`conversation` is the bot's durable canonical root when the sender knows it. It is
seeded as `HermesConversation.root` (`linkedRoot`), so a link to a chat the host has since
replaced opens the current one with the same notice as a reattach (#1339).

The Bot widget (#1643, `HermesLiveActivityWidget/BotWidget.swift`) shows one bot on a small
widget (its `bot` setting) or a row of 4 per row on medium and large (its ordered `bots` list, up
to 4 and 8), each bot its own link. Every tap uses a second route,
`hermes-agent://bot-widget?server=<digest>&profile=…` (`BotWidgetDestination`), because the
app group holds no server URL and a connection UUID dies on sign-out. Its own host keeps
`botDestination(from:)` from reading it. `ContentView` finds the configured server whose URL
digest matches (none: the app just opens). With a saved Bot connection it becomes an ordinary
bot link and routes as above; a signed-out Hermes server is made active so its sign-in form
shows, and `PendingLinks.botWidget` holds the tap until sign-in saves the new connection, or
drops it once another server is active. The widget and its picker read only
`Widgets/bot-chats.json`, which `BotWidgetPublisher` writes on each roster read; avatars are
rendered only for configured bots, once per look revision and Bot connection, after the inbox's photos load.

## Opening a Hermes session from outside the app (#1176)

`hermes-agent://session?server=…&id=<stored key>[&profile=…]` names one stored session on one
configured server: `HermesSessionDestination`, built by `HermesDeepLink.sessionURL(for:)` (widget-
shared, Foundation only) and parsed and resolved in `Features/Hermes/HermesSessionLookup.swift`.
A missing `profile` is unknown; an empty one is the host's default Profile.
`HermesSessionLinkRouter` routes it as a bot link is routed, from the registry and auth state:
an unconfigured server drops it; another server, signed in or on its sign-in form, is switched
away from first; signed out, it waits for sign-in. A webui server's link becomes its
`WebuiPushDestination`, as `webui-push` and a local alert's do, and `session?id=` without a
server keeps its webui route (#971). The home turns to Sessions and closes Settings and Add
Server; its list pops its chat and pushed screens and closes its sheets and confirmations
(`HermesSessionListCovers`), so the chat or notice shows on the list, and looks the session up
(`HermesSessionLookup`) on the server's saved connection:

- A named Profile is one `GET /api/sessions/{id}?profile=` read; `""` reads the Profile
  `profiles.list` marks `is_default`; none reads every Profile at once. One hit opens, none
  says "That chat is no longer on <server>.", two or more say "That chat is in more than one
  Profile. Open it from Sessions." and open nothing, both as the list's `ActionToast`.
- A reply whose `id` isn't the link's key is no hit (ADR 0130). The read doesn't
  follow a compression chain or name its root, so the
  lookup steps up while the parent ended in `compression` (at most 8 parents): the chat opens by
  the link's key and caches under that root (`HermesSessionChat.lineageRoot`), as its row does.
- The found row opens the way its list row does: a Bot Chat through the bot route (#1146), any
  other session in the main chat. A room's session never opens.
- A failed read (unreachable host, a 503 store) drops the link with no notice; a refused sign-in
  keeps it held while the server signs out to its sign-in form (#942), and it opens after.
  A link never sends a prompt or answers a request.

## Shortcuts on Hermes (#1180)

New Chat and New Chat with Voice on an active Hermes server, signed in or not, open a new session
there (`HermesNewChatDestination.onActiveServer`), never a webui server; on a webui server they are
unchanged. New Chat in Profile takes a `ProfileEntity`: a Hermes server's Profile is
`<server URL>|<profile>`, so the same name on two servers is two choices, and queues
`new-chat-profile?server=…&profile=…`; one whose server or Profile doesn't parse opens nothing
(`HermesDeepLink.isWebuiNewChatInProfileURL`). A bare id is a webui profile and keeps its webui
route, so a Shortcut saved before #1180 opens as it did (#971); every bare id resolves through
`ProfileEntityProvider.profileServer`, the one place #707 can redirect them.

`PendingLinks.hermesNewChat` routes from the registry and auth state as a session link does: a
removed server drops it, another active server is switched away from, a signed-out server holds it
for sign-in. The home turns to Sessions and the list opens `.new(profile:)` over whatever covers
its rows, in the Shortcut's Profile or the one New Session uses, once the list has read the host
live (`SessionListViewModel.isHermesLive`), even when the Shortcut names its Profile, and never
from the offline cache (New Session is off offline). The voice variant starts
dictation (`HermesSessionChat.autoStartsVoiceInput`). A Profile is a bot: it is listed once and
opens a new session, never its Bot Chat.

The picker (`ProfileEntityQuery.suggestedEntities`) has a section per configured server, untitled
when only one server lists anything. A Hermes section reads the public `GET /api/status`
`profiles` (names only, reported behind the sign-in too) with the server's saved Connection
Headers and no sign-in, titled by the name the Bots roster last showed
(`HermesProfileNameCache`, app group, keyed by a digest of the server URL, written on every roster read, kept across sign-out,
deleted with the server) with the Profile's name under it. An unreadable host lists that cache. A
webui section, "<server> (Web UI)", is the `profileServer` list with its model · provider subtitle.
A saved Hermes id resolves from the id while its server is configured, without a network read.

## Shares on Hermes (#1181)

A share while a Hermes server is active opens a new session there, never a webui server. The
extension and its app-group inbox are unchanged: `ContentView` reserves the next share and hands
it to `HermesServerHome`, which turns to Sessions; without a saved connection it releases the
share, which stays queued. Once the list has settled New Session's Profile and read the host live
(`SharedImportReservation.hermesOpening`, as a Shortcut's new chat), it moves the share into that Profile's new-session
draft (`transfer`, `moveIntoDraft`, `ChatDraftStore.appendShare`): the text goes after any unsent
text and the files, prepared as a Hermes send takes them under Bot Chat's limits, after any staged
ones, all written to disk before `ContentView` consumes the reservation. A file that can't go now
(its type or size, an unreadable image, a full draft, rechecked as the move commits) fails the
whole move, which releases the share; one
cut short by leaving the list hands it back still reserved (`SharedImportQueue.abandon`), so a
staged share is never lost. The list claims the share as its move starts, and no home, on this
server or another, is offered it until that move ends, so a server switch mid-write can't put it
in two servers' drafts. The draft records
the share's item id with its content (`ChatDraft.sharedImportIDs`), so a retry, or a replay after
the app quit before consuming, adds nothing and is consumed. A composer already open on that draft
keeps records it never saw (`setAttachments(_:replacing:for:)`), and a move whose records or text
are gone by the time its write lands takes back only what it added, on disk before the share is
released, and stays queued (#1198 tracks the composer's side). The list then pushes `.new(profile:)`, whose composer restores that draft, and the first Send creates
the session and uploads each file once (#1012). Leaving without sending keeps it for the next New
Session, and a Profile picked before sending carries the draft into the new Profile's chat
(#1015), unless a draft already waits there. A webui list opens one share and offers later ones in
its Open Next banner; the Hermes home has none, so it opens each share as it arrives
(`SharedImportQueue.reserveNext`), and each adds to whatever the same Profile's draft already holds.

A share (not a Shortcut text) first opens the Share To sheet over the list (#1915,
`HermesShareDestinationSheet`); New Session is the path above. An existing session, or a Bot Chat
(`.canonicalChat(profile:)`), takes the same move into its own draft key, then opens there: a
session over the list, a Bot Chat through `pendingBotDestination` on the Bots tab. A group room
takes text only, since `groups.send` carries no files: its row is disabled for a share with files,
and a text share is consumed as the room opens, its text handed over in memory
(`BotInboxSelection.open(room:draft:)`). The reader consumes that handoff once and appends the text
to any existing draft; if the room closes first (an unavailable room driver), the inbox keeps the text
with the room's draft. Text that arrives during an unresolved send waits in memory until the draft
can be edited again. Rooms list from the inbox's room list, cached rows included; the sheet opens the inbox if it is idle and closes it on dismiss unless it handed a room to Bots; a Bot Chat pick closes it before the draft move, so the Bots tab opens its own inbox and dismissal can't close that one. The sheet lists what the extension skipped, since Bot Chat and rooms show no share notice. A share queued behind a room pick waits while that room stays open (`sharedRoom`), then turns to Sessions once the user leaves it. In compact layout this clears the Bots selection and parks the draft in the inbox. Cancel or swipe-down releases the share,
which is offered again on the next foreground. A share stays reserved while the sheet is open, and the extension skips
content already queued or reserved, so a reservation left by an earlier launch (the app quit or was
killed over the sheet) returns to the queue on the next reserve (`reservationOwner`) instead of after
`reservationLifetime`; only the app reserves, so no live owner loses it. The compact home's stack is keyed by tab, so a
share that turns to Sessions also pops a pushed room or Bot Chat instead of opening under it.

New Chat with Content's text (#1402) rides the same inbox as a Shortcut record bound to one Hermes
server and, optionally, one Profile; it opens only there, switching servers or waiting for sign-in
(`SharedImportQueue.shortcutRoute`). A named Profile is checked with a fresh `profiles.list` before
the move (`confirmingProfile`), since a chat over the list pauses its updates. While a Shortcut
text's chat shows, later Shortcut texts wait behind it (`SharedImportQueue.reviewing`), whatever
`SharedImportQueue.reserveNext` says about shares, until that chat's notice offers Open Next or Discard or the
chat closes.

## Bot lifecycle

The inbox's `+` button and a row's context menu create, duplicate and delete
bots on the current Bot connection (#483). Hide stays the non-destructive
alternative and is offered again inside the delete confirmation.

`BotCreator` owns one create or duplicate for one connection. The Profile name
is the slug of the typed display name under the host's rule
(`[a-z0-9][a-z0-9_-]{0,63}`, never `default` or another reserved word); a name
already on the roster is refused before any write. Setup is three host writes
in order, each with its own outcome: `profiles.create` (name, optional
description, optional `model` + `provider`, `clone_from` when duplicating),
`profiles.configure` with the drawn look under `ui_meta_expected_revisions` 0,
then the canonical chat: an exact-title `session.list` first (adopt before
mint, as Desktop), and only on a confirmed absence `session.create({profile,
title: "Bot Chat", hidden, follow_profile_config})` followed by `session.title`
on the runtime id so the lazy row is persisted before any prompt; a `4022`
title collision re-reads and adopts the winner. No kickoff prompt is sent.
Try Again repeats only steps that are not done, and a step whose reply was
lost re-reads the host (`profiles.list`, `session.list`) before writing again,
so a retry never mints a second Profile or chat. A look failure is reported
and the chat step still runs; the Edit screen fixes the look later. Leaving
the sheet mid-write marks pending steps uncertain; nothing retries on its own.

Credential inheritance is one explicit switch, on by default: on sends
`share_auth: true` so the bot reads the host's `auth.json` in place (one token
pool, no forked refresh), off sends `mirror_credentials: false` so the bot
starts with no keys. Secret values never reach the phone. A create whose reply
reports neither `model_set` nor `mirrored.model_inherited` shows a one-line
note to pick a model. Duplicates clone config, skills and `SOUL.md` through
`clone_from`; the drawn look is copied, the photo asset and Desktop
organization (`pinned`, `sectionId`, `sectionName`) are not, and the chat
stays with the original. Create-from-description (`llm.oneshot`) is not
offered.

Delete is `DELETE /api/profiles/{name}` over the client's authenticated cookie
session, because the gateway has no `profiles.delete` RPC; only a 200 with
`ok` counts. The confirmation names the host and states that the Profile
folder (instructions, settings, skills, saved keys, chat history) is removed
and cannot be undone. On success the phone drops its unread mark, avatar,
drafts (`ChatDraftStore.discardBotDrafts(profile:)`) and offline-cache copy of its chat
for that bot, then re-reads the roster. A
refused delete leaves everything; a lost reply is reported as uncertain and
settled by the next roster read, which purges the phone's state for a bot the
host no longer lists and keeps it for one that survived. `default` is never
deletable. Once the Profile write has been dispatched the sheet locks the name,
role, model, credential switch and look: a retry finishes the remaining steps
with the values already on the host. A create that finished with leftovers (a
look that did not save, no model) stays up with the results until Done; a clean
one closes on its own.

`BotClient` admits `profiles.create`, `session.create` and `session.title` as a
second typed exception: the create shape above, exactly the canonical-chat
parameters, and nothing else. Handler shapes were verified against the
compatibility pin `3abeca16e66cad4875f7b40beb0eb54bc4a589d5`
(`tui_gateway/methods_profiles.py` `profiles.create`,
`tui_gateway/methods_session.py` `session.create` and `session.title`,
`hermes_cli/web_routers/profiles.py` `delete_profile_endpoint`,
`hermes_cli/profiles.py` name rules) without a live mutation.

Unread is device-local. `BotUnreadStore` keeps, per connection UUID and Profile,
the canonical `last_active` the user last saw, in `UserDefaults` because the
values are timestamps and never leave the phone. The first roster load seeds a
missing mark so a fresh install starts quiet; opening a chat marks it seen, and
returning marks the next roster read seen once so activity that was on screen
during the visit does not come back as unread. Removing the connection deletes
its marks with its drafts.

Live status comes from `session.active_list`, on a gateway once per bot with its Profile
named and otherwise once with `{}` params (ADR 0093; the latter verified at the
`d337b736` pin, where a waiting bot shows only once no other Profile holds its chat: handler `tui_gateway/methods_session.py`, item `server.py`
`_session_live_item`, enum `contracts/sessions.py` `LiveSessionStatus`). The
roster row carries no turn state for the canonical chat, and its
`worker_session` heartbeats describe kanban and tool workers rather than the
conversation. Without a gateway, `session.active_list` lists every non-finalized runtime in the
host process, across Profiles, as `{id, session_key, status, ...}`, and is
read-only. The inbox reads it after every `profiles.list` and matches an item to
a bot when its `session_key` equals the canonical chat's root
(`canonical_session.id`) or the tip the roster read (`resolved_id`). A key two
bots share there marks neither, since stored ids can repeat across Profiles; several
items on one bot keep the most urgent. `waiting` (an open approval, question, or
other server request) shows "Waiting for you"; `working`, `starting` and
`streaming` show "Working"; idle, `resuming` (deferred hydration, not a turn), a
reaped runtime and unknown values show nothing. The word replaces the row's date
and sits under a pinned tile's name, tinted like the Sessions list's attention
states, and never animates. Inside every group (each tile group and each
section) chats sort waiting, then working, then unread, then newest (in Activity;
Manual keeps the user's order); rooms rank with idle bots. `-32601` hides statuses until the next socket; any other failed
read keeps that bot's last known status, marked stale, and never drops the socket (the read is
cancellation-safe and a stall fails only it). The read runs beside the room
read: the inbox goes live without waiting for it. A dropped socket, a changed
connection, or a failed connection read clears them; leaving the screen keeps
them. Because `sessions.changed` can miss a turn's end (post-turn work writes
nothing), the inbox re-reads `session.active_list` alone every five seconds
while it is open, connected, and some bot is busy (or a read failed while one
was), and stops once all are idle. Caveats: `waiting` relies on the
`client.capabilities` handshake (`hermes-server.md`); messaging-gateway and cron turns run in
other processes and never appear; a tip the live agent rotated after the roster
read matches no bot until the next roster read.

A webui server's Bots row sits behind `BotModeGate`, one app-wide `@AppStorage`
bool that is off by default and owned by the Settings "Bot Mode (beta)" row (#496),
which sits under Archived Sessions so new users notice it. Off hides the Bots row on a
webui server's session list and pops the Bots inbox if it is open; nothing else
changes, and Bot connections and drafts stay in the Keychain until it is turned on
again. Hermes servers ignore it (#712). The gate is not per-server because it hides
screens rather than storing user data.

The Bots inbox is a utility destination of the session list, pushed like Tasks
(the detail column on iPad), so the system back button returns to Sessions and
bot chats push on from the inbox. It has no title of its own: the back button
and its search / new / connection toolbar are the whole header.

New Bot code belongs only to the main app and XCTest target, apart from the Live
Activity below. Shares open a new Hermes session on a Hermes server (#1181), with the
extension unchanged; App Intents open Hermes sessions on a Hermes server (#1180).
Existing external entry points (session deep links, App Intents, shared imports,
webui push) replace the navigation destination, which pops an open Bots inbox.

The implementation issue links the installed contract evidence, signed-build and
test results, and remaining manual gates. Physical-phone transport, native
accessibility and integrated live behavior must be validated before declaring
the MVP complete. Simulator or isolated fixtures are not physical-phone evidence.

## Bot Live Activity

A working bot shows on the Lock Screen and Dynamic Island through the same
`AgentLiveActivityManager` and widget as a webui run; there is no second manager
(#489). A bot's chat (`HermesChatTurnCoordinator`) starts, updates and ends the manager
itself, as a Hermes session does (below); it borrows `BotLiveActivity.writeAvatar` for the
avatar and `BotLiveActivity.countChips` for the work counts.

- **Identity.** `AgentRunActivityBot.key` is `bot:<connection UUID>:<Profile>` and
  stands in for the session id; the stream id adds the host's turn start. Equal
  Profile names on two connections never reuse an activity, a reconnect inside a
  turn re-adopts it, and the next turn gets a new one. The tap target is the #554
  bot route, so a tap validates the stored connection like any other bot link.
- **Freshness.** Bot activities request ActivityKit update tokens. For a paired
  server, `PushActivityRegistrar` forwards each token to the relay under the stored
  agent session ID (`session_key`, the resolved compression tip) and registered
  device token. The gateway's short-lived RPC `session_id` and the canonical chat
  root are different IDs; plugin progress hooks use neither of them. After registration succeeds,
  suspension leaves freshness to push; the relay sets a fifteen-minute stale date
  and the widget uses ActivityKit's stale flag. For a session no phone watches (the
  relay answers its progress `no_activity`), the plugin sends routine progress about
  once a minute after the turn's first 30 seconds, so an activity started mid-turn
  catches up within a minute, or at the next status change if that comes sooner.
  Unpaired or failed registrations
  still show "Not connected" / "Open to reconnect" on suspend. A webui run on a
  paired server takes the same handoff (#566): its attributes carry the configured
  server, it requests a token, and it registers under its webui session ID, which
  webui also gives the agent. Webui runs on unpaired servers stay local-only
  (`pushType: nil`). A legacy compression that moves a bot's or a Hermes session's
  stored key mid-turn (`session.info`'s `stored_session_id`) moves the driven
  activity's registration with it (`movePushSession`, #1179): the registrar deletes
  the old route, then puts the token under the new key, so the plugin's progress
  still reaches it. `LiveActivityPushKeys` keeps the moved key for a relaunch (ADR 0071).
  A webui run's compression
  still moves its ID out from under the relay. Ending an orphaned webui activity, or finding one finished at cold launch,
  retires its registration so the relay stops holding that session's banners.
  There is no push-to-start.
- **Attention.** Entering an approval or a question alerts: a paired server's relay
  sends the banner, and otherwise the app's write carries an `AlertConfiguration` when
  it is not in the foreground (`AgentLiveActivityAlertPolicy`, #740). The alert stays
  owed until a write actually lands, so a same-tick chips write cannot drop
  it, and an ask that arrives while ActivityKit is still creating the activity alerts
  on its first write. A repeated waiting event stays silent. On a paired server the
  run's finish or failure can also alert once, through the relay's final update, under
  the Replies and subagent-mute preferences (see Push previews and taps, #888).
- **Ownership.** Before every stale or end call the chat checks
  `drivenSessionID`, so an activity a webui run or another bot took over is never
  touched. Token rotation and retirement are serialized: an in-flight registration
  must be cleaned up before its replacement can register the same session. Those
  checks compare the relay's route (relay, install, device token, session), not the
  configured server, so removing one of two entries for one host (#1178) never deletes
  the route the other registered. Ending,
  dismissal, and server unpairing retire registrations. Cold launch observes paired
  activities without resuming their chats; legacy/unpaired bot activities are removed
  (`LeftoverLiveActivitySettlement`). Its decisions apply only to an activity no chat
  took over, and whose state and key did not change, while the host read or a route
  retirement was in flight.
- **Privacy.** Chips are counts only (plan step, workers, tools). Reply text
  appears only behind the existing response-excerpt setting.
- **Avatar.** The app renders the bot's photo or drawn face to one PNG under
  `LiveActivityAvatars/` in the app group, named by connection UUID, and the
  widget reads it; that is why the widget target carries the app-group
  entitlement. A missing file falls back to the status dot.

A Hermes session in the main chat drives the same manager from
`HermesChatTurnCoordinator` (#1014), starting, updating and ending the activity where
its turn does, with the webui layouts. The key is `hermes:<profile>:<root>`, the chat's
identity (the key it opened by), and the stream id the host's `turn_started_at`, so a
reattach, or the session reopened mid-turn, adopts the turn's activity
(ADR 0036). Only a session's
first turn after an attach is sure to learn `turn_started_at` live; a later one uses the
chat's own turn id, so reopening the session during it replaces the activity. Reply text
follows the excerpt setting; with it off, the reply still moves the status on to writing. An open approval shows as waiting for approval and any other request
as a question. Leaving or a dropped socket marks it stale, and it checks
`drivenSessionID` like a bot's chat. Its attributes carry its server, its tap
(`destinationURL`, the #1176 session link to the root, which opens the session as its row
does, an archived Bot Chat row by its key with its Bot Chat root) and the stored key its
pushes start under (`pushSessionID`). On a paired server it requests a token and the relay
keeps it fresh like a bot's, moving with the stored key (above). One a build before #1179
started has neither: no route (a tap opens the app as it is) and no push. The webui orphan
reconciler skips it. Cold launch adopts a paired one like a bot's; an unpaired one on the
signed-in active Hermes server is checked with one `session.active_list` read (never
`session.resume`): listed under its key, the key it last moved to, or its root with any
status but `idle`, it stays (so does one naming no key);
otherwise it ends as complete ("Response complete"), since how the run ended is unknown, and
retires any registration. A read that fails, or another server's activity, leaves it to its
stale date. A bot's Bot Chat in the main chat (#1145) keeps the Bot identity
instead: `startBot` with `AgentRunActivityBot` for the bot's `BotDestination` at the canonical
root, the stored key as its push session, the bot's name as the title (session titles never
replace it), its rendered avatar, and one stream per `turn_started_at`, so a tap opens the
bot's chat.

The shared content state accepts both existing local fields and the relay's compact
`v`, `status`, `tool`, `tool_calls`, `started_at`, `updated_at` shape. With no reply
text, a webui activity shows `ContentState.detailChips` in place of the panel (#644):
the relay's tool count, then "Updated … ago" drawn by the system, or "Open to read the
reply" once complete. Only a real update time is shown: an app write, or a relay state
with `updated_at`; a state from an older relay shows the count alone. An update within
ten seconds of the run's start is left out too, since it would only repeat the elapsed
timer (a turn without tools sends nothing between its start and its end). Local writes keep
the count the activity already shows, since only the relay counts a webui run's tools. The wire status remains a
string; unknown statuses or newer versions render a generic existing status.
Identity/title come from immutable activity attributes when a push omits them.
The app and widget share this decoder; the share and notification extensions do
not consume it. The relay contract lives in `hermex-push/relay/README.md`.

Rooms have no Live Activity.

## Bot mentions

A bot's chat's composer offers up to eight `@` completions from the roster
for its own connection, excluding the open bot. The same panel also lists this
conversation's workspace files below the roster; see File references. It reuses
the slash panel's presentation and caret-local replacement behavior. Rows show a small static avatar
from the inbox's connection-scoped image cache, falling back to the bot's existing
face; opening or filtering the picker never fetches images. Once selected or
followed by whitespace, a recognized mention becomes the shared composer's
atomic chip with the bot's avatar and display name. The expanded editor and
collapsed pill use the same cached rendering; copy, cut, draft storage and send
retain the original `@tag`. Backspace removes the reference as one unit. Unknown,
ambiguous and code-span mentions stay plain text. Friendly titles and core
`display_name` values supply slug/collapsed aliases; the Profile handle remains
valid, with `default` exposed as `hermes`. Reserved friendly aliases cannot claim
`hermes`, `default`, `all`, `everyone` or `user`. Any form claimed by multiple bots
is unresolved, even if more than two bots claim it. Autocomplete falls back to an
unambiguous handle when a friendly tag collides, and omits bots with no usable
tag. Transcript filtering validates the complete trailing identification note
before hiding it; similar user-authored examples remain visible.

Mentions identify agents; they do not deliver messages. At an explicit Send,
Queue, Steer or Redirect, `BotMentions` ignores inline/fenced code and email
addresses, resolves the original draft, and appends Desktop's identification
note to the existing prompt payload. Attachment references are not scanned for
mentions. Each resolved bot appears once, in mention order. The draft stays as
typed; live and restored user bubbles hide the trailing note. The agent decides
whether to call its server-side `message_agent` tool, which owns attribution and
delivery. A session without that tool is instructed to say messaging is
unavailable. Existing admission, error, cancellation and no-retry rules apply.
The webui Sessions composer and `BotClient` method allowlist are unchanged.

Contract checked against the compatibility pin's Desktop `hermes-bots/data.ts`
(`mentionNameForms`, `botMentionTag`, `resolveRosterMentions`) and `plugin.tsx`
mention middleware. No live prompt or relay mutation was used for validation.

Cross-connection messaging remains an upstream gap. The phone never calls
`bot_relay.roster.sync`, `outbox.drain`, `deliver` or `reply`: taking over Desktop's
roster or draining its envelopes from a suspendable phone could strand work.
A manually typed `@name@connection` can be interpreted by `message_agent` when
Desktop has synced the peer roster within ten minutes, and delivery requires
that Desktop to remain running. The phone cannot autocomplete remote bots
because there is no read-only remote-roster RPC. Real phone support needs that
RPC and a relay owner independent of a Desktop renderer.

## File references

The `@` panel is one panel with two groups: the roster above (see Bot mentions),
then this conversation's workspace files. With no roster the panel is files
alone; with no file rows (a failed or empty lookup) it is the roster alone. One
gesture, no mode rules: a mention-shaped word (`@res`) can offer both, and a
path-shaped one (`@src/Ch`) can only match files, because bot tags contain no
slash. `BotAtPanelSection` owns that ordering, and a lookup still in flight
shows the Files group with no rows yet so the first answer can appear.

File rows come from the direct connection's `complete.path` (#552; the epic's
exclusion was reversed 2026-09-17). The client sends `{word, session_id,
profile}`: `word` is the path being typed — a bare `@` sends `.`, because the
host answers an empty word with no items — and `session_id` is the live runtime,
so rows resolve against the session's working directory (`session.cwd.set`). The
reply's `items` rows are plain relative paths or the host's `@file:`/`@folder:`
directive spellings; directories end in `/` and carry `meta: "dir"`. Rows a
`@path` reference cannot carry — directives, whitespace, `..`, absolute paths —
are dropped. The host ranks and caps its own rows (30), so the phone neither
relists nor rescores them.

Picking a file inserts `@path` plus the trailing space and draws the same chip
the Sessions composer draws; picking a folder inserts `@path/` and leaves the
panel open on its contents. A picked path is remembered for the conversation's
lifetime so its chip draws, and is forgotten when the workspace moves: a path is
only a file inside the workspace it was found in. A failed lookup hides the
Files group and never blocks typing; a reply that lands after a newer query is
dropped by the panel's generation guard, the same one the Sessions panel runs
under.

`BotClient` admits `complete.path` as a fourth typed exception: exactly `word`,
`session_id` and `profile`, one bare word with no whitespace and both ids
non-empty. Cancelling a completion drops its reply without dropping the
conversation, because a completion has no outcome to recover. Group rooms are
untouched: `BotRoomComposerView` keeps its members-only mention panel and never
gets the Files group.

Contract verified read-only against the live host on 2026-09-18 (the host
reported 0.21.3; `HERMES_AGENT_TESTED_SHA` was 0.21.2) with authenticated
`complete.path` calls: `word: ""` answers `{items: []}`, `word: "."` lists the
root, directories carry a trailing `/` and `meta: "dir"`, and the listing caps
at 30. The shape matches the pin's
`tui_gateway/methods_complete.py::complete.path`; the listing root resolves as
`cwd` → live session cwd → profile-configured cwd → launch cwd. No resume,
prompt or mutation was executed.

## Slash suggestions

A Hermes chat's panel, a bot's chat included, is described under Hermes chats below; a
bot's chat leaves out the commands `HermesChatPolicy` refuses. `BotSlashCatalog` reads a
`commands.catalog {session_id}` reply: the `skills` keys for which entries are skills and
the `pairs` rows for their descriptions, **dropping any skill key that also
appears in `canon` or `commands`** (ADR 0005). Choosing a skill inserts its
**slug**, which `ComposerChipCatalog` is
keyed by, and the send path resolves the slug back to the host's own key, so a key like
`/Weekly_Report` completes as `/weekly-report` and still dispatches under its real name.

`prompt.submit` never interprets a leading `/`. So at Send or Queue, a draft that
opens with a catalog skill is expanded first: `command.dispatch {name, arg,
session_id}` returns `{type: "skill", message, name, display}`, and `message` is
what gets submitted. Only a catalog skill name is ever dispatched, and only a
`skill` reply is used — anything else, or a failed dispatch, sends nothing and
leaves the draft with an error. The catalog is re-read immediately before
dispatching, because the cached one is a connect-time snapshot and a command added
to the host since then would shadow the skill; the read also refreshes the panel.
The last microseconds of that race cannot be closed from the phone — the gateway
has no skill-only dispatch. Expansion happens before any durable marker, so a
failure cannot strand a submission. The transcript still shows the typed line:
`session.resume` projects the invocation back over the stored message
(`display_kind: "skill_invocation"`), and a Hermes chat's REST pages, which do not, get the
same projection from `HermesTranscriptProjection.skillInvocation`.

`BotClient` allowlists `commands.catalog` (exactly `session_id`) and `command.dispatch`
(exactly `name`, `arg`, `session_id`; a bare name with no slash or whitespace) as
its third typed exception.

### Hermes chats (#1036)

A Hermes chat's panel lists its host's whole `commands.catalog`, as Hermes Desktop
and the CLI do: built-ins (Hermes-only ones such as `/context` included), the
user's `quick_commands`, plugin commands and skills. `HermesSlashCatalog` reads
the command rows as the `pairs` keys `canon` knows, attaches each command's
aliases from `canon` (so `/ctx` finds `/context`), and keeps skills apart through
`BotSlashCatalog.skills`. `HermesSlashCommands` reads it on every connect with the
runtime's `session_id`; a reply for an older attach is dropped, a failed read
keeps the last list (the panel shows Hermex's own commands until one answers),
and nothing is persisted or crosses servers.

The panel ranks on the phone. Only a host command's argument stage asks the
host: `complete.slash {text, session_id}` with the draft up to the caret, about
150 ms after typing stops, newest reply only, cancelled when the caret leaves.
The panel shows its rows only while the host has suggestions; a pick replaces
from `replace_from`.

Send resolves a draft that opens with `/name` in this order:

1. **Hermex's own** (`SlashCommandCatalog.hermesCommands`): `/new`, `/stop`,
   `/model`, `/reasoning`, `/personality`, `/title`, `/goal`, `/btw`, `/bg` and
   `/background`, `/retry` and `/undo`, `/compress`, `/compact` and `/clear`, `/yolo`
   (the session's `config.set yolo`), and `/sessions` and `/resume` (#1053).
   Each keeps its native path; an alias such as `/reset` resolves to its command first.
   `/title` (#1048) is `session.title {session_id: <runtime>, title}`; the header takes
   the title the host kept, and `session.info`'s `title` after that. A title in use or
   too long is 4022 with the host's message, and the draft stays. `/retry` and `/undo`
   (#1049) rewind the session as above, never through the host's `command.dispatch`,
   whose retry still needs a follow-up submit. `/compress`, `/compact` and `/clear`
   (#1050) compress and start a new chat as above. `/sessions` and a bare `/resume`
   (#1053) go back to the Sessions list under the chat, or push one in the chat's
   Profile; `/resume <name>` opens the session whose ID is exactly `<name>` in the chat's
   Profile, as upstream's `/resume` does (#1772), then the one session the list's search
   finds titled exactly `<name>` (ignoring case), and otherwise the list searching `<name>`. `/branch` and `/fork`
   (#1051) branch the whole session as above. `/rollback` (#1728) is the runtime's
   `rollback.list`, `rollback.diff` and `rollback.restore {session_id, hash, file_path?}`,
   never `slash.exec`, which a gateway's Webapp refuses for it. `/rollback` lists the
   checkpoints, `/rollback diff N` reads the list again and shows that checkpoint's stat and
   diff, and `/rollback N [file]` reads the list again, asks first with that checkpoint's time
   and message, and sends its hash. Both send the hash, never the number, so a checkpoint
   taken meanwhile can't shift it, and a number or hash the list doesn't hold sends nothing:
   the host answers an unknown hash's diff empty, as if nothing changed. `--all` gets the
   usage notice: the host's default keeps the user's hand edits. A whole-tree restore is
   refused while a turn runs (4009, or a Webapp's 4001 `session_busy`) and in a Bot Chat,
   and holds Send while it is out, as `/undo` does; when its `history_removed` is above 0 the
   newest rows are read again and replace the transcript, as after `/undo`. Only a 4001 that
   says the host no longer holds the runtime (a dashboard's `session not found`, a Webapp's
   `not_found` or `runtime_retired`) reattaches; any other 4001, such as
   `unsupported_terminal_backend`, shows the host's reason. `enabled: false` says
   checkpoints are off on the host.
2. **A catalog skill**: `command.dispatch` expands it and `message` is submitted.
3. **Any other catalog command or alias**: `slash.exec {session_id, command}`
   with the typed line, once.
4. **Anything else** is sent as typed.

`slash.exec` answers `{output, warning?}` or a directive. Output, warnings and
notices show as a local notice (pinned while a turn runs), the output in a code
block so its line breaks survive. `send` and `skill` submit `message` through
the normal send path, so a running turn queues it; `prefill` replaces the draft;
`alias` runs its target once with the typed argument, and a second alias is
refused. A refusal shows the host's message and keeps the draft; in a chat with
nothing sent yet it says to send a message first. `slash.exec` waits
twice the usual deadline (ADR 0085), and its timeout fails only that
command, never the chat's connection.

`/yolo` stays Hermex's own because a worker-run `/yolo` changes only the slash
worker: only `model`, `approvals`, `personality`, `prompt`, `compress`, `fast`,
`reload-mcp` and `stop` mirror back into the live session (`_SLASH_MIRRORS`).
At the pin, an unsent chat's `/context` answers "No active agent -- send a
message first." as plain output.

Group rooms are out of scope: `BotRoomComposerView` is a separate composer and
does not get the panel.

Contract checked against the `HERMES_AGENT_TESTED_SHA` pin (`3abeca16`, 0.21.2):
`tui_gateway/methods_tools.py` (`commands.catalog`, `command.dispatch`,
`_dispatch_quick`/`_dispatch_skill`), `tui_gateway/methods_complete.py`
(`complete.slash`, which the catalog replaces at the command stage) and
`tui_gateway/session_history.py` (`_skill_scaffold_projection`). At 0.21.4
(`d337b736`) `commands.catalog` binds skill discovery to the session it is given
(`_session_home_scope`), so the phone passes the runtime id and the list follows
that session's Profile and workspace. No live mutation was used for validation.

## Chat controls

A Hermes chat's composer reuses Sessions' model/effort menu and model sheet.
`BotChatControls`, owned by `HermesChatSettings`, holds the model, effort and Fast
controls' connection/Profile/runtime context independently of webui configuration.

`model.options` supplies provider groups, model choices and the active agent's
model/provider. Do not take the active selection from `session.info.model`: that
field deliberately projects a queued next-turn choice. `config.set` is allowlisted
for model, reasoning and fast. Model requires a runtime and an explicit `--session` flag plus
`scope: session`. The value is `<model> --provider <provider> --session`; identifiers
containing flag tokens or whitespace are rejected before dispatch because the
host uses a whitespace parser, not shell quoting. The model reply's `key`, `value`, `scope`, `confirm_required`, `confirm_message`
and `deferred` determine whether to request confirmation, show a next-turn pick,
or re-read the active model. No pending pick gets an active checkmark. The catalog is
read on connect and again when a turn ends with a pick still waiting, never polled.

The catalog projection is `HermesModelCatalog` (#1015). A goal and side work read
`session.control` on their own (`HermesChatSideTasks`). Picking another Profile in the
composer's chip opens a new chat in it (ADR 0028).

Reasoning and fast mode use `config.set` with `{profile, session_id, scope:
"session", key, value}`. Reasoning sends only `none`, `minimal`, `low`, `medium`,
`high`, `xhigh`, `max` or `ultra` (never the host's display commands). Fast sends
`fast` or `normal`, never a retry-sensitive toggle. Matching `key`/`value` replies
acknowledge the selection; rejections preserve the old value. Both choices are
bound to the captured runtime and active model, and are invalidated on disconnect.

A Hermes session's composer (#1016) offers the same ladder, narrowed to
`capabilities[model].reasoning_efforts` when the host sends that list (#2146; only for a
model that declares its levels), without `none` when
`capabilities[model].can_disable_reasoning` is false, and hides it for
`reasoning: false`. Effort is session-scoped: the next chat in the Profile keeps
its own. `session.info.reasoning_effort_wire` names the level the model's route
actually takes; the chip shows it when it differs ("XHigh · sent as High").
`/reasoning` there refuses the display words. Its Fast chip (#1142) is shown
once `session.info` reports `fast`, unless `capabilities[model].fast` is false and Fast is
off. The attach's `session.resume` info restores effort and Fast when the controls
reconnect. Personality is the opposite:
`config.set {key: "personality"}` always writes the Profile's default
(ADR 0092) and also switches the session, so
`/personality <name>` asks first and names the Profile. Its list is
`complete.slash {text: "/personality ", session_id}`.

A Hermes session's folder chip (#1117) shows the `cwd` its `session.info` reports, as does the
chat's header. Its picker has no workspace registry to manage: untyped, it lists the chat's
folder, the Profile's user projects' folders (`projects.tree {profile}`, automatic lanes left
out) and the `cwd`s on the first page of the Profile's Sessions list, each once; a path from `/`
or `~/` completes through `complete.path {word, profile}` outside a session, and any other text
filters the list. A pick is Move to Project's `session.workspace.move {session_key, cwd,
profile}`, not `session.cwd.set`, so the stored row keeps the folder. A new chat
nothing can have run in (no prompt reached the socket, whatever its reply, no turn started, no
saved rows) moves at once: the host re-homes its live runtime and the first prompt's row inherits
the folder. Any other asks first in Move to Project's words. The client refuses while a reply
runs, though the host would move it mid-turn, and checks again at the socket write, since another
client can start a turn meanwhile. 4017 says the folder doesn't exist. A move is a `cwd` change
like any other: Files, the `@path` chips and Git leave the old folder (#1112–#1116).

**Accepted host limitation (#479):** in the compatibility pin's
`tui_gateway/methods_config_set.py`, `_set_reasoning` and `_set_fast` fall back to
writing Profile config if the runtime disappears, even with `scope: session`.
The maintainer explicitly accepted this race to enable parity with Cadu. A client
preflight cannot eliminate it; the host must eventually reject stale runtimes.
This is not authorization to deliberately write Profile defaults.

The contract was checked against the source named by `HERMES_AGENT_TESTED_SHA`:
`methods_complete.py::model.options`, `inventory.py::build_model_options_payload`,
`server.py::_session_info`, `methods_config_set.py::_set_model`,
and `model_switch.py::parse_model_switch_args`. No live host mutation was used.
Socket dispatch, read completion and confirmations all validate the captured context;
disconnect invalidates them and never retries a write. Rejections keep the previous value
and preserve the host's error text.

## Recent chat entry

`BotHistoryCache.recent` keeps each recently visited room's log for at most 12 rooms
within an 8 MiB estimated payload budget. It is memory-only and separate from the lossy
disk search index. A room's entry keeps system events as well as messages, its replay
cursor and earlier boundary. Thumbnails may still load separately.

A room's reader reads its entry synchronously before starting network recovery. Only a
fresh server response grants working state, approvals or send permissions; refresh
continues delta replay. Warm room search still anchors to its selected sequence.

The store uses configured server hash + connection UUID + room ID. Each recovery claims a
writer token, so a superseded screen cannot overwrite a newer log. Offline-cache clearing,
connection/server removal, disband and an authoritative room list invalidate the
corresponding entries and writers. The small lock only protects in-memory value copies;
disk work stays on the history actor. No sockets, credentials, pending actions or live
permissions are cached. App termination discards all of it.

## Local search

The top-right search button opens a sheet with a focused search field and an
All / Bots / Messages filter. Bot names use the current roster, including hidden
bots when a query matches. A bot's chat is searched on the host (#1146):
`BotInbox.searchBotChats` asks `HermesREST.sessionSearch` once per roster Profile while the
inbox is live, keeps each Profile's Bot Chat match (who wrote it, and the FTS snippet), and a
hit opens that passage in the bot's chat. Only the roster's current Bot Chat (`canonical_session` root or tip)
counts; a replaced one under the same title is not a hit. A match on the session id names no message (no `role`), so that hit
shows as the bot's plain result. Room messages stay local: user/member messages from group room
pages this iPhone has loaded, under the label “Messages saved on this iPhone.” Bot Chat's own
snapshots are dropped from the cache when it loads (#1148). There is no initial server crawl,
attachment indexing, or live-token indexing.

`BotHistoryCache` serializes disk access and matching off the main actor, with no runtime
identifier. The cache is disposable, under Library/Caches with file protection: 30-day
lifetime, 100 rooms, 8 MB encoded globally, and up to the latest 500 messages per room.
Messages over 16 KB are omitted. Search returns at most 100 matches and asks the user to
refine at the cap. Tool output, credentials from prompt cards and drafts are not indexed.

Room rows use configured server hash + connection UUID + room ID, never the room
name or member Profile. Completed replay windows append by `seq`; overlaps do
not replace existing messages. Pages in each window commit together so fetching
earlier history preserves the newer cached window. Only `message.user` and `message.member` text, sender identity and time
are saved. The separate cursor includes invisible events. Cached coverage stays
contiguous; eviction advances its earlier boundary. Every room's results share
the 100-hit limit and global storage budget. A room hit shows its room and sender
and opens the normal room at the saved sequence, revalidating the connection and
room after search dismisses. When the room list is unavailable (including cold
start offline), saved room names and sender text remain searchable. Selecting a
hit admits only that cached identity for navigation; runtime permissions and
members still come from fresh state. A successful room list always wins over the
cached fallback, including if it refreshes while search is dismissing. If the cache was evicted, the reader fetches that
sequence again. Expiry/disband revokes late writes and removes the room rows;
a complete active room list also removes cached rooms that have disappeared.

Clear Offline Cache clears this server's Bot cache too. Removing a Bot connection,
replacing its endpoint/account, signing out, or removing its configured server
also removes its saved messages. Removal revokes pending writes for the old
connection; clearing rejects writes captured before the clear and permits future
pages. Identical room IDs on different connections never share history.

## Group rooms

The gateway owns room execution. iOS may poll reads while a room is visible;
it never orchestrates member turns, retries work, or opens the hidden
`Group: <room_id>` sessions. There are no room push events at the tested pin.

On inbox open and pull to refresh, `groups.capabilities` gates room rows: `driver`
must be true and `methods` must include `groups.list`,
`groups.state`, and `groups.log`. Missing capabilities hide rooms, including name
search. Group rooms sit in the unfiled block with unfiled bots; every block puts
waiting and working bots first, then unread ones, then the rest newest first,
using room updated time and bot last activity. Undated chats sort last; ties use
stable chat identity. Revealed hidden bots join that order, with
the reveal control at the bottom. Pinned bot tiles remain above the list.
The top-right + menu, or the home's new chat, offers New Bot and New Group Chat; group creation is disabled
when the host lacks its capability. `groups.list` pages all active
rooms; disbanded entries are excluded. Identity is configured server URL + Bot
connection UUID + `room_id`; names and member Profiles are never room keys.
Avatars resolve against that connection’s roster, with a placeholder for unknown
members. Search matches room names and previously loaded room messages through the local cache above.

`BotRoomReader` owns its own client on the shared socket and an in-memory `BotRoomLog`. Opening
restores cached messages first, then reads state and drains pages from the saved
cursor until `has_more` is false. Without cache it starts at
`max(0, latest_seq - 200)` (or the selected search sequence). Each completed replay window
updates the best-effort cache; cache read/write failures never stop live reading. Load earlier first reveals up to 50 loaded events the room view is hiding, then reads the preceding 200-event window. Duplicate
`seq` values are ignored, events sort by sequence, and invisible/unknown kinds
still advance the cursor. Authority epochs never reset the cursor. An authority
change triggers a state read; a foreign gateway shows “Managed by another Hermes”.

While visible and foregrounded, state reads run every two seconds when working
or blocked and every ten seconds when idle. Log reads happen only after sequence
advancement. Unchanged polls do not assign the transcript. Backgrounding, closing,
and socket loss stop polling and invalidate late replies. Reconnect closes the
old client before opening and re-reading state/history. The room view suspends
its reader with the loaded log kept, so a search target outside the bounded
recent cache survives backgrounding. Bounded cached messages remain after the
reader is discarded.

The transcript renders `message.user` and `message.member` with the existing
Bot markdown renderer; member messages include their sender and roster avatar.
`turn.failed`, `turn.cancelled`, `room.stop_requested`, and `room.renamed` are
centered system lines. `room.activity`, `turn.settled`, `turn.deferred`,
`authority.*`, and all unknown kinds remain invisible. Driver status reports
room-wide working/blocked state, never an inferred active member. Pending actions
use the participant controls below; unknown kinds show Desktop attention. Room profiles link to existing bot profiles and expose the lifecycle controls below.

A new room opens on a welcome instead of an empty transcript: every member's
still face and name in centred rows of up to three (stacked at accessibility
text sizes), then “Say something to the group” while the composer shows. It
shows while the room is live with no earlier history and no user or member
message loaded (`BotRoomReader.showsWelcome`), so a rename before anyone speaks
keeps it, and the first message replaces it for good.

The socket allowlist admits four room reads, four participant commands and three lifecycle commands with typed parameter checks.
Room RPC errors preserve `data.reason`: `room_history_expired` or code 4114 removes
the room with a toast; 4123 asks for a gateway restart on the Mac. No replica, peer, promotion, or demotion method is permitted.

Contract: `tui_gateway/methods_groups.py` and `gateway/hosted_rooms.py` at
`HERMES_AGENT_TESTED_SHA`; read-only tunnel checks on 2026-09-16 captured
capabilities, the “Comms” list/state, and its empty log on 0.21.2. The checked-in
fixture replaces the installation identity. Synthetic pages cover non-empty replay.

The room is one flat timeline in `seq` order, as on Desktop (#1861); threads show
only through Reply. Disk snapshots persist optional thread and event IDs; older
snapshots remain readable without inventing either. Search scrolls the timeline to
its sequence target within the bounded render window. Stop and pending actions
remain room-wide.

### Room participation

The text-only composer uses room member handles and display names for mention
completion, plus `all` and `everyone`. Text is sent as typed, without the Bot Chat
identification annotation. Each explicit send mints an `event_id`. A plain send
starts a fresh `thread_id`. Reply, as on Desktop, is offered on a message with a valid
`thread_id` or from a member with a handle: user messages carry it in the long-press
menu, member messages in the text-selection menu their long-press opens (and in a
long-press menu on the sender name, for a message with no selectable text), and both
as a VoiceOver action. It is withheld while a send's outcome is unknown and never
depends on a command in flight, so rows don't change while one runs. It sets
`BotRoomReader.reply`: a "Replying to" chip above the composer (named for the author,
a scheduled post's task included) with the message's first non-empty line, the
message's `thread_id` (an unthreaded member message starts a fresh one), and
`@handle` before the draft for a member unless the draft's first word already is
that mention. Cancelling or switching a reply removes only the unchanged prefix that
Hermex inserted. Typed mentions stay in the draft. An accepted send clears the chip.
A reply continues its thread. Work already in progress may still finish.
`groups.send` acknowledges a durable append and admission, not a bot response.
The result inserts one bubble by sequence without advancing the log read cursor;
polling cannot duplicate that bubble or skip earlier events. The server may trim
surrounding whitespace in its acknowledged text.

A lost reply preserves the draft and reports an unknown outcome. Reconnect only
reads state/history. Only the explicit Retry send button reuses the original id,
thread and text; ordinary Send in that composer stays disabled while its outcome
is unresolved, and the reply chip cannot be cancelled. The room keeps one draft and one uncertain send.
Pending log suppression matches the exact server event identity, not the thread,
so earlier user messages in a continued thread remain visible.
Pending commands are invalidated before a room closes or backgrounds. What the inbox keeps
of a room that was left, what a reopened one resumes and when it is dropped is in
ADR 0042. Only Retry can resubmit an unconfirmed send.

Stop targets every bot in the room without confirmation. Its `cancelled` receipt
is informational; the status stays Stopping until a subsequent state read reports
no stopping tasks. Queued/running counts govern whether Stop can be tapped.

Approvals use the existing request card with only `once` and `deny`. Dispatch
revalidates the room, socket owner, authority epoch and exact member/task/generation/
request tuple. Retry targets the pending task; on a canonical host (#1605) it also names the
task's `member_id` and `execution_generation` as the action gave them, which for a stalled
preparation is every member it couldn't wake (`"chief, coder"`). A canonical task whose outcome
is unknown after a host restart comes as a `discard` action instead: its card offers Discard,
never Retry, behind an action sheet, and sends `groups.discard` with the same four fields. A
stale retry or discard (4001 `stale_generation`) says to reopen. Codes 5119 and 5118 re-read state;
an addressed approval tuple stays inert, including across reconnect after an
unknown outcome. Commands are never automatically resent. A retry becomes
available for a later stalled attempt only after the previous pending action
has disappeared. Unknown or incomplete pending kinds show Desktop attention.

Foreign authority hides the composer. Missing authority or unadvertised methods
cannot dispatch participant commands. No peer or authority administration is exposed. These helpers belong only to the app target; share
extension, Live Activities and App Intents do not participate in rooms.

### Room lifecycle

New Group Chat selects two to six bots from the current connection, including
hidden bots when the filter names them, then asks for a name of up to 200 Unicode
scalars (the server's character count). Members are frozen after creation.
`groups.create` sends a device UUID `room_id`, `name`, and `members` containing
`member_id`, `profile`, `handle`, and optional roster `display_name`; it never
sends `target`. At the compatibility pin, `profiles.list` has no separate handle,
so all three identifiers use the Profile name, including `default`. A canonical host names
the Profiles it can seat (`groups.capabilities.seatable_profiles`, #1605): the creator lists,
selects and sends only those, says when it left some out, and rechecks at Create, where a
bot the host stopped seating drops from the selection.

The first dispatched attempt freezes its ID and payload. Try Again explicitly
reuses both, even after a lost reply; it cannot create a second room. Error 4110
re-reads the active list; a room with the attempted ID, same authority and frozen
member identities completes creation even if another client renamed it after a
lost reply. On the canonical host, a Try Again with an unseatable member reads the
active list instead of resending (ADR 0011). Other conflicts stay errors. Code 4123
asks for a gateway restart on the Mac.
Closing or backgrounding the sheet invalidates late replies. Success opens the
acknowledged room under the same configured server and connection identity.

Inline rename sends `groups.rename {room_id, event_id, name}` with a new event
UUID. The profile, pill and inbox update after acknowledgment; a concurrent poll
cannot publish the pending name. At the pin the result is `{room}` with the event
nested in `room.event`; the log renders `room.renamed` once by sequence.

Disband permanently removes the room and history from every device and stops its
bots. Its confirmation states those consequences. The control waits while Stop
is finishing; a 5114 rejection refreshes state. `groups.disband {room_id}` succeeds
only on a matching tombstone. A lost reply reads the complete active list, never
resends disband; a failed read keeps the outcome unknown until Reconnect.
A tombstoned room ID is permanently reserved and must never be reused.
Foreign-authority rooms hide rename/disband; absent capabilities disable writes.
The room and profile share state but claim separate view ownership so navigation
cannot let an old screen close the new screen's client. Lifecycle helpers belong
only to the app target; the share extension and Live Activity do not manage rooms.

## Activity presentation

The room composer has one action pill (`BotComposerPill`) for requests, errors, reconnect,
Update sign-in and retry; a Hermes chat borrows its Update sign-in. In rooms, command
errors and uncertain-send recovery take precedence over a blocked member's request; its
inline action card remains available. Routine Working/Connecting banners are omitted. Room
requests link to their cards; Stop and uncertain-send guards remain in effect.

Rooms have no elapsed row: the tested `groups.state` contract exposes aggregate
activity but no current-work start timestamp.

## Push provisioning

The Hermes connection screen is not behind the Bot Mode gate (ADR 0123):
`SettingsServerPage` links it for every configured server while the Bots inbox
stays gated. Its copy says "Hermes connection" and why a webui-only user would
add one.

Notification controls live on the Settings → Notifications page. It owns push setup/disable, the per-device reply/subagent/preview/open-chat
choices for the selected server, and the existing global local-alert and Live
Activity excerpt controls. The Hermes connection screen only edits the host login.
Push preferences live with the pairing in server-scoped Keychain storage; older
pairings adopt the relay defaults (replies and previews on, subagents muted) plus
"Quiet the Open Chat" on.
Registration refreshes and preference writes run in order so a launch or token
rotation cannot overwrite an accepted choice. Failed saves keep the confirmed
values visible. A durable pending-sync marker is saved before remote writes; if
confirmation or rollback fails, Settings hides the unconfirmed switches and offers
retry. Returning to Settings or refreshing registration reconciles the saved choices
before clearing that marker. Changing preferences does not retire an existing Live Activity.

Turning notifications on is one confirmed action per server, driven by
`HermexPushProvisioner` over `BotDashboardClient` (the host's REST surface, no
gateway socket). It reads `GET /api/plugins/hermex-push/pairing` first, and only that
route's own answers decide what the host needs: 200 means the relay is set and the plugin
loaded, so it is paired as it stands, with nothing installed and no restart interrupting
work; 409 means a loaded plugin with nowhere to send, which needs the address alone, since
the plugin re-reads it. A 404 is read by its body (hermes-agent `ca678285`, #1178):

| 404 body | Meaning | Setup |
| --- | --- | --- |
| `{"detail":"Plugin not found"}` | off, or not installed (auth middleware) | the full sequence |
| `{"detail":"No such API endpoint: …"}` | on, but the dashboard never mounted its routes | plugins hub: on disk → "Restart Hermes to finish"; not on disk → the full sequence; no plugins list → Pair step fails, host unchanged |
| `{"error":"Headless backend (hermes serve): …"}` | `hermes serve`'s catch-all, read like the line above | as above |

Anything else — another 404, a timeout, a server error, keys this build cannot read — is
reported as it is, because reconfiguring on those would replace a self-hosted relay and
restart a gateway over a failure that had nothing to do with setup. The full sequence runs
in the order the host needs: `PUT /api/env` sets
`HERMEX_PUSH_RELAY_URL` at the root so every Profile inherits it, `POST
/api/dashboard/agent-plugins/install` and `…/hermex-push/enable` install the
plugin, `POST /api/gateway/restart` loads it, and `GET
/api/plugins/hermex-push/pairing` returns `{relay_url, install_key, preview_key,
platform, payload_version, plugin_version}` (`plugin_version` from plugin 0.2.0 on). Verified against a live 0.21.3 host on 2026-09-19:
install takes `{identifier, force, enable, catalog_name, ref}` with no Profile
parameter, enable and disable are path-only, and only `PUT /api/env` and the
restart accept one. The install identifier is
`https://github.com/uzairansaruzi/hermex-push.git/plugin`, sent with `force` true (ADR 0122).
The revision is whatever the repository resolves to; pinning a
`ref` is an open owner decision.

`POST /api/gateway/restart` restarts only the messaging gateway (`hermes gateway restart`),
not the dashboard that serves the pairing route: the dashboard mounts plugin routes once,
when it starts. So the restart loads nothing new there; it is kept as it runs today, being
harmless for push (owner decision, #1178). A plugin turned off after the dashboard
mounted it answers again once enabled. One the dashboard never mounted — a fresh install,
or one installed after it started — answers "No such API endpoint", and setup stops at that
read instead of retrying it: Settings shows the plugin card's "Restart Hermes to finish"
(`.setupNeedsRestart`), which asks the user to restart `hermes dashboard` on the host, then
"Check again". The phone never restarts a dashboard that hasn't loaded the plugin, since
only the plugin's own route can. Check again re-reads the pairing route and pairs a host
that now answers (setting the relay address first if it answers 409); it installs and
restarts nothing. Other missing routes, a 409 from an unread relay address and a refused
connection are retried on a fixed schedule before the step fails. A failure names its step and leaves nothing half-paired: the keys
are wiped, and the host hands back the same pair on the next attempt, because the
plugin keeps them in `plugin-data` rather than its install directory.

The relay address is not a field on the phone. A host that already names its own relay
keeps it — that is what the probe protects — and a host that has never been set up gets
`HermexPushPlugin.defaultRelayURL`. Self-hosting stays a server-side setting.

Notification permission is checked before any host call: a phone that cannot show a
push is never the reason a plugin gets installed or a gateway restarted. `enable()` asks
iOS only when it has never been asked; a denial, then or earlier, makes no host call and
shows "Notifications are off for Hermex" with a link to Hermex's page in iOS Settings, not
a red step failure. Permission revoked mid-run shows the same notice, with the host
steps that already finished still checked. A paired server shows the same notice when
permission is later denied. The section re-reads the permission on appear and on every return to the app,
which clears the notice without re-running setup.

A failed step says what answered it in provisioning's own words: the host (the status
code, a timeout, a rejected sign-in), the relay (its status code, or unreachable), or iOS
(no device token). Only a connection failure at sign-in, before anything on the host has
changed, says the host could not be reached. `BotFailure`'s chat copy never reaches this
screen.
`BotDashboardClient` signs in on the connection the Bot screens share, and its sign-in
and each step wait up to 120 seconds, because installing clones a repository on the host and a
restart takes the gateway down and back up.

`HermexPushPlugin` owns only what the plugin itself defines: its name, its install
identifier, the env var it reads, and a strict decode of the pairing route — a 64-hex
install key, a preview key that is base64 of 32 bytes, and an https relay (plain http
only to loopback). Strict rather than tolerant on purpose: a key the relay would refuse
would pair a phone that could never receive a push. The keys themselves are a
`PushPairing`, and storing them, minting a device token and registering it are
`PushRegistrar`'s job (`HermesMobile/Push/`, #558); provisioning holds no copy and
reaches that side only through `PushPairingEnabling`.

A confirmed run is never cancelled when the screen closes — the host has already been
asked to change — so it can outlive a removal. It commits nothing without re-reading the
saved connection first: if the connection or its server is gone, the keys are not written
and a device registered seconds earlier is dropped again, so teardown stays final.

Settings' "Send Test Notification" (#874) is the only place the phone calls the relay's
`POST /installs/<install key>/notify`, the plugin's own route, whose only credential is the
key in the path. `PushRelayClient.sendTestNotification` posts exactly the strict notify
schema: `v` 1, a fresh 32-hex `event_id` per tap (never deduplicated), fixed 32-hex
`thread_id` and `collapse_id` (a new test banner replaces the last), `session_id`
`hermex-test`, `source` `other` (a tap only opens the app), `is_subagent` false, `sent_at`,
`kind` `reply`, and a `sealed` preview the phone seals itself (`PushPreview.seal`, app target
only) with the pairing's keys. It rings every iPhone paired with the host and says nothing
about the host → relay leg. The relay answers 200 even when it holds no device for the
install, so each tap first registers this iPhone again with that server's relay
(`PushRegistrar.reregister`, the launch refresh's own step for one server, with that entry's
saved preferences). If that fails, nothing is sent and Settings shows the failure. Leaving the
page before registration finishes also sends nothing. One tap is one notify with no retry. Any
200 is delivered, which still can't show that Apple refused the token just registered: the relay
drops such a device and answers 200;
`apns_rejected`, the busy codes (`delivery_retry`, `temporarily_unavailable`,
`event_limit`), a non-JSON refusal from the relay's hosting (#834), and any other answer
each get their own message. The button is off while Reply Notifications or
Hermex's iOS notifications are off (ADR 0123).

Settings also offers a plugin update (#851). `HermexPushPlugin.minimumVersion` is the oldest
plugin this build works properly with; at or above it, the host's own update check can still
offer a newer one, and the Sessions list shows the offer as a card (#1803, ADR 0122). Each time the Notifications section appears on a paired server,
`checkPlugin()` makes one read of the pairing route: its `plugin_version` is the code the
dashboard process has loaded, and a missing or unparseable one counts as older than every
known version. A version read that 404s "No such API endpoint" means the dashboard has
not mounted the plugin since it was installed, so it reads as nothing loaded (#1235): with the
newest on disk the card is "Restart Hermes to finish", not a refused read. Only a plugin that is behind costs a second read, `GET
/api/dashboard/plugins/hub`, whose per-plugin `version` is `plugin.yaml` on disk; the newest
on disk means the update is only waiting for a restart. The answer lives in memory, never in
`PushPairing`, so "Restart Hermes to finish" always reflects what the host says now. The
update is one confirmed action: `POST /api/dashboard/agent-plugins/hermex-push/disable`, the
same forced install setup uses (it clones `main` again and turns the plugin back on; the keys
stay in `plugin-data`, so the phone stays paired), `POST /api/gateway/restart`, then the
pairing route again. The plugin goes off first because Hermes refuses the dashboard's
reinstall of an enabled plugin that declares Python packages (hermex-push declares
`cryptography`) with a 400, and a failed install turns it back on (ADR 0122). The hub
caches for 5 s and an install clears it, so no rescan is
needed. The usual end is "Restart Hermes to finish". A plugin older than
0.4.0 has no way to restart it: its card asks the user to restart `hermes dashboard` on the
host, with "Check again", so the first update to 0.4.0 still costs one manual restart. From
0.4.0 the plugin mounts `POST /api/plugins/hermex-push/restart` (#934): 202, then about a
second later it re-execs the dashboard with its own command line (same PID, so a supervisor
keeps tracking it). With 0.4.0 or newer loaded (`HermexPushPlugin.canRestart`), the card's one
action is "Restart Hermes…", behind a destructive confirmation because running Bot turns stop.
`restartHermes()` then waits about 60 s for the newest plugin to load; ADR 0122 has the probe and
what each last answer shows. An HTTP error before the restart ran is "Couldn't restart Hermes" with
"Try again". Silence is "Hermes didn't come back" with "Check again", which turns into a failed read
once the host answers with an error. Without a configured signing secret the
dashboard's basic-auth session key is per process, so the first read after a restart signs in
again. A version read that fails after the reinstall and restart also offers "Check again",
never a second reinstall and restart. A failure whose copy says "Update the hermex-push plugin." (keys this build cannot
use, at setup or from the test notification) offers the same update. An update started there
never pairs by itself; "Turn on notifications…" stays the way to pair. Turning notifications
off drops the offer, because its install would enable the plugin again. Bump the constant in
the release that follows a plugin release (TESTFLIGHT.md's release gates).

Features that call a hermex-push route other than pairing and restart (Git's Fetch, Pull and
New branch, #1236; provider limits, #1237) gate on what the dashboard has mounted, not on a
version number (ADR 0123). From 0.5.0 the plugin answers `GET
/api/plugins/hermex-push/capabilities` with `{plugin_version, routes}`, each route a method and
the path below the mount (`"GET /pairing"`), built from its own router so it can't drift. It has
no side effects and never answers 409, so a host that uses the plugin without push set up can
be read. `BotDashboardClient.companionRoutes()` reads it when the feature's screen loads,
through that server's own connection, with no cache; any 404 (an older plugin, one not
loaded, one turned off) is `HermexCompanionRoutes.closed`, and the feature just doesn't show.
The restart nudge stays in Settings → Notifications, which owns the plugin's standing.

Every way out removes this phone at the relay and wipes the keys, except that a relay
device another entry for the same host still shares stays registered (`push.md`, #1178).
`HermexPushProvisioner.disable()` stops the host sending first, then calls
`PushRegistrar.disable`, so a failure at either end changes nothing the user has to
unpick. `PushRegistrar.forget` is the teardown that cannot fail — the keys go whether or
not the relay could be told — and connection removal, a changed account identity,
sign-out and server removal all run it.

## Push previews and taps

`HermesNotificationService` is the fourth target (#559). A relay banner arrives
content-free ("Hermex / New activity") with `mutable-content`, and outside `aps` carries
`v`, `kind`, `event_id`, `install_hash`, `session_id`, `source`, `is_subagent` and
`sealed`. The extension finds the pairing whose `sha256(install_key)` equals
`install_hash`, opens `sealed` (base64 of `nonce(12) || AES-256-GCM ciphertext ||
tag(16)`, AAD `hermex-preview-v1:<that hash>`) and rewrites title, subtitle and body.
Plugin 0.3.0 also seals `bot_name`, the name the bot roster shows (#887). With it, the
extension builds the title in the phone's language from `bot_name` and the cleartext
`kind`: `<name> · Approval needed`, `· Question` or `· Turn failed`, and the name alone
for a reply. Without it, or for a kind this build has no label for, the sealed title (the
plugin's English `<name> · <label>`) stays. On any failure — a null `sealed`, no pairing, a
wrong key, a tampered blob, running out of time before it opens — the banner stays
content-free, with only `New activity` localized. Format and test vector: `hermex-push`
`plugin/hermex_push_tests/fixtures/sealed_preview.json`.

Target membership is deliberate. The extension compiles `NotificationService.swift`,
`HermesMobile/Push/PushPreview.swift` and `HermesMobile/Push/PushSender.swift` and bundles
`Localizable.xcstrings`; the shared files import only Foundation, CryptoKit, Security,
UserNotifications and Intents, and read the push access group with `SecItemCopyMatching`
so KeychainAccess is not linked. Its entitlements are the push Keychain group and the app
group, which it only reads avatars from: no networking, no SwiftData.
`PushPreviewKeys` decodes the same Keychain JSON `KeychainPushPairingStore` writes, and
takes the server from the item's `push_pairing::<server URL>` account, so a rename of
`installKey` or `previewKey` in `PushPairing`, or of that key, breaks previews or avatars.

A bot's banner shows the bot's avatar in place of the app icon, as a
communication notification (#957, ADR 0125). While a paired server's Bots
inbox loads its roster and avatars,
`PushAvatarPublisher` renders each bot's photo, or its drawn face on a dark tile, to one
PNG under `NotificationAvatars/` in the app group, named by digests of the server URL and
the Profile plus the pairing generation. The extension opens only the exact
path for the current pairing. A freshly fetched photo
replaces the file atomically, even at an unchanged look revision. A failed write
preserves the last image at that path. Enabling or copying a pairing republishes
the loaded inbox for that URL if its connection still matches the saved one.
The publisher holds the inbox weakly. Without a loaded inbox, banners stay plain
until the inbox publishes. A chat that sees a newer photo revision asks the live
inbox on that connection to refresh its roster before publishing.
The inbox drops obsolete photos when a roster removes a bot, clears an asset or
changes its look revision. Chat and inbox refreshes share the result for a given
revision. A superseded roster read or a failed fetch leaves the refresh pending
for the next roster update. Session activity alone otherwise skips this work.
If another client replaces a photo without changing its nonempty look revision
or asset flag, reopening the inbox reuses the in-memory image. The inbox fetches
the new image after a revision change or after the cache is cleared, for example
on app restart. Unpairing or forgetting a server requests removal of its files
before asking iOS to delete that server's donations.
After it opens the preview, the extension looks for the sealed Profile's avatar
(`default` for the default's `""`) only under URLs sharing the install key and preview
key that opened the payload. For a `bot` source with `bot_name` and a file (`webui` and
`other` banners carry `bot_name` too and stay plain), it donates an incoming
`INSendMessageIntent` from that bot and delivers `content.updating(from:)`; anything
else, a failed donation included, delivers the opened banner as before. The sender is named with the
banner's title (`<name> · Approval needed`), the subtitle becomes the body's first line, and the
intent carries no message text. The app target has the Communication Notifications
entitlement, and both targets declare `INSendMessageIntent` in `NSUserActivityTypes`.
Communication notifications break through a scheduled notification summary by default.

The Profile exists only inside the ciphertext, so the extension writes it back to
`userInfo["hermex_profile"]` (a named Profile only: the default's `""` stays out).
`PushAppDelegate` is the notification-center delegate, and a tap becomes
`PushNotificationRouter.link`, queued through `AppIntentRouter`; the pairing picks the
server, the active one first when one host is configured twice. On a Hermes server every
non-webui push (`source` is `bot` for `ios`, `desktop` and `tui` sessions alike) becomes
the Hermes session link (#1177) for its `session_id`, the session's stored key in every
hook, with the written-back Profile or none. The Sessions list resolves it as any session
link: gone or in two Profiles says so, a Bot Chat opens its bot, and a legacy compression
chain opens at its tip. `is_subagent` adds `subagent=1`, and the lookup opens the
`_delegate_from` key when present; otherwise it takes one `parent_session_id` hop,
and opens nothing (`.gone`) if that parent ended in compression. An approval card appears only from the host's
`open_requests` on resume. Only on a webui server does `source == "bot"` still open
`botDestination`, its Bot connection's bot (legacy Bot Mode). A tap only navigates; an
approval is never answered from a banner. Anything unroutable just opens the app. Webui taps use the install's configured webui server
(never a Hermes alias of the same host) and `session_id`, independently of Bot Mode and preview decryption. After switching to
that server (and signing in if needed), a live session lookup opens the conversation;
a missing session leaves its session list without an error. It never searches another
server or uses a stale cached session. A paired server suppresses local completion
notifications from both chat and cold-launch Live Activity reconciliation; disabling
push restores the existing global local-notification preference. Webui Live Activities
on a paired server hand off to the relay like a bot's (see Bot Live Activity). Grouping (`thread-id`), the self-rewriting banner (`apns-collapse-id`) and "no
reply or error banner while a Live Activity carries the session" are relay policy (`relay/src/policy.ts`),
not app code. Approvals and questions still banner during an activity, since its
`waiting` update is silent (#740). In place of the reply or error banner, the run's end
alerts once (#888): before the `end`, the relay sends the activity a final update with
a sound and the text "Hermex" / "Response complete" or "Response failed", the body a
`loc-key` that iOS resolves from `Localizable.xcstrings` (the iPhone shows the expanded
activity; only Apple Watch shows the text). A finish follows the server's Replies
preference and muted subagents; a failure follows only the subagent mute. The `end` then
removes the activity from the Lock Screen after 5 minutes (done) or 30 s (failed), as the
app's local end does. The plugin reports a stopped run as `done`, so a run stopped from
another device alerts "Response complete"; a Stop in Hermex retires the registration
first, so it usually does not. APNs stores only the latest push for an offline phone, so
a phone that is offline when the run ends gets the `end` without the alert.

While the app is open, `PushAppDelegate` presents relay pushes itself (#566); iOS would
otherwise show none, approvals included. `PushPresence` records the conversation on
screen (a webui session ID, or a Hermes session's current stored key) and, when that server's
"Quiet the Open Chat" preference is on (the default), hides its pushes except
`approval`, `clarify`, `input` and `turn_error`. The preference travels to the relay as
`presence_suppression`, but the app never sends the relay's `active_session_id` /
`active_until` lease: the app knows exactly what is on screen, and a lease would keep
muting replies for up to two minutes after the user leaves. Local completion alerts are
still never shown in the foreground.
