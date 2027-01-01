# 0201. Bulk selection

Area: sessions, tasks

## Send one request per item and show only what the host confirmed

Hermes has no batch archive or pause route, so `BulkSelection` runs the existing per-item requests one after another (#2170). A row changes only after its own reply: an optimistic batch would have to put back an arbitrary subset. Refused items stay selected with the host's reason, and Retry sends only those. A dropped connection ends the run, because every later item would fail for the same reason.

Cancel, backgrounding and leaving the screen withdraw a `BulkPermit` instead of cancelling the task. The permit is checked before each item and again as `validateDispatch`, after any ownership read or sign-in and just before the write leaves, so nothing new is sent. A write already on its way may have been applied, so its reply is still recorded. The permit also reads the visible rows again, so a filter or a refresh that hides a row keeps it from being changed. Undo is the exception: archived rows are no longer on screen, so it asks the view model whether the change still holds. A stopped Undo keeps the items it didn't reach in `BulkOutcome.notUndone` and offers Undo for them again. A stopped Retry likewise keeps the earlier reason for each item it didn't reach, so an item leaves `failures` or `notUndone` only once it is answered or found already done. Undo reverses only the confirmed items, so `failuresBeforeUndo` keeps the original reasons beside its own.

Switching Profile ends the selection in an open Tasks or Archived Sessions detail too, because on iPad they stay on screen beside the sidebar.

The Session list falls back to cached rows when the host is lost. Those can't be changed, but they must not clear the selection either, or Retry would be gone once the host is back; `BulkCandidates.offline` marks that case. Undo waits for the host as well.

A run belongs to the selection that started it. Leaving can happen before the run's task first executes, so it checks its generation on entry as well as after every reply; otherwise it would clear the next selection's progress. A Session reply that interrupts a list read asks for a new one, because leaving mid-run skips the refresh at the end.

A confirmed reply can also arrive after a newer list was shown or after the page was left. It may then be older than the rows on screen, so the view models drop any read still under way and read the list again instead of applying it: applying it could bring back a deleted Task or remove a Session restored elsewhere. Undo of a restore reads the archive again for the same reason when the list was refreshed in between: putting the row back at its old position would move the paging offset and skip a Session.

Lives in: `HermesMobile/Features/Shared/BulkSelection.swift`

## Identify a selected item by Profile and ID

Cloned Profiles can hold Sessions and Tasks with the same IDs. `BulkItem` pairs the Profile with the Session's lineage root (its key changes when Hermes compresses it) or the Task's ID, and a selection stays in the Profile of its first item. Matching on the ID alone would archive or overwrite the other Profile's row. `TasksViewModel.upsert` matches the Profile for the same reason.

Lives in: `HermesMobile/Features/Shared/BulkSelection.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/Tasks/TasksViewModel.swift`

## Check a Task's owner before a bulk pause, and its reply after

`POST /api/cron/jobs/{id}/pause` and `resume` treat `profile` as a hint. If that Profile no longer holds the ID, the host acts on the first Profile that has a job with that ID or name. `TasksViewModel.change` therefore reads `GET /api/cron/jobs?profile=` first and sends nothing unless exactly one Task there has the ID and can still change. IDs that are empty, repeated in the Profile or `unknown`, which the host gives every Task without one, can't be selected.

The reply counts only when it names the same ID and Profile and the new `enabled` value. A reply that leaves those out is settled by reading the owner's list again. One that names another Task ends the run and refreshes the list, without showing that Task or sending anything to reverse it.

The host has no conditional pause, so a Task that moves between the read and the write can still change its twin in another Profile. The app can only detect that from the reply and say so.

Lives in: `HermesMobile/Features/Tasks/TasksViewModel.swift`, `HermesMobile/Networking/Hermes/HermesCronClient.swift`

## Keep a paused Task's run on screen

Hermes' `pause_job` stops future runs and never touches the one in progress. On a Hermes host, pausing therefore leaves `runningJobs` and `runningElapsed` alone and the row reads "Running, schedule paused" until the list says the run ended. Clearing them would hide a live run and its Stop button. Legacy webui servers keep the old behavior.

Lives in: `HermesMobile/Features/Tasks/TasksViewModel.swift`, `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`, `HermesMobile/Features/Tasks/CronJobRowView.swift`
