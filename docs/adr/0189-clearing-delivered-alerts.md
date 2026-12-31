# 0189. Clearing delivered alerts

Area: push

## Clear an alert only when its sealed Profile, install and session all match

Two Profiles can hold the same session key, and the Profile travels only inside the sealed preview. `PushAlertMatch` therefore opens the preview with the pairing stored now for the chat's server and compares the Profile, the install hash and the session's current stored key. An alert with previews off, a preview the relay dropped for size, no Profile, or a preview sealed for an earlier pairing stays, because nothing on the phone can say whose it is. An empty sealed Profile is the default one: the plugin writes `""` for it.

Two entries for the same host (LAN and a tunnel) share an install, so reading the chat through either clears its alert. An alert from an earlier compression segment names a different session key and stays, as do webui and local alerts. A subagent has its own session key, so its alert clears only when that subagent's own chat is read, never when its parent is.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`

## Date the read from the start of the newest history read

The push carries no send time, so the phone compares its own delivery time with the moment its newest successful transcript read began (`newestReadBeganAt`). A reply alert delivered before then is about a turn the host had already saved, so the loaded chat includes it. One delivered later may not be, and stays. Using the end of the read instead would clear a reply that arrived during it.

Attaching isn't reading. A continuous reattach replays only the events of the phone's own gateway and keeps the old rows, so a reply written by another process would be missing from the chat. A reset therefore drops the evidence of the last read, and the chat clears nothing until history is read again, usually when a replayed or live turn finishes. Keeping the old date isn't safe: the clock can go back and forward again while the app is suspended, and rows written meanwhile can reuse a tool call ID. An empty transcript proves nothing either: a missing session also answers with no rows.

The last read may not have reached the result of an old request, so its alert can still be waiting when an older page loads after a reset, usually because the user scrolled back. If that page holds a finished call and the server has a push pairing, the coordinator reads the newest page, at most once until the next reset (`settleAlerts(afterPrepending:)`). Rows after the newest loaded one aren't displayed, move nothing on screen, mark no reply as read and clear nothing themselves. Any tool call ID they use is only withheld from clearing, because it may have been reused. If the read fails, or the page doesn't contain the newest loaded row because of a gap or a rewind, nothing clears.

The scan for finished calls runs only with a pairing.

A reply can be read just before the app goes to the background, and its alert can arrive just after. The return is a continuous reattach, so nothing would read history again and the alert would stay. `PushPresenceModifier` therefore asks for one check per return from the background, once the chat is visible, unlocked and connected. `alertForShownReply` first waits for a history read already under way. It then reads the newest 20 rows only if exactly one matching `reply` alert that no read covers is still delivered and its preview is about the last reply shown, so a return without one costs no request. The alert clears only if those rows equal the end of the loaded history. Equal rows alone aren't enough: Desktop can get a reply and undo it while the app is suspended, which leaves an alert for a reply the phone never showed. The push can't name its reply, because `event_id` hashes the agent's turn ID, which Hermes 1.0.0 doesn't send to clients. Two more checks cover it:

- **The session's `execution_generation` is the one the loaded history was read at.** The gateway raises it for every turn it starts and every undo. A model change raises it too, and then the alert stays.
- **The sealed prompt and reply are the last ones shown.** A CLI running outside the gateway can write and undo turns without raising the generation. `PushPreviewText` repeats the plugin's Markdown flattening and `ShownReply` its clipping, including its limit of 8,000 scalars, so the comparison is exact. If the plugin's rules change, or the prompt was an expanded skill, the alert stays.

Matching text alone never clears an alert. What's left is a turn from such a CLI with the same prompt and an identical preview, undone while the app was suspended. That alert clears.

What clears is that one notification, by identifier, event ID and delivery date, under the pairing that matched it, so a replacement that lands during the check stays. The final read of delivered notifications doesn't go back to the main actor to ask again whether the chat is still visible, because that would widen the gap in which a replacement could be removed. A new or unsaved row, a rewind, a new turn, a reconnect, a failed read, or leaving the chat keeps the alert until history is next read. The check changes no rows and doesn't set `readMark`, so it can't trigger itself.

The phone's clock can change while a chat is open. If it goes back, an alert that arrives later can look older than the read. `HistoryReadStart` keeps a monotonic instant beside the date and, for each alert, uses the earlier of the recorded date and the same moment on the current clock.

`HermesChatTurnCoordinator.readMark` is dropped with it. `PushPresenceModifier` acts on it only while the chat is the one `PushPresence` shows, the scene active and the app unlocked. On iPad a chat opened from the Settings sheet covers the selected one, so `PushPresence` keeps both and shows the last to enter. The sheet itself enters without a chat, so going back to its list doesn't show the chat underneath. When the sheet closes, that chat is shown again and can make its check. A chat enters when it appears, before its session is known, so one that loads slowly can't end up above the sheet. The chat's own sheets, such as Files, and its search results leave it the open chat for its banners and its read mark. The return check is stricter, because a reply can finish behind them just before the app goes to the background: it doesn't run while anything is presented over the chat (`ChatCover`) or search results hide the transcript. Closing the search lets it run. After closing a sheet, the alert stays until the app next becomes active or history is next read. A chat that jumped to an older prompt shows a separate page without its newest reply, so it has no read mark and makes no check until it is back at the latest messages. Only `reply` alerts count as read. A `turn_error` stays.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Push/PushNotificationRouter.swift`

## Clear a request alert only when history shows its tool call's result

An approval or question missing from `open_requests` isn't settled: another process (Desktop's private backend, a TUI) can hold it and this host can't see it. The IDs don't connect either. At Hermes 1.0.0 the gateway's `pre_approval_request` hook carries no `request_id`, and a question's push carries the tool call ID, while the card has its own prompt or `srq-` ID.

Both hooks do carry the tool call ID, and the plugin derives `event_id` from it: HMAC-SHA256 over `event:<kind>:<session>:<tool call ID>`, cut to 32 hex digits, with the key `sha256("hermex-ids-v1:" + install key)`. `PushPreviewKeys.eventID` computes the same value, so a finished call names exactly one alert.

The proof is a tool result in history read from the host, and the alert must have been delivered before that read began. Hermes saves a call before running it, so a request still waiting at that point shows as a call without a result, and `finishedCallIDs` lets a later call that reuses an ID withdraw the earlier result. A `tool.complete` event isn't used: a provider can reuse `call_0` after a rewind, and a replayed completion of the old call would clear the alert of the new one. While a request of the same kind is open in the chat, no alert of that kind is cleared.

So an approval alert goes when the turn has finished or the chat is next loaded, not when the approval is answered. Clearing sooner needs the host to pass the prompt's ID to the hook and the plugin to put it in the push. If the plugin's derivation changes, nothing matches and alerts stay.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`, `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`

## Remove inside the read of delivered notifications

The relay uses one collapse ID per session, and iOS makes it the notification's identifier, so a newer alert replaces the older one under the same identifier. iOS has no conditional removal. `UNUserNotificationCenter.removeDelivered` decides and removes in the same callback to keep that gap as small as it can be. A replacement that lands inside it would still be removed.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`
