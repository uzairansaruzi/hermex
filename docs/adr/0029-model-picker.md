# 0029. Model picker and model names

Area: chat-composer

## Match model selections by provider and bare id

The webui server prefixes every model of a non-active provider with `@provider:` (`_apply_provider_prefix` in `api/config.py` @ 399cd7ab, verified on the live deployment, where `openai-codex` is active and its models are bare while `@deepseek:` and `@gemini:` ones are prefixed). The same model is therefore spelled differently depending on which provider is active, so a saved default written under one spelling stopped matching the catalog under the other and the picker showed no checkmark at all. `ServerCatalog` compares the bare id without the prefix. A provider named on either side, the prefix included, has to agree, so two providers offering the same bare id can't be confused; the deployment really serves `@gemini:gemini-2.5-flash` and `@google:gemini-2.5-flash` side by side. A selection that names no provider is the active provider's spelling, because the prefix is exactly what the server adds to everyone else, so it never matches a prefixed option, which would tick every provider offering the same bare id.

Lives in: `HermesMobile/Models/ServerCatalog.swift`, `HermesMobileTests/ModelCatalogTests.swift`

## Match in-flight model rows by id and provider

Two providers can offer the same bare id after the live catalog replaces a cached, prefixed id. The picker keys rows and marks a pending save by the pair of id and provider. This also keeps both choices visible when they share a single Favorites or Recent section.

Lives in: `HermesMobile/Features/Shared/ModelPickerSheet.swift`

## Search models by what the picker shows

The picker's search must find what the user sees on screen. A group whose display name matches the query keeps all of its models, so a provider stays findable by the name it is shown under: the id is spelled `openai-codex` where the header reads "OpenAI Codex", and matching only ids would answer "no models". Rows render the prettified label, so searching "GLM 5.3" must match `zai/glm-5.3-flash:local`, not only its raw id.

Lives in: `HermesMobile/Features/Shared/ModelPickerSheet.swift`

## Record a switch when the host confirms it

Hermes can ask the user to confirm the cost of a model or defer a switch until a turn finishes. The tap alone tells us neither which model ran nor whether the user accepted. The same activation that applies a preset records the new model and the one it replaced in that server’s history. A first switch can then offer the previous model as a shortcut. The webui session update records the pair when the returned selection agrees with the request.

If the catalog read after an accepted switch fails, the chat remembers the pair until a later read identifies the active model. Only a matching model and provider can add it to Recent or apply a preset. A new pick or a change of server, profile or session retires the pair.

Thinking and Fast replies identify the setting and value, but omit the model. Another client can switch away and back before the catalog recovers, even if this client receives no intervening session report. A change sent during verification applies to the session only. The chat remembers which fields changed so it can restore the untouched fields without saving an edit to the wrong model. If a settings request is still in flight when the catalog recovers, the chat waits for its reply.

A conflicting model or provider in a session report supersedes the pending switch and triggers a fresh catalog read. If the read fails, the next model report or explicit Thinking or Fast change retries it. The chat can save a new edit to a preset once it verifies the active model before sending the edit. Returning to the original model cannot activate the old switch or restore its preset.

A write still invalidates earlier catalog reads. A read started during a Thinking or Fast change can verify the model even if the settings reply arrives first. Only a model switch can make that newer read stale.

## Present a cost warning on the visible screen

A deferred switch can ask for confirmation while the user is browsing All Models. The open catalog presents that warning. Tapping a model hands presentation back to the chat or Model Settings immediately. SwiftUI can still report that the catalog is presented during dismissal, and a fast reply would otherwise send the warning to a view that has already left the window.

SwiftUI also writes `false` to the dialog binding as Duo replaces the presentation during a fold. Only the dialog actions settle the decision. A tap outside the popover invokes Cancel, while the replacement screen can present a still-pending warning.

## Keep an open picker with its chat across size changes

When Duo changes width, SwiftUI replaces the chat view. A text field can report lost focus while its old sheet disappears. The chat keeps the open picker’s query, scope, custom fields and last editing field for the new view. The new chat view suppresses its usual empty-chat autofocus while the picker is open so typing continues in the picker. Submitting or scrolling ends editing, and dismissing the catalog discards the draft.

## Save the webui server default model as a bare id

The custom entry's `.composer` mode needs both provider and model, because a model selected mid-session is always addressed by provider. `.serverDefault` commits a bare model id with no provider, which is what Settings has always sent. Only the composer prefills the provider field; prefilling it for the server default would quietly turn every bare-id save into a provider-scoped one.

Lives in: `HermesMobile/Features/Shared/ModelPickerSheet.swift`

## Prettify only model ids, never server-provided names

The catalog's `displayName` is the server-provided `name`/`label` when the webui transport carried one and falls back to the raw id otherwise, so exact, case-sensitive equality with the id is the signal that nothing was provided, and only that fallback is prettified. A server name renders verbatim because the server owns that string: prettifying "Team / Production" to "Production", or "Qwen-Max" (differing from `qwen-max` in case alone) to "Qwen Max", would rename someone else's model. This is display only: matching by id, favorites, and the `--session` string never see it.

Lives in: `HermesMobile/Models/ModelDisplayNames.swift`

## Keep the full GGUF quant in model tags

The tag keeps the quant's full component: `Q4_K_M` and `Q4_K_S` are different files that can appear together in the shortcut menu, so truncating to the family would render both as `Q4`. The `UD-` uploader prefix stays too, because it names a distinct build.

Lives in: `HermesMobile/Models/ModelDisplayNames.swift`

## Label and hide benched models

The server's stale-call circuit breaker benches a model after sessions abort several calls to it in a row. ``model.options`` reports that per provider row as ``breaker.models[<id>]`` with its window timestamps, and the app owns the wording: a row appends the localized " — rate limited", and the picker's eye toggle hides benched rows behind ``modelPicker.hidesRateLimitedModels``. The selected model stays in the list even while hiding is on: the picker never hides the model you are on.

Both the suffix and the hiding are display only. Search, favorites, recents, and the commit path keep working on the raw model id. A hidden model that is already selected still shows in the composer and stays selectable; a bench is a transient label, never a lockout.

Lives in: `HermesMobile/Networking/Hermes/HermesModelCatalog.swift`, `HermesMobile/Features/Shared/ModelPickerSheet.swift`
