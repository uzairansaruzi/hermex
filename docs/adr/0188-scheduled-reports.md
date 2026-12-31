# 0188. Scheduled reports

Area: sessions

## Take Delivered from `inbox.list`, never from the Session

A Task run is a `cron` Session whether or not Hermes delivered it to the user. Only `inbox.list` knows which runs were delivered, so Delivered and Unread show its items as they come and All keeps every run. Guessing from a title, an ID prefix or an unread mark would put local-only runs among the reports. The project and status filters apply to All only, because an item names neither.

An item's `session_id` is the live end of a run that was continued or compressed, and it can lie outside the loaded Scheduled pages. `HermesReport.summary(loaded:)` therefore builds a row that opens without the loaded Session.

An ordinary row swaps its unread dot and time for the working, approval or input badge. A report row (`SessionRowView.isReport`) keeps both and puts the badge beside the Profile, because the host can answer `running` and `unread` together and the list has to show when a report arrived.

Lives in: `HermesMobile/Features/SessionList/HermesReportInbox.swift`, `HermesMobile/Features/SessionList/ScheduledReportsSection.swift`

## Ask for 200 and keep the host's count

`inbox.list` has no offset and at 1.0.0 caps `limit` at 200, so the app asks for all it can get. `unread_count` may exceed the unread rows it returned: `HermesReportList` keeps the larger number, and marks that are still being written only add to it or subtract from it. Counting rows instead would hide reports the host still holds.

The full Inbox is read only while Scheduled is on screen, one request per Profile. The lookup described below is the only other read. A Profile that fails keeps its last reports and gets its own Retry row, so it can't empty the others or look like an empty Inbox. `-32601` hides the filter strip, drops the reports already read and isn't asked again until the socket reconnects.

Lives in: `HermesMobile/Features/SessionList/HermesReportInbox.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Mark a run read only after its chat opened

An ordinary row is marked read on tap. A Task run waits in `hermesOpeningRuns` until `ChatViewModel` is connected and has its history (`onHermesOpened`), because a report that failed to open would otherwise vanish from Unread on every client. Leaving before that marks nothing.

`inbox.read` moves the same read watermark as the Session's own unread flag, so both share one mark per Profile and key. A mark counts as saved only when the reply's `unread` is what was asked for; anything else restores the dot. The context menu also reports the failure; the automatic mark doesn't, because the dot is still there to act on. A list read that overlaps a saved mark is asked again, because its answer may predate the mark. Once a mark is saved, the next Inbox answer wins over it, so a later change on Desktop shows even before the Session list reloads.

The automatic mark is sent once, when the chat opens, and never later. If the list has no live connection then, or the host refuses it, the run stays unread and the context menu can mark it. A mark held back for the next list read could undo a mark-unread made on Desktop in between, and nothing would show which came first.

## Keep a run that Desktop marked unread

Returning from a chat marks its Session read again, because replies seen there are newer than the mark. For a run that would undo a mark-unread made on Desktop in the meantime. The host tells the two apart: marking unread sets `last_read_at` to 0, while new content leaves the earlier read time in place. So `applyHermes` leaves a run alone when its row has `last_read_at` 0 (`wasMarkedUnread`) and marks it read otherwise. A delivered run that was replied to moves to the ordinary list with `source` `local` and `created_source` `cron`, and still counts as a run. New content after a mark-unread keeps `last_read_at` at 0, so such a run stays unread until it is opened again. Ordinary Sessions keep the older rule.

Only a list read that started after the return may answer it (`hermesReturnedFrom` keeps the read serial). On iPad the list keeps reading beside an open chat, so a read already on its way could carry a row from before Desktop's change.

The Scheduled total adds continued runs from the ordinary list to the host's `cron` total. Without them, replying to the only run would hide Scheduled, and with it the way to Delivered and Unread.

Only loaded rows are counted, so every run of a Profile can be replied to and lie past the loaded pages. Only then, with a Scheduled total of 0 and more ordinary pages to load, `lookForUnlistedReports` asks `inbox.list` whether the Profile has any report, one Profile at a time and stopping at the first that does. A report shows Scheduled without a count. `limit` 1 saves only the size of the reply, because the host builds its whole window of 200 either way, so the answer is kept for as long as the list lives: later list reads, reconnects and Profile switches reuse it. "None" is forgotten when that Profile lists a run again or the user pulls to refresh, and opening Scheduled replaces the answer with what the Inbox says. A failed lookup isn't an answer: it is tried again after a reconnect or a pull to refresh, not on every list read. Nothing is asked while Scheduled is turned off in Settings. A Profile whose only reports were archived, with no more pages to load, isn't asked either: the runs are under Archived, and asking would cost every Profile without Tasks a lookup.

Session and Inbox unread can differ for a run that was replied to: new turns make the Session unread, but the Inbox counts it only after an explicit mark-unread. So an Inbox answer never overwrites a Session row.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`, `HermesMobile/Networking/Hermes/HermesSessionPage.swift`
