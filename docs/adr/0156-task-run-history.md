# 0156. Task run history

Area: tasks

## Advance the run-history cursor by page size, not rows returned

`CronRunHistoryResponse.total` counts every run the server holds, not the rows in a page. Upstream `GET /api/crons/history` slices `all_files[offset:offset + limit]` and then drops any entry whose `stat()` throws, so a page can return fewer rows than it consumed. Callers of `APIClient.cronHistory` advance `offset` by the `limit` they requested and stop at `total`; `TaskDetailViewModel` moves `historyOffset` by `historyPageSize` (50) on every page. Advancing by `runs.count` silently re-reads rows already loaded.

Lives in: `HermesMobile/Models/CronRunHistory.swift`, `HermesMobile/Networking/APIClient+Cron.swift`, `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Drop run-history pages from a superseded list

`TaskDetailViewModel.loadMoreRuns` drops a page when a refresh landed while it was in flight: the page describes a list that no longer exists, and splicing it onto the new one would leave the pages between them unreachable. It checks `historyOffset` as well as `historyGeneration`, because a reload that began before the request bumped the generation ahead of it, so matching generations alone do not prove the two describe the same list.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Deduplicate run-history pages by filename

`TaskDetailViewModel.appendRuns` skips runs already on screen by filename, because the server's `total` can shift while a job is writing new output, which is enough to make two offset pages overlap.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Read a Hermes Task's job before its runs

A Hermes host's job carries its running state and last outcome, and the host stamps `last_run_at` once the run's session has ended. `TaskDetailViewModel` reads the job (`reloadJob`) before the run history, so the run that outcome describes is among them (#1042). `latestRun`, which the header's "See full output" opens, is then the run of the job's `latest_execution`, matched by execution id, by exact finish time for a metadata-only row, or, for any other row without an id, by being the only one that ended during the execution. That holds only when the execution's claimed-to-finished window contains `last_run_at`: a refused Run Now or a missed run gets a newer `latest_execution` that `last_run_at` does not describe. If no row matches, `latestRun` is nil, because a run can fail before it leaves a row and the next one down belongs to an older run. Only when neither the job nor any row names an execution does it fall back to position: the newest run that ended by that stamp. A row's `FAILED · reason` title is not an execution, so an older titled row doesn't rule that out, but beside one the newest run must be an untitled agent run. A newest row with its own title, or an output file, is claimed by nothing. Pause, Resume and Trigger replies omit `latest_execution`, so the app keeps the one it had while `last_run_at` is unchanged, and otherwise reads the job again when a row names an execution or has such a title, which the host also gives an output file from its ledger. The header claims an execution only when `last_run_at` is not before its exact `claimed_at`; output rows are compared with whole seconds, because their file names keep no more. While the runs on screen were read before the job's outcome (a Run Now's, or a refresh whose runs read failed), `latestRun` is nil because its run is not listed yet.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Refresh a Task in its own task

SwiftUI can cancel the `.refreshable` task as soon as the load changes the view, which left history saying the request was cancelled. `TaskDetailView` awaits a separate `Task`, as `MessagingAccessView` does, and cancels it when the user leaves, so a late load can't put an old copy back in the Tasks list.

Lives in: `HermesMobile/Features/Tasks/TaskDetailView.swift`

## Claim a run outcome only where the server reports one

A row keeps the outcome its own host title records (`FAILED · reason` and the like, which script-only and unstarted runs carry). Beyond that, `TaskDetailViewModel.outcome(of:)` gives a verdict only to `latestRun`, because the job record reports only on its most recent finished run; a run still going is running. Every other webui row is an output file a finished run wrote, so it reads as completed. A Hermes host's run list returns no outcome for older agent runs, so those claim none, and never borrow the job's error.

A delivery failure needs more proof than a run failure, because the run's own row looks healthy. It goes to a row only when that row belongs to the execution above, or, on a host that reports no execution ids, when it is the newest finished run. Without that proof the header still shows the failure, which `last_status` establishes, and the row claims nothing.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Never take another Profile's copy of a Task

The host treats `profile` as a hint. When that Profile no longer holds the job id, run history, Pause, Resume, Edit, Trigger and Delete fall back to any Profile that does, and the all-Profiles job list keeps only one copy of a shared id. `TaskDetailViewModel` therefore ignores a job whose Profile isn't exactly the one it opened, in a list or a reply, even when either names none, and keeps the one it opened. It can't undo what the host already did to the other copy, so it reports that the Task is unavailable.

For runs, `HermesCronClient` compares the `profile` the host puts on session rows. Output and metadata rows carry none, so a page made only of those is confirmed with one `GET /api/cron/jobs?profile=`, the read that never falls back. It must return exactly one job with that id, naming that Profile, since an older host could ignore the filter. A page that fails either check is dropped whole.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`, `HermesMobile/Networking/Hermes/HermesCronClient.swift`

## Don't trust `last_delivery_error` on its own

The host leaves an earlier `last_delivery_error` in place when a later run is silent (`last_run_silent`) or its delivery is still queued (`delivery_queued`). `CronJob.failure` reads `last_status` first and uses the bare delivery error only for an `ok` run that was not silent. An `ok` status always outranks a leftover `last_error`. With `state` `error` beside an `ok` status it says the next run could not be scheduled, so it is `scheduleError`, which needs attention but is not a failed run and offers no Fix in Chat.

Lives in: `HermesMobile/Features/Tasks/TaskAgenda.swift`

## Drop non-finite run timestamps before making a Date

`Date(timeIntervalSince1970:)` accepts NaN and infinity and then traps deep inside date formatting. `CronRunHistoryItem` decoding turns a non-finite `modified` mtime into no date, and `HermesCronClient`'s run-history decoding drops non-finite `started_at` and `ended_at` the same way, so the `isFinite` checks must stay.

Lives in: `HermesMobile/Models/CronRunHistory.swift`, `HermesMobile/Networking/Hermes/HermesCronClient.swift`
