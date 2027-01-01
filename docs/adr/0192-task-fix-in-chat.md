# 0192. Fix in Chat for a failed Task

Area: tasks

## Give each failed run its own draft slot

A new session's draft is keyed by Profile and folder, and the shared text route appends to it, so using that route would join the error to an unrelated unsent New Chat and carry that chat's quotes and files along. `ConversationTarget.new` carries a `HermesNewChatSource`, here a `HermesTaskRunSource`: the Task's id and the run's, and drafts under `ChatDraftKey.Context.hermesTaskRun`. The host gives a job with no id the id `unknown`, which several Tasks can share, so those get no Fix in Chat.

Opening the same run again resumes what the user left there, in the folder the chat was in, which is saved with the draft and not in its key, as ADR 0198 does for a reply. The first accepted prompt moves the draft to the session's key and frees the slot. The slot goes with its Profile, connection or server.

Fix in Chat is disabled while that first message is sending, for the reason in ADR 0198 ("Don't reopen a reply's new chat while its first message is sending"). The check matches the run by its evidence, because the page may know more or less about the run than the draft did. `HermesNewChatSource` holds either a reply or a Task run, so a new chat never has both and their drafts can't mix (#2166, #2169).

Lives in: `HermesMobile/Features/Hermes/HermesConversation.swift`, `HermesMobile/Persistence/ChatDraftStore.swift`

## Identify a run by evidence, not by its row id

A metadata-only row is named `cron_output:<job>:exec:<index>`, counted from the newest attempt, so every new run renumbers the older ones, and `:latest` always names the newest. Keying by that id would open one failure's edited draft, or its output sheet, for another. `HermesCronClient` gives those rows an id built from their time instead: the attempt's `finished_at`, or `last_run_at` for `:latest`. A row without a usable time, or two attempts with the same one, gets a throwaway id and no Fix in Chat.

`HermesTaskRunSource` holds everything proven about the run: its row id, execution id, finish time and `last_run_at`. A saved draft matches when it shares any one of them and contradicts none: two different execution ids are two runs, whatever their times say. It then keeps the combined set. When several drafts match, only an exact one reopens; otherwise a new draft opens and the others stay as they are. So a draft started on the Task before history loads is found again from the run's row, and still is after that row gets older or a refused Run Now replaces `latest_execution`. Times are compared in whole milliseconds, all that `ISO8601DateFormatter` keeps.

One limit is accepted. An output file's row names no execution, so a draft started on the Task and never opened again while that row was provably the last run can't be found from the row later. A new draft opens instead, because guessing could show another run's diagnosis.

Lives in: `HermesMobile/Networking/Hermes/HermesCronClient.swift`, `HermesMobile/Models/CronRunHistory.swift`, `HermesMobile/Persistence/ChatDraftStore.swift`

## Check the Profile before leaving the Task

`openFix` reads `profiles.list` before it saves a draft or opens anything. When the job names no Profile, or the host doesn't serve it, the user stays on the Task with an alert; when the host can't be reached, the Task shows the error. It never falls back to the default Profile, which would diagnose the wrong setup. The chat is pushed from the Task, so Back returns there. Leaving the Task cancels the check, so a late answer saves and opens nothing.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`, `HermesMobile/Features/Tasks/TaskDetailView.swift`

## Break `@` references in host text

Hermes expands `@diff`, `@staged`, `@file:`, `@folder:`, `@git:`, `@url:` and any plugin's `@name:` wherever they appear in a prompt, including inside quotes and code fences (`agent/context_references.py`), and the agent can follow an `@session:` link. A Task's name or error can contain one, so sending the draft could attach files the user never chose. `FailedTaskRun` puts a visible space after such an `@`, as its last step, so neither redaction nor truncation can form a new one. Backticks and double quotes become apostrophes where they would close the error's fence or the name's quotes.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`

## Redact again, and keep only a URL's host

The host already redacts most secrets. The draft redacts again because it is copied into a chat and sent to a model. A quoted secret is hidden up to its closing quote, past any escaped ones, or to the end of the line when the quote is cut off. A URL keeps only its scheme and host, because webhook and signed URLs put the secret in the path or query, where no pattern can tell it from an ordinary word. The host's own mask can swallow a secret's opening quote and leave the rest (`API_KEY=*** rest"`), so everything after a masked credential goes too. Quoted secrets go before URLs, so a URL inside one can't swallow its closing quote. Only the first line of the error goes in, 300 characters at most, and never the run's output.

Lives in: `HermesMobile/Features/Tasks/TaskDetailViewModel.swift`
