# 0189. Clearing delivered alerts

Area: push

## Clear an alert only when its sealed Profile, install and session all match

Two Profiles can hold the same session key, and the Profile travels only inside the sealed preview. `PushAlertMatch` therefore opens the preview with the pairing stored now for the chat's server and compares the Profile, the install hash and the session's current stored key. An alert with previews off, a preview the relay dropped for size, no Profile, or a preview sealed for an earlier pairing stays, because nothing on the phone can say whose it is. An empty sealed Profile is the default one: the plugin writes `""` for it.

Two entries for the same host (LAN and a tunnel) share an install, so reading the chat through either clears its alert. An alert from an earlier compression segment names a different session key and stays, as do subagent, webui and local alerts.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`

## Date the read from before the attach

The push carries no send time, so the phone compares its own delivery time with the moment the attach began. A reply alert delivered before then is about a turn the host had already saved, so the loaded chat includes it. One delivered later may not be, and stays until the next load. `HermesChatTurnCoordinator.readMark` exists only after a successful attach with loaded history, and is dropped on leaving. `PushPresenceModifier` acts on it only while the chat is visible, the scene active and the app unlocked. Using the end of the load instead would clear a reply that arrived during it.

Only `reply` alerts count as read. A `turn_error` stays.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Push/PushNotificationRouter.swift`

## Clear a request alert only when its tool call has finished

An approval or question missing from `open_requests` isn't settled: another process (Desktop's private backend, a TUI) can hold it and this host can't see it. The IDs don't connect either. At Hermes 1.0.0 the gateway's `pre_approval_request` hook carries no `request_id`, and a question's push carries the tool call ID, while the card has its own prompt or `srq-` ID.

Both hooks do carry the tool call ID, and the plugin derives `event_id` from it: HMAC-SHA256 over `event:<kind>:<session>:<tool call ID>`, cut to 32 hex digits, with the key `sha256("hermex-ids-v1:" + install key)`. `PushPreviewKeys.eventID` computes the same value, so a finished call names exactly one alert. The proof is a live or replayed `tool.complete`, or a tool result in history read from the host. A later call that reuses an ID withdraws the earlier proof, and the alert must be older than the proof. While a request of the same kind is open in the chat, no alert of that kind is cleared.

So an approval alert goes when the approved command finishes, not when it is approved. Clearing sooner needs the host to pass the prompt's ID to the hook and the plugin to put it in the push. If the plugin's derivation changes, nothing matches and alerts stay.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`, `HermesMobile/Features/Chat/HermesTranscriptHistory.swift`

## Remove inside the read of delivered notifications

The relay uses one collapse ID per session, and iOS makes it the notification's identifier, so a newer alert replaces the older one under the same identifier. iOS has no conditional removal. `UNUserNotificationCenter.removeDelivered` decides and removes in the same callback to keep that gap as small as it can be. A replacement that lands inside it would still be removed.

Lives in: `HermesMobile/Push/DeliveredPushAlerts.swift`
