# 0166. Session split view

Area: ui-theming

## Hide the plain List background in a split sidebar

A split view's sidebar paints gray behind a plain List, and only its rows cover it. `BotsInboxView` and `HermesSessionListView` set `.scrollContentBackground(.hidden)` and paint the app canvas (`Color(.appCanvas)`) themselves.

Lives in: `HermesMobile/Features/Bots/BotsInboxView.swift`, `HermesMobile/Features/SessionList/HermesSessionListView.swift`

## Track a user-collapsed sidebar apart from columnVisibility

`SessionSplitView` tracks whether the user collapsed the sidebar apart from `columnVisibility`, because the system also writes `.detailOnly` there for a sidebar that `.automatic` hid, which isn't a collapse. `NavigationSplitViewVisibility.isCollapsedByUser(after:was:)` counts only a move from a showing sidebar to `.detailOnly`, since the system only hides a sidebar that's out when the user asks it to.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`

## Pop the detail column's UINavigationController on root selection

The split view adopts the detail `NavigationStack` into a `UINavigationController` that outlives the stack's identity: re-identifying the stack rebuilds the root but leaves screens the old root pushed (Settings subpages, workspace files, forks) on top. `DetailColumnNavigation` holds that controller, and `popToRoot()` pops the old root's screens as a root selection lands, before the new root appears, so the new root starts on an empty stack and can push right away (#116).

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`

## Build the detail inside its column

Opening a chat on an unfolded iPhone Duo overflowed the main-thread stack in Debug. Building the detail in `SessionSplitView.init` initialized `ChatView` while the session list's body and navigation builders were still on the stack. `SessionSplitView` stores the builder and calls it inside the detail stack, after the list body returns.

The simulator has a larger main-thread stack. The hosted selection tests mount the chat with the same 1,008 KiB budget as the phone using `withPhoneStack` from the Markdown rendering tests.

Lives in: `HermesMobile/Features/SessionList/SessionListComponents.swift`, `HermesMobileTests/SessionNavigationStateTests.swift`, `HermesMobileTests/MarkdownMathRendererTests.swift`

## Keep the Sessions list connected during a fold

When the Duo changes width, SwiftUI can show the incoming list before the outgoing list disappears. They share one model. The outgoing list used to close the connection underneath its replacement, which disabled New Chat and stopped project updates.

Each visible list registers with the model. Overlapping lists share the first read, even if it's still in flight. Only the last one to leave closes the connection or hands it to a covering chat. Backgrounding always cancels the read and closes the connection.

Lives in: `HermesMobile/Features/SessionList/SessionListViewModel.swift`, `HermesMobile/Features/SessionList/HermesSessionListView.swift`, `HermesMobileTests/HermesSessionListTests.swift`
