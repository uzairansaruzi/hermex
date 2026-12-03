# Triage Labels

The skills speak in terms of five canonical triage roles, and this repo adds `icebox` for long-horizon ideas. This file maps the six roles to the label strings used in this repo's issue tracker.

| Label in mattpocock/skills | Label in our tracker | Meaning |
| --- | --- | --- |
| `needs-triage` | `needs-triage` | Maintainer needs to evaluate this issue |
| `needs-info` | `needs-info` | Waiting on reporter for more information |
| `ready-for-agent` | `ready-for-agent` | Fully specified, ready for an AFK agent |
| `ready-for-human` | `ready-for-human` | Needs a human decision, mock pick, or hands-on implementation soon |
| `icebox` | `icebox` | Valid idea, not planned for the next couple of releases |
| `wontfix` | `wontfix` | Will not be actioned |

When a skill mentions a role, use the corresponding label string from this table.

Every open issue carries exactly one triage role. Agents apply and correct labels without asking; closing an issue or posting a public comment still needs the owner's approval.

`needs-info` means a question was asked publicly on the issue and the reporter has not answered it. An issue that is waiting on the owner soon is `ready-for-human`; long-horizon bets (new platforms, multi-week features not scheduled for the next couple of releases) take `icebox` instead so `ready-for-human` stays an actionable queue while community threads stay open.

## Routing flags

These labels combine with a triage role; they do not replace it.

| Label | Combines with | Meaning |
| --- | --- | --- |
| `needs-manual-validation` | `ready-for-agent` | The owner must manually test before the PR publishes, so implementation uses staged mode (human gate per stage) instead of express mode. |

Apply `needs-manual-validation` sparingly: only when automated tests genuinely cannot cover the risk (gestures, share extension, live activities, streaming UI).

| Label | Combines with | Meaning |
| --- | --- | --- |
| `upstream-change` | any triage role | The root cause is in hermes-webui/hermes-agent, not this app. Link the upstream issue on the ticket. As a client repo, a chunk of incoming bugs are really server bugs. |

| Label | Combines with | Meaning |
| --- | --- | --- |
| `release-blocker` | any triage role | Must be fixed before the next release ships. The release gate in `TESTFLIGHT.md` checks for it. |

Apply `release-blocker` at triage when a daily workflow is broken: sign-in, sending, streaming, a crash, or data loss. A bug report whose Impact is "Blocks work completely" is a prompt to check, not an automatic blocker.

| Label | Combines with | Meaning |
| --- | --- | --- |
| `via-triage` | `needs-triage` | A user's Hermes agent drafted the issue with `.github/triage/PLAYBOOK.md`. Check its diagnosis against the source before trusting it. Issues posted from an account that cannot label lose it; their body ends with a "Triaged by" line instead. |

> **Why no `needs-response` label?** It was considered ("maintainer replied, waiting on reporter") and judged redundant: `needs-info` already means the ball is in the reporter's court. Keep `needs-info` as the single waiting-on-reporter label.

## Other labels

| Label | Meaning |
| --- | --- |
| `duplicate` | The issue repeats an earlier one. Close it as a duplicate with a link to the original, rather than as not planned. |
| `improve` | A finding from a codebase audit. The one label for audit findings. |

## Component labels

`area:*` labels route external issue volume to the affected subsystem. They share one color family (`#006B75`), combine freely with the triage roles above, and an issue may carry more than one.

| Label | Covers |
| --- | --- |
| `area:streaming` | Streaming chat responses (SSE, run lifecycle) |
| `area:auth` | Login, session cookies, Keychain credentials |
| `area:voice` | Voice notes, dictation, speech-to-text |
| `area:live-activity` | Live Activities and Dynamic Island |
| `area:i18n` | Localization, RTL, plurals, translations |
| `area:share-extension` | Share extension |
| `area:widgets` | Home/lock screen widgets and App Intents |
| `area:settings` | Settings and appearance |
| `area:networking` | Connectivity, ATS, tunnels, Tailscale |
| `area:kanban` | Kanban Boards, Cards, and Dispatcher |

If the GitHub repository does not yet have these labels, create them before applying them.
