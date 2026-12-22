# 0169. Usage report sending

Area: usage-reports

## Send an ended week whatever its age

#1659 discarded tallies older than the week just ended, so a week was reported only when the app was also opened the next week. Weeks before a gap, and every churned user's last week, never arrived, and the collector counted phones active two weeks in a row (#1891). `UsageReports.rollOver` now sets aside any stored week before the current one, and `sendEndedWeek` sends it under its own `week`. A week is sent only when it is later than `lastDeliveredWeek`, so a clock moved back cannot send a week twice. Bringing back the discard would skew retention and churn again.

Lives in: `HermesMobile/Config/UsageReports.swift`

## Read the ended week's tallies only after the device await

`UsageReports.sendEndedWeek` awaits `device()` before it loads the ended week's tallies, so turning reports off during that await, even if they are turned on again, leaves nothing to send. From that read to the request nothing awaits, so the consent check (`isRecording`, `consent.acceptedVersion`) sits just before the post. Reading the tallies before the await would send a week the user withdrew consent for.

Lives in: `HermesMobile/Config/UsageReports.swift`

## Roll the tallies over before awaiting in the preview

`UsageReports.preview` calls `rollOver(now)` before it awaits `device()`. If the rollover ran after the await, a resume in a later week with the captured `now` would discard that later week's tallies.

Lives in: `HermesMobile/Config/UsageReports.swift`

## Keep a week's tallies until the collector answers

#1659 recorded the attempt before the post and never retried, so one failed request lost that week for good, and nothing on the phone or the collector showed it. `UsageReports.sendEndedWeek` now clears `endedWeek` and advances `lastDeliveredWeek` only after a success, or a `400`, which means the collector refused this report and would refuse it again. Any other outcome (offline, a rate limit, a block in front of the collector, a server error, the app killed mid-request) leaves the tallies for the next foreground. There is no timer, background task or queue: one ended week is held, and a newer one replaces it.

If the collector stores a report but its answer is lost, that week is sent twice. The report carries no identifier to deduplicate by, and adding one would let reports be linked, so an occasional duplicate is accepted.

Launch and scene activation both call `appBecameActive`, so `isSending` lets one send run at a time. Without it both would post the still-stored week.

`lastDeliveredWeek` keeps the stored key `usageReports.lastAttemptedWeek`: renaming the key would forget which week a phone last sent and flag a second report as the first of its month.

Lives in: `HermesMobile/Config/UsageReports.swift`
