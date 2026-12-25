# 0051. Markdown math

Area: chat-transcript

## Give inline math images a nonempty alt

`MarkdownMathFormatter.inlineMathImages` emits each inline math image with a nonempty alt (`\u{FFFC}`), because Foundation drops an image with an empty alt inside a link.

Lives in: `HermesMobile/Features/Chat/MarkdownMathFormatter.swift`

## Never open inline math on a dollar followed by a digit or whitespace

`$` followed by a digit or whitespace is currency or prose, not math. Two bare amounts on one line used to pair into an inline-math span and TeX-render the prose between them, with hyphenated words like "pay-in-arrears" qualifying through the operator heuristic. `MarkdownMathFormatter` mirrors hermes-webui's inline-math boundary guard, so amounts like "$250" or "$5 and $10" never open a span that swallows the text up to the next `$` on the line.

Lives in: `HermesMobile/Features/Chat/MarkdownMathFormatter.swift`, `HermesMobileTests/MarkdownMathRendererTests.swift`

## Never close inline math on a dollar after whitespace

`MarkdownMathFormatter` reads whitespace directly before a `$` as a prose boundary, not the close of a math span. This matches hermes-webui, KaTeX auto-render, and markdown-it-katex.

Lives in: `HermesMobile/Features/Chat/MarkdownMathFormatter.swift`

## Reject $$ pairs that read as prose

`$$` is also the shell's PID: `$$ and $$` is prose, `$$42$$` is math. `MarkdownMathSegmenter` leaves a `$$` pair whose body reads as prose (whitespace, and failing `MarkdownMathFormatter.looksLikeMath`) literal, and the rejected pair's closer never opens a later span.

Lives in: `HermesMobile/Features/Chat/MarkdownMathSegmenter.swift`

## Run the display-math pass only when its marker is present

`MarkdownMathLayoutCache` first scans the text's bytes for `$$` or `\[` (`MarkdownMathFormatter.mayContainDisplayMath`). Without one there is no display math, so the whole text goes straight to the inline pass, which returns text without an inline opener untouched. A streaming reply pays for this on every reveal tick, and each pass that does run copies the reply into an array of characters and masks its code. The scan ignores escapes and code, so it can only match too often: a false positive costs one pass, while a false negative would lose an equation.

When the marker is there but the segments hold no math, the whole text still goes to the inline pass instead of being joined from the segments. The segmenter recognizes but drops a display span whose body is empty or whitespace-only (`$$$$`, `\[ \]`), so joining would silently swallow that literal text.

Lives in: `HermesMobile/Features/Chat/MarkdownMathSegmenter.swift`
