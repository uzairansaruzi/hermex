# 0193. Model routing per Profile

Area: networking-hermes

## Read a Profile's config twice

`HermesModelRoutingClient` reads `GET /api/config` with and without `include_defaults=false`. The saved copy keeps `${VAR}` references; the merged one has the real keys in their place, and the host restores references in a list by position, so writing back a reordered merged list saves the keys as plain text. Edits therefore start from the saved copy. The merged copy shows what runs: an administrator's value replaces the saved one there, and `PUT /api/config` answers `ok` while leaving a pinned key out. When the two disagree on provider, model or a fallback's `base_url`, the setting is read-only. That includes a `base_url` holding a `${VAR}`, whose expansion looks the same as an administrator's URL. The merged URL is compared and never kept. A merged name missing from the saved copy shows as a dash, or Custom for delegated work: it may be an administrator's `${VAR}`, already expanded. The first read counts as the saved copy only when the merged one adds a setting to it or expands one of its `${VAR}`s. Otherwise the host may have ignored the parameter, and nothing can be edited. A value that merely differs isn't enough, because the config can change between the two reads (#2171).

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`

## Lock what can't be written back safely

The host replaces `fallback_providers` as a whole, so moving one entry sends every entry back. The list is read-only when an entry holds a literal credential, a masked one, a URL with credentials or a query, a literal HTTP header, a missing or hidden name, or a number `Double` can't hold, and when the older `fallback_model` is set, because the host appends it to the list. Delegated work is read-only with a `delegation.backend` other than `default`, which ignores its model, and with an endpoint of its own: clearing only the model leaves the endpoint and key in use, and changing the provider makes the host delete them. It is also read-only when the block isn't an object or holds an unusable value, because a write would replace what is there; with a `profile`, whose own model wins; and with a header or key in `request_overrides`, which the host would send to the newly chosen provider.

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`

## Refuse a Profile named `current`

`/api/config` reads `profile=current` as the dashboard's own Profile, while a real one can have that name. Hermex doesn't load or save routing for it.

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`

## Hide names that may be credentials

Config is hand-edited, so a model or provider can hold a key, a mask, a URL or a `${VAR}` that the merged copy expands. Hermex shows a dash, or Custom for delegated work, and never the merged value of a placeholder. Only an editable list keeps its raw entries, from the saved copy. Errors from these requests show Hermex's own text, since a refusal can quote the config. The same check refuses a custom model or provider typed into the picker.

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`, `HermesMobile/Features/Settings/HermesDefaultModelView.swift`

## Keep the delegated fallback states apart

A missing or null `delegation.fallback_providers` inherits the Profile's list, `[]` turns fallbacks off, and a list is delegated work's own. Delegated work with its own model or provider doesn't inherit, so a missing list shows None there and the saved value isn't touched: inheritance returns once the model is cleared.

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`, `HermesMobile/Features/Settings/HermesDefaultModelView.swift`

## Confirm a save by reading it back

`PUT /api/config` has no revision check. `HermesModelRoutes` reads again just before a write and stops when the setting differs from the one the edit started from, which narrows the race but can't close it. After a write, or one whose answer was lost, only another read decides whether it was saved. Try Again repeats the edit against its first starting point, so it can't undo a change made elsewhere. A load of the same Profile waits for a write still under way, or it could show the old value.

Lives in: `HermesMobile/Features/Settings/HermesDefaultModelView.swift`

## Tie each change to the Profile it was made on

A tap starts a task that can run after the page closed or another Profile loaded. Each action carries the `serial` of the load it was made on, and `HermesModelRoutes` drops it when that load is no longer current. Opening another load also dismisses the picker. The default model and routing don't save at the same time for one Profile, even after leaving it and coming back.

Lives in: `HermesMobile/Features/Settings/HermesDefaultModelView.swift`
