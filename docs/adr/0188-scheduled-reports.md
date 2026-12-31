# 0188. Scheduled reports

Area: sessions

## Take Delivered from `inbox.list`, never from the Session

A Task run is a `cron` Session whether or not Hermes delivered it to the user. Only `inbox.list` knows which runs were delivered, so Delivered and Unread show its items as they come and All keeps every run. Guessing from a title, an ID prefix or an unread mark would put local-only runs among the reports. The project and status filters apply to All only, because an item names neither.

An item's `session_id` is the live end of a run that was continued or compressed, and it can lie outside the loaded Scheduled pages. `HermesReport.summary(loaded:)` therefore builds a row that opens without the loaded Session.

Lives in: `HermesMobile/Features/SessionList/HermesReportInbox.swift`, `HermesMobile/Features/SessionList/ScheduledReportsSection.swift`

## Ask for 200 and keep the host's count

`inbox.list` has no offset and at 1.0.0 caps `limit` at 200, so the app asks for all it can get. `unread_count` may exceed the unread rows it returned: `HermesReportList` keeps the larger number, and marks that are still being written only add to it or subtract from it. Counting rows instead would hide reports the host still holds.

Reports are read only while Scheduled is on screen, one request per Profile. A Profile that fails keeps its last reports and gets its own Retry row, so it can't empty the others or look like an empty Inbox. `-32601` hides the filter strip and isn't asked again until the socket reconnects.

Lives in: `HermesMobile/Features/SessionList/HermesReportInbox.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`

## Mark a run read only after its chat opened

An ordinary row is marked read on tap. A Task run waits in `hermesOpeningRuns` until `ChatViewModel` is connected and has its history (`onHermesOpened`), because a report that failed to open would otherwise vanish from Unread on every client. Leaving before that marks nothing.

`inbox.read` moves the same read watermark as the Session's own unread flag, so both share one mark per Profile and key. A mark counts as saved only when the reply's `unread` is what was asked for; anything else restores the dot and says so. A list read that overlaps a saved mark is asked again, because its answer may predate the mark.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
