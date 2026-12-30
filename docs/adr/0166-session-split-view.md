# 0166. Session split view

Area: ui-theming

## Hide the plain List background in a split sidebar

A split view's sidebar paints gray behind a plain List, and only its rows cover it. `BotsInboxView` and `HermesSessionListView` set `.scrollContentBackground(.hidden)` and paint the app canvas (`Color(.appCanvas)`) themselves.

Lives in: `HermesMobile/Features/Bots/BotsInboxView.swift`, `HermesMobile/Features/SessionList/HermesSessionListView.swift`

## Track a user-collapsed sidebar apart from columnVisibility

`SessionSplitView` tracks whether the user collapsed the sidebar apart from `columnVisibility`, because the system also writes `.detailOnly` there for a sidebar that `.automatic` hid, which isn't a collapse. `NavigationSplitViewVisibility.isCollapsedByUser(after:was:)` counts only a move from a showing sidebar to `.detailOnly`, since the system only hides a sidebar that's out when the user asks it to. A change `settleWidth()` made itself doesn't count: `.automatic` already equals `.detailOnly` in portrait, so a width reset looks like a collapse and would keep the sidebar hidden after the window widens again.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`

## Ignore background layout passes

As an app enters the background, iOS lays it out at sizes the user isn't looking at, then puts the real size back: an iPad in Full Screen Apps mode gets the other orientation, and an unfolded iPhone Duo gets the folded size. Reacting to those passes closed the sidebar on each return to an iPad narrower than 850 pt in portrait. On the Duo it rebuilt the home, which forgot whether the sidebar was open. Windowed Apps and Stage Manager send no such pass.

`scenePhase` is already `.background` when the passes arrive. `SessionSplitView` only records the width then, and settles once the scene leaves the background if the width really changed. `HermesServerHome` holds its split or compact layout for the same period.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`, `HermesMobile/ContentView.swift`

## Pop the detail column's UINavigationController on root selection

The split view adopts the detail `NavigationStack` into a `UINavigationController` that outlives the stack's identity: re-identifying the stack rebuilds the root but leaves screens the old root pushed (Settings subpages, workspace files, forks) on top. `DetailColumnNavigation` holds that controller, and `popToRoot()` pops the old root's screens as a root selection lands, before the new root appears, so the new root starts on an empty stack and can push right away (#116).

On iOS 27.3, a screen the new root pushes as it appears reuses the popped screen's controller and `@State`; a push 50 ms later gets a fresh screen. Give a destination pushed on appear its own `.id`, which resets the state. No detail screen pushes on appear today.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`

## Build the detail inside its column

Opening a chat on an unfolded iPhone Duo overflowed the main-thread stack in Debug. Building the detail in `SessionSplitView.init` initialized `ChatView` while the session list's body and navigation builders were still on the stack. `SessionSplitView` stores the builder and calls it inside the detail stack, after the list body returns.

The simulator has a larger main-thread stack. The hosted selection tests mount the chat with the same 1,008 KiB budget as the phone using `withPhoneStack` from the Markdown rendering tests.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`, `HermesMobileTests/SessionNavigationStateTests.swift`, `HermesMobileTests/MarkdownMathRendererTests.swift`

## Keep the Sessions list connected during a fold

When the Duo changes width, SwiftUI can show the incoming list before the outgoing list disappears. They share one model. The outgoing list used to close the connection underneath its replacement, which disabled New Chat and stopped project updates.

Each visible list registers with the model. Overlapping lists share the first read, even if it's still in flight. Only the last one to leave closes the connection or hands it to a covering chat. Backgrounding always cancels the read and closes the connection.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/SessionList/HermesSessionListView.swift`, `HermesMobileTests/HermesSessionListTests.swift`

## Hold the home layout while something is presented

A size-class change (a Duo fold, an iPad resize, Stage Manager) rebuilds the Hermes home as a split or a single stack. Replacing the presenter dismisses its sheets and covers, pops pushed editors and drops their local state. Editors, previews, pushed destinations and tools with an active search or filter call `preserveNavigationOnResize(while:)`, which registers an ID with `HermesServerHome` while the view is visible and removes it on disappear. While any ID is registered, the home keeps its current layout; once the last one leaves, it adopts the layout for the new size. Pushed Settings keeps the compact stack the same way instead of turning into a sheet on unfold.

A held split prefers the detail column when it collapses and hides the sidebar controls. Back clears the selection, so the compact stack that takes over doesn't push the same destination again.

The Chats home search holds the layout too while its field has focus. A split that collapses under it shows the sidebar and keeps holding until the search closes or a destination is picked, and the field is focused again after the size change.

Lives in: `HermesMobile/ContentView.swift`, `HermesMobile/Features/SessionList/SessionListComponents.swift`, `HermesMobile/Features/SessionList/HermesSessionListView.swift`
