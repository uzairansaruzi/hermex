# 0037. Hermes side tasks, delegated workers and background processes

Area: chat-streaming

## Buffer side-task completions that arrive before their ask's reply

The host can finish a `/btw` or `/background` task (`btw.complete`, `background.complete`)
before the chat has read the ask's reply that names the task id. `HermesChatSideTasks` keeps
such completions in `unclaimed`, keyed by task id, only while an ask or start is in flight,
so they are not dropped as unknown ids.

Lives in: `HermesMobile/Features/Chat/HermesChatSideTasks.swift`

## Require a start timestamp before interrupting a worker

Subagent ids are treated as potentially reusable across snapshots, even though current
hosts generate a fresh id per spawn. `HermesDelegatedWorker.canInterrupt` therefore
requires the generation-bearing `startedAt` timestamp as part of the identity a
destructive control acts on.

Lives in: `HermesMobile/Features/Chat/HermesDelegatedWork.swift`

## Re-list workers before interrupting one

`HermesDelegatedWork.interrupt` re-lists the roster immediately before the destructive
call. That rejects a worker that completed during confirmation and an id that has since
been reused; the gateway then resolves the authorized live record at dispatch time.

Lives in: `HermesMobile/Features/Chat/HermesDelegatedWork.swift`

## Keep work controls reachable when the toolbar fills

On a compact iPhone, putting Goal, Files, Git and both work counts in the
navigation bar hid the title and left an empty system overflow button.
The title opens chat settings. Keep it, Files and Git reachable by putting
the work counts and remaining actions in a native More menu when the bar
is crowded. The vertical bar still gets individual items.

## Confirm process identity again before Stop

In [#1420](https://github.com/uzairansaruzi/hermex/issues/1420), the process row's
`session_id` identifies a command. The RPC's `session_id` identifies the chat runtime.
Hermex rechecks the connection, runtime, attach generation, row id,
command and available start fields before sending a single `process.kill`. The dashboard
reports `started_at` and `uptime_seconds`. The Webapp reports `started_epoch`.
Both can return output immediately and supply the exit code only on the next list.
That read can fill in the code without losing the confirmed output or outcome.

Both pinned hosts delivered `agent.terminal.output` after the turn. Only live chunks
for a listed running process extend its tail. Replayed output is already in the next
snapshot. `terminal.close` describes closing a desktop tab and neither host sent it on
process exit, so the list and the result of Stop determine the displayed status.

Lives in: `HermesMobile/Features/Chat/HermesChatActivity.swift`, `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`
