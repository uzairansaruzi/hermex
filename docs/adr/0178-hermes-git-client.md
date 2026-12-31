# 0178. Hermes Git client

Area: workspace-git

## Guard Hermes Git writes in the client, because the host's routes guard nothing

`HermesGitClient` reads a Hermes chat's repository through the host's Git routes on the sign-in its Bot screens share (#1114) and maps it into webui's Git models, so the menu, Changes sheet, diffs and turn-changes card read it unchanged. Writes (#1115) go through the host's review routes, which guard nothing: a file-less stage or revert covers the whole tree, `file` is a git pathspec, a commit with nothing staged stages everything first, and a push on a detached HEAD does nothing. So every write names one exact file (`HermesREST.isGitFile`), reads the rows it acts on again, checks its guards here ahead of the request (`HermesGitRefusal`), and asks the owning chat first (`WriteOwner`); each successful write reads status again. Fetch, pull and New Branch (#1236) exist only in the host's hermex-push plugin and show only while it lists their routes (`supportsSync()`); This Branch (#1386) and a turn's range since the HEAD its send read (#1392) are read-only over the same review routes, and the branch's pull request (#1391) comes from the host's `gh` through ship-info. Neither the repository root nor git's own output (a refusal's `detail`, which can name host paths) reaches the screen or a log. Checked at the `HERMES_AGENT_TESTED_SHA` pin (ca678285) in `hermes_cli/web_git.py` and `web_routers/git.py`.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`

## Send each Git write's file as a literal pathspec

Each repository write (#1115) answers `{ok}`, or 400 `{detail}` with git's stderr. The host hands `file` to git as a pathspec, where `*` matches other files and `.` or no file means the whole tree. `HermesREST.gitWrite` sends `:(literal)file` and refuses a file that isn't a single repository-relative path (`isGitFile`). Stage always names a file, since without one the host runs `git add -A`.

Lives in: `HermesMobile/Networking/Hermes/HermesREST.swift`

## Match a write's rows by exact, untrimmed path

`HermesGitClient.rows(for:in:)` returns the current rows for `files` by exact path, never trimmed. A path that isn't one file (`HermesREST.isGitFile`), which the host would read as the whole tree, is refused. So is a path the host lists twice: the host trims a tracked file's name, so ` a` and `a` can share one row.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`

## Refuse staging, discarding or committing a conflicted file

`HermesGitClient.stage` stages each file with something to stage, one request per file, and refuses a conflicted file (`HermesGitRefusal.conflictedStage`) because staging it would mark it resolved. webui refuses to discard or commit a conflicted file, so none of those requests is sent for one either.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobileTests/GitWorkspaceViewModelTests.swift`

## Refuse unstaging a rename

`HermesGitClient.unstage` unstages each staged file with one request per file and refuses a rename (`HermesGitRefusal.renamedUnstage`). The host's row names only the rename's new path, so its old path's deletion would stay staged.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`

## Discard one file at a time and delete only when the confirmation said so

`HermesGitClient.discard` returns each file to HEAD one at a time. A staged file is unstaged first, so a file new in the index becomes untracked and goes too, since the host deletes an untracked file. Without `deleteUntracked` (a confirmation that didn't say so) a file that would be deleted is left alone. A conflicted file is refused, as webui refuses it, and so is a rename: the host's row names only its new path, so its old one couldn't be put back.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`

## Refuse a commit with nothing staged or with a conflict

`HermesGitClient.commit` commits what is staged, or only `files` (`commitSelected`), and never pushes in the same call. With nothing staged the host's commit route (`HermesREST.gitCommit`, `/api/git/review/commit`) runs `git add -A` first, so the client checks the staged count before sending and refuses an empty one; it also refuses while the repository has a conflict. A successful commit shows HEAD's short sha.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobile/Networking/Hermes/HermesREST.swift`, `HermesMobileTests/GitWorkspaceViewModelTests.swift`

## Refuse a push on a detached HEAD

`HermesGitClient.push` pushes the branch to its upstream, or to origin as its new upstream, naming the repository root. The host would skip a detached HEAD without a word, so one is refused (`HermesGitRefusal.detachedHead`) with webui's copy and never sent. The status is read again either way.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobileTests/GitWorkspaceViewModelTests.swift`

## List Hermes changes past the 200-file status cap from review/list

A Hermes host caps `status.files` at 200 but lists every change in `review/list`, so a change past the cap is still a row and the list isn't marked truncated. Such a row takes untracked and conflicted from its status letter. Whether a staged one also has worktree edits is unknown, so it opens its whole change against HEAD, never only the staged half.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobileTests/GitWorkspaceViewModelTests.swift`

## Confirm a worker checkout's folder and branch around every read

A worker's checkout can be removed or switch branch while its review is open (#2148). For a missing folder, or one left without its `.git`, `fs/git-root` walks up and answers the parent repository, and Git run in the leftover folder does the same, so a checkout nested in `.worktrees/` would show its parent's changes under the worker's name. `HermesCheckoutReader` therefore pins the head it opened with and, after each read, requires `git-root` to answer the checkout's own `path` and the branch (or a detached HEAD's sha) to be unchanged before returning anything. A read that finds either changed ends the whole review, not only the file it was for. A review also belongs to the row it was opened from, because the row names the worker. The host reads a row's branch when it lists it, but records the goal once per folder, so a branch found later may not be that worker's. `HermesCheckoutReview` therefore accepts only the branch its row listed or, for a row listed detached, the first commit it resolves, and keeps that through every refresh and retry. The row's branch keeps the host's spelling, though the host trims trailing whitespace from it. Anything else ends in the branch-changed error with no files or pull request, even a new commit on a detached HEAD. Going back reads the list again, so the row then shows the branch the folder is on now. Its client starts with `path` as its root instead of resolving one. The pull request comes from `git/review/pr-list` by branch name, because `ship-info` answers for whatever branch is checked out when it runs and names none. The host lists only the repository's own pull requests there, so one opened from a fork isn't shown. The head comes from the host's worktree list (`git/worktrees`), not from `git/status`: the status parser takes a branch from every record, so a renamed file called `# branch.head x` would make it report branch `x`. The list must hold exactly one entry whose path is the checkout's own, byte for byte once a Windows entry's forward slashes are turned into backslashes, and that entry must be either on a branch or detached. Anything else is refused, never answered from status instead. That refuses a submodule, a repository with a separate git directory and a checkout moved by hand, because Git lists those under another path. Each summary read with the change lists must also name the pinned head, which catches a checkout that switched and came back between two reads. The list trims a branch name's trailing whitespace and status doesn't, so a branch ending in a no-break space is refused, and a switch between two names that differ only there goes unseen until the next refresh. The host's reads aren't atomic, so a switch and return inside one read can still go unseen. The host resolves a symlink before it diffs an untracked file, so a link to a file in another checkout would show that file under the worker's name. The diff's header can't be trusted to tell them apart: git drops the leading slash of an absolute path, and prefixes and quoting are configurable. So for a diff that adds a whole file, and for a staged addition's text, the review also asks `fs/read-text` for the file's resolved `path` and shows it only when that is exactly the path it asked for, written with backslashes when the checkout's root is a Windows path. Windows spellings were checked offline only, never on a Windows host. Paths and branch names are compared byte for byte, because Linux can hold two Unicode spellings that Swift calls equal. Being inside the checkout isn't enough, because another worker's checkout can be nested there, so a linked file isn't shown even when its target is the worker's own. Both requests send the same absolute path, because the host expands a relative `~` or `file:` to somewhere else. Staged and branch diffs come from Git's own records of this checkout, so they can't show another one's files. They still follow links, so a changed link that Git tracks can show the diff of the file it points to in the same checkout. A review reads each file by the exact path the host listed, not the trimmed one the app displays, because ` .worktrees/x` and `.worktrees/x` are different files. The host itself trims a tracked file's name when it lists it, so the listed path can still name a file in a checkout nested in this one. A tracked folder can also be replaced by another checkout, whose text Git then compares with this one's. So every diff that reads the working tree is shown only when `fs/git-root` answers this checkout for that file, and a whole file is never shown for a row listed as modified. That also refuses an unstaged submodule change, because `diff.submodule=diff` would put the inner checkout's edits in it; staged and branch diffs of a submodule still open. A tracked name the host trimmed is refused or shows this checkout's own file of the trimmed name. It refuses what the host could respell: a name ending in whitespace, which the host trims, and a name containing `%` that is no longer on disk, which the host may decode to another file. It also refuses an empty branch diff, which means the listed name wasn't found; the host lists branch files with Git's quoting, so a name with non-ASCII characters can't be opened under This Branch. Two names that differ only in Unicode spelling, or a path listed twice (removed from the index but still on disk), share one row identity in the diff screen, so a review opens neither. The `fs/*` routes answer from a profile's SSH machine when it has one, while the Git routes always run on the host. The host records checkouts only for a local terminal, so a review sends the chat's own profile with both `fs/*` reads and refuses a chat whose terminal is SSH. A gateway doesn't report the terminal, so a profile moved to SSH after its workers ran is caught there only when the SSH machine lacks the same path. A refused file shows the usual load failure and leaves the rest of the review open. A file with both staged and unstaged edits opens its whole change against HEAD, since the review can't stage and would otherwise hide the staged half. Every write throws. A checkout's path is shown, unlike a repository root elsewhere, because it is what tells two checkouts apart.

Lives in: `HermesMobile/Networking/Hermes/HermesGitClient.swift`, `HermesMobile/Features/Chat/HermesDelegatedWork.swift`
