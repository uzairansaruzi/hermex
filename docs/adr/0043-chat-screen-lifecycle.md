# 0043. Chat screen lifecycle

Area: chat-transcript

## Count on-screen ChatViews in ChatContinuity instead of naming one owner

An iPad window crossing compact and regular width, or an iPhone Duo folding, swaps the navigation stack for the split view, and SwiftUI makes a new `ChatView` in the other branch (#1528). Whoever says which chat is open holds a `ChatContinuity` for as long as it is open and hands it to the `ChatView` of either branch; the new view takes the old one's model, with its loaded history, its stream, its follow latch, and the reader's place in the transcript. SwiftUI gives no order to the swap: the new view can appear before or after the old one leaves, and a split view can build an extra `ChatView` that appears and leaves while another stays on screen. So `ChatContinuity` counts the views on screen rather than naming one owner.

The outer work disclosure belongs to the chat model. Nested disclosures keep their choices in the row and record explicit changes in a dictionary on `ChatContinuity`. The replacement row can reopen the same thought, tool output, or diff. The dictionary is deliberately unobserved so opening one output does not invalidate every other row in a long transcript. Its lifetime ends with the open chat.

Long results scroll independently inside a capped window. Each open row remembers its fraction of the scrollable distance so text can rewrap on the other display. A replacement window starts at the cap because SwiftUI applies its initial scroll anchor before measuring the content. Starting at zero shifts the reader several lines down. Closing a disclosure clears its position.

Opening a long output can move the latest reply out of view without a drag. The scroll observer ignores layout motion while a disclosure holds the offset, so the chat uses the distance to the bottom during that resize to release follow. Otherwise a fold restores the open output but scrolls past it to the reply. Closing the output back to the bottom resumes follow.

When folding back to compact width, the outgoing chat can disappear just before the incoming chat appears in the same layout update. Disconnecting in that gap made a new session lose its chosen reasoning effort on reconnect. The last departure still parks queued messages and returns waiting sends immediately. Connection and polling teardown wait until the next turn of the main queue, when the chat can tell whether a replacement appeared. Background suspension stays immediate.

Lives in: `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Detect navigation push completion through UIKit viewDidAppear

`NavigationStack` does not expose push completion directly. `NavigationAppearanceCompletionObserver` is a `UIViewControllerRepresentable` that reports the first completed UIKit appearance transition for a SwiftUI destination, because `viewDidAppear` and the transition coordinator stay synchronized with the system animation speed.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`

## Fold the previous turn when a new stream starts, not in the stream handler

A new turn starting folds the previous one, even one that opened itself after failing or being stopped. `ChatView` removes the previous turn's key from `viewModel.expandedTurnKeys` in `.onChange(of: viewModel.activeStreamID)`, not in `handleActiveStreamChange`, because a rebuilt view also runs that handler as it appears, with the same turn still going.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`
