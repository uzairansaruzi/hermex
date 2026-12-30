# 0052. Markdown reply rendering

Area: chat-transcript

## Hide drawable-fence controls anywhere inside a streaming reply

The `markdownReplyIsStreaming` environment value is true inside a streaming reply, sealed chunks included. Sealed chunks render with `isStreaming: false` to get highlighting, but the reply swaps to its settled view when it ends, so a control there (a drawable fence's View button) would vanish mid-use. The control is gated on this flag, not on `isStreaming`.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Force code blocks left to right

Code and diff blocks apply `.forcedLeftToRight()` so they never mirror inside an RTL message (#259): the language header, the copy and wrap controls, and the source itself stay LTR. `DrawableFenceViewButton`'s sheet inherits that forced direction, so it sets `layoutDirection` from `UIApplication.shared.userInterfaceLayoutDirection` to follow the app again.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Bound the width of unwrapped code

On the Duo simulator, RenderBox failed to draw a 12,057-pixel-wide texture for 500 monospaced characters. The text disappeared even when Find drew a highlight behind it. Unwrapped code and diffs use shorter text segments, keeping composed characters intact. Wrapped lines use a single text value to avoid recursive SwiftUI concatenation.

Find matches the complete line and maps the UTF-16 ranges back into each segment. Selecting a result reveals its first match inside a horizontal scroller as well as in the transcript.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`, `HermesMobile/Features/Chat/ResponseTextSelection.swift`, `HermesMobile/Features/Chat/ChatTranscriptSupportingViews.swift`

## Draw code eight lines at a time

With one `Text` per line, every streamed update measured every line of the block again: 17 ms per update in the first 3 KB and 42 ms past 9 KB on the iPhone 17e simulator. `CodeText.joinedLines` joins up to eight lines into one `Text`, which keeps those at 14 and 23 ms. A line over 80 characters stays alone, in its own segments.

Groups stay small because of the texture size above. At the largest code size with wrapping on, a group 72 rows tall (7,900 pixels) drew and one of 80 rows (8,700 pixels) disappeared. A group therefore also stops at 240 characters, which keeps Chinese and Japanese code well under that height in a list three levels deep. On Hermex's own Swift code this makes 8% more groups than eight lines alone.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Cap inline elements per markdown paragraph

MarkdownUI joins a paragraph's inline elements with `Text` `+`, which SwiftUI resolves recursively; about 600 overflow an iPhone's 1 MB main-thread stack (#1333). `MarkdownContentRenderingPolicy.maxInlineElementsPerParagraph` is 300, and a paragraph over it (`hasTooManyInlineElements`) renders as one `Text`.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Color Swift code with Highlightr too

Splash used to color Swift code. It calls itself once for every character of a word, an operator or a run of spaces, so a word of about 460 characters filled the 512 KB stack of the background thread it ran on, and the app closed each time the chat opened. Highlightr has no such limit and colors every other language already.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Give every code class a single color rule

Highlightr applies a theme's rules in random order and splits nested selectors, so `.hljs-meta .hljs-keyword` colors plain keywords too. In `vs2015` (VS Code dark) they came out gray instead of blue in 10 of 24 launches, and attributes such as `@State` changed color between launches in light mode as well. Highlightr has no way to pass it a theme of our own.

`Highlightr.themed(isDark:)` renames those classes in highlight.js's output to classes that only one rule colors: keywords to literals, attributes to strings (dark) or section titles (light). Dark regular expressions become strings too, since the theme's brown has a contrast of only 3.4:1 on a code block. Highlightr keeps its `hljs` object private, so the function reads it by reflection.

A selector that joins two classes, such as `.hljs-variable.language_`, makes Highlightr skip everything before it in the list. `github-dark` lists keywords and types that way, which left them white.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Content-address the code highlight cache

`MarkdownCodeHighlighter` keeps its highlights in an `NSCache` marked `nonisolated(unsafe)`: `NSCache` is thread-safe, which is what lets the main actor peek it synchronously through `cachedHighlight(for:)`. The cache is content-addressed, so a hit needs the code itself and entries never reveal one server's transcript under another.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Measure markdown table cells at their clamped width

`Grid` sizes table rows from each cell's ideal size. A plain `.frame(maxWidth:)` caps the ideal width but still reports the single-line ideal height, so long cell text wrapped at render time without the row growing and rows overlapped (#233). `TableCellWidthCap` is a single-child `Layout` that caps the cell's width and reports the height the content needs at that capped width, so the reported height matches what is drawn.

Lives in: `HermesMobile/Features/Chat/MarkdownRenderer.swift`

## Never sum diff hunk counts

`MarkdownDiffFormatter` compares and decrements `@@` hunk counts but never sums them, so a header like `-1,9223372036854775807` cannot overflow.

Lives in: `HermesMobile/Features/Chat/MarkdownDiffCodeBlock.swift`

## Keep the response selection adapter out of the accessibility tree

`UITextInteraction` promotes a `UITextInput` to an accessibility element. `ResponseSelectionInput` is only a container adapter, so it reports `isAccessibilityElement` as false and VoiceOver reaches the hosted text and controls instead.

Lives in: `HermesMobile/Features/Chat/ResponseSelectionInput.swift`

## Forward every environment value hosted replies read

`ResponseTextSelection` hosts reply content in its own SwiftUI graph, which sees only the values in `ResponseSelectionEnvironment` plus UIKit traits. A renderer that reads another environment value must join `ResponseSelectionEnvironment`, or a settled reply keeps the old value until its text changes.

Lives in: `HermesMobile/Features/Chat/ResponseTextSelection.swift`

## Track hosted reply height as state

`ResponseTextSelection` keeps the hosted content's height as state and reads it in `updateUIViewController`. The content can grow after its first layout (MarkdownUI block margins, async code highlighting); reading the height there turns that growth into an update, so SwiftUI asks `sizeThatFits` again instead of keeping a stale height that lets the reply spill under the rows above and below it.

Lives in: `HermesMobile/Features/Chat/ResponseTextSelection.swift`

## Prepare text for selection only at rest

Drawing a reply so it can be selected costs far more than drawing it plainly, since it records the place of every glyph. Replies used to switch that on as they scrolled into view, and a fast scroll through 100 messages on the iPhone 17e simulator missed 228 frames. Without it the same scroll missed 2 or 3.

`View.preparesResponseSelectionAtRest()` tells replies when the transcript is scrolling, and `ResponseSelectionScope.follow(_:in:)` turns the recording on once a reply is on screen and the transcript is still. It stays on while the reply is within two screens and turns off beyond that: leaving it on for every reply once seen froze the chat for up to 444 ms.

A finger resting on a still transcript (`.tracking`) doesn't count as scrolling, so a long press can select. Media loading follows `reach` alone and doesn't wait for the scroll to end.

Lives in: `HermesMobile/Features/Chat/ResponseTextSelection.swift`

## Never draw a tall text block with a text renderer

SwiftUI draws a `Text` that has a `TextRenderer` into one texture. Past the GPU's height limit the texture can't be made (`RBLayer: unable to create texture`) and the text is blank, while plain `Text` is drawn in tiles and has no limit. The limit is in pixels: on the iPhone 17 simulator 8,192 draws and 8,193 doesn't, which is 2,730 points at 3x and would be 4,096 at 2x. Metal documents 16,384 for the GPUs in current iPhones, so a device may draw more; that is not confirmed. A 6,000-character paragraph was enough, or a 2,000-character one at a large accessibility text size.

A block over `ResponseSelectionRenderer.maxHeight` is therefore drawn plainly, and its glyph places come from `Text.LayoutKey` instead, so it can still be selected. Shorter blocks keep the renderer: `LayoutKey` holds an anchor that changes on every scrolled frame, and reading it for the hundreds of blocks in a 60,000-character reply raised a frame from 0.2 to 2 ms in a Debug build. For the same reason `ResponseGlyphGeometry.measure(_:text:)` skips a layout it already has.

Lives in: `HermesMobile/Features/Chat/ResponseTextSelection.swift`
