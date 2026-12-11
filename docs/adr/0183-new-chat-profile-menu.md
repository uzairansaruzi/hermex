# 0183. New Chat profile menu

Area: sessions

## Two homes, two new-chat controls

A Hermes host (the default kind) renders `HermesServerHome` → `HermesSessionListView`; a legacy `hermes-webui` host renders `SessionListView`. Changing one of the two ships the feature to half the hosts and looks like nothing happened on the other, and the Hermes half is the one most installs see.

The Hermes New Session button is a `Menu` with `primaryAction`: tap starts a chat in the listed profile as before, a long press lists every host profile. A toolbar `Menu` costs no styling, so the reliable long-press path is free there.

The webui floating capsule owns its press animation through `HapticButton` and `SessionListFloatingChatButtonStyle`, so it keeps the button and hangs the profile list off a `.contextMenu` instead. `SessionNewChatProfileMenu` renders the button bare when there is no choice to offer, because an empty `contextMenu` still consumes the long press.

## The pick lands in a SwiftUI update

The chosen profile is recorded in view state and applied from `onChange`, so `covers.chat` is set by a normal SwiftUI update rather than in the middle of a menu's dismissal. Setting it from a menu action directly is what left the chrome hiding New Session while no push happened.

## No menu below two named profiles

`newChatProfiles` returns nothing in single profile mode, when the server reports one profile, and drops profiles without a `name` (the sidebar picker disables those rows for the same reason). Below two choices a menu would only repeat what the tap does.

## Haptic on menu open is still open

Android-style press feedback on the hold is not reachable from SwiftUI: `Menu` exposes no menu-open callback, and a simultaneous long-press gesture on a toolbar Menu never fires. A UIKit `UIButton` (the `ChatUIKitMenuButton` shape) does deliver it through `UIDeferredMenuElement`, but driving the push out of its `UIAction` set `covers.chat` without navigating, and the screen came back to an empty list with New Session gone. The SwiftUI control is what ships until that is solved.

Lives in: `HermesMobile/Features/SessionList/HermesSessionListView.swift`, `HermesMobile/Features/SessionList/SessionListView.swift`, `HermesMobile/Features/SessionList/SessionListComponents.swift`, `HermesMobile/Features/SessionList/SessionListViewModel.swift`
