# 0135. Session search

Area: sessions

## Collapse JSON escapes in search excerpts

The server previews the raw stored message text, so an excerpt from a serialized tool result arrives carrying that JSON's escapes, such as `...0% /\n---\nRAM: 8.0 GB", "exit_code": 0,...`. `SessionSearchExcerpt` turns those two-character escapes into spaces and collapses whitespace runs so the line reads. A Windows path (`C:\new`) is the accepted false positive: the excerpt is a truncated preview never used as data, and guessing whether an excerpt "is JSON" misfires in both directions.

Lives in: `HermesMobile/Features/SessionList/SessionSearchExcerpt.swift`

## Don't fold diacritics when bolding search hits

The excerpt bolds every occurrence of the query, or a Hermes snippet's marked matches. Matching is case-insensitive over `String` ranges, so composed and decomposed spellings match each other and the bolded range is the text's own, not the query's length. Diacritics are not folded: the server matched the query literally, so folding would bold a span the server never treated as the hit. When redaction has replaced the match, nothing is bolded and the plain excerpt still shows.

Lives in: `HermesMobile/Features/SessionList/SessionSearchExcerpt.swift`

## Open the passage the user picked

A Hermes message hit can include a marked excerpt and a speaker without a message ID. An assistant can quote the entire prompt. `ChatFind` checks the passage and the supplied speaker when choosing the initial match, then keeps both speakers available for stepping. When several messages on the scanned page match the same excerpt, the reader chooses from the dated results and can still return to the original Sessions search.

If the passage is outside the loaded window, Find offers an earlier search. When the transcript turns a file reference into a chip, it keeps the original prompt in memory for matching. Hermes can return a snippet entirely inside a path, with neither the opening marker nor the filename. Find checks the selected passage against that original prompt even when the displayed text contains none of the search words. The result row uses the displayed prompt. Two uploads with the same filename stay distinguishable without showing their folders. The cache stores only the displayed prompt and its chips, so a cached message matches clipped paths against its chips’ paths instead.

The search request keeps the selected excerpt across transcript refreshes. Only the pending selection can move the reader. Editing the query starts an ordinary search of displayed text. Continuing past an older match rereads a window anchored to its newest row. A rewind can leave that row last in the window or move it newer, and new messages move it older. Compacted chats place copied prompts with high row IDs before lower ones, so ID values cannot tell direction. When the row is missing from the window, the reader alternates older and newer windows until it finds the row or reaches both ends. If the row is last in its window, the reader moves newer before treating history as exhausted. Find's search of earlier history saves its oldest scanned row with the offset and finds that row the same way before resuming, so a rewind cannot skip unscanned rows.

Hermes expands search prefixes and marks whole words. A marked word can reveal a folder name the reader never typed. Find keeps the reader’s query in the field and reading bar. The original excerpt and its marked term are used for matching and highlighting.

Sessions, Bots and Find apply Hide Attachment Paths to previews. A snippet can cut through either end of a quoted path, including a filename with spaces. Keep the prompt before a cut attachment marker. Ignore HTTP and HTTPS links, standalone fractions and dates when checking for paths. A file extension after a number rules out a date. If both ends are missing, a separator touching either word can be the only clue left in a path like `field notes /Cedar Lake`. Omit that ambiguous preview even if the same spelling could occur in prose.

Sessions and Bots attach the matched conversation ID and excerpt to an in-memory `BotDestination`. Neither goes into the link. A profile can keep its name after Hermes replaces its Bot Chat. Open the current chat as usual, but wait for Hermes to identify its root and tip before showing a matching passage. A new tip under the same root keeps the search. A replacement root drops it. Each match gets a fresh chat continuity, and Bot Chat is keyed by it, so a match for the bot already on screen remounts the chat and still opens its passage.

A Sessions list opened from a chat disappears when the tab changes, so the matching server’s home list keeps the query for Back.

On the compact Duo, switching tabs replaces the navigation stack and clears the outgoing selection. Popping Bot Chat in the same update left the next chat’s composer behind the keyboard. Back lets the tab change clear the selection on compact layouts. The split view keeps its stack, so Back clears the Bot selection there.

## Paint highlights in the text layout's coordinate system

SwiftUI reports glyph rectangles in their final visual order, including right-to-left and mixed runs. Mirroring the background path again puts the color under different words. The highlight draws those rectangles in physical coordinates. The text and its controls keep the app's layout direction.

## Exclude the list's hidden sources from Hermes session search

`HermesREST`'s session search excludes the same sources the session list leaves out, so a search never finds a row the list never shows.

Lives in: `HermesMobile/Networking/Hermes/HermesREST.swift`

## Hide group room sessions from lists and search

A group room's session (#1127) is hidden and titled `Group: <room id>`, or Desktop's older `Group: <name> · …`. No screen lists or opens one (#1146): the host refuses a prompt into a room it runs (4122), and a regular chat on a Desktop room would fall out of step with it. A search result carries no `hidden`, so there the title alone tells, and `HermesSessionListTests` covers that a room session is never a search match.

Lives in: `HermesMobile/Networking/Hermes/HermesSessionPage.swift`, `HermesMobileTests/HermesSessionListTests.swift`

## Keep local matches stable during a host search

The host may match text inside a session even when none of the local titles match. While the query settles and the host searches, show progress below the local matches. A failed search offers a retry there. This keeps the rows stationary and reserves the empty state for a completed search. Each request has a separate identity because clearing and retyping the same words can leave two identical queries in flight. Only the current request can publish matches or finish the search.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/SessionList/SessionListComponents.swift`
