# 0195. Session references

Area: chat

## Link `@session:` after Markdown is parsed

Hermes's `session_search` tool writes a past conversation as `@session:<profile>/<id>`, or
`@session:<id>` when it can't name the Profile. `InlineMathTextRequest.linkingSessions` replaces
the token in the parsed text, skipping runs that are code, an image or already a link. Rewriting the
Markdown source instead would nest links, show link syntax inside indented code, and let a title such
as `Fix [cache]` be read as Markdown.

Lives in: `HermesMobile/Features/Chat/DisplayMathView.swift`, `HermesMobile/Features/Chat/HermesSessionReferences.swift`

## Never look up another Profile's reference

A token that names another Profile draws as an unavailable Session without a request, even when the
host would answer: showing its title would put one Profile's work into another's chat. A bare ID is
only ever read on the chat's own Profile. A missing ID reads as unavailable too; a failed read is not
an answer, so the token stays as written and is asked again.

The host stamps every list, search and single row with the Profile it was asked for
(`_serving_profile`). A row naming a different one is dropped, including a parent read for a
compressed Session's title, because `HermesSessionRow.summary(in:)` trusts the row's own Profile and
would open it there. A row with no Profile belongs to the one requested.

Lives in: `HermesMobile/Features/Chat/HermesSessionReferences.swift`, `HermesMobile/Features/Hermes/HermesSessionLookup.swift`

## Send the reference and nothing else

The host's `agent/context_references.py` does not expand `@session:`. The draft and the sent message
hold only the token, and the agent reads the conversation with its own tool. Copying a title or
transcript into the message would go stale on a rename and send text the user never saw.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`

## Take a match's folder from the recent list

`GET /api/sessions/search` returns no `cwd`, and it matches message text as well as titles. One
recent page of `GET /api/sessions` supplies folders and names two Sessions with the same title apart;
an older match shows only its time rather than costing a read per row. Rows that match only in a
message are dropped, or typing a file name would push Files out of the panel.

Lives in: `HermesMobile/Features/Chat/HermesSessionReferences.swift`
