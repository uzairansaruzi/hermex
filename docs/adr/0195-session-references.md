# 0195. Session references

Area: chat

## Link `@session:` after Markdown is parsed

Hermes's `session_search` tool writes a past conversation as `@session:<profile>/<id>`, or
`@session:<id>` when it can't name the Profile. `InlineMathTextRequest.linkingSessions` replaces
the token in the parsed text, skipping runs that are code, an image or already a link. A value quoted in
backticks parses as a code run right after the plain marker, so that one pair is read as a reference. Rewriting the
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

The host accepts almost any Session ID and scans the whole message for `@diff`, `@staged` and
`@kind:value`, even inside backticks, so a mention of `report-@staged` would attach a Git diff. The
picker offers only IDs that `HermesREST.isSegment` allows: letters, digits, `_` and `-`. Those can't
hold a directive or end a quoted token, and Hermex can't load any other ID anyway. Typed and received
tokens are unchanged.

Lives in: `HermesMobile/Features/Chat/ChatComposerView.swift`, `HermesMobile/Features/Chat/HermesSessionReferences.swift`,
`HermesMobile/Networking/Hermes/HermesREST.swift`

## Confirm a message hit before offering it

`GET /api/sessions/search` returns no `cwd` and no `hidden`, and it lists message hits before title
hits, without leaving hidden Sessions out of them. One recent page of `GET /api/sessions` supplies
folders and names two Sessions with the same title apart. An older Session whose title matches but
that arrives as a message hit is read once with `GET /api/sessions/{id}`, at most five per search,
and offered only if that row is neither hidden nor archived. Dropping those hits instead would lose older Sessions
whose title word also appears in their messages. Rows that match only in a message are dropped, or
typing a file name would push Files out of the panel.

Lives in: `HermesMobile/Features/Chat/HermesSessionReferences.swift`

## Drop answers asked for before a Session was withdrawn

Opening a reference, or a search hit marked archived, is newer than the recent page. If the Session is
gone or archived, the picker stops offering it, and a list, search or read that was already on its way when that happened can't bring it
back. A request made afterwards can, so a Session restored elsewhere returns. The reference itself only
ignores an older read once its Session is gone, because an archived one still opens.

A list asked for before a by-ID read finished also keeps that read's title, so it can't undo a rename.
After a reconnect, a title learned on the old connection isn't used for a new reference: the Session
must be in the new list or is read by ID.

Lives in: `HermesMobile/Features/Chat/HermesSessionReferences.swift`

## Drop a slow open when the reader moves on

A tapped reference may take seconds to look up. Leaving the chat, moving to or from an older prompt
page and backgrounding the app all cancel it, so no chat or alert appears later. An inactive scene
does not, because a system prompt or Control Center only covers the chat.

Lives in: `HermesMobile/Features/Chat/ChatView.swift`
