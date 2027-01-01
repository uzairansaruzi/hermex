# 0199. Git references

Area: chat-composer

## Offer `@diff` and `@staged` only when the host answers twice

Hermes expands `@diff` and `@staged` when the turn starts, in the session's own folder. Outside a repository the turn still runs, with Git's usage text attached as a warning, so the composer offers them only inside one.

`complete.path` with a bare `@` lists both tokens for any local folder, repository or not. It proves that the attached runtime expands them and that its folder is on the host: the shared gateway answers nothing for SSH. `/api/fs/git-root`, asked with the session's folder and Profile, proves the repository. `offersGitReferences` needs both answers, and drops them if the folder or runtime changed meanwhile. The chat's Git controls can't stand in for this, because the shared gateway usually omits `terminal_backend` and they require `local`. Neither request reads a diff or the status.

`ChatViewModel.checkGitReferences` asks once each time the `@` panel opens, not per keystroke, and again if the chat reconnects while the panel is open. The bare `@` can't share the panel's file request, because the host answers it with tokens and Profiles only. The last answer stays on screen during a new check, and a folder move clears it. Turning off Git Actions in Settings hides the rows and skips the check.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`, `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobile/Features/Chat/ChatViewModel.swift`

## Never let a picked path carry a host directive

Hermes looks for directives anywhere in the text, even in quotes, code and file names (`agent/context_references.py`). `@diff.txt` and `@notes-@diff.patch` both attach the whole diff, and `@copy-@file:a.txt` reads another file. A plugin can claim any `@word:`, and the app can't list those, so every such prefix counts as one.

`HermesReferenceSyntax.inertPath` spells a path so that nothing in it expands. A leading `./` is enough when only the start is unsafe, as in `./diff.txt`. `complete.path` keeps that `./` in its answer, so the file chip still confirms after a reload. No spelling helps with a directive inside a name, because `@file:` would attach the file's contents, so the picker leaves those paths out. Mention in a file preview refuses both kinds. Browsing still lists every file, and typed text is sent unchanged, but an unsafe typed path gets no file chip.

The pattern spells out letters, digits and `_` because Python's `\w` excludes combining marks and ICU's includes them. With `\w`, a decomposed `é` before `@diff` would look safe here and still expand on the host.

Lives in: `HermesMobile/Features/Workspace/FileReference.swift`, `HermesMobile/Features/Bots/BotFilePathSearch.swift`

## Give `@diff` to Git when a Bot has that name

Exact lowercase `@diff` and `@staged` never resolve to a Bot, because Hermes attaches the diff whatever the app means by them. A Bot whose tag would expand, such as `diff` or `staged-helper`, is offered as `@Diff` or `@Staged-helper`: the host's pattern is case-sensitive and the app's mentions aren't. The note after the prompt uses the same spelling. With the plain one, mentioning that Bot by its title would still attach a diff. The note also leaves out a Bot's title that holds a directive, such as "Review @staged", because the user never sees the note and the Profile name already identifies the Bot.

Lives in: `HermesMobile/Features/Bots/BotMentions.swift`

## Color the token without touching the draft

The draft colors `@diff` and `@staged` with TextKit 2 rendering attributes, which live outside the text storage. A stored color would leak into typing after the token, and `textColor` reads the first character's color, so `applyPresentationStyle` would repaint the draft on every update. The color goes wherever the host would expand, including inside a typed `@diff.txt`. The font stays the editor's, because a monospaced token would change the layout and need stored attributes.

Lives in: `HermesMobile/Features/Chat/ComposerChipTextView.swift`, `HermesMobile/Features/Chat/ComposerChipRendering.swift`

## Leave the token alone in a steer

Steer and Redirect hand their text to the running reply without expanding references, so the agent reads the literal `@diff`. Send and Queue expand it. The composer doesn't change the send mode or replace the token with a patch: a patch made on the phone could differ from what the host would attach.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`
