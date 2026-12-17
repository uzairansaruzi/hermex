# 0023. Composer layout, motion, and focus

Area: chat-composer

## Keep one editor mounted while reading, searching and writing

The empty composer folds to a pill. A saved draft shows its first two lines. Only visible file chips open previews on tap. Hit testing uses the laid-out text so wrapping, truncation and right-to-left text do not shift those targets. Both keep the original text view mounted so tapping back into the draft keeps its selection and undo history. Attachments and controls share the editor's glass surface. The full-height editor uses an opaque fill to keep the transcript from showing through.

The shortcut browser uses a separate field. Closing it discards the query and restores the selection without editing the document. A file or skill replaces that selection. A command goes before the whole prompt because Hermes reads commands at the beginning. Ignore a pick if the draft changed during search. When closing the browser, SwiftUI can still read the outgoing field for one update. Bind the query directly and allow the search to be absent during that update.

Session startup can finish while the user is already searching. Automatic focus checks the current search just before focusing the draft. Choosing **Ask Hermex** returns to the editor immediately. Switching fields can leave the keyboard in place or use a hardware keyboard, so there may be no keyboard notification to open the card.

## Bound the editor to the chat viewport

The toast and prompt overlays reserve the measured composer height plus a gap. If the expanded composer grows to fill their shared stack, it can take that gap as additional space on every layout pass and hang the main thread. Limit its proposed height to the viewport above the keyboard and anchor the stack to the bottom.

## Carry the editing position across a Duo fold

A compact navigation stack and a split view can briefly own the same chat. Only the newest visible view can publish the editor position to `ChatContinuity`. The replacement restores focus, expansion, the search and the UTF-16 selection once its hydrated draft matches. The initial empty-chat focus policy runs once per chat so folding cannot reopen a keyboard the user dismissed.

## Open the composer card with the keyboard, not with focus

`ChatComposerView.isCardOpen` follows keyboard visibility rather than text focus. Focus flips while UIKit takes first responder, which stalls the main thread, so a SwiftUI animation started then jumps while the keyboard, animated on the render server, keeps moving smoothly. `cardFallback` opens the card when no keyboard answers focus, such as with a hardware keyboard.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`

## Animate the pill and card with the keyboard

UIKit can change focus outside an animation transaction. `ChatComposerView` animates changes to `usesCardLayout` with the keyboard curve when opening and the composer curve when closing. Keeping a draft or an attachment on screen keeps the card in place when the keyboard closes.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`

## Do not wrap the composer in a GlassEffectContainer

`ChatComposerView.composerWithLifecycle` has no `GlassEffectContainer` around the composer. On device, after the card collapsed with a send, the container kept taking taps where the card had been, above the pill, and the scroll-to-bottom arrow there stopped working.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`

## Keep the composer surface glass non-interactive

`ChatComposerSurfaceStyle`, shared by the chat and bot composers, draws plain glass, not interactive glass. On an iPad with a trackpad, the pointer stays over the pill after the click that focuses it. In #1650's recording the pill then held its shape, vanished, and the card appeared at once, while the same morph under touch, where the finger lifts, ran smoothly, including on an iPad simulator with a hardware keyboard. Interactive glass held in its hover state is the likely cause; no pointer was available to confirm it. Plain glass has no hover state to hold. The composer's buttons keep their own interactive glass.

Lives in: `HermesMobile/Features/Chat/ChatComposerPresentation.swift`

## Defer composer focus until a navigation transition finishes

UIKit re-promotes the last editor while a navigation pop is still animating, before SwiftUI's keyboard safe area can follow, which leaves the composer behind the keyboard (#810). `ComposerChipTextView.becomeFirstResponder` defers focus until the owning view controller's `transitionCoordinator` finishes. UIKit's own restoration can re-request focus after a bound blur in the same pop (#831), so cancelling the pending focus cannot guarantee the blur wins; `wantsDeferredFocus` reads the owner's current focus intent as the deferred focus lands and can veto it.

Lives in: `HermesMobile/Features/Chat/ComposerChipTextView.swift`

## Drop composer focus while a workspace sheet is up

Git, turn-diff, and file-reference sheets open from the chat rather than the composer, so the composer reads their transition as navigation and keeps its focus intent. A still-focused composer would then take the keyboard back over a field on the sheet, such as Comment…'s. While `presentsWorkspaceSheet` is set, `ChatView` saves and clears `composerIsFocused` and restores it afterwards.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`

## Apply Chat settings changes after the sheet closes

A change made in Chat settings can raise an alert from `ChatView`, and SwiftUI cannot present that alert over the open sheet. `ChatComposerView.chatSettingsSheet` offers the same controls and gates as the new-chat row plus the context details, and queues every change in `afterChatSettingsDismiss`, which runs only once the sheet has closed.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`

## Distinguish waiting for a connection from a normal send

A cached chat and a disconnected live chat can both hold one plain-text message. The composer offers Send on reconnect for eligible text and hides unavailable host controls. Attachments, quoted replies and slash commands still require a connection. Cancel returns the text to the draft, as does leaving the chat before delivery. The message expires after ten minutes. Delivery still requires a fresh connection to the same conversation.

Lives in: `HermesMobile/Features/Chat/ChatComposerSendGate.swift`, `HermesMobile/Features/Chat/ChatComposerView.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`
