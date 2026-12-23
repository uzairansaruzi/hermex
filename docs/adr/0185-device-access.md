# 0185. Device Access

Area: hermes

## Use Nous's connector, not hermex-push

A Hermes agent reads this iPhone through `hermes-mobile-app-connector`, the plugin Nous ships in the Hermes catalog from 0.23.6. It already gives the agent the `mobile_*` tools and queues their requests per Profile, and a second set of tools in `hermex-push` would compete with it on every host that has both. Hermex talks to its version 2 routes (`/setup`, `/devices/{id}`, `/pending`, `/results/{id}`) with `?profile=`, because each Profile has its own store.

Checked against connector 2.0.4 (`dashboard/device_api.py`, `device/bridge.py`) on the `HERMES_AGENT_TESTED_SHA` pin.

## The phone decides what is shared

Every request is checked against the grants saved on the phone, whatever the host allowed. Turning something off takes effect on the phone before the host hears about it, and turning something on only after the host accepted it. A change the host did not accept stays marked and is sent again when the next turn starts or the app opens. The connector has no route to delete a device, so stopping is a registration with no grants.

Registrations run one at a time per server. Two overlapping ones could otherwise land in the wrong order and leave the host with wider access than the user last chose. One that a newer choice has replaced is dropped right before it would be sent. Signing out queues its revocation behind the rest instead of cancelling them, because a cancelled request may still reach the host, and it stops waiting after 4 s.

The share is read again right before an answer is sent. An answer worked out under a share that has changed since is dropped, because the user may have turned that data off in between. The connector cancels its request at the same moment.

Sharing belongs to one connection. When another host is connected at the same address, its first 403 would otherwise register it with everything the previous host was given, so `BotConnectionStore` deletes the record whenever the saved connection's id changes.

A 403 on `/pending` means the host lost this device, for example after a restored home. Hermex registers again once per turn with the grants already saved.

## An event is never added twice

The connector hands a request out again when its 35 s lease passes without an answer. Hermex records the request before it saves the event and records the answer after. A repeat with an answer sends that answer again, byte for byte. A repeat without one means Hermex stopped in between, so it reports that the event may exist instead of adding another. The check and the record happen in one step after the last wait, since a second delivery can arrive while the first is still looking up calendars. If the record can't be saved, the event is not added. Records are kept for a day, as long as the connector keeps its requests.

## When requests are answered

The tool waits at most 20 s, so during a turn Hermex claims at once when `tool.start` names a `mobile_*` tool, and three times more over the next seconds because that event can arrive before the request is stored. A 5 s poll covers hosts whose tool progress is off, where `tool.start` never comes. Only Profiles that share something are polled. Opening the app also claims once, since a request lives for 5 minutes and can come from a scheduled task or another client.

Nothing is answered while Hermex is closed. The connector wakes its phone through `/devices/{id}/wake` on the push relay, which Hermex's relay does not have. Bot rooms don't follow turns through `HermesChatTurnCoordinator`, so a request from a room waits until the app is next opened or a chat with that Profile runs.

## Notes and attendees stay on the phone

Event answers carry the title, times, location and calendar. They leave out notes and attendees, which often hold meeting links, passcodes and other people's addresses.

Lives in: `HermesMobile/Features/DeviceAccess/`, `HermesMobile/Networking/Hermes/HermesDeviceAccessClient.swift`
