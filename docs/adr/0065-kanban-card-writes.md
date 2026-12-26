# 0065. Kanban Card writes

Area: kanban

## Reread the Board after Hermes Card writes

A Hermes host's write reports no `changed` and can move other Cards too: a promoted dependent, a gated one. A new prerequisite can send a Ready dependent back to To Do, and a removed one can promote it. So once a Card write settles, `KanbanFeatureState.reloadBoardAfterHermesWrite` reads the Board again to show where the host put each Card (#1044).

Lives in: `HermesMobile/Features/Kanban/KanbanFeatureState.swift`

## Resolve links against the current Board

A detail response identifies related Cards by ID. The Board supplies titles and Status for links it contains, including the options in the searchable Prerequisite picker. A filtered or missing Card keeps its selectable ID. Opening a link uses a fresh detail request on the same Board. A read-only detail or unknown Status blocks writes even when the surrounding Board allows changes.

Lives in: `HermesMobile/Features/Kanban/KanbanCardDetailView.swift`, `HermesMobile/Features/Kanban/KanbanCardEditorView.swift`, `HermesMobile/Features/Kanban/KanbanFeatureState.swift`

## Resolve uncertain comments before sending again

Comments are permanent. When a write loses its response and the next read fails, the composer keeps the draft and waits for a refresh before accepting another send. A refresh that finds the original comment clears only a matching draft, leaving any new text intact.

Lives in: `HermesMobile/Features/Kanban/KanbanCardDetailState.swift`, `HermesMobile/Features/Kanban/KanbanCardDetailView.swift`

## Review competing Card edits before saving

A Card update can replace fields the editor never touched. During a conflict, select the local value for fields the user edited and the latest host value for other fields. Each editable difference can be selected independently. Applying the selection updates the draft and its comparison point. Save reads the Card again before sending anything because the host has no revision token. A second change reopens review. Leaving Running still needs confirmation, even if the Card only started running during the first edit.

Lives in: `HermesMobile/Features/Kanban/KanbanCardEditorState.swift`, `HermesMobile/Features/Kanban/KanbanCardEditorView.swift`, `HermesMobile/Features/Shared/EditReview.swift`

## Send a Card's assignee to a Hermes host only when it changed

`changesAssignee` on the Card update request says whether `assignee` differs from the server's Card the save replaces: the one the editor opened or the version the user reviewed. A Hermes host reassigns on any `assignee` it gets, and refuses a running Card's with a 409, so it gets one only when it changed (#1044). webui always gets it.

Lives in: `HermesMobile/Models/Kanban.swift`

## Offer no To Do when creating a Card on a Hermes host

`KanbanBackend.createStatuses` says where a Card can go on each server (#1044). A Hermes host promotes a To Do Card whose prerequisites are all done to Ready on its next dispatcher tick, so To Do never sticks: a Card goes to Triage or Ready, and the host itself puts it in To Do while a prerequisite is open. Only a Bulk Action moves Cards into Scheduled or Review, as on webui (#1677). webui keeps Triage, To Do and Ready.

Lives in: `HermesMobile/Models/Kanban.swift`

## Require a result to complete a Card outside Review on a Hermes host

`KanbanBackend.completionNeedsResult(from:)` says whether completing a Card needs a note of what was done. A Hermes host completes a Card outside Review only with a result, and refuses it without one with a 400 (#1677).

Lives in: `HermesMobile/Models/Kanban.swift`

## Accept the landings a Hermes host makes for a Status write

`KanbanBackend.accepts(_:requested:from:)` decides whether the Status the server now reports shows that a write took effect. webui lands a Card where it was asked. A Hermes host can land a blocked Card in Triage (a repeat block), and a Card asked into Ready (an unblock or a reopened review) in To Do while a prerequisite is open, or back in Review; those count as success.

Lives in: `HermesMobile/Models/Kanban.swift`

## Let Undo Archive run while the Board refreshes

Archiving on a Hermes host reloads the Board at once, so Undo is usually offered during a refresh. Other Card writes wait for a fresh Board; Undo reads the Card itself first, so `KanbanFeatureState.canRestoreArchivedCard` lets it run during a refresh or after a failed one. Offline, read-only and Board-wide operations still block it, and a blocked or failed Undo stays on offer as Try Again until another Card is archived: only the newest archive has an offer, and an older Undo never changes it.

A refresh already running when the host confirms a Card's Status can answer with the Board from before it and hide the restored Card, so `refreshBoard` reads the Board again before showing it.

Lives in: `HermesMobile/Features/Kanban/KanbanFeatureState.swift`

## Undo Archive to Ready, never to Done, on a Hermes host

`KanbanBackend.restoreStatus(after:)` gives the Status Undo Archive returns a Card to, or nil when Undo can't. A Hermes host restores only to an ordinary destination, so everything but Triage goes to Ready, except Done: the host refuses Done from Archived, and Ready would hand finished work back to the dispatcher. Such a Card is restored from the Archived filter. webui refuses a move to Running, so a Card archived while running gets no Undo there either.

Lives in: `HermesMobile/Models/Kanban.swift`
