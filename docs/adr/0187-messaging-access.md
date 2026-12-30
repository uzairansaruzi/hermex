# 0187. Messaging access

Area: networking-hermes

## Leave the host's word "pairing" out of the app

Hermes calls these routes `/api/pairing` and their event `pairing.changed`, but in Hermex "pairing" is the push relay's (`HermexPushPairing`). The routes are `messagingAccess`, `approveMessagingAccess` and `revokeMessagingAccess` in `HermesREST`, and the page is Messaging Access (#1738).

Lives in: `HermesMobile/Networking/Hermes/HermesREST.swift`

## List only requests that can be approved

`MessagingAccessList` drops a pending entry without a `request_id`: the host can't approve it by id either, and it expires within an hour. A person who messages again after 10 minutes gets a second entry, so entries are merged by platform and user ID and the newest one is kept, because it expires last. Approving removes only that one entry, and the host goes on listing the older one until it expires, so a pending entry of someone already approved is dropped too. Without that, an approved person would stay under Waiting for up to an hour.

Lives in: `HermesMobile/Networking/Hermes/HermesMessagingAccessClient.swift`

## Tell the four 404s apart

At 1.0.0 the host answers 404 for an expired request or a person already revoked, for a Profile that no longer exists (`Profile '…' does not exist.`), and for a route it lacks. A missing route has a catch-all body (`isMissingRoute`), or is a 405 for a POST. `HermesMessagingAccessClient` reads a 404 as "already gone" only when its `detail` is exactly the host's own message for that action, platform and person (`approve_pairing` and `revoke_pairing` in `ops.py`). Every other 404 is an ordinary error: a proxy's `Not Found` on Revoke must not tell the owner that access is gone while the person still has it. If a later Hermes rewords the message, the page shows the host's own text instead.

Lives in: `HermesMobile/Networking/Hermes/HermesMessagingAccessClient.swift`

## An unanswered write may have happened

A timeout, a dropped connection, a proxy's 502–504 or 520–530, or a 2xx reply without `ok: true` leaves an Approve or Revoke unknown. The page says so, reads the list again and never resends. A row stays busy until a read that started after its answer arrives, because a row that came back too early could be approved twice, and the second try would claim that the request had expired. For the same reason a failed read after a write replaces the list with the error, while one after a change event keeps the rows.

A `pairing.changed` refresh never replaces the read of a page load, a Profile switch or a write, because `HermesChangeFeed` cancels its refresh when the socket drops or the app goes to the background, which would leave the row busy or the page loading. The change is noted and the list is read once more afterwards. For the same reason a refresh that has to load the page, and pull to refresh, run in a task that their caller can't cancel. A Profile switch still drops older reads.

Writes are keyed by Profile, platform and user ID. After a Profile switch the reply only frees its row: its message is dropped and the new Profile's list isn't touched.

Lives in: `HermesMobile/Features/Settings/MessagingAccessModel.swift`

## Treat a display name as the stranger's own text

Anyone who messages the bot picks the name that the Approve alert shows. `MessagingAccessPerson` collapses line breaks and runs of spaces, so a name can't imitate the alert's own lines, and the alert adds the platform's user ID, which the person can't choose.

Lives in: `HermesMobile/Networking/Hermes/HermesMessagingAccessClient.swift`, `HermesMobile/Features/Settings/MessagingAccessView.swift`
