# 0125. Notification delivery and taps

Area: push

## Set the notification delegate during launch

`PushAppDelegate` sets `UNUserNotificationCenter.current().delegate` inside `didFinishLaunchingWithOptions`. Set any later, the tap that cold-started the app is lost.

Lives in: `HermesMobile/Push/PushAppDelegate.swift`

## Route bot push taps by pairing, not Profile name

`PushNotificationRouter.botDestination` picks the server from the push's pairing, so a tap can never land on a bot with the same Profile name under another server. It returns nil, and the app simply opens, for a webui or other source, a preview that never opened (the Profile lives inside it), a pairing since wiped, or a server with no Bot connection. One host reached through two configured servers (LAN and a tunnel) hands both the same install key, so the tap stays on `activeServer` when it is one of them and otherwise takes the first by URL that has a Bot connection. The destination carries no conversation: the payload's `session_id` is the run's live session, not the bot's durable root, and a bot has one chat; a Hermes server's push opens its session instead.

A host can rotate the preview key while keeping the install key. For a sealed non-webui push, the router checks each current pairing against the original sealed preview and verifies any named Profile before applying the active-server preference. This prevents a tap from handing a Profile to an old alias that cannot open the preview, including when the correct pairing has been removed since delivery. Unsealed pushes and webui session links keep their existing install-based routing.

Lives in: `HermesMobile/Push/PushNotificationRouter.swift`

## Let only the entering screen clear push presence

Presence records which conversation is on screen so its banners can be suppressed, keyed by the owner that called `enter`. `leave(owner:)` clears it only for that owner, so an old chat disappearing after its replacement appeared, even one for the same conversation, leaves the new one on record.

Lives in: `HermesMobile/Push/PushNotificationRouter.swift`

## Deliver notification service content exactly once under a lock

In `HermesNotificationService`, the system calls `serviceExtensionTimeWillExpire` on its own thread while `didReceive` may still be working, and the content handler must run exactly once. `deliver` takes and clears `contentHandler` under a lock, so whoever gets there first wins.

Lives in: `HermesNotificationService/NotificationService.swift`

## Keep shared push preview code to Foundation, CryptoKit, Security and Intents

`PushPreview.swift` and `PushSender.swift` are shared by the app and `HermesNotificationService`, and the extension links no networking, no SwiftData, and no third-party package, so nothing in those files may reach for one. Intents is there only for the bot avatar's communication notification. `PushPreviewKeys.stored` reads every pairing in the shared push access group with Security directly, so the extension does not link KeychainAccess; the items are the generic passwords `KeychainPushPairingStore` writes, and anything unreadable is skipped.

Lives in: `HermesMobile/Push/PushPreview.swift`, `HermesMobile/Push/PushSender.swift`

## Show a bot's avatar through a communication notification without its text

iOS draws a sender image in place of the app icon only for a communication notification, so the extension donates an incoming `INSendMessageIntent` and delivers `content.updating(from:)` (#957). The donation outlives the banner in the system's interaction store, so the intent carries the bot's name, avatar and the relay's opaque `thread-id`, never the decrypted message text, and its group is the digest of the server URL that supplied the avatar. iOS draws a communication banner's title from the sender's name and drops `subtitle` (checked on iOS 27.3), which would hide an approval's label and description, so the sender is named with the banner's whole title and the subtitle moves into the body's first line. Apple asks for the donation to finish before the update; a failed donation delivers the opened banner instead, and so does running out of time, since `didReceive` makes the opened content the fallback before it donates.

The install hash narrows the candidate list. A host can replace its preview key independently of its install key, so the extension tries the matching records until one opens the preview. Only URLs sharing both keys with that record can supply an avatar. If they disagree about the relay URL or lack one, the extension delivers the opened banner without donating an interaction. Otherwise the first eligible URL with an avatar owns the donation.

Disabling or forgetting one URL requests deletion of its group from iOS. Other paired URLs keep their groups. Deletion is best effort and the app does not confirm erasure. The extension holds the original avatar file open through donation. On completion it checks the file's link count and reads the pairing again from Keychain. Each enable or copy assigns a fresh local generation UUID, so pairing again at the same URL invalidates an earlier donation even if file removal failed. At launch the app assigns a fresh UUID to each pairing saved without one. This covers a pairing recreated by an older build after rollback. Until the UUID is saved, the extension uses that pairing only to open previews. If the original file or pairing is gone or replaced, the extension requests deletion of the late interaction and delivers the ordinary opened banner.

The relay supplies the outer `source` label. The sealed preview authenticates the profile and bot name but does not include the source. The extension relies on the relay for that classification, so a mislabeled genuine preview can enter communication delivery when a matching avatar exists. A failed content update or an expiry that wins delivery causes the donation callback to request deletion of the unused interaction. This cleanup depends on iOS allowing the callback to run.

The app-group entitlement grants access to the whole shared container, including widget snapshots. The extension confines avatar reads to `NotificationAvatars/` and derives filenames locally. The extension can neither reach the host nor draw SwiftUI, so the app renders the avatars into the app group while a Bots inbox loads, only for servers with a push pairing so a user without push pays nothing. Each server URL, Profile and pairing generation has one image path. The extension opens that exact path for a server paired with the payload’s install. Atomic replacement keeps two revisions from competing, and a new pairing cannot reuse a previous generation’s file if removal failed. After a successful enable or copy the publisher asks the loaded inbox for that URL to republish if its connection is still current. A newer photo revision observed by chat triggers a roster refresh in the live inbox. The inbox owns publication so an older chat response cannot overwrite its roster.

Lives in: `HermesNotificationService/NotificationService.swift`, `HermesMobile/Push/PushSender.swift`, `HermesMobile/Push/PushAvatarPublisher.swift`

## Guard relay Live Activity loc-keys in the String Catalog

The hermex-push relay sends "Response complete" and "Response failed" as the `loc-key` of a Live Activity's end alert (#888), and iOS resolves them from the String Catalog. A rename or cleanup there has no compile error to catch it and the alert would silently fall back to the English key, so `LocalizationCatalogTests` checks the keys are localized in every shipped language.

Lives in: `HermesMobileTests/LocalizationCatalogTests.swift`
