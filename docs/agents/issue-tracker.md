# Issue Tracker: GitHub

Issues and PRDs for this repo live as GitHub issues. Use the `gh` CLI for issue operations.

## Repository

- GitHub repo: `uzairansaruzi/hermex`
- Remote: `https://github.com/uzairansaruzi/hermex.git`

Infer the repo from `git remote -v` when possible; `gh` does this automatically when run inside the clone.

## Conventions

- **Create an issue**: `gh issue create --title "..." --body "..."`
- **Read an issue**: `gh issue view <number> --comments`
- **List issues**: `gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'`
- **Comment on an issue**: `gh issue comment <number> --body "..."`
- **Apply a label**: `gh issue edit <number> --add-label "..."`
- **Remove a label**: `gh issue edit <number> --remove-label "..."`
- **Close an issue**: `gh issue close <number> --comment "..."`

Use heredocs for multi-line issue bodies and comments.

## Issue Body

Every issue opens with a plain header written for the owner, above the spec:

```markdown
**What the user gets:** one sentence.
**Why it matters:** who asked, or what breaks without it.
**Cost:** Small, Medium, or Large, and whether it needs the owner's hands on a phone.
```

- An issue the owner or an agent creates carries the header at the top of its body.
- On an outside reporter's issue, leave their words alone: the header goes in the owner's first triage comment.
- Do not write a `Priority: Pn` line. Order comes from the release milestone.

## Pull Requests as a Triage Surface

**PRs as a request surface: no.** Bug reports and feature requests belong in issues, not in PR comments. Review comments on an open PR are still actionable — triage and address them as described below.

## Branch and PR Workflow

GitHub Issues are the work queue; pull requests are the review and merge record.

- Pick implementation work from issues in the open release milestone (see Release Milestones) that are labeled `ready-for-agent`, unless the human selects another issue. The triage label says whether an issue is technically ready for an agent; the milestone says when.
- **Two-lane start gate:** `ready-for-agent` means technically specified, not standing permission to build features:
  - **Maintenance & clear bugs** (CI flakes, crashes, objective regressions, review follow-ups): agents may run autonomously in an owner-approved batch.
  - **Features & UX changes** (`enhancement`, parity items, new surfaces): never start coding just because an issue is in a milestone or labeled `ready-for-agent`. First present a short Keep / Icebox / Close pitch (what it adds, real evidence, and complexity) and get the owner's go-ahead; for non-trivial UI/flow changes, publish static mocks and wait for a pick before editing Swift views.
- Skip an issue assigned to someone other than the owner: that contributor has the go-ahead to build it (`CONTRIBUTING.md` § PR workflow).
- Once approved to start, `ready-for-agent` issues default to express mode (autonomous from approved plan to review-addressed PR). An issue also labeled `needs-manual-validation` forces staged mode, where the owner manually tests before the PR publishes. See `docs/agents/triage-labels.md`.
- Create a short `issue/<n>-slug` branch for one issue or narrow slice (no-issue branches use `chore/`/`fix/`).
- Commit completed, validated work locally with the matching handoff updates.
- Push feature branches and open PRs only when the human asks to publish/open a PR. Open them ready for review, not as drafts: the review bots only run on ready PRs.
- Use the PR for review: GitHub/Copilot review, CI, external agent review, and human comments should live there when possible.
- Address PR review comments by triaging them first; do not blindly accept automated review feedback.
- Merge into `master` only after validation passes, review feedback is resolved, and the human approves.
- Keep `master` buildable because it is the release-candidate branch.

## Release Milestones

- One open milestone per release, named for the marketing version (`1.9`). A serious bug found after a release ships gets a patch milestone (`1.9.1`).
- Cap an active release milestone at roughly 6–10 issues, with at most 2–3 labeled `needs-manual-validation` so phone testing does not bottleneck the release. Fold 2–3 small `ready-for-agent` CI flakes or review follow-ups into each release (or clear them in a cleanup sweep) so micro-issues do not pile up.
- Everything in the milestone is intended for that release. The release ships when the milestone has no open issues, no open issue is labeled `release-blocker`, and the gates in `TESTFLIGHT.md` pass.
- Close the milestone right after release (`TESTFLIGHT.md`), and close the `Release X.Y` issue once day-7 checks finish (or once superseded by the next release).
- To ship sooner, the owner moves what is left to the next milestone. Agents never add an issue to a milestone or take one out without the owner saying so.
- An issue with no milestone is backlog. Backlog is unranked.

## Triage Routine

Work from two saved GitHub filters instead of browsing the full open issue list:

- **Weekly inbox (10 minutes):** `is:open -label:ready-for-agent -label:ready-for-human -label:icebox -label:needs-info` plus `is:open label:needs-triage`. Empty each item into `ready-for-agent`, `ready-for-human`, `icebox`, `needs-info`, or close it.
- **Daily work:** `is:open milestone:"<current>"`. When browsing backlog outside the milestone, filter `-label:icebox`.

## Choosing the Next Release

The owner picks what goes into a milestone. An agent asked what to work on next offers a shortlist of about 10 candidates, each shown by its plain header and the evidence for it (who asked, reactions, what it unblocks), excluding `icebox` unless asked. It does not rank the whole backlog.

## Bulk Findings and Epics

- When an agent produces many findings at once (an audit, a review sweep), it gives the owner one list of plain one-liners, and only the ones the owner accepts become issues.
- Keep large comparisons and multi-part epics as a markdown checklist inside one umbrella issue. Promote a checklist item into a standalone GitHub issue only when it is pulled into the next milestone or explicitly selected by the owner — do not pre-file dozens of unscheduled child issues at once.

## Upstream Parity Tracking

- Track upstream parity in the thin, always-current index `docs/agents/feature-gap-index.md` (route group → status + priority + safety + one-line note).
- Create GitHub issues from a `roadmap` row in the index only when a specific gap becomes selected or ready for triage.
- Validate request/response shapes **just-in-time** at implementation time against the pinned upstream copy (not pre-cached in the index); record the validated shape, handler name, and upstream commit in the issue/PR, and reference the archived catalog section when its notes still help.

## Skill Semantics

When a skill says "publish to the issue tracker", create a GitHub issue.

When a skill says "fetch the relevant ticket", run `gh issue view <number> --comments`.
