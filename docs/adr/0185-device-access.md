# 0185. Device Access

Area: hermes

## Use Nous's connector, not hermex-push

A Hermes agent reads this iPhone through `hermes-mobile-app-connector`, the plugin Nous ships in the Hermes catalog from 0.23.6. It already gives the agent the `mobile_*` tools and queues their requests per Profile, and a second set of tools in `hermex-push` would compete with it on every host that has both. Hermex talks to its version 2 routes (`/setup`, `/devices/{id}`, `/pending`, `/results/{id}`) with `?profile=`, because each Profile has its own store.

Checked against connector 2.0.4 (`dashboard/device_api.py`, `device/bridge.py`) on the `HERMES_AGENT_TESTED_SHA` pin.

## The phone decides what is shared

Every request is checked against the grants saved on the phone, whatever the host allowed. Turning something off takes effect on the phone before the host hears about it, and turning something on only after the host accepted it. A change the host did not accept stays marked and is sent again when the next turn starts or the app opens. The connector has no route to delete a device, so stopping is a registration with no grants.

Registrations run one at a time per server. Two overlapping ones could otherwise land in the wrong order and leave the host with wider access than the user last chose. One that a newer choice has replaced is dropped right before it would be sent. Signing out queues its revocation behind the rest instead of cancelling them, because a cancelled request may still reach the host, and it stops waiting after 4 s.

The share is read again right before an answer is sent. An answer worked out under a share that has changed since is dropped, because the user may have turned that data off in between. The connector cancels its request at the same moment. Turning sharing off and on again counts as a change too, because the connector doesn't bring back what it cancelled.

Sharing belongs to one connection. When another host is connected at the same address, its first 403 would otherwise register it with everything the previous host was given, so `BotConnectionStore` deletes the record whenever the saved connection's id changes.

A 403 on `/pending` means the host lost this device, for example after a restored home. Hermex registers again once per turn with the grants already saved.

## A write never happens twice

The connector hands a request out again when its 35 s lease passes without an answer. Hermex records the request before it saves an event, reminder or alarm and records the answer after. A repeat with an answer sends that answer again, byte for byte. A repeat without one means Hermex stopped in between, so it reports that the write may have happened instead of repeating it. Edits and completions are recorded too, because repeating one could undo what the user changed since. The check and the record happen in one step after the last wait, since a second delivery can arrive while the first is still looking up calendars or lists. If the record can't be saved, nothing is written. Nothing new is started 30 s after a claim either: iOS may have suspended Hermex in between, and the request may be gone. A saved answer is repeated even when iOS access was turned off since, because the write did happen. Records are kept for a day, as long as the connector keeps its requests.

## When requests are answered

The tool waits at most 20 s, so during a turn Hermex claims at once when `tool.start` names a `mobile_*` tool, and three times more over the next seconds because that event can arrive before the request is stored. A 5 s poll covers hosts whose tool progress is off, where `tool.start` never comes. Only Profiles that share something are polled. Opening the app also claims once, since a request lives for 5 minutes and can come from a scheduled task or another client.

That one claim is best effort. If the user changes sharing while it is being answered, the rest of it is dropped. The connector offers those requests again after 35 s, and Hermex takes them at the next turn or the next time it opens. Otherwise they expire, and the agent is told so. A second timer for that rare case isn't worth its upkeep. A batch claimed just before Hermex goes to the background may still finish: the user shared those things and iOS suspends the app soon after.

Nothing is answered while Hermex is closed. The connector wakes its phone through `/devices/{id}/wake` on the push relay, which Hermex's relay does not have. Bot rooms don't follow turns through `HermesChatTurnCoordinator`, so a request from a room waits until the app is next opened or a chat with that Profile runs.

## Notes and attendees stay on the phone

Event answers carry the title, times, location and calendar. They leave out notes and attendees, which often hold meeting links, passcodes and other people's addresses.

## Reminders

The connector has no way to share only some lists, so sharing covers all of them. Hermex registers the features `reminders.query` and `reminders.update`; without them the connector refuses filters, list and priority choices, and edits.

An all-day reminder counts as due at 23:59 of its day. It then shows up in a query for today and isn't overdue until tomorrow, as in the Reminders app. A reminder due at a time also gets an alarm, because EventKit doesn't add one and the reminder would stay silent. Changing the due date replaces only that alarm. iOS wants a start date with every due date (`EKReminder.h`), so both are set together.

The connector refuses an answer longer than 128 000 characters with every non-ASCII character escaped, which 50 reminders with long Chinese notes reach. A page stops before that and `next_offset` points at the rest.

Creating, editing and completing answer with the id alone. A full answer would show a reminder to a Profile that may edit but not read, and a repeated one would after Read is turned off.

On iOS 27.3 `EKEventStore.authorizationStatus(for: .reminder)` keeps returning `.notDetermined` in the process that was just granted access, until the app is started again. `EventKitReminders` remembers the grant. Calendar access doesn't have this problem.

## Contacts

Consent is asked once, when the first category is turned on. It says where contacts go, and each later switch names exactly what it adds. Only the detail categories the user turned on are fetched. The name always comes with them. Looking someone up by phone number or email address needs that category to be shared, since a match alone says whose number or address it is. When iOS limits Hermex to some contacts, the answer says so, because the agent would otherwise report that a person isn't there.

## Location

Hermex asks iOS only for location while in use, and for the approximate one (`NSLocationDefaultAccuracyReduced`) unless the user turns on Precise Location in iOS Settings. Allow Once ends some time after Hermex leaves the screen and puts iOS back to undecided, so an area that is shared but undecided offers the prompt again. An answer carries the coordinates, accuracy and time. A fix from the last minute is reused, otherwise Hermex waits up to 15 s, which stays inside the 20 s the tool waits. No place name is included, because looking one up would send the location to Apple.

## Alarms and timers

They need AlarmKit, so the area is hidden below iOS 26. Clock doesn't list another app's alarms, which is why the page shows every one Hermex set on this iPhone and can delete it. Settings shows the same list while there are any. It needs no host, so an alarm can be deleted when the server is offline, its plugin is off, or it was removed. There is no consent alert, because an agent only gets to see what it set itself.

AlarmKit returns an alarm without its title, and a timer without its end. `AlarmKitAlarms` keeps those in `UserDefaults` together with the owner: the device id registered with that server, and the Profile. They are saved before the alarm is set, so none is ever without its owner. An agent lists and cancels only alarms with its own owner. An alarm that rings or is snoozed is listed without `fires_at`, because AlarmKit doesn't say when a snooze ends.

Turning sharing off, signing out or removing the server leaves alarms set. Someone counting on a 6:30 alarm would sleep through it, and nothing would say why. A new sign-in gets a new device id, so older alarms are then only in Hermex's own lists. With no server left, Settings can't be reached until one is added again.

The countdown is a Live Activity in the widget extension. AlarmKit may drop an alarm that counts down, which a snoozed one does too, when the app has no such view. Its button cancels a timer, but only stops an alarm: `cancel` would also delete a repeating one that was merely snoozed.

On the iOS 27.3 simulator AlarmKit refuses the permission without asking, because `mobiletimerd` lacks an entitlement for the prompt. Turn it on in the simulator's Settings → Apps → Hermex → Alarms.

## Health

Reading and logging are chosen per category and separately, because the connector keeps a list for each. iOS is asked only for the category being turned on, or for all of them with Turn On All. Reading asks for consent first. Logging doesn't, since the agent gets nothing back but what it logged. The connector checks almost nothing of a request, so Hermex checks the range, the amounts and the date.

HealthKit has no permission for all of Health, so the page works from these rules, seen on iOS 27.3:

- iOS never says that reading was refused. A category without data is `null`, and the answer says that this can mean either.
- After a request to read, `authorizationStatus(for:)` returns `.sharingDenied` for logging too, although nobody was asked. A category counts as refused only if iOS also wouldn't ask about it again.
- A request to log a category makes iOS forget the answer about reading it, and the other way round. Another Profile's sharing would then silently stop working. `HealthKitStore` asks for both whenever the other one was already answered.
- Since iOS 27 the user can limit reading to recent data. Older totals would look low, so the answer names the first readable day in `readable_since`.

A night belongs to the day it ends, and naps more than two hours away count as their own night. iPhone, Watch and sleep apps record the same night, so its stages come from the source that saw the most sleep and only time in bed combines them all. Everything else is summed by HealthKit, which already leaves out what two devices both counted.

A workout carries its heart rate and steps only when those categories are shared too. Energy, distance, pace and power are part of the workout itself. A long answer lists the newest workouts and the last 92 nights, which keeps it below the connector's 128 000 characters. Totals and series still cover the whole range.

Health can't be read while the device is locked, and the answer says so.

Lives in: `HermesMobile/Features/DeviceAccess/`, `HermesMobile/Networking/Hermes/HermesDeviceAccessClient.swift`, `HermesMobile/LiveActivities/DeviceAlarmActivity.swift`, `HermesLiveActivityWidget/DeviceAlarmLiveActivity.swift`
